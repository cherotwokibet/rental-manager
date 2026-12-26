// Damage charges for current tenants, and the deposit settlement at move-out.
// Money goes through the ledger (postInvoice / postPayment) like everything else.
import type { DocumentSnapshot, Firestore } from "firebase-admin/firestore";
import { AlreadyPosted, postCreditRefund, postInvoice, postPayment } from "./ledger/post";
import { damageItems, depositHeld, DamageItem, settle, Settlement, validateItems } from "./domain/deposit";
import { nairobiPeriod } from "./domain/mpesa";
import { nairobiDate } from "./domain/reminders";
import type { LedgerEntry } from "./domain/types";

export class DamageError extends Error {}

/** The rent due date on or after `today` (YYYY-MM-DD), for a due day of the month. */
export function nextDueDate(today: string, dueDay: number): string {
  const [y, m, d] = today.split("-").map(Number);
  const due = (yy: number, mm: number) => `${yy}-${String(mm).padStart(2, "0")}-${String(dueDay).padStart(2, "0")}`;
  if (d <= dueDay) return due(y, m);
  return m === 12 ? due(y + 1, 1) : due(y, m + 1);
}

/** A current tenant pays for damage with their next rent: billed now, due on the next rent due date. */
export async function chargeDamage(db: Firestore, agencyId: string, leaseId: string, raw: unknown, by: string, now = new Date()) {
  const items = damageItems(raw);
  const errs = validateItems(items, false);
  if (errs.length) throw new DamageError(errs.join("; "));
  const a = db.collection("agencies").doc(agencyId);
  const lease = await a.collection("leases").doc(leaseId).get();
  if (!lease.exists) throw new DamageError(`no lease ${leaseId}`);
  if (lease.get("status") !== "active") throw new DamageError("This tenant has moved out: record damage in the deposit settlement instead");
  const agency = await a.get();
  const today = new Date(now.getTime() + 3 * 3_600_000).toISOString().slice(0, 10);
  const prior = await a.collection("invoices").where("leaseId", "==", leaseId).where("kind", "==", "damage").get();
  const id = `${leaseId}-damage-${prior.size + 1}`;
  const total = items.reduce((s, i) => s + i.amountCents, 0);
  await postInvoice(db, agencyId, {
    id, leaseId, unitId: lease.get("unitId"), landlordId: lease.get("landlordId"), period: nairobiPeriod(now.toISOString()),
    lines: items.map((i) => ({ account: "damage", amountCents: i.amountCents, description: `Damage: ${i.description}` })),
    totalCents: total, issuedAt: now.toISOString(), dueDate: nextDueDate(today, agency.get("settings.dueDay") ?? 5),
    source: "manual", ...({ kind: "damage", recordedBy: by } as object),
  });
  return { invoiceId: id, totalCents: total };
}

async function ledgerOf(db: Firestore, agencyId: string, leaseId: string): Promise<LedgerEntry[]> {
  const q = await db.collection("agencies").doc(agencyId).collection("leases").doc(leaseId).collection("ledgerEntries").get();
  return q.docs.map((d) => ({ id: d.id, ...(d.data() as Omit<LedgerEntry, "id">) }));
}

/** Water is billed by meter and nobody has typed the number at move-out: the last water is not on the balance yet. */
async function lastWaterWaits(db: Firestore, agencyId: string, lease: DocumentSnapshot): Promise<boolean> {
  if (lease.get("waterOut")) return false;
  const a = db.collection("agencies").doc(agencyId);
  const unit = await a.collection("units").doc(lease.get("unitId")).get();
  const propertyId = unit.get("propertyId") as string | undefined;
  return !!propertyId && !!(await a.collection("properties").doc(propertyId).get()).get("waterRateCents");
}

/** What settling would do, without posting anything (for the office to check first). */
export async function previewSettlement(db: Firestore, agencyId: string, leaseId: string, raw: unknown, deductUnpaid: boolean) {
  const items = damageItems(raw);
  const errs = validateItems(items, true);
  if (errs.length) throw new DamageError(errs.join("; "));
  const lease = await db.collection("agencies").doc(agencyId).collection("leases").doc(leaseId).get();
  if (!lease.exists) throw new DamageError(`no lease ${leaseId}`);
  const entries = await ledgerOf(db, agencyId, leaseId);
  return { waterWaits: await lastWaterWaits(db, agencyId, lease), items, settlement: settle(entries, depositHeld(entries, lease.get("depositHeldCents") ?? 0), items, deductUnpaid), lease };
}

