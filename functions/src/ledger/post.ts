// The only code that writes money to Firestore. Used by Cloud Functions and
// by the import tool, so imported data goes through the same checks.
import type { Firestore, Transaction, DocumentReference } from "firebase-admin/firestore";
import { invoiceEntries, paymentEntry, project, reversalOf, splitPayment } from "../domain/ledger";
import type { Account, Invoice, LedgerEntry, Payment } from "../domain/types";

type NewEntry = Omit<LedgerEntry, "id">;

const agency = (db: Firestore, agencyId: string) => db.collection("agencies").doc(agencyId);

/** What one transaction writes to one lease. */
interface Part {
  leaseId: string;
  unitId: string;
  /** Create-only: the whole transaction stops when one of these exists. */
  docs: { ref: DocumentReference; data: object }[];
  entries: NewEntry[] | ((existing: LedgerEntry[]) => NewEntry[]);
  docData?: (made: NewEntry[]) => object;
  /** Fields set on documents that already exist (a reversed payment is marked, never edited). */
  marks?: { ref: DocumentReference; data: object }[];
}

/**
 * Write each part's `docs` (create-only) and `entries`, then recompute the lease and unit
 * balance projections, all in one transaction. create() fails if a document
 * already exists, which makes a repeated M-Pesa callback a no-op.
 */
async function commitParts(db: Firestore, agencyId: string, parts: Part[]): Promise<void> {
  const a = agency(db, agencyId);
  await db.runTransaction(async (tx: Transaction) => {
    // Firestore wants every read before the first write.
    const read = [];
    for (const p of parts) {
      for (const d of p.docs) {
        const snap = await tx.get(d.ref);
        if (snap.exists) throw new AlreadyPosted(d.ref.path);
      }
      // Entries live under their lease, so a transaction only locks that lease's ledger.
      const ledger = a.collection("leases").doc(p.leaseId).collection("ledgerEntries");
      const existing = await tx.get(ledger);
      const unitRef = a.collection("units").doc(p.unitId);
      const unit = await tx.get(unitRef);
      const all: LedgerEntry[] = existing.docs.map((s) => ({ id: s.id, ...(s.data() as NewEntry) }));
      const made = typeof p.entries === "function" ? p.entries(all) : p.entries;
      read.push({ p, ledger, unitRef, unit, all, made });
    }
    const createdAt = new Date().toISOString();
    for (const { p, ledger, unitRef, unit, all, made } of read) {
      for (const d of p.docs) tx.create(d.ref, { ...d.data, ...(p.docData ? p.docData(made) : {}), createdAt });
      for (const m of p.marks ?? []) tx.set(m.ref, m.data, { merge: true });
      for (const e of made) {
        const ref = ledger.doc();
        tx.create(ref, { ...e, agencyId, createdAt });
        all.push({ id: ref.id, ...e });
      }
      const balance = project(all);
      tx.set(a.collection("leases").doc(p.leaseId), { balance }, { merge: true });
      // The unit shows its current tenant's balance. A late payment from a tenant who
      // has moved out updates their lease only, not the next tenant's unit card.
      const current = unit.get("currentLeaseId");
      if (!unit.exists || current === p.leaseId || current === undefined) {
        tx.set(unitRef, { balance, balanceLeaseId: p.leaseId }, { merge: true });
      }
    }
  });
}

const commit = (
  db: Firestore, agencyId: string, leaseId: string, unitId: string,
  docs: Part["docs"], entries: Part["entries"], docData?: Part["docData"],
) => commitParts(db, agencyId, [{ leaseId, unitId, docs, entries, docData }]);

export class AlreadyPosted extends Error {
  constructor(public path: string) { super(`already posted: ${path}`); }
}

export async function postInvoice(db: Firestore, agencyId: string, inv: Invoice): Promise<void> {
  const ref = agency(db, agencyId).collection("invoices").doc(inv.id);
  await commit(db, agencyId, inv.leaseId, inv.unitId, [{ ref, data: inv }], invoiceEntries(inv));
}

