// Cloud Functions entry points. All money logic lives here (and in ledger/),
// apps only read Firestore and call these.
import { initializeApp } from "firebase-admin/app";
import { getFirestore, DocumentReference } from "firebase-admin/firestore";
import { onCall, onRequest, HttpsError, CallableRequest } from "firebase-functions/v2/https";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { logger } from "firebase-functions";
import { AlreadyPosted, postInvoice, postPayment, reverseEntry } from "./ledger/post";
import { MPESA_RECEIPT, toCents } from "./domain/ledger";
import { ACCEPT, REJECT_ACCOUNT, REJECT_AMOUNT, C2BCallback, accountKey, amountCents, nairobiPeriod, parseTransTime } from "./domain/mpesa";
import { generateStatement } from "./statements";
import { NO_PROVIDER, queueReminders, sendQueued } from "./reminders";
import { getStorage } from "firebase-admin/storage";
import { defineSecret, defineString } from "firebase-functions/params";
import { africasTalking } from "./sms/africastalking";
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

// ---------------------------------------------------------------------------
// M-Pesa (Daraja C2B). Register these URLs per landlord paybill as
//   https://<region>-<project>.cloudfunctions.net/darajaValidation?token=<DARAJA_CALLBACK_TOKEN>
// Daraja does not sign callbacks, so the URL carries a secret token.
// ---------------------------------------------------------------------------
const darajaToken = defineSecret("DARAJA_CALLBACK_TOKEN");

/** Create a document unless it already exists (Daraja repeats callbacks). */
async function createOnce(ref: DocumentReference, data: object) {
  try { await ref.create(data); } catch (e) { if ((e as { code?: number }).code !== 6 /* ALREADY_EXISTS */) throw e; }
}

