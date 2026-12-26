// Expenses, monthly repeats, landlord advances and the payout steps
// (checked, approved, paid). Only Cloud Functions write these; every change
// records who made it.
//   agencies/{a}/expenses/{id}           one-off costs, deducted on that month's statement
//   agencies/{a}/recurringExpenses/{id}  monthly costs (caretaker wage, security...)
//   agencies/{a}/advances/{id}           money advanced to a landlord, recovered monthly
//   agencies/{a}/payouts/{landlord-period}
import { FieldValue, Firestore, Transaction } from "firebase-admin/firestore";
import {
  AdvanceRow, ExpenseError, locksStatement, nextStatus, PayoutAction, PayoutError, PayoutStatus, previousPeriod,
  validateAdvance, validateExpense, ExpenseInput, AdvanceInput,
} from "./domain/payouts";
import { nairobiDate } from "./domain/reminders";
import { monthName } from "./domain/statementEmail";
import { ClosedStatement, countedTwice } from "./domain/statementCarry";

const agency = (db: Firestore, a: string) => db.collection("agencies").doc(a);
export const payoutId = (landlordId: string, period: string) => `${landlordId}-${period}`;

async function payoutStatus(db: Firestore, agencyId: string, landlordId: string, period: string): Promise<PayoutStatus | undefined> {
  const p = await agency(db, agencyId).collection("payouts").doc(payoutId(landlordId, period)).get();
  return p.exists ? (p.get("status") as PayoutStatus) : undefined;
}

async function refuseIfLocked(db: Firestore, agencyId: string, landlordId: string, period: string) {
  if (locksStatement(await payoutStatus(db, agencyId, landlordId, period))) {
    throw new ExpenseError(`The ${monthName(period)} payout for this landlord is already approved. Ask an admin to reopen it, or put this on next month.`);
  }
}

async function building(db: Firestore, agencyId: string, propertyId: string, unitId: string | null) {
  const p = await agency(db, agencyId).collection("properties").doc(propertyId).get();
  if (!p.exists) throw new ExpenseError("No such building");
  if (unitId) {
    const u = await agency(db, agencyId).collection("units").doc(unitId).get();
    if (!u.exists || u.get("propertyId") !== propertyId) throw new ExpenseError("That unit is not in this building");
  }
  return { landlordId: p.get("landlordId") as string, propertyName: (p.get("name") as string) ?? propertyId };
}

export async function recordExpense(db: Firestore, agencyId: string, input: Partial<ExpenseInput>, by: string) {
  const e = validateExpense(input);
  const b = await building(db, agencyId, e.propertyId, e.unitId);
  await refuseIfLocked(db, agencyId, b.landlordId, e.period);
  const ref = agency(db, agencyId).collection("expenses").doc();
  await ref.create({ ...e, ...b, source: "office", createdAt: new Date().toISOString(), createdBy: by });
  return { expenseId: ref.id, landlordId: b.landlordId };
}

export async function cancelExpense(db: Firestore, agencyId: string, expenseId: string, reason: string, by: string) {
  const ref = agency(db, agencyId).collection("expenses").doc(expenseId);
  const e = await ref.get();
  if (!e.exists) throw new ExpenseError("No such expense");
  if (e.get("cancelled") === true) return { ok: true };
  if (String(e.get("source") ?? "").startsWith("repair") || expenseId.startsWith("repair-")) {
    throw new ExpenseError("Repair costs are changed on the repair ticket");
  }
  if (!String(reason ?? "").trim()) throw new ExpenseError("Give a reason");
  await refuseIfLocked(db, agencyId, e.get("landlordId"), e.get("period"));
  await ref.update({ cancelled: true, cancelledReason: String(reason).trim().slice(0, 120), cancelledBy: by, cancelledAt: new Date().toISOString() });
  return { ok: true };
}

export async function addRecurringExpense(db: Firestore, agencyId: string, input: Partial<ExpenseInput>, by: string) {
  const e = validateExpense(input);
  const b = await building(db, agencyId, e.propertyId, e.unitId);
  await refuseIfLocked(db, agencyId, b.landlordId, e.period);
  const ref = agency(db, agencyId).collection("recurringExpenses").doc();
  const { period, reference: _r, ...rest } = e;
  await ref.create({ ...rest, ...b, startPeriod: period, endPeriod: null, createdAt: new Date().toISOString(), createdBy: by });
  return { recurringId: ref.id };
}