export async function postPayment(db: Firestore, agencyId: string, p: Payment): Promise<void> {
  const ref = agency(db, agencyId).collection("payments").doc(p.id);
  // Imported history keeps the sheet's own accounts, so import balances still match the sheet.
  if (p.source === "import") {
    await commit(db, agencyId, p.leaseId, p.unitId, [{ ref, data: p }], [paymentEntry(p)]);
    return;
  }
  const base = paymentEntry(p);
  // Deposit used at move-out: the settlement decides the accounts (damage first).
  if (p.source === "deposit") {
    if (!p.allocation?.length) throw new Error(`deposit payment ${p.id} needs an allocation`);
    const total = p.allocation.reduce((t, a) => t + a.amountCents, 0);
    if (total !== p.amountCents) throw new Error(`deposit payment ${p.id}: allocation ${total} != amount ${p.amountCents}`);
    await commit(db, agencyId, p.leaseId, p.unitId, [{ ref, data: p }],
      p.allocation.map((a) => ({ ...base, account: a.account, amountCents: -a.amountCents, description: "Paid from deposit" })));
    return;
  }
  await commitParts(db, agencyId, [splitPart(ref, p)]);
}

/** A payment put on what the tenant owes at that moment (splitPayment), with the split kept on the document. */
function splitPart(ref: DocumentReference, p: Payment): Part {
  const base = paymentEntry(p);
  return {
    leaseId: p.leaseId, unitId: p.unitId, docs: [{ ref, data: p }],
    entries: (existing) => splitPayment(existing, p.amountCents).map((a) => ({ ...base, account: a.account, amountCents: -a.amountCents })),
    docData: (made) => ({ allocation: made.map((e) => ({ account: e.account, amountCents: -e.amountCents })) }),
  };
}

/**
 * Rent paid ahead, given back at move-out. Kept in `payments` as money out (minus), so the
 * landlord's statement takes back what it had counted. `allocation` is per account: minus for
 * credit handed back or used up, plus for a bill that credit paid.
 */
export async function postCreditRefund(db: Firestore, agencyId: string, p: Payment): Promise<void> {
  const total = (p.allocation ?? []).reduce((t, a) => t + a.amountCents, 0);
  if (!p.allocation?.length || total !== p.amountCents || total > 0) throw new Error(`refund ${p.id}: allocation ${total} != amount ${p.amountCents}`);
  const ref = agency(db, agencyId).collection("payments").doc(p.id);
  await commit(db, agencyId, p.leaseId, p.unitId, [{ ref, data: p }], p.allocation.map((a) => ({
    leaseId: p.leaseId, unitId: p.unitId, landlordId: p.landlordId, type: "adjustment" as const, account: a.account,
    amountCents: -a.amountCents, period: p.period, effectiveAt: p.paidAt, ref: `payments/${p.id}`,
    description: a.amountCents < 0 ? "Paid ahead: refunded or used at move-out" : "Paid from money paid ahead",
  })));
}

/** Balance brought forward when a lease is first loaded. Positive = arrears, negative = credit. */
export async function postOpeningBalance(
  db: Firestore, agencyId: string,
  o: { leaseId: string; unitId: string; landlordId: string; account: Account; amountCents: number; period: string; effectiveAt: string; batchId: string },
): Promise<void> {
  const entry: NewEntry = {
    leaseId: o.leaseId, unitId: o.unitId, landlordId: o.landlordId, type: "opening_balance",
    account: o.account, amountCents: o.amountCents, period: o.period, effectiveAt: o.effectiveAt,
    ref: `importBatches/${o.batchId}`, description: "Balance brought forward",
  };
  // Marker doc keeps this idempotent per lease+account+batch.
  const ref = agency(db, agencyId).collection("openingBalances").doc(`${o.batchId}-${o.leaseId}-${o.account}`);
  await commit(db, agencyId, o.leaseId, o.unitId, [{ ref, data: entry }], [entry]);
}

export class ReversalError extends Error {}

const isReversed = (all: LedgerEntry[], id: string) => all.some((x) => x.type === "reversal" && x.reversesEntryId === id);

