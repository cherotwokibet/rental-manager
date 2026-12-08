// Daraja C2B validation and confirmation, shared by the HTTP callbacks and by
// demo/mock tooling so every simulated payment goes through the same matching.
import type { DocumentReference, Firestore } from "firebase-admin/firestore";
import { logger } from "firebase-functions";
import { AlreadyPosted, postPayment } from "../ledger/post";
import { ACCEPT, REJECT_ACCOUNT, REJECT_AMOUNT, C2BCallback, accountKey, amountCents, nairobiPeriod, parseTransTime } from "../domain/mpesa";
import type { Payment } from "../domain/types";

/** Create a document unless it already exists (Daraja repeats callbacks). */
async function createOnce(ref: DocumentReference, data: object) {
  try { await ref.create(data); } catch (e) { if ((e as { code?: number }).code !== 6 /* ALREADY_EXISTS */) throw e; }
}

/** Landlord by paybill, then a let unit of that landlord by the account the tenant typed. */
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
  return { landlord, agencyRef, unit: unit?.get("currentLeaseId") ? unit : undefined };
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
  const { landlord, agencyRef, unit } = await findUnit(db, b);
  const paidAt = parseTransTime(b.TransTime);
  const transId = String(b.TransID).toUpperCase();
  if (agencyRef && landlord && unit) {
    const p: Payment = {
      id: transId, leaseId: unit.get("currentLeaseId"), unitId: unit.id, landlordId: landlord.id,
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