/** Stops a monthly cost: it no longer applies from `fromPeriod` on. */
export async function stopRecurringExpense(db: Firestore, agencyId: string, id: string, fromPeriod: string, by: string) {
  const ref = agency(db, agencyId).collection("recurringExpenses").doc(id);
  const r = await ref.get();
  if (!r.exists) throw new ExpenseError("No such monthly expense");
  if (!/^\d{4}-\d{2}$/.test(fromPeriod)) throw new ExpenseError("Month must be YYYY-MM");
  await refuseIfLocked(db, agencyId, r.get("landlordId"), fromPeriod);
  const end = previousPeriod(fromPeriod);
  await ref.update({ endPeriod: end < r.get("startPeriod") ? previousPeriod(r.get("startPeriod")) : end, stoppedBy: by, stoppedAt: new Date().toISOString() });
  return { ok: true };
}

export async function recordAdvance(db: Firestore, agencyId: string, input: Partial<AdvanceInput>, by: string) {
  const v = validateAdvance(input);
  const l = await agency(db, agencyId).collection("landlords").doc(v.landlordId).get();
  if (!l.exists) throw new ExpenseError("No such landlord");
  const ref = agency(db, agencyId).collection("advances").doc();
  await ref.create({
    ...v, landlordName: l.get("name"), recoveries: {}, recoveredCents: 0, status: "active",
    createdAt: new Date().toISOString(), createdBy: by,
  });
  return { advanceId: ref.id };
}

export async function cancelAdvance(db: Firestore, agencyId: string, id: string, by: string) {
  const ref = agency(db, agencyId).collection("advances").doc(id);
  const a = await ref.get();
  if (!a.exists) throw new ExpenseError("No such advance");
  if ((a.get("recoveredCents") ?? 0) > 0) throw new ExpenseError("Part of this advance is already recovered; it cannot be cancelled");
  await ref.update({ status: "cancelled", cancelledBy: by, cancelledAt: new Date().toISOString() });
  return { ok: true };
}

/** Rows for the statement calculation. */
export async function statementExtras(db: Firestore, agencyId: string, landlordId: string) {
  const a = agency(db, agencyId);
  const [recurring, advances] = await Promise.all([
    a.collection("recurringExpenses").where("landlordId", "==", landlordId).get(),
    a.collection("advances").where("landlordId", "==", landlordId).get(),
  ]);
  return {
    recurring: recurring.docs.map((d) => ({
      id: d.id, description: d.get("description"), unitId: d.get("unitId") ?? null, amountCents: d.get("amountCents"),
      startPeriod: d.get("startPeriod"), endPeriod: d.get("endPeriod") ?? null,
      category: d.get("category") ?? null, propertyId: d.get("propertyId") ?? null,
    })),
    advances: advances.docs.map((d) => ({
      id: d.id, description: d.get("description"), amountCents: d.get("amountCents"), installmentCents: d.get("installmentCents"),
      startPeriod: d.get("startPeriod"), recoveries: d.get("recoveries") ?? {}, status: d.get("status"),
    }) as AdvanceRow),
  };
}

/** The statements behind this landlord's approved and paid payouts. */
export async function closedStatements(
  db: Firestore, agencyId: string, landlordId: string, tx?: Transaction,
): Promise<(ClosedStatement & { leftOutPaymentIds?: string[] })[]> {
  const a = agency(db, agencyId);
  const q = a.collection("payouts").where("landlordId", "==", landlordId);
  const payouts = await (tx ? tx.get(q) : q.get());
  const refs = payouts.docs.filter((p) => locksStatement(p.get("status")) && p.get("statementId"))
    .map((p) => a.collection("landlordStatements").doc(p.get("statementId")));
  if (!refs.length) return [];
  return (await (tx ? tx.getAll(...refs) : db.getAll(...refs))).filter((s) => s.exists).map((s) => ({
    period: s.get("period"), generatedAt: s.get("generatedAt") ?? "", countedPaymentIds: s.get("countedPaymentIds"),
    carriedItems: s.get("carriedItems"), leftOutPaymentIds: s.get("leftOutPaymentIds"),
  }));
}

/** Months of this landlord that are approved or paid. */
export async function closedMonths(db: Firestore, agencyId: string, landlordId: string): Promise<Set<string>> {
  const q = await agency(db, agencyId).collection("payouts").where("landlordId", "==", landlordId).get();
  return new Set(q.docs.filter((p) => locksStatement(p.get("status"))).map((p) => p.get("period") as string));
}

/** Called before a statement is made: refuses a month whose payout is approved or paid. */
export async function assertStatementOpen(db: Firestore, agencyId: string, landlordId: string, period: string) {
  const s = await payoutStatus(db, agencyId, landlordId, period);
  if (locksStatement(s)) throw new PayoutError(`The ${monthName(period)} payout is ${s}; reopen it before making a new statement`);
}