/** The part that takes a payment back off its lease. A payment split across deposit, rent and water goes as a whole. */
function reversalPart(db: Firestore, agencyId: string, p: Payment, reason: string, by: string, at: string, movedTo?: string): Part {
  const a = agency(db, agencyId);
  const ref = a.collection("payments").doc(p.id);
  return {
    leaseId: p.leaseId, unitId: p.unitId,
    docs: [{ ref: a.collection("reversals").doc(`payment-${p.id}`), data: { paymentId: p.id, leaseId: p.leaseId, reason, by, ...(movedTo ? { movedTo } : {}) } }],
    entries: (existing) => {
      const own = existing.filter((x) => x.type === "payment" && x.ref === `payments/${p.id}`);
      if (!own.length) throw new ReversalError("This payment is not on the tenant's statement");
      if (own.some((x) => isReversed(existing, x.id))) throw new AlreadyPosted(`reversals/payment-${p.id}`);
      return own.map((x) => reversalOf(x, reason, at));
    },
    marks: [{ ref, data: { reversed: true, reversedAt: at, reversedReason: reason, reversedBy: by, ...(movedTo ? { movedTo } : {}) } }],
  };
}

async function reversiblePayment(db: Firestore, agencyId: string, paymentId: string): Promise<Payment> {
  const snap = await agency(db, agencyId).collection("payments").doc(paymentId).get();
  if (!snap.exists) throw new ReversalError("No such payment");
  const p = { ...(snap.data() as Payment), id: snap.id };
  if (p.source === "deposit" || p.source === "refund") throw new ReversalError("This is part of the deposit settlement at move-out, so it cannot be changed here");
  if (p.reversed) throw new AlreadyPosted(`reversals/payment-${paymentId}`);
  return p;
}

/** Takes a payment off the tenant's account. The payment stays on record, marked as reversed. */
export async function reversePayment(db: Firestore, agencyId: string, paymentId: string, reason: string, by: string): Promise<Payment> {
  const p = await reversiblePayment(db, agencyId, paymentId);
  await commitParts(db, agencyId, [reversalPart(db, agencyId, p, reason, by, new Date().toISOString())]);
  return p;
}

/** A free id for money that is already on record under a reversed payment: ABC, then ABC-r2, ABC-r3... */
export async function nextPaymentId(db: Firestore, agencyId: string, paymentId: string): Promise<string> {
  const base = paymentId.replace(/-r\d+$/, "");
  const col = agency(db, agencyId).collection("payments");
  for (let n = 2; ; n++) if (!(await col.doc(`${base}-r${n}`).get()).exists) return `${base}-r${n}`;
}

/**
 * Moves a payment recorded on the wrong tenancy: off one and onto the other in one step, so the
 * money is never on both or on neither. It keeps its date, month and M-Pesa code. The first
 * document stays under the M-Pesa code, so a repeated callback still cannot post it again.
 */
export async function movePayment(
  db: Firestore, agencyId: string, paymentId: string, to: { leaseId: string; unitId: string; landlordId: string }, reason: string, by: string,
): Promise<Payment> {
  const p = await reversiblePayment(db, agencyId, paymentId);
  if (p.leaseId === to.leaseId) throw new ReversalError("The payment is already on this tenancy");
  if (p.method === "mpesa" && p.landlordId !== to.landlordId) {
    throw new ReversalError(`${to.unitId} belongs to another landlord; this M-Pesa money is on ${p.unitId}'s paybill`);
  }
  const id = await nextPaymentId(db, agencyId, paymentId);
  const moved: Payment = {
    id, ...to, amountCents: p.amountCents, account: p.account, method: p.method, mpesaReceipts: p.mpesaReceipts ?? [],
    period: p.period, paidAt: p.paidAt, source: "manual", flags: [...(p.flags ?? []), `moved_by:${by}`],
    ...(p.reference ? { reference: p.reference } : {}), ...(p.proofId ? { proofId: p.proofId } : {}), movedFrom: paymentId,
  };
  await commitParts(db, agencyId, [
    reversalPart(db, agencyId, p, reason, by, new Date().toISOString(), id),
    splitPart(agency(db, agencyId).collection("payments").doc(id), moved),
  ]);
  return moved;
}

