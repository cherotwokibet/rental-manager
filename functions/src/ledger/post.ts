// The only code that writes money to Firestore. Used by Cloud Functions and
// by the import tool, so imported data goes through the same checks.
import type { Firestore, Transaction, DocumentReference } from "firebase-admin/firestore";
import { invoiceEntries, paymentEntry, project, reversalOf, splitPayment } from "../domain/ledger";
import type { Account, Invoice, LedgerEntry, Payment } from "../domain/types";

type NewEntry = Omit<LedgerEntry, "id">;

const agency = (db: Firestore, agencyId: string) => db.collection("agencies").doc(agencyId);

/**
 * Write `docs` (create-only) and `entries`, then recompute the lease and unit
 * balance projections, all in one transaction. create() fails if a document
 * already exists, which makes a repeated M-Pesa callback a no-op.
 */
async function commit(
  db: Firestore, agencyId: string, leaseId: string, unitId: string,
  docs: { ref: DocumentReference; data: object }[], entries: NewEntry[] | ((existing: LedgerEntry[]) => NewEntry[]),
  docData?: (made: NewEntry[]) => object,
): Promise<void> {
  const a = agency(db, agencyId);
  await db.runTransaction(async (tx: Transaction) => {
    for (const d of docs) {
      const snap = await tx.get(d.ref);
      if (snap.exists) throw new AlreadyPosted(d.ref.path);
    }
    // Entries live under their lease, so a transaction only locks that lease's ledger.
    const ledger = a.collection("leases").doc(leaseId).collection("ledgerEntries");
    const existing = await tx.get(ledger);
    const unitRef = a.collection("units").doc(unitId);
    const unit = await tx.get(unitRef);
    const all: LedgerEntry[] = existing.docs.map((s) => ({ id: s.id, ...(s.data() as NewEntry) }));
    const made = typeof entries === "function" ? entries(all) : entries;
    for (const d of docs) tx.create(d.ref, { ...d.data, ...(docData ? docData(made) : {}), createdAt: new Date().toISOString() });
    for (const e of made) {
      const ref = ledger.doc();
      tx.create(ref, { ...e, agencyId, createdAt: new Date().toISOString() });
      all.push({ id: ref.id, ...e });
    }
    const balance = project(all);
    tx.set(a.collection("leases").doc(leaseId), { balance }, { merge: true });
    // The unit shows its current tenant's balance. A late payment from a tenant who
    // has moved out updates their lease only, not the next tenant's unit card.
    const current = unit.get("currentLeaseId");
    if (!unit.exists || current === leaseId || current === undefined) {
      tx.set(unitRef, { balance, balanceLeaseId: leaseId }, { merge: true });
    }
  });
}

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
  await commit(db, agencyId, p.leaseId, p.unitId, [{ ref, data: p }],
    (existing) => splitPayment(existing, p.amountCents).map((a) => ({ ...base, account: a.account, amountCents: -a.amountCents })),
    (made) => ({ allocation: made.map((e) => ({ account: e.account, amountCents: -e.amountCents })) }));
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

export async function reverseEntry(
  db: Firestore, agencyId: string, leaseId: string, entryId: string, reason: string, by: string,
): Promise<void> {
  const a = agency(db, agencyId);
  const snap = await a.collection("leases").doc(leaseId).collection("ledgerEntries").doc(entryId).get();
  if (!snap.exists) throw new Error(`no ledger entry ${entryId}`);
  const e = { id: snap.id, ...(snap.data() as NewEntry) };
  const marker = a.collection("reversals").doc(`${leaseId}-${entryId}`); // one reversal per entry
  const at = new Date().toISOString();
  // A payment split across deposit, rent and water is reversed as a whole.
  await commit(db, agencyId, e.leaseId, e.unitId, [{ ref: marker, data: { entryId, reason, by } }], (existing) =>
    e.type === "payment" && e.ref
      ? existing.filter((x) => x.type === "payment" && x.ref === e.ref).map((x) => reversalOf(x, reason, at))
      : [reversalOf(e, reason, at)]);
}

/** Rebuild one lease's projection from its ledger (repair tool; should be a no-op). */
export async function rebuildBalance(db: Firestore, agencyId: string, leaseId: string, unitId: string) {
  await commit(db, agencyId, leaseId, unitId, [], []);
}
