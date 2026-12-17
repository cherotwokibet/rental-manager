// Daraja C2B validation and confirmation, shared by the HTTP callbacks and by
// demo/mock tooling so every simulated payment goes through the same matching.
import type { DocumentReference, Firestore } from "firebase-admin/firestore";
import { logger } from "firebase-functions";
import { AlreadyPosted, postPayment } from "../ledger/post";
import { ACCEPT, REJECT_ACCOUNT, REJECT_AMOUNT, C2BCallback, accountKey, amountCents, nairobiPeriod, parseTransTime } from "../domain/mpesa";
import type { Payment } from "../domain/types";
import { phoneLast3 } from "../domain/inboxMatch";

/** Create a document unless it already exists (Daraja repeats callbacks). */
async function createOnce(ref: DocumentReference, data: object) {
  try { await ref.create(data); } catch (e) { if ((e as { code?: number }).code !== 6 /* ALREADY_EXISTS */) throw e; }
}

/**
 * Landlord by paybill, then where the money goes by the account the tenant typed:
 * a let unit's code pays its current tenancy; a tenancy's own number (e.g.
 * KIL-B4-L1, sent to former tenants who still owe) pays that tenancy, even after
 * the tenant has moved out and someone else lives in the unit.
 */
export async function findUnit(db: Firestore, b: C2BCallback) {
  const landlords = await db.collectionGroup("landlords")
    .where("paybill.shortcode", "==", String(b.BusinessShortCode)).limit(1).get();
  const landlord = landlords.docs[0];
  if (!landlord) return { landlord: undefined, agencyRef: undefined, unit: undefined };
  const agencyRef = landlord.ref.parent.parent!;
  const key = accountKey(b.BillRefNumber);
  const units = key
    ? await agencyRef.collection("units").where("landlordId", "==", landlord.id).where("accountKey", "==", key).limit(1).get()
    : undefined;
  const unit = units?.docs[0];
  if (unit?.get("currentLeaseId")) return { landlord, agencyRef, unit, leaseId: unit.get("currentLeaseId") as string };
  const byLease = /^(.+)L(\d{1,3})$/.exec(key);
  if (byLease) {
    const u = (await agencyRef.collection("units").where("landlordId", "==", landlord.id).where("accountKey", "==", byLease[1]).limit(1).get()).docs[0];
    const lease = u ? await agencyRef.collection("leases").doc(`${u.id}-L${Number(byLease[2])}`).get() : undefined;
    if (u && lease?.exists) return { landlord, agencyRef, unit: u, leaseId: lease.id };
  }
  // An account staff taught us when matching from the inbox ("ROOM 7" means KS-7).
  if (key) {
    const alias = await agencyRef.collection("accountAliases").doc(`${landlord.id}_${key}`).get();
    const u = alias.exists ? await agencyRef.collection("units").doc(alias.get("unitId")).get() : undefined;
    if (u?.get("currentLeaseId") && u.get("landlordId") === landlord.id) return { landlord, agencyRef, unit: u, leaseId: u.get("currentLeaseId") as string };
  }
  return { landlord, agencyRef, unit: undefined, leaseId: undefined };
}

export async function validateC2B(db: Firestore, b: C2BCallback) {
  if (!(Number(b?.TransAmount) > 0)) return REJECT_AMOUNT;
  const { unit } = await findUnit(db, b);
  return unit ? ACCEPT : REJECT_ACCOUNT;
}

export type ConfirmOutcome =
  | { kind: "posted" | "duplicate"; agencyId: string; unitId: string; paymentId: string }
  | { kind: "inbox"; agencyId: string; inboxId: string }
  | { kind: "unrouted"; transId: string };

/** Post a confirmed payment once; unmatched money goes to the inbox, unknown paybills to unroutedPayments. */
export async function confirmC2B(db: Firestore, b: C2BCallback): Promise<ConfirmOutcome> {
  const { landlord, agencyRef, unit, leaseId } = await findUnit(db, b);
  const paidAt = parseTransTime(b.TransTime);
  const transId = String(b.TransID).toUpperCase();
  if (agencyRef && landlord && unit && leaseId) {
    const p: Payment = {
      id: transId, leaseId, unitId: unit.id, landlordId: landlord.id,
      amountCents: amountCents(b.TransAmount), account: "rent", method: "mpesa", mpesaReceipts: [transId],
      period: nairobiPeriod(paidAt), paidAt, source: "daraja", flags: [],
    };
    try {
      await postPayment(db, agencyRef.id, p);
      return { kind: "posted", agencyId: agencyRef.id, unitId: unit.id, paymentId: transId };
    } catch (e) {
      if (!(e instanceof AlreadyPosted)) throw e;
      return { kind: "duplicate", agencyId: agencyRef.id, unitId: unit.id, paymentId: transId };
    }
  }
  if (agencyRef) {
    // create(), not set(): a repeated callback must not reopen an item staff already matched.
    await createOnce(agencyRef.collection("reconciliationInbox").doc(transId), {
      nameAsWritten: [b.FirstName, b.MiddleName, b.LastName].filter(Boolean).join(" "),
      accountAsTyped: b.BillRefNumber ?? null, amountCents: amountCents(b.TransAmount),
      receipts: [transId], status: "open", source: `M-Pesa paybill ${b.BusinessShortCode}`,
      // M-Pesa masks or hashes the payer's number; the last three digits still help find the tenant.
      phoneLast3: phoneLast3(b.MSISDN), paidAt,
      landlordId: landlord?.id ?? null, createdAt: new Date().toISOString(), flags: ["unknown_account"],
    });
    return { kind: "inbox", agencyId: agencyRef.id, inboxId: transId };
  }
  // A paybill registered to us but not on any landlord: keep the money on record, never drop it.
  logger.error("payment to unknown paybill", { shortcode: b.BusinessShortCode, transId });
  await createOnce(db.collection("unroutedPayments").doc(transId), {
    shortcode: String(b.BusinessShortCode), accountAsTyped: b.BillRefNumber ?? null,
    amountCents: amountCents(b.TransAmount), paidAt, receivedAt: new Date().toISOString(), status: "open",
  });
  return { kind: "unrouted", transId };
}