/** Takes a wrong bill off the tenant's balance. The bill stays on record, marked as cancelled. */
export async function cancelInvoice(db: Firestore, agencyId: string, invoiceId: string, reason: string, by: string): Promise<void> {
  const a = agency(db, agencyId);
  const ref = a.collection("invoices").doc(invoiceId);
  const inv = await ref.get();
  if (!inv.exists) throw new ReversalError("No such bill");
  const at = new Date().toISOString();
  await commitParts(db, agencyId, [{
    leaseId: inv.get("leaseId"), unitId: inv.get("unitId"),
    docs: [{ ref: a.collection("reversals").doc(`invoice-${invoiceId}`), data: { invoiceId, leaseId: inv.get("leaseId"), reason, by } }],
    entries: (existing) => existing
      .filter((x) => x.type === "invoice" && x.ref === `invoices/${invoiceId}` && !isReversed(existing, x.id))
      .map((x) => reversalOf(x, reason, at)),
    marks: [{ ref, data: { cancelled: true, cancelledAt: at, cancelledReason: reason, cancelledBy: by } }],
  }]);
}

/** Cancels one ledger entry (a waived late fee, a wrong bill). An entry made by a payment reverses the whole payment. */
export async function reverseEntry(
  db: Firestore, agencyId: string, leaseId: string, entryId: string, reason: string, by: string,
): Promise<void> {
  const a = agency(db, agencyId);
  const snap = await a.collection("leases").doc(leaseId).collection("ledgerEntries").doc(entryId).get();
  if (!snap.exists) throw new Error(`no ledger entry ${entryId}`);
  const e = { id: snap.id, ...(snap.data() as NewEntry) };
  if (e.type === "payment" && e.ref) {
    await reversePayment(db, agencyId, e.ref.split("/")[1], reason, by);
    return;
  }
  const marker = a.collection("reversals").doc(`${leaseId}-${entryId}`); // one reversal per entry
  await commit(db, agencyId, e.leaseId, e.unitId, [{ ref: marker, data: { entryId, reason, by } }], [reversalOf(e, reason, new Date().toISOString())]);
}

/**
 * One-time repair for bills posted before ledger entries carried a due date: copies it from the
 * invoice and refreshes the balance. Amounts are never touched. Returns how many entries lacked it.
 */
export async function backfillDueDates(db: Firestore, agencyId: string, leaseId: string, dryRun = false) {
  const a = agency(db, agencyId);
  const leaseRef = a.collection("leases").doc(leaseId);
  return db.runTransaction(async (tx) => {
    const lease = await tx.get(leaseRef);
    const ledger = await tx.get(leaseRef.collection("ledgerEntries"));
    const unitRef = a.collection("units").doc(lease.get("unitId"));
    const unit = await tx.get(unitRef);
    const missing = ledger.docs.filter((d) => d.get("type") === "invoice" && !d.get("dueDate") && d.get("ref"));
    const refs = [...new Set(missing.map((d) => d.get("ref") as string))];
    const invoices = refs.length ? await tx.getAll(...refs.map((r) => a.collection("invoices").doc(r.split("/")[1]))) : [];
    const dueOf = new Map(invoices.map((i) => [`invoices/${i.id}`, i.get("dueDate") as string | undefined]));
    const fixes = missing.filter((d) => dueOf.get(d.get("ref")));
    const balance = project(ledger.docs.map((d) => ({
      id: d.id, ...(d.data() as NewEntry), ...(fixes.includes(d) ? { dueDate: dueOf.get(d.get("ref")) } : {}),
    })));
    if (!dryRun && fixes.length) {
      for (const d of fixes) tx.update(d.ref, { dueDate: dueOf.get(d.get("ref")) });
      tx.set(leaseRef, { balance }, { merge: true });
      if (unit.exists && unit.get("currentLeaseId") === leaseId) tx.set(unitRef, { balance, balanceLeaseId: leaseId }, { merge: true });
    }
    return { fixed: fixes.length, balance, before: lease.get("balance") as { totalCents?: number } | undefined };
  });
}

/** Rebuild one lease's projection from its ledger (repair tool; should be a no-op). */
export async function rebuildBalance(db: Firestore, agencyId: string, leaseId: string, unitId: string) {
  await commit(db, agencyId, leaseId, unitId, [], []);
}