/**
 * Move-out: the assessed damage is billed, the deposit pays it (and, if chosen,
 * unpaid rent and bills), and the rest is a refund due to the tenant. Once per lease.
 */
export async function settleDeposit(
  db: Firestore, agencyId: string, leaseId: string, raw: unknown, deductUnpaid: boolean, by: string, now = new Date(),
): Promise<{ settlement: Settlement; items: DamageItem[] }> {
  const a = db.collection("agencies").doc(agencyId);
  const { items, settlement: s, lease } = await previewSettlement(db, agencyId, leaseId, raw, deductUnpaid);
  const unit = await a.collection("units").doc(lease.get("unitId")).get();
  const leaving = lease.get("status") === "ended" || (unit.get("currentLeaseId") === leaseId && unit.get("status") === "notice");
  if (!leaving) throw new DamageError("Settle the deposit when the tenant has given notice or moved out");
  const at = now.toISOString();
  const period = nairobiPeriod(at);
  const tenant = await a.collection("tenants").doc(lease.get("tenantId")).get();
  // The settlement record is created first and only once: a second attempt stops here.
  const rec = a.collection("depositSettlements").doc(leaseId);
  try {
    await rec.create({
      leaseId, unitId: lease.get("unitId"), landlordId: lease.get("landlordId"), tenantId: lease.get("tenantId"),
      tenantName: tenant.get("name") ?? null, phone: (tenant.get("phones") as string[] | undefined)?.[0] ?? null,
      items, deductUnpaid, ...s, refundStatus: s.refundCents > 0 ? "due" : "none", status: "posting", settledBy: by, settledAt: at,
    });
  } catch (e) {
    if ((e as { code?: number }).code === 6) throw new DamageError("This deposit is already settled");
    throw e;
  }
  const base = { leaseId, unitId: lease.get("unitId"), landlordId: lease.get("landlordId") };
  if (items.length) {
    await postInvoice(db, agencyId, {
      id: `${leaseId}-moveout-damage`, ...base, period,
      lines: items.map((i) => ({ account: "damage", amountCents: i.amountCents, description: `Damage at move-out: ${i.description}` })),
      totalCents: items.reduce((t, i) => t + i.amountCents, 0), issuedAt: at, dueDate: nairobiDate(now), source: "moveout",
    }).catch((e) => { if (!(e instanceof AlreadyPosted)) throw e; });
  }
  if (s.appliedCents > 0) {
    await postPayment(db, agencyId, {
      id: `${leaseId}-deposit`, ...base, amountCents: s.appliedCents, account: "damage", method: "deposit", mpesaReceipts: [],
      period, paidAt: at, source: "deposit", flags: [`settled_by:${by}`], allocation: s.applied,
    }).catch((e) => { if (!(e instanceof AlreadyPosted)) throw e; });
  }
  // Money paid ahead leaves the ledger (as bills it paid, and as part of the refund), and comes back off the landlord's statement.
  if (s.creditCents > 0) {
    await postCreditRefund(db, agencyId, {
      id: `${leaseId}-credit`, ...base, amountCents: 0 - s.creditRefundCents, account: "rent", method: "deposit", mpesaReceipts: [],
      period, paidAt: at, source: "refund", flags: [`settled_by:${by}`], allocation: s.creditMoves,
    }).catch((e) => { if (!(e instanceof AlreadyPosted)) throw e; });
  }
  await rec.update({ status: "settled" });
  await lease.ref.update({ depositSettledAt: at, depositRefundCents: s.refundCents });
  return { settlement: s, items };
}

/** The office paid the refund (M-Pesa, bank or cash) and records how. */
export async function recordRefundPaid(db: Firestore, agencyId: string, leaseId: string, method: unknown, reference: unknown, by: string) {
  const m = String(method);
  if (!["mpesa", "bank", "cash"].includes(m)) throw new DamageError("How was it paid: mpesa, bank or cash?");
  const ref = String(reference ?? "").trim().slice(0, 40);
  if (m !== "cash" && !ref) throw new DamageError("Add the M-Pesa code or bank reference");
  const rec = db.collection("agencies").doc(agencyId).collection("depositSettlements").doc(leaseId);
  await db.runTransaction(async (tx) => {
    const r = await tx.get(rec);
    if (!r.exists) throw new DamageError("No settlement for this lease");
    if (r.get("refundStatus") !== "due") throw new DamageError(r.get("refundStatus") === "paid" ? "Already recorded as paid" : "No refund is due");
    tx.update(rec, { refundStatus: "paid", refundMethod: m, refundReference: ref || null, refundPaidBy: by, refundPaidAt: new Date().toISOString() });
  });
  return { ok: true };
}