async function findUnit(b: C2BCallback) {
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

/** Refuse a payment whose account is not a let unit on that paybill, before money leaves the phone. */
export const darajaValidation = onRequest({ region: REGION, secrets: [darajaToken] }, async (req, res) => {
  if (req.query.token !== darajaToken.value()) { res.status(403).end(); return; }
  const b = req.body as C2BCallback;
  if (!(Number(b?.TransAmount) > 0)) { res.json(REJECT_AMOUNT); return; }
  const { unit } = await findUnit(b);
  res.json(unit ? ACCEPT : REJECT_ACCOUNT);
});

/** Record the payment once, keyed by TransID; anything unmatched goes to the reconciliation inbox. */
export const darajaConfirmation = onRequest({ region: REGION, secrets: [darajaToken] }, async (req, res) => {
  if (req.query.token !== darajaToken.value()) { res.status(403).end(); return; }
  const b = req.body as C2BCallback;
  const { landlord, agencyRef, unit } = await findUnit(b);
  const paidAt = parseTransTime(b.TransTime);
  const transId = String(b.TransID).toUpperCase();
  if (agencyRef && landlord && unit) {
    const p: Payment = {
      id: transId, leaseId: unit.get("currentLeaseId"), unitId: unit.id, landlordId: landlord.id,
      amountCents: amountCents(b.TransAmount), account: "rent", method: "mpesa", mpesaReceipts: [transId],
      period: nairobiPeriod(paidAt), paidAt, source: "daraja", flags: [],
    };
    try { await postPayment(db, agencyRef.id, p); } catch (e) { if (!(e instanceof AlreadyPosted)) throw e; }
  } else if (agencyRef) {
    // create(), not set(): a repeated callback must not reopen an item staff already matched.
    await createOnce(agencyRef.collection("reconciliationInbox").doc(transId), {
      nameAsWritten: [b.FirstName, b.MiddleName, b.LastName].filter(Boolean).join(" "),
      accountAsTyped: b.BillRefNumber ?? null, amountCents: amountCents(b.TransAmount),
      receipts: [transId], status: "open", source: `M-Pesa paybill ${b.BusinessShortCode}`,
      landlordId: landlord?.id ?? null, createdAt: new Date().toISOString(), flags: ["unknown_account"],
    });
  } else {
    // A paybill registered to us but not on any landlord: keep the money on record, never drop it.
    logger.error("payment to unknown paybill", { shortcode: b.BusinessShortCode, transId });
    await createOnce(db.collection("unroutedPayments").doc(transId), {
      shortcode: String(b.BusinessShortCode), accountAsTyped: b.BillRefNumber ?? null,
      amountCents: amountCents(b.TransAmount), paidAt, receivedAt: new Date().toISOString(), status: "open",
    });
  }
  res.json(ACCEPT); // always acknowledge, or Daraja retries
});

/** Match an inbox payment to a unit: posts the payment and closes the inbox item. */
export const matchInboxPayment = onCall({ region: REGION }, async (req) => {
  const { agencyId, inboxId, unitId, amountKes } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  const a = db.collection("agencies").doc(agencyId);
  const [item, unit] = await Promise.all([a.collection("reconciliationInbox").doc(inboxId).get(), a.collection("units").doc(unitId).get()]);
  if (!item.exists || item.get("status") !== "open") throw new HttpsError("failed-precondition", "Inbox item is not open");
  if (!unit.get("currentLeaseId")) throw new HttpsError("failed-precondition", "Unit has no active lease");
  const cents = item.get("amountCents") ?? toCents(Number(amountKes));
  if (!cents) throw new HttpsError("invalid-argument", "Amount needed: the original amount is unknown");
  const receipts = (item.get("receipts") as string[]) ?? [];
  const when = item.get("createdAt") ?? new Date().toISOString();
  const p: Payment = {
    id: receipts[0] && MPESA_RECEIPT.test(receipts[0]) ? receipts[0] : `inbox-${inboxId}`,
    leaseId: unit.get("currentLeaseId"), unitId, landlordId: unit.get("landlordId"), amountCents: cents, account: "rent",
    method: "mpesa", mpesaReceipts: receipts, period: nairobiPeriod(when), paidAt: when, source: "manual",
    flags: [`matched_from_inbox:${inboxId}`, `matched_by:${uid}`],
  };
  await postPayment(db, agencyId, p);
  await item.ref.update({ status: "matched", matchedPaymentId: p.id, resolvedBy: uid, resolvedAt: new Date().toISOString() });
  return { paymentId: p.id };
});

// ---------------------------------------------------------------------------
// Landlord statements and reminders
// ---------------------------------------------------------------------------
export const generateLandlordStatement = onCall({ region: REGION }, async (req) => {
  const { agencyId, landlordId, period: p } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  if (!/^\d{4}-\d{2}$/.test(String(p))) throw new HttpsError("invalid-argument", "period must be YYYY-MM");
  const r = await generateStatement(db, getStorage().bucket(), agencyId, landlordId, p, uid);
  return { id: r.id, pdfPath: r.pdfPath, netPayoutCents: r.statement.totals.netPayoutCents, warnings: r.statement.warnings };
});

/** 3rd of each month, 07:00 Nairobi: last month's statement for every landlord. */
export const monthlyStatements = onSchedule(
  { region: REGION, schedule: "0 7 3 * *", timeZone: "Africa/Nairobi" },
  async () => {
    const last = new Date(); last.setUTCDate(1); last.setUTCMonth(last.getUTCMonth() - 1);
    const p = period(last);
    for (const a of (await db.collection("agencies").get()).docs) {
      for (const l of (await a.ref.collection("landlords").get()).docs) {
        await generateStatement(db, getStorage().bucket(), a.id, l.id, p, "scheduler");
      }
    }
  },
);

// Africa's Talking. Leave AT_USERNAME empty to queue without sending.
const atUsername = defineString("AT_USERNAME", { default: "" });
const atEnv = defineString("AT_ENV", { default: "sandbox", input: { select: { options: [{ value: "sandbox" }, { value: "live" }] } } });
const atSenderId = defineString("AT_SENDER_ID", { default: "" });
const atApiKey = defineSecret("AT_API_KEY");

function smsProvider() {
  if (!atUsername.value()) return NO_PROVIDER;
  return africasTalking({
    username: atUsername.value(), apiKey: atApiKey.value(), senderId: atSenderId.value() || undefined,
    env: atEnv.value() === "live" ? "live" : "sandbox",
  });
}

/** Daily 08:00 Nairobi: queue D-3 / D+1 / D+5 reminders, then send them. */
export const dailyReminders = onSchedule(
  { region: REGION, schedule: "0 8 * * *", timeZone: "Africa/Nairobi", secrets: [atApiKey] },
  async () => {
    const queued = await queueReminders(db);
    const sent = await sendQueued(db, smsProvider());
    logger.info("reminders", { queued, sent });
  },
);

/** Admin: send one test SMS to a number, to check the Africa's Talking setup. */
export const sendTestSms = onCall({ region: REGION, secrets: [atApiKey] }, async (req) => {
  const { agencyId, to } = req.data ?? {};
  requireStaff(req, agencyId, ["admin"]);
  const p = smsProvider();
  if (!p) throw new HttpsError("failed-precondition", "No SMS provider configured (AT_USERNAME is empty)");
  try {
    return await p.send(String(to), "Test message from the rental manager. No action needed.");
  } catch (e) {
    throw new HttpsError("internal", String(e));
  }
});