/** After a statement is made: its payout goes (back) to draft with the new figures. */
export async function payoutForStatement(
  db: Firestore, agencyId: string, statementId: string, s: { landlordId: string; landlordName: string; period: string; totals: { netPayoutCents: number } },
  version: number, by: string,
) {
  const ref = agency(db, agencyId).collection("payouts").doc(payoutId(s.landlordId, s.period));
  await ref.set({
    landlordId: s.landlordId, landlordName: s.landlordName, period: s.period, statementId, version,
    netPayoutCents: s.totals.netPayoutCents, status: "draft", updatedAt: new Date().toISOString(),
    checkedBy: null, checkedAt: null, approvedBy: null, approvedAt: null,
    history: FieldValue.arrayUnion({ step: "statement", version, by, at: new Date().toISOString() }),
  }, { merge: true });
}

export interface PayoutDetails { method?: string; reference?: string; paidOn?: string; note?: string }

/** One step on a landlord's payout. Approving records each advance recovery; reopening takes it back. */
export async function payoutStep(
  db: Firestore, agencyId: string, landlordId: string, period: string, action: PayoutAction, role: string, by: string, d: PayoutDetails = {},
) {
  const a = agency(db, agencyId);
  const ref = a.collection("payouts").doc(payoutId(landlordId, period));
  return db.runTransaction(async (tx) => {
    const p = await tx.get(ref);
    if (!p.exists) throw new PayoutError("Make the statement first");
    const from = p.get("status") as PayoutStatus;
    const to = nextStatus(from, action, role);
    const now = new Date().toISOString();
    const st = await tx.get(a.collection("landlordStatements").doc(p.get("statementId")));
    const items = (st.get("advanceItems") ?? []) as { id: string; amountCents: number }[];
    const advRefs = items.map((i) => a.collection("advances").doc(i.id));
    const advs = await Promise.all(advRefs.map((r) => tx.get(r)));
    if (action === "approve") {
      const twice = countedTwice({
        period, generatedAt: st.get("generatedAt") ?? "", countedPaymentIds: st.get("countedPaymentIds"), carriedItems: st.get("carriedItems"),
      }, await closedStatements(db, agencyId, landlordId, tx));
      if (twice.length) throw new PayoutError("Another month was approved since this statement was made, and it counts some of the same payments. Make this statement again first");
    }
    const update: Record<string, unknown> = { status: to, updatedAt: now };
    if (action === "check") Object.assign(update, { checkedBy: by, checkedAt: now });
    if (action === "approve") {
      Object.assign(update, { approvedBy: by, approvedAt: now, sameCheckerAndApprover: p.get("checkedBy") === by });
      advs.forEach((adv, n) => {
        if (!adv.exists) return;
        const rec = { ...(adv.get("recoveries") ?? {}), [period]: items[n].amountCents };
        const total = Object.values(rec).reduce((s: number, c) => s + (c as number), 0);
        tx.update(advRefs[n], { recoveries: rec, recoveredCents: total, status: total >= adv.get("amountCents") ? "cleared" : "active" });
      });
    }
    if (action === "reopen") {
      Object.assign(update, { checkedBy: null, checkedAt: null, approvedBy: null, approvedAt: null, reopenNote: String(d.note ?? "").slice(0, 120) || null });
      if (from === "approved") {
        advs.forEach((adv, n) => {
          if (!adv.exists) return;
          const rec = { ...(adv.get("recoveries") ?? {}) };
          delete rec[period];
          const total = Object.values(rec).reduce((s: number, c) => s + (c as number), 0);
          tx.update(advRefs[n], { recoveries: rec, recoveredCents: total, status: adv.get("status") === "cancelled" ? "cancelled" : "active" });
        });
      }
    }
    if (action === "pay") {
      const method = String(d.method ?? "");
      if (!["mpesa", "bank", "cheque", "cash"].includes(method)) throw new PayoutError("How was it paid? M-Pesa, bank, cheque or cash");
      const reference = String(d.reference ?? "").trim();
      if (method !== "cash" && reference.length < 4) throw new PayoutError("Enter the M-Pesa code, bank reference or cheque number");
      const paidOn = String(d.paidOn ?? nairobiDate(new Date(now)));
      if (!/^\d{4}-\d{2}-\d{2}$/.test(paidOn)) throw new PayoutError("Paid on must be YYYY-MM-DD");
      Object.assign(update, { paidBy: by, paidAt: now, method, reference: reference.toUpperCase() || null, paidOn });
    }
    update.history = FieldValue.arrayUnion({ step: action, by, at: now, ...(d.note ? { note: String(d.note).slice(0, 120) } : {}) });
    tx.update(ref, update);
    return { status: to };
  });
}
