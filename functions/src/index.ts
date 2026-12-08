// Cloud Functions entry points. All money logic lives here (and in ledger/),
// apps only read Firestore and call these.
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { onCall, onRequest, HttpsError, CallableRequest } from "firebase-functions/v2/https";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { logger } from "firebase-functions";
import { AlreadyPosted, postInvoice, postPayment, reverseEntry } from "./ledger/post";
import { toCents } from "./domain/ledger";
import type { Invoice, Payment } from "./domain/types";

initializeApp();
const db = getFirestore();
const REGION = "africa-south1"; // GUESS: nearest Firebase region to Kenya

/** Callers carry custom claims { agencyId, role } set when staff are invited. */
function requireStaff(req: CallableRequest, agencyId: string, roles = ["admin", "accounts"]) {
  const t = req.auth?.token as { agencyId?: string; role?: string } | undefined;
  if (!t || t.agencyId !== agencyId || !roles.includes(t.role ?? "")) {
    throw new HttpsError("permission-denied", "Not allowed for this agency");
  }
  return req.auth!.uid;
}

const period = (d: Date) => d.toISOString().slice(0, 7);

/** Bank or cash payment entered by agency staff, with proof reference. */
export const recordManualPayment = onCall({ region: REGION }, async (req) => {
  const { agencyId, unitId, amountKes, method, reference, paidAt } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  if (!["bank", "cash", "mpesa"].includes(method)) throw new HttpsError("invalid-argument", "method");
  const unit = await db.doc(`agencies/${agencyId}/units/${unitId}`).get();
  const leaseId = unit.get("currentLeaseId");
  if (!leaseId) throw new HttpsError("failed-precondition", "Unit has no active lease");
  const when = paidAt ? new Date(paidAt) : new Date();
  const p: Payment = {
    id: method === "mpesa" && reference ? String(reference).toUpperCase() : db.collection("_").doc().id,
    leaseId, unitId, landlordId: unit.get("landlordId"), amountCents: toCents(Number(amountKes)),
    account: "rent", method, mpesaReceipts: method === "mpesa" && reference ? [String(reference).toUpperCase()] : [],
    period: period(when), paidAt: when.toISOString(), source: "manual", flags: [`entered_by:${uid}`],
  };
  try {
    await postPayment(db, agencyId, p);
  } catch (e) {
    if (e instanceof AlreadyPosted) throw new HttpsError("already-exists", "This receipt is already recorded");
    throw e;
  }
  return { paymentId: p.id };
});

export const reverseLedgerEntry = onCall({ region: REGION }, async (req) => {
  const { agencyId, leaseId, entryId, reason } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  if (!reason) throw new HttpsError("invalid-argument", "A reason is required");
  await reverseEntry(db, agencyId, leaseId, entryId, reason, uid);
  return { ok: true };
});

/** 1st of each month, 06:00 Nairobi: one rent invoice per active lease. Safe to re-run. */
export const generateMonthlyInvoices = onSchedule(
  { region: REGION, schedule: "0 6 1 * *", timeZone: "Africa/Nairobi" },
  async () => {
    const now = new Date();
    const p = period(now);
    const agencies = await db.collection("agencies").get();
    for (const a of agencies.docs) {
      const leases = await a.ref.collection("leases").where("status", "==", "active").get();
      let made = 0;
      for (const l of leases.docs) {
        const rent = l.get("rentCents") as number;
        if (!rent) continue;
        const inv: Invoice = {
          id: `${l.id}-${p}`, leaseId: l.id, unitId: l.get("unitId"), landlordId: l.get("landlordId"),
          period: p, lines: [{ account: "rent", amountCents: rent, description: `Rent ${p}` }],
          totalCents: rent, issuedAt: now.toISOString(), dueDate: `${p}-05`, source: "scheduler", // GUESS: due on the 5th
        };
        try { await postInvoice(db, a.id, inv); made++; } catch (e) { if (!(e instanceof AlreadyPosted)) throw e; }
      }
      logger.info("invoices generated", { agency: a.id, period: p, made });
    }
  },
);

/**
 * Daraja C2B validation URL: refuse a payment whose account number is not a
 * unit code on that landlord's paybill, before the money leaves the phone.
 * NOT YET TESTED against the Daraja sandbox.
 */
export const darajaValidation = onRequest({ region: REGION }, async (req, res) => {
  const { BusinessShortCode, BillRefNumber } = req.body ?? {};
  const code = String(BillRefNumber ?? "").trim().toUpperCase().replace(/\s+/g, "");
  const landlords = await db.collectionGroup("landlords").where("paybill.shortcode", "==", String(BusinessShortCode)).limit(1).get();
  const landlord = landlords.docs[0];
  if (landlord) {
    const agencyRef = landlord.ref.parent.parent!;
    const unit = await agencyRef.collection("units").doc(code).get();
    if (unit.exists && unit.get("landlordId") === landlord.id && unit.get("currentLeaseId")) {
      res.json({ ResultCode: "0", ResultDesc: "Accepted" });
      return;
    }
  }
  res.json({ ResultCode: "C2B00012", ResultDesc: "Invalid Account Number" });
});

/** Daraja C2B confirmation URL: record the payment once, keyed by TransID. */
export const darajaConfirmation = onRequest({ region: REGION }, async (req, res) => {
  const b = req.body ?? {};
  const code = String(b.BillRefNumber ?? "").trim().toUpperCase().replace(/\s+/g, "");
  const landlords = await db.collectionGroup("landlords").where("paybill.shortcode", "==", String(b.BusinessShortCode)).limit(1).get();
  const landlord = landlords.docs[0];
  const agencyRef = landlord?.ref.parent.parent;
  const unit = agencyRef ? await agencyRef.collection("units").doc(code).get() : undefined;
  const paidAt = new Date().toISOString(); // TODO parse TransTime (YYYYMMDDHHmmss, Nairobi time)
  if (agencyRef && unit?.exists && unit.get("currentLeaseId")) {
    const p: Payment = {
      id: String(b.TransID), leaseId: unit.get("currentLeaseId"), unitId: unit.id, landlordId: landlord!.id,
      amountCents: toCents(Number(b.TransAmount)), account: "rent", method: "mpesa", mpesaReceipts: [String(b.TransID)],
      period: paidAt.slice(0, 7), paidAt, source: "daraja", flags: [],
    };
    try { await postPayment(db, agencyRef.id, p); } catch (e) { if (!(e instanceof AlreadyPosted)) throw e; }
  } else if (agencyRef) {
    await agencyRef.collection("reconciliationInbox").doc(String(b.TransID)).set({
      nameAsWritten: [b.FirstName, b.MiddleName, b.LastName].filter(Boolean).join(" "),
      accountAsTyped: b.BillRefNumber ?? null, amountCents: toCents(Number(b.TransAmount)),
      receipts: [String(b.TransID)], status: "open", source: "daraja", createdAt: paidAt,
    }, { merge: true });
  } else {
    logger.error("payment to unknown paybill", { shortcode: b.BusinessShortCode, transId: b.TransID });
  }
  res.json({ ResultCode: "0", ResultDesc: "Accepted" });
});
