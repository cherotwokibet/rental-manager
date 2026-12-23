// Payments the office records, reverses and moves. The money itself goes through ledger/post.
import type { Firestore } from "firebase-admin/firestore";
import { AlreadyPosted, movePayment, nextPaymentId, postPayment, ReversalError, reversePayment } from "./ledger/post";
import { formatKes } from "./domain/ledger";
import { nairobiPeriod } from "./domain/mpesa";
import { nairobiDate } from "./domain/reminders";
import { checkManualPayment, checkProof, ManualPaymentError, ManualPaymentInput } from "./domain/manualPayment";
import { openMonth } from "./domain/statementCarry";
import { closedMonths } from "./payouts";
import type { Payment } from "./domain/types";

/** Looks like a payment already recorded; the office may still record it (two equal cash payments in a day). */
export class PossibleDuplicate extends Error {}

const agency = (db: Firestore, agencyId: string) => db.collection("agencies").doc(agencyId);

/** The tenancy money goes on: the one named, or the unit's current one. */
async function tenancyOf(db: Firestore, agencyId: string, unitId: string, leaseId: string | null) {
  const a = agency(db, agencyId);
  const unit = await a.collection("units").doc(unitId).get();
  if (!unit.exists) throw new ManualPaymentError(`No unit ${unitId}`);
  const id = leaseId ?? (unit.get("currentLeaseId") as string | undefined);
  if (!id) throw new ManualPaymentError(`${unitId} has no tenant now. Pick the past tenant who paid`);
  const lease = await a.collection("leases").doc(id).get();
  if (!lease.exists || lease.get("unitId") !== unitId) throw new ManualPaymentError(`That tenancy is not on ${unitId}`);
  return { leaseId: id, unitId, landlordId: (lease.get("landlordId") ?? unit.get("landlordId")) as string };
}

/** The month whose landlord statement will count this money: its own, or the next one still open. */
const statementMonth = async (db: Firestore, agencyId: string, landlordId: string, period: string) =>
  openMonth(period, await closedMonths(db, agencyId, landlordId));

/** An M-Pesa code already in the books, or waiting in Unmatched payments, cannot be typed in a second time. */
async function mpesaId(db: Firestore, agencyId: string, receipt: string): Promise<string> {
  const a = agency(db, agencyId);
  const [paid, waiting] = await Promise.all([
    a.collection("payments").where("mpesaReceipts", "array-contains", receipt).get(),
    a.collection("reconciliationInbox").where("receipts", "array-contains", receipt).get(),
  ]);
  const live = paid.docs.find((d) => d.get("reversed") !== true);
  if (live) throw new ManualPaymentError(`${receipt} is already recorded on ${live.get("unitId")}. If that is the wrong unit, open it and move the payment`);
  if (waiting.docs.some((d) => d.get("status") === "open" || d.get("status") === "matching")) {
    throw new ManualPaymentError(`${receipt} is waiting in Unmatched payments. Match it to the unit there`);
  }
  return paid.empty ? receipt : nextPaymentId(db, agencyId, receipt);
}

export async function recordPayment(db: Firestore, agencyId: string, raw: Partial<ManualPaymentInput>, by: string, now = new Date()) {
  const i = checkManualPayment(raw, nairobiDate(now));
  const proof = checkProof(raw, i.reference, `paymentProofs/${agencyId}/${by}/`);
  const to = await tenancyOf(db, agencyId, i.unitId, i.leaseId);
  const payments = agency(db, agencyId).collection("payments");
  // The same tap sent twice (weak signal) is one payment.
  if (i.requestId && (await payments.doc(i.requestId).get()).exists) return { paymentId: i.requestId, statementPeriod: null };
  const paidAt = i.paidOn === nairobiDate(now) ? now.toISOString() : `${i.paidOn}T09:00:00.000Z`;

  let id = i.requestId ?? payments.doc().id;
  if (i.method === "mpesa") id = await mpesaId(db, agencyId, i.reference!);
  else if (!i.sureNotDuplicate) {
    const same = (await payments.where("leaseId", "==", to.leaseId).get()).docs.find((d) =>
      d.get("reversed") !== true && d.get("amountCents") === i.amountCents && nairobiDate(new Date(d.get("paidAt"))) === i.paidOn);
    if (same) throw new PossibleDuplicate(`${formatKes(i.amountCents)} for ${i.unitId} on that day is already recorded`);
    const ref = i.reference && i.method === "bank"
      ? (await payments.where("reference", "==", i.reference).get()).docs.find((d) => d.get("reversed") !== true) : undefined;
    if (ref) throw new PossibleDuplicate(`Reference ${i.reference} is already recorded on ${ref.get("unitId")} (${formatKes(ref.get("amountCents"))})`);
  }
  // Kept apart from the payment, which the tenant can read: the message shows the office phone's own balance.
  const proofRef = proof ? agency(db, agencyId).collection("paymentProofs").doc() : null;
  await proofRef?.create({ ...proof, addedBy: by, addedAt: now.toISOString() });
  const p: Payment = {
    id, ...to, amountCents: i.amountCents, account: "rent", method: i.method,
    mpesaReceipts: i.method === "mpesa" ? [i.reference!] : [], period: nairobiPeriod(paidAt), paidAt, source: "manual",
    flags: [`entered_by:${by}`], ...(i.method !== "mpesa" && i.reference ? { reference: i.reference } : {}),
    ...(proofRef ? { proofId: proofRef.id } : {}),
  };
  try {
    await postPayment(db, agencyId, p);
  } catch (e) {
    await proofRef?.delete();
    if (e instanceof AlreadyPosted) throw new ManualPaymentError("This payment is already recorded");
    throw e;
  }
  return { paymentId: id, statementPeriod: await statementMonth(db, agencyId, to.landlordId, p.period) };
}

const why = (reason: unknown) => {
  const r = String(reason ?? "").trim().slice(0, 200);
  if (r.length < 3) throw new ManualPaymentError("Say why, for the record");
  return r;
};
const once = (e: unknown): never => {
  if (e instanceof AlreadyPosted) throw new ManualPaymentError("This payment has already been reversed or moved");
  if (e instanceof ReversalError) throw new ManualPaymentError(e.message);
  throw e;
};

export async function undoPayment(db: Firestore, agencyId: string, paymentId: string, reason: unknown, by: string) {
  const p = await reversePayment(db, agencyId, paymentId, why(reason), by).catch(once);
  return { ok: true, statementPeriod: await statementMonth(db, agencyId, p.landlordId, p.period) };
}

export async function rehomePayment(
  db: Firestore, agencyId: string, paymentId: string, unitId: string, leaseId: string | null, reason: unknown, by: string,
) {
  const text = why(reason);
  const to = await tenancyOf(db, agencyId, unitId, leaseId);
  const p = await movePayment(db, agencyId, paymentId, to, text, by).catch(once);
  return { paymentId: p.id, statementPeriod: await statementMonth(db, agencyId, to.landlordId, p.period) };
}

