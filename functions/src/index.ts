// Cloud Functions entry points. All money logic lives here (and in ledger/),
// apps only read Firestore and call these.
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { onCall, onRequest, HttpsError, CallableRequest } from "firebase-functions/v2/https";
import { onSchedule } from "firebase-functions/v2/scheduler";
import { logger } from "firebase-functions";
import { AlreadyPosted, ReversalError, reverseEntry } from "./ledger/post";
import { PossibleDuplicate, recordPayment, rehomePayment, undoPayment } from "./payments";
import { ManualPaymentError } from "./domain/manualPayment";
import { toCents } from "./domain/ledger";
import { ACCEPT, C2BCallback, nairobiPeriod } from "./domain/mpesa";
import { confirmC2B, validateC2B } from "./mpesa/c2b";
import { handleStkCallback, mockStk, mockStkCallback, NO_STK, requestStk, StkError } from "./mpesa/stk";
import { exportStatement, generateStatement, StatementExportError } from "./statements";
import { ExportError, exportFormat } from "./domain/statementExport";
import { InvalidTerms, setCommission } from "./commission";
import { changeUnitStatus, publishVacancy, StatusError, withdrawVacancy } from "./vacancy";
import { ListingAppError, ListingSink, mockListingApp, NO_LISTING_APP } from "./listings";
import { AdvertError } from "./domain/advert";
import { advertForm, connect as connectApp, connectionOf, disconnect as disconnectApp, PROVIDER, realtorPlatform, saveAdvert, syncAfterEdit, syncAllAgencies } from "./listingApp";
import { NO_PROVIDER, queueReminders, sendQueued } from "./reminders";
import { getStorage } from "firebase-admin/storage";
import { defineSecret, defineString } from "firebase-functions/params";
import { africasTalking } from "./sms/africastalking";
import { mockSms } from "./sms/mock";
import { generateInvoices } from "./invoicing";
import { billFinalWater, billFirstReading, billWater, checkHandover, lastMeter, noteMeterAt, processReading, readAgain, ReadingError, recordHandover, replaceMeter, showStart, SureOfReading } from "./water";
import { recordRepairCost, RepairError, reportRepair, updateRepair } from "./repairs";
import { LeaseError, leaseCharges, setLeaseCharges, startLease } from "./leases";
import { cancelRentChange, changeTerms, NeedsAgreement, startDueRents } from "./tenancyTerms";
import { applyPenalties, PenaltyError, setPenaltyExempt, waivePenalty } from "./penalties";
import { PENALTY_OFF, termsFromDocs, validateDueDay, validatePenalty } from "./domain/charges";
import { nairobiDate } from "./domain/reminders";
import { agencyDashboard } from "./dashboard";
import { NoticeError, queueBill, queueReceipt, sendBuildingNotice, sendNow } from "./alerts";
import { onDocumentCreated } from "firebase-functions/v2/firestore";
import { emailStatement, setLandlordContact, StatementEmailError } from "./statementEmails";
import { mockEmail, NO_EMAIL } from "./email";
import { claimTenancy, prepareTenantEmail, TenancyError } from "./tenantLogin";
import { callerIp, takeTry } from "./throttle";
import { changePass, createPass, openPass, PassError, sweepPasses } from "./demoPass";
import { CallerToken, DemoAsError, demoSignInAs } from "./demoSignIn";
import { chargeDamage, DamageError, previewSettlement, recordRefundPaid, settleDeposit } from "./damage";
import { settlementText } from "./domain/deposit";
import { firstName } from "./domain/reminders";
import { getAuth } from "firebase-admin/auth";
import { changeAccess, inviteMember, listTeam, updateMember } from "./team";
import { coversBuilding, TeamError } from "./domain/team";
import { addRecurringExpense, cancelAdvance, cancelExpense, payoutStep, recordAdvance, recordExpense, stopRecurringExpense } from "./payouts";
import { ExpenseError, PayoutError } from "./domain/payouts";
import { agencyChecks } from "./checks";
import { ignorePayment, InboxError, inboxSuggestions, matchPayment, reopenPayment } from "./inbox";
import { addChargeType, addUnits, archiveProperty, removeUnit, restoreProperty, restoreUnit, saveLandlord, saveProperty, updateUnit } from "./property";
import { PropertyError } from "./domain/property";
import { makeTenantStatement, unitTenancies } from "./tenantStatements";
import { checkRange, TenantStatementError } from "./domain/tenantStatement";
import { answerComplaint, fileComplaint, tenantComplaintAction } from "./complaints";
import { ComplaintError } from "./domain/complaints";
import { acknowledgeNotice, closeNotice, issueNotice, NoticeError as TenancyNoticeError, recordService } from "./tenancyNotices";
import { AgreementError, makeTenancyDraft, myAgreements, openAgreement, saveAgreement, updateAgreement } from "./agreements";
import { ContactClashError, joinTenantRecords, searchTenants, TenantJoinError } from "./tenantIdentity";
import { canTakeFromFormer } from "./domain/tenantIdentity";
import { deliverInvoice, InvoiceSettingError, isMonthlyInvoice, issueInvoices, runInvoiceDay, sendTenantMessage, sendTenantSms, Senders, setInvoiceDay, setTenantContact } from "./tenantInvoices";

initializeApp();
const db = getFirestore();
const REGION = "africa-south1"; // GUESS: nearest Firebase region to Kenya
// Cloud Scheduler is not offered in africa-south1, so timed jobs run from Europe.
// They still read and write the Firestore database in africa-south1.
const SCHEDULE_REGION = "europe-west1";

// Africa's Talking. Leave AT_USERNAME empty to queue without sending.
const atUsername = defineString("AT_USERNAME", { default: "" });
const atEnv = defineString("AT_ENV", { default: "sandbox", input: { select: { options: [{ value: "mock" }, { value: "sandbox" }, { value: "live" }] } } });
const atSenderId = defineString("AT_SENDER_ID", { default: "" });
const atApiKey = defineSecret("AT_API_KEY");

function smsProvider() {
  if (atEnv.value() === "mock") return mockSms;
  if (!atUsername.value()) return NO_PROVIDER;
  return africasTalking({
    username: atUsername.value(), apiKey: atApiKey.value(), senderId: atSenderId.value() || undefined,
    env: atEnv.value() === "live" ? "live" : "sandbox",
  });
}

/** A demo pass's sign-in stops working when the pass ends (the end travels in its token). */
function refuseEndedPass(req: CallableRequest) {
  const until = (req.auth?.token as { demoUntil?: number } | undefined)?.demoUntil;
  if (typeof until === "number" && Date.now() >= until) throw new HttpsError("permission-denied", "This demo has ended");
}

/** Callers carry custom claims { agencyId, role } set when staff are invited. */
function requireStaff(req: CallableRequest, agencyId: string, roles = ["admin", "accounts"]) {
  refuseEndedPass(req);
  const t = req.auth?.token as { agencyId?: string; role?: string } | undefined;
  if (!t || t.agencyId !== agencyId || !roles.includes(t.role ?? "")) {
    throw new HttpsError("permission-denied", "Not allowed for this agency");
  }
  return req.auth!.uid;
}

const period = (d: Date) => d.toISOString().slice(0, 7);

interface Claims { agencyId?: string; role?: string; propertyIds?: string[]; leaseId?: string; unitId?: string }
const claims = (req: CallableRequest) => { refuseEndedPass(req); return (req.auth?.token ?? {}) as Claims; };

/** Caretakers may act only on units in their own buildings. */
async function requireUnitAccess(req: CallableRequest, agencyId: string, unitId: string) {
  const t = claims(req);
  if (t.role !== "caretaker") return;
  const u = await db.doc(`agencies/${agencyId}/units/${unitId}`).get();
  if (!coversBuilding(t.propertyIds, u.get("propertyId"))) throw new HttpsError("permission-denied", "This unit is not in your buildings");
}

const paymentErr = (e: unknown): never => {
  if (e instanceof PossibleDuplicate) throw new HttpsError("already-exists", e.message, { possibleDuplicate: true });
  if (e instanceof ManualPaymentError) throw new HttpsError("failed-precondition", e.message);
  throw e;
};

/** Office: cash, a bank transfer or an M-Pesa message, put on the tenant's balance. The tenant gets a receipt by SMS. */
export const recordManualPayment = onCall({ region: REGION }, async (req) => {
  const { agencyId, unitId, leaseId, amountKes, method, reference, paidOn, requestId, sureNotDuplicate, mpesaMessage, proofFiles } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return recordPayment(db, agencyId, { unitId, leaseId, amountKes, method, reference, paidOn, requestId, sureNotDuplicate, mpesaMessage, proofFiles }, uid).catch(paymentErr);
});

/** Admin: take a payment off (typed twice, bounced cheque). It stays on record as reversed. */
export const reverseTenantPayment = onCall({ region: REGION }, async (req) => {
  const { agencyId, paymentId, reason } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  return undoPayment(db, agencyId, String(paymentId), reason, uid).catch(paymentErr);
});

/** Admin: a payment recorded on the wrong tenant goes to the right one, in one step. */
export const moveTenantPayment = onCall({ region: REGION }, async (req) => {
  const { agencyId, paymentId, unitId, leaseId, reason } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  return rehomePayment(db, agencyId, String(paymentId), String(unitId), leaseId ? String(leaseId) : null, reason, uid).catch(paymentErr);
});

export const reverseLedgerEntry = onCall({ region: REGION }, async (req) => {
  const { agencyId, leaseId, entryId, reason } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  if (!reason) throw new HttpsError("invalid-argument", "A reason is required");
  await reverseEntry(db, agencyId, leaseId, entryId, reason, uid).catch((e) => {
    if (e instanceof AlreadyPosted) throw new HttpsError("already-exists", "Already reversed");
    if (e instanceof ReversalError) throw new HttpsError("failed-precondition", e.message);
    throw e;
  });
  return { ok: true };
});

/**
 * Daily 06:00 Nairobi: each landlord's tenants get their monthly invoice (PDF, SMS and
 * email) on that landlord's invoice day (default the 1st). Safe to re-run.
 * On the 1st, water is billed for last month's meter readings first.
 */
export const generateMonthlyInvoices = onSchedule(
  { region: SCHEDULE_REGION, schedule: "0 6 * * *", timeZone: "Africa/Nairobi", secrets: [atApiKey] },
  async () => {
    const today = nairobiDate(new Date());
    if (today.endsWith("-01")) {
      const last = new Date(); last.setUTCDate(1); last.setUTCMonth(last.getUTCMonth() - 1);
      for (const a of (await db.collection("agencies").get()).docs) {
        logger.info("water billed", a.id, await billWater(db, a.id, period(last)));
      }
    }
    logger.info("new rents started", await startDueRents(db, today));
    logger.info("invoice day", await runInvoiceDay(db, senders(), today));
  },
);

// ---------------------------------------------------------------------------
// M-Pesa (Daraja C2B). Register these URLs per landlord paybill as
//   https://<region>-<project>.cloudfunctions.net/darajaValidation?token=<DARAJA_CALLBACK_TOKEN>
// Daraja does not sign callbacks, so the URL carries a secret token.
// ---------------------------------------------------------------------------
const darajaToken = defineSecret("DARAJA_CALLBACK_TOKEN");

/** Refuse a payment whose account is not a let unit on that paybill, before money leaves the phone. */
export const darajaValidation = onRequest({ region: REGION, secrets: [darajaToken] }, async (req, res) => {
  if (req.query.token !== darajaToken.value()) { res.status(403).end(); return; }
  res.json(await validateC2B(db, req.body as C2BCallback));
});

/** Record the payment once, keyed by TransID; anything unmatched goes to the reconciliation inbox. */
export const darajaConfirmation = onRequest({ region: REGION, secrets: [darajaToken] }, async (req, res) => {
  if (req.query.token !== darajaToken.value()) { res.status(403).end(); return; }
  await confirmC2B(db, req.body as C2BCallback);
  res.json(ACCEPT); // always acknowledge, or Daraja retries
});

/** M-Pesa Express result. Always acknowledged, or Daraja retries. */
export const darajaStkResult = onRequest({ region: REGION, secrets: [darajaToken] }, async (req, res) => {
  if (req.query.token !== darajaToken.value()) { res.status(403).end(); return; }
  const r = await handleStkCallback(db, req.body);
  logger.info("stk result", r);
  res.json(ACCEPT);
});

// Paying from the tenant app. Only the mock exists until each landlord's paybill
// has M-Pesa Express keys (STK_ENV=mock); otherwise tenants see the paybill instructions.
const stkEnv = defineString("STK_ENV", { default: "none" });
const stkProvider = () => (stkEnv.value() === "mock" ? mockStk : NO_STK);

/** A tenant asks for an M-Pesa PIN prompt for their own unit. */
export const payWithMpesa = onCall({ region: REGION }, async (req) => {
  const { agencyId, amountKes, phone, demoOutcome } = req.data ?? {};
  requireStaff(req, agencyId, ["tenant"]);
  const t = claims(req);
  const r = await requestStk(db, stkProvider(), agencyId, { uid: req.auth!.uid, leaseId: t.leaseId, unitId: t.unitId }, { amountKes, phone })
    .catch((e) => { if (e instanceof StkError) throw new HttpsError("failed-precondition", e.message); throw e; });
  // Demo: play the tenant entering their PIN a moment later, through the real callback handler.
  if (stkEnv.value() === "mock" && demoMode.value() === "true" && demoOutcome !== "none") {
    // Emulator/demo only: a timer after the response is fine there, not in production.
    const outcome = demoOutcome === "cancelled" || demoOutcome === "wrong_pin" ? demoOutcome : "paid";
    const req2 = await db.doc(`agencies/${agencyId}/stkRequests/${r.checkoutRequestId}`).get();
    setTimeout(() => {
      handleStkCallback(db, mockStkCallback(r.checkoutRequestId, outcome, Number(amountKes), req2.get("phone"),
        `SIM${Date.now().toString(36).toUpperCase()}`.slice(0, 10))).catch((e) => logger.error("mock stk", e));
    }, 4000);
  }
  return r;
});

// ---------------------------------------------------------------------------
// Unmatched payments inbox
// ---------------------------------------------------------------------------
/** Who did it, as the office will recognise them on the history line. */
const staffName = (req: CallableRequest): string | null =>
  (req.auth?.token.name as string | undefined) ?? (req.auth?.token.email as string | undefined) ?? (req.auth?.token.phone_number as string | undefined) ?? null;
const inboxErr = (e: unknown): never => {
  if (e instanceof InboxError) throw new HttpsError("failed-precondition", e.message);
  throw e;
};

/** The best few units for every payment waiting in the inbox, with the reasons. */
export const getInboxSuggestions = onCall({ region: REGION }, async (req) => {
  const { agencyId } = req.data ?? {};
  requireStaff(req, agencyId);
  return { suggestions: await inboxSuggestions(db, agencyId) };
});

/**
 * Match an inbox payment to a unit's current tenancy, a former tenancy of that unit
 * (leaseId), or split it across several (parts). Posts the payment(s), closes the item,
 * remembers the payer and, if asked, the typed account.
 */
export const matchInboxPayment = onCall({ region: REGION }, async (req) => {
  const { agencyId, inboxId, unitId, leaseId, amountKes, parts, rememberAccount } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  const list = Array.isArray(parts) && parts.length ? parts : [{ unitId, leaseId }];
  return matchPayment(db, agencyId, uid, { inboxId, parts: list, amountKes, rememberAccount: rememberAccount === true }, staffName(req)).catch(inboxErr);
});

/** Set a payment aside with a reason (refunded, wrong paybill, duplicate...). It can be reopened. */
export const ignoreInboxPayment = onCall({ region: REGION }, async (req) => {
  const { agencyId, inboxId, reason, note } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  await ignorePayment(db, agencyId, uid, inboxId, reason, note, staffName(req)).catch(inboxErr);
  return { ok: true };
});

export const reopenInboxPayment = onCall({ region: REGION }, async (req) => {
  const { agencyId, inboxId } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  await reopenPayment(db, agencyId, uid, inboxId).catch(inboxErr);
  return { ok: true };
});

// ---------------------------------------------------------------------------
// Landlord statements and reminders
// ---------------------------------------------------------------------------
export const generateLandlordStatement = onCall({ region: REGION }, async (req) => {
  const { agencyId, landlordId, period: p } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  if (!/^\d{4}-\d{2}$/.test(String(p))) throw new HttpsError("invalid-argument", "period must be YYYY-MM");
  const r = await generateStatement(db, getStorage().bucket(), agencyId, landlordId, p, uid).catch(moneyErr);
  return { id: r.id, pdfPath: r.pdfPath, netPayoutCents: r.statement.totals.netPayoutCents, warnings: r.statement.warnings };
});

// Email: mock only until the agency picks a provider (EMAIL_ENV=mock).
const emailEnv = defineString("EMAIL_ENV", { default: "none" });
const emailProvider = () => (emailEnv.value() === "mock" ? mockEmail : NO_EMAIL);
const emailErr = (e: unknown): never => {
  if (e instanceof StatementEmailError) throw new HttpsError("failed-precondition", e.message);
  throw e;
};

/** A landlord statement as an Excel file or a CSV (its PDF is kept in Storage). */
export const exportLandlordStatement = onCall({ region: REGION }, async (req) => {
  const { agencyId, statementId, format } = req.data ?? {};
  requireStaff(req, agencyId);
  if (!statementId || String(statementId).includes("/")) throw new HttpsError("invalid-argument", "Which statement?");
  if (format !== "xlsx" && format !== "csv") throw new HttpsError("invalid-argument", "Choose Excel or CSV");
  return exportStatement(db, agencyId, String(statementId), format).catch((e) => {
    if (e instanceof StatementExportError) throw new HttpsError("not-found", e.message);
    throw e;
  });
});

/** Office staff email a statement to its landlord. Sending the same version twice needs resend: true. */
export const emailLandlordStatement = onCall({ region: REGION }, async (req) => {
  const { agencyId, statementId, resend } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return emailStatement(db, getStorage().bucket(), emailProvider(), agencyId, String(statementId), uid, { resend: resend === true })
    .catch(emailErr);
});

/** Admin: a landlord's email address, and whether statements are emailed automatically each month. */
export const updateLandlordContact = onCall({ region: REGION }, async (req) => {
  const { agencyId, landlordId, email, emailStatements } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  return setLandlordContact(db, agencyId, String(landlordId), email ? String(email) : null, emailStatements === true, uid)
    .catch(emailErr);
});

/**
 * Admin sets a landlord's commission terms from a given month. Earlier months keep
 * the terms they had; regenerating an old statement uses the terms of that month.
 */
export const setLandlordCommission = onCall({ region: REGION }, async (req) => {
  const { agencyId, landlordId, rateBps, basis, flatMonthlyCents, vatBps, effectiveFrom } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  try {
    const terms = await setCommission(db, agencyId, String(landlordId),
      { rateBps, basis, flatMonthlyCents, vatBps, effectiveFrom, placeholder: false }, uid);
    return { terms };
  } catch (e) {
    if (e instanceof InvalidTerms) throw new HttpsError("invalid-argument", e.message);
    throw e;
  }
});

// ---------------------------------------------------------------------------
// Vacancies: notice, move-out, repair, and advertising on the agency's listing app
// ---------------------------------------------------------------------------
const listingsEnv = defineString("LISTINGS_ENV", { default: "none" });
/** Addresses a connection code may point to besides Google's own, comma-separated (an agency's own domain). */
const listingAppHosts = () => (process.env.LISTING_APP_HOSTS ?? "").split(",").map((h) => h.trim()).filter(Boolean);
const bucket = () => getStorage().bucket();
/** The agency's Realtor Platform once connected; else the demo's pretend app; else none. */
async function listingSink(agencyId: string): Promise<ListingSink> {
  const c = await connectionOf(db, agencyId);
  if (c) return realtorPlatform(db, bucket, c);
  return listingsEnv.value() === "mock" ? mockListingApp(db) : NO_LISTING_APP;
}
const listingErr = (e: unknown): never => {
  if (e instanceof ListingAppError) throw new HttpsError(e.kind === "unreachable" ? "unavailable" : "failed-precondition", e.message);
  if (e instanceof StatusError || e instanceof AdvertError) throw new HttpsError("failed-precondition", e.message);
  throw e;
};
const statusErr = (e: unknown): never => {
  if (e instanceof SureOfReading) throw new HttpsError("failed-precondition", e.message, { askSure: true });
  if (e instanceof ReadingError) throw new HttpsError("failed-precondition", e.message);
  if (e instanceof StatusError) throw new HttpsError("failed-precondition", e.message);
  throw e;
};

/** Notice given, notice withdrawn, moved out, under repair, not rented. Caretakers may record these too. */
export const updateUnitStatus = onCall({ region: REGION }, async (req) => {
  const { agencyId, unitId, to, moveOutDate, note, waterM3, waterSure } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin", "accounts", "caretaker"]);
  await requireUnitAccess(req, agencyId, String(unitId));
  const water = waterM3 == null ? undefined : await checkHandover(db, agencyId, String(unitId), waterM3, nairobiDate(new Date()), undefined, waterSure === true).catch(statusErr);
  const r = await changeUnitStatus(db, await listingSink(agencyId), agencyId, String(unitId), { to, moveOutDate, note, waterM3: water }, uid).catch(statusErr);
  // Still advertised (a notice given, or the tenant gone): when it is available from has changed.
  await syncAfterEdit(db, bucket, agencyId, { unitId: String(unitId) });
  // Their last water, billed now so it is there when the deposit is settled.
  const finalWaterCents = r.leaseEnded && water !== undefined ? await billFinalWater(db, agencyId, r.leaseEnded) : 0;
  if (water !== undefined) await noteMeterAt(db, agencyId, String(unitId));
  return { ...r, finalWaterCents };
});

/** What the unit's water meter showed last, for the move-out and move-in pop-ups. */
export const unitMeterNow = onCall({ region: REGION }, async (req) => {
  const { agencyId, unitId, day, withoutSwap } = req.data ?? {};
  requireStaff(req, agencyId, ["admin", "accounts", "caretaker"]);
  await requireUnitAccess(req, agencyId, String(unitId));
  return lastMeter(db, agencyId, String(unitId), /^\d{4}-\d{2}-\d{2}$/.test(String(day)) ? String(day) : nairobiDate(new Date()), withoutSwap ? String(withoutSwap) : undefined);
});

/** The unit's water meter was replaced: the old one's last number and the new one's first. `replaces` corrects the last one typed; `remove` takes it off. */
export const recordMeterReplacement = onCall({ region: REGION }, async (req) => {
  const { agencyId, unitId, day, oldM3, newM3, replaces, remove, sure } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  if (remove === true && !replaces) throw new HttpsError("invalid-argument", "replaces is needed to remove");
  return replaceMeter(db, agencyId, String(unitId), uid, {
    swap: remove === true ? null : { day: String(day ?? ""), oldM3: oldM3 ?? null, newM3 }, replaces: replaces ? String(replaces) : undefined, sure: sure === true,
  }).catch(statusErr);
});

/** The water meter at a move-in or move-out, entered afterwards. Water held for it is billed. Caretakers fill in a missing number; only the office changes one. */
export const recordMeterHandover = onCall({ region: REGION }, async (req) => {
  const { agencyId, leaseId, kind, readingM3, sure } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin", "accounts", "caretaker"]);
  if (kind !== "in" && kind !== "out") throw new HttpsError("invalid-argument", "kind must be in or out");
  if (claims(req).role === "caretaker") {
    const lease = await db.doc(`agencies/${agencyId}/leases/${String(leaseId)}`).get();
    if (!lease.exists) throw new HttpsError("not-found", "No such tenancy");
    await requireUnitAccess(req, agencyId, lease.get("unitId"));
    if (lease.get(kind === "in" ? "waterIn" : "waterOut")) throw new HttpsError("failed-precondition", "This number is already typed. Ask the office to change it");
  }
  return recordHandover(db, agencyId, String(leaseId), kind, readingM3, uid, new Date(), sure === true).catch(statusErr);
});

/** Let a vacant unit: new tenant and lease, move-in bill (deposit + first month), listing taken down. */
export const letUnit = onCall({ region: REGION }, async (req) => {
  const { agencyId, unitId, tenantName, phone, idNumber, email, rentKes, depositKes, startDate, endDate, tenantId, takeFromFormer, waterM3, waterSure } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin", "accounts"]);
  const leaseErr = (e: unknown) => { if (e instanceof LeaseError) throw new HttpsError("failed-precondition", e.message); throw e; };
  let charges;
  try { charges = leaseCharges(req.data ?? {}); } catch (e) { leaseErr(e); }
  // The number belongs to the day they move in: entered late, it is checked against that day; ahead of time, it is read on the day.
  const today = nairobiDate(new Date()), start = String(startDate ?? "");
  const water = waterM3 == null || start > today ? undefined
    : await checkHandover(db, agencyId, String(unitId), waterM3, /^\d{4}-\d{2}-\d{2}$/.test(start) ? start : today, undefined, waterSure === true).catch(statusErr);
  const r = await startLease(db, await listingSink(agencyId), agencyId, String(unitId), {
    charges, waterM3: water,
    tenantName: String(tenantName ?? ""), phone: String(phone ?? ""), idNumber: idNumber ? String(idNumber) : undefined, email: email ? String(email) : null,
    tenantId: tenantId ? String(tenantId) : null, takeFromFormer: takeFromFormer === true,
    rentCents: toCents(Number(rentKes)), depositCents: toCents(Number(depositKes ?? 0)),
    startDate: start, endDate: endDate ? String(endDate) : null,
  }, uid).catch((e) => {
    if (e instanceof LeaseError) throw new HttpsError("failed-precondition", e.message);
    return clashErr(e);
  });
  if (water !== undefined) {
    await showStart(db, agencyId, r.leaseId);
    await billFirstReading(db, agencyId, String(unitId));
    await noteMeterAt(db, agencyId, String(unitId));
  }
  return r;
});

/** A lease's monthly charges (service charge, garbage, or any of the agency's own charge types), from the next invoice. */
export const updateLeaseCharges = onCall({ region: REGION }, async (req) => {
  const { agencyId, leaseId } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin", "accounts"]);
  try {
    return await setLeaseCharges(db, agencyId, String(leaseId), leaseCharges(req.data ?? {}), uid);
  } catch (e) {
    if (e instanceof LeaseError) throw new HttpsError("failed-precondition", e.message);
    throw e;
  }
});

const termsErr = (e: unknown): never => {
  if (e instanceof NeedsAgreement) throw new HttpsError("failed-precondition", e.message, { needsAgreement: true });
  if (e instanceof LeaseError) throw new HttpsError("failed-precondition", e.message);
  throw e;
};

/** Office: a sitting tenant's rent from a chosen month, a lease renewed, or both. The tenant is told by SMS. */
export const changeTenancyTerms = onCall({ region: REGION, secrets: [atApiKey] }, async (req) => {
  const { agencyId, leaseId, rentKes, rentFrom, renew, endDate, agreed, tellTenant } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin", "accounts"]);
  const r = await changeTerms(db, agencyId, String(leaseId), { rentKes, rentFrom, renew: renew === true, endDate, agreed: agreed === true, tellTenant: tellTenant !== false }, uid).catch(termsErr);
  if (r.message) await sendNow(r.message, smsProvider());
  return { told: r.message !== null };
});

/** Office: take back a change of rent before it starts. */
export const cancelTenantRentChange = onCall({ region: REGION, secrets: [atApiKey] }, async (req) => {
  const { agencyId, leaseId, tellTenant } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin", "accounts"]);
  const r = await cancelRentChange(db, agencyId, String(leaseId), uid, tellTenant !== false).catch(termsErr);
  if (r.message) await sendNow(r.message, smsProvider());
  return { told: r.message !== null };
});

/** Late penalty rule for the agency (off until set; must match the tenancy agreements). */
export const setPenaltyRule = onCall({ region: REGION }, async (req) => {
  const { agencyId, enabled, type, value, graceDays } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  const rule = { ...PENALTY_OFF, enabled: enabled === true, type, value: Number(value), graceDays: Number(graceDays) };
  const errs = validatePenalty(rule);
  if (errs.length) throw new HttpsError("invalid-argument", errs.join("; "));
  await db.doc(`agencies/${agencyId}`).update({ "settings.penalty": { ...rule, setBy: uid, setAt: new Date().toISOString() } });
  return { rule };
});

/**
 * Admin: a landlord's own payment terms. dueDay: 1-28, or null for the agency's.
 * penalty: null for the agency's rule, or { enabled, type, value, graceDays } of their own
 * (enabled false = no late fees for this landlord's tenants).
 */
export const setLandlordPaymentTerms = onCall({ region: REGION }, async (req) => {
  const { agencyId, landlordId, dueDay, penalty } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  if (dueDay != null) { const err = validateDueDay(dueDay); if (err) throw new HttpsError("invalid-argument", err); }
  let rule = null;
  if (penalty != null) {
    rule = { enabled: penalty.enabled === true, type: penalty.type, value: Number(penalty.value), graceDays: Number(penalty.graceDays) };
    const errs = validatePenalty(rule);
    if (errs.length) throw new HttpsError("invalid-argument", errs.join("; "));
  }
  const ref = db.doc(`agencies/${agencyId}/landlords/${landlordId}`);
  if (!(await ref.get()).exists) throw new HttpsError("not-found", "No such landlord");
  await ref.update({ dueDay: dueDay == null ? null : Number(dueDay), penalty: rule, termsSetBy: uid, termsSetAt: new Date().toISOString() });
  return { dueDay: dueDay == null ? null : Number(dueDay), penalty: rule };
});

const penaltyErr = (e: unknown): never => {
  if (e instanceof PenaltyError) throw new HttpsError("failed-precondition", e.message);
  throw e;
};

/** Admin: a tenancy whose signed agreement has no late-fee clause never gets late fees. */
export const setLeasePenaltyExempt = onCall({ region: REGION }, async (req) => {
  const { agencyId, leaseId, exempt } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  return setPenaltyExempt(db, agencyId, String(leaseId), exempt === true, uid).catch(penaltyErr);
});

/** Admin: waive one late fee, with a reason. */
export const waiveLateFee = onCall({ region: REGION }, async (req) => {
  const { agencyId, invoiceId, reason } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  return waivePenalty(db, agencyId, String(invoiceId), String(reason ?? ""), uid).catch(penaltyErr);
});

/**
 * Admin: put a vacant unit on the listing app. With Realtor Platform connected, `advert`
 * is the form (kind of home, area, map pin, text, photos); it is kept for next time.
 */
export const publishUnitListing = onCall({ region: REGION, timeoutSeconds: 300, memory: "512MiB" }, async (req) => {
  const { agencyId, unitId, description, advert } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  try {
    const sink = await listingSink(agencyId);
    if (sink.name === PROVIDER && advert) await saveAdvert(db, bucket(), agencyId, String(unitId), advert, uid);
    return await publishVacancy(db, sink, agencyId, String(unitId), uid, { description: description ?? advert?.description });
  } catch (e) { return listingErr(e); }
});

export const withdrawUnitListing = onCall({ region: REGION }, async (req) => {
  const { agencyId, unitId } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  return withdrawVacancy(db, await listingSink(agencyId), agencyId, String(unitId), uid);
});

/** What the Advertise form opens with. */
export const getUnitAdvert = onCall({ region: REGION }, async (req) => {
  const { agencyId, unitId } = req.data ?? {};
  requireStaff(req, agencyId, ["admin"]);
  return advertForm(db, agencyId, String(unitId)).catch(listingErr);
});

/** Admin: connect the agency's Realtor Platform with the code its owner made there. Not in a demo pass. */
export const connectListingApp = onCall({ region: REGION }, async (req) => {
  const { agencyId, code } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  if ((req.auth?.token as { demoUntil?: number }).demoUntil) throw new HttpsError("permission-denied", "Not in a demo");
  return connectApp(db, agencyId, code, uid, { hosts: listingAppHosts(), local: process.env.FUNCTIONS_EMULATOR === "true" }).catch(listingErr);
});

/** Admin: every advert comes down, and the key is forgotten. */
export const disconnectListingApp = onCall({ region: REGION, timeoutSeconds: 540 }, async (req) => {
  const { agencyId } = req.data ?? {};
  requireStaff(req, agencyId, ["admin"]);
  return disconnectApp(db, bucket, agencyId).catch(listingErr);
});

/** Hourly: what could not be sent or taken down then, and what was approved, sent back or closed on Realtor Platform. */
export const syncListingApps = onSchedule(
  { region: SCHEDULE_REGION, schedule: "25 * * * *", timeZone: "Africa/Nairobi", timeoutSeconds: 900, memory: "512MiB" },
  async () => logger.info("listing apps", await syncAllAgencies(db, bucket, (agencyId, e) => logger.error("listing app sync failed", { agencyId, error: String(e) }))),
);

// ---------------------------------------------------------------------------
// Caretakers and tenants: meter readings, repairs, how to pay
// ---------------------------------------------------------------------------
export const onMeterReading = onDocumentCreated(
  { region: REGION, document: "agencies/{agencyId}/meterReadings/{readingId}" },
  async (ev) => processReading(db, ev.params.agencyId, ev.params.readingId),
);

/** A reading held for checking, read again at the meter by the caretaker (or the office). */
export const readMeterAgain = onCall({ region: REGION }, async (req) => {
  const { agencyId, unitId, period: p, readingM3 } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin", "accounts", "caretaker"]);
  if (!/^\d{4}-\d{2}$/.test(String(p))) throw new HttpsError("invalid-argument", "period must be YYYY-MM");
  return readAgain(db, agencyId, { uid, ...claims(req) }, String(unitId), String(p), readingM3).catch(statusErr);
});

const repairErr = (e: unknown) => {
  if (e instanceof RepairError) throw new HttpsError("failed-precondition", e.message);
  throw e;
};

export const reportRepairTicket = onCall({ region: REGION }, async (req) => {
  const { agencyId, unitId, title, description, photoPaths } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin", "accounts", "caretaker", "tenant"]);
  return reportRepair(db, agencyId, { uid, ...claims(req), role: claims(req).role! }, { unitId, title, description, photoPaths }).catch(repairErr);
});

export const updateRepairTicket = onCall({ region: REGION }, async (req) => {
  const { agencyId, repairId, status, note } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin", "accounts", "caretaker"]);
  return updateRepair(db, agencyId, { uid, ...claims(req), role: claims(req).role! }, String(repairId), { status, note }).catch(repairErr);
});

/**
 * Office staff or the building's caretaker add a charge to a repair: the landlord
 * pays (deducted on their statement) or the current tenant does (billed with rent).
 */
export const addRepairCost = onCall({ region: REGION }, async (req) => {
  const { agencyId, repairId, amountKes, description, period: p, payer } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin", "accounts", "caretaker"]);
  const who = { uid, ...claims(req), role: claims(req).role! };
  return recordRepairCost(db, agencyId, who, String(repairId), { amountKes, description, period: p, payer }, nairobiDate(new Date()))
    .catch(repairErr);
});

/** After phone sign-in: link the account to the tenant's current lease (tenant claims). */
export const linkMyTenancy = onCall({ region: REGION }, async (req) => {
  if (!req.auth) throw new HttpsError("unauthenticated", "Sign in first");
  const t = req.auth.token as { phone_number?: string; email?: string; role?: string; firebase?: { sign_in_provider?: string } };
  // Only a number Firebase verified by SMS counts; or the tenancy email, whose password came by a link sent to it.
  const phone = t.firebase?.sign_in_provider === "phone" ? t.phone_number : undefined;
  const email = !phone && t.firebase?.sign_in_provider === "password" && t.role === "tenant" ? t.email : undefined;
  return claimTenancy(db, getAuth(), req.auth.uid, phone, t.role, req.data?.leaseId ? String(req.data.leaseId) : undefined,
    { email, list: req.data?.list === true })
    .catch((e) => { if (e instanceof TenancyError) throw new HttpsError("failed-precondition", e.message); throw e; });
});

/**
 * "Set your password", before Firebase sends the reset email: says whether the email
 * is on file (a staff account, or the contact email on a current tenancy), so the app
 * can warn about a typo. A tenant's email gets its tenant account here. Each caller
 * may ask only a few times (EMAIL_CHECKS_PER_WINDOW per 15 minutes), so the answer
 * cannot be used to test lists of emails.
 */
const EMAIL_CHECKS_PER_WINDOW = 10;
export const prepareTenantPassword = onCall({ region: REGION }, async (req) => {
  const email = String(req.data?.email ?? "").trim().toLowerCase();
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email) || email.length > 200) {
    throw new HttpsError("invalid-argument", "That does not look like an email address.");
  }
  const t = await takeTry(db, "email-check", callerIp(req.rawRequest as never), EMAIL_CHECKS_PER_WINDOW, 15 * 60_000);
  if (!t.allowed) {
    throw new HttpsError("resource-exhausted", `Too many tries. Wait ${t.waitMinutes} minute${t.waitMinutes === 1 ? "" : "s"} and try again, or sign in with your phone.`);
  }
  let found = false;
  try {
    found = (await prepareTenantEmail(db, getAuth(), email)) !== "none";
    // Staff (and anyone else with a role). An account whose tenancy email was changed has none.
    if (!found) found = !!(await getAuth().getUserByEmail(email).catch(() => null))?.customClaims?.role;
  } catch (e) {
    logger.error("prepareTenantPassword", e);
    return { ok: true, found: null }; // unknown: the app still tries the reset email
  }
  return { ok: true, found };
});

/** The tenant's paybill and account number, so the app can show how to pay. */
export const tenantPaymentInfo = onCall({ region: REGION }, async (req) => {
  const { agencyId } = req.data ?? {};
  requireStaff(req, agencyId, ["tenant"]);
  const t = claims(req);
  const unit = await db.doc(`agencies/${agencyId}/units/${t.unitId}`).get();
  const landlord = await db.doc(`agencies/${agencyId}/landlords/${unit.get("landlordId")}`).get();
  const agency = await db.doc(`agencies/${agencyId}`).get();
  return {
    paybill: landlord.get("paybill.shortcode") ?? null, account: unit.id,
    dueDay: termsFromDocs(agency, landlord).dueDay, agencyName: agency.get("name") ?? null,
    payInApp: stkEnv.value() !== "none", balanceCents: unit.get("balance.totalCents") ?? 0,
  };
});

/** 3rd of each month, 07:00 Nairobi: last month's statement for every landlord. */
export const monthlyStatements = onSchedule(
  { region: SCHEDULE_REGION, schedule: "0 7 3 * *", timeZone: "Africa/Nairobi" },
  async () => {
    const last = new Date(); last.setUTCDate(1); last.setUTCMonth(last.getUTCMonth() - 1);
    const p = period(last);
    for (const a of (await db.collection("agencies").get()).docs) {
      for (const l of (await a.ref.collection("landlords").get()).docs) {
        const r = await generateStatement(db, getStorage().bucket(), a.id, l.id, p, "scheduler").catch((e) => {
          if (e instanceof PayoutError) return null; // already approved or paid: leave it
          throw e;
        });
        if (!r) continue;
        if (l.get("emailStatements") === true) {
          const sent = await emailStatement(db, getStorage().bucket(), emailProvider(), a.id, r.id, "scheduler")
            .catch((e) => ({ status: "failed", error: String(e) }));
          if (sent.status === "failed") logger.warn("statement email failed", { agency: a.id, statement: r.id, sent });
        }
      }
    }
  },
);

// Receipts and new-bill alerts go out as soon as the payment or bill is posted.
export const onPaymentPosted = onDocumentCreated(
  { region: REGION, document: "agencies/{agencyId}/payments/{paymentId}", secrets: [atApiKey] },
  async (ev) => {
    const ref = await queueReceipt(db, ev.params.agencyId, ev.params.paymentId);
    if (ref) await sendNow(ref, smsProvider());
  },
);
export const onInvoicePosted = onDocumentCreated(
  { region: REGION, document: "agencies/{agencyId}/invoices/{invoiceId}", secrets: [atApiKey] },
  async (ev) => {
    // Monthly invoices are sent with their PDF by the invoice-day run (tenantInvoices.ts).
    const inv = ev.data?.data();
    if (inv && isMonthlyInvoice(ev.params.invoiceId, inv.leaseId, inv.period)) return;
    const ref = await queueBill(db, ev.params.agencyId, ev.params.invoiceId);
    if (ref) await sendNow(ref, smsProvider());
  },
);

/** Month figures for the office dashboard (default: this month). */
export const getDashboard = onCall({ region: REGION }, async (req) => {
  const { agencyId, period: p } = req.data ?? {};
  requireStaff(req, agencyId, ["admin", "accounts"]);
  const month = p ? String(p) : nairobiPeriod(new Date().toISOString());
  if (!/^\d{4}-\d{2}$/.test(month)) throw new HttpsError("invalid-argument", "period must be YYYY-MM");
  return agencyDashboard(db, agencyId, month);
});

/** Office sends a notice by SMS to every current tenant of one building. */
export const sendNotice = onCall({ region: REGION, secrets: [atApiKey] }, async (req) => {
  const { agencyId, propertyId, text } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin", "accounts"]);
  return sendBuildingNotice(db, smsProvider(), agencyId, String(propertyId), String(text ?? ""), uid).catch((e) => {
    if (e instanceof NoticeError) throw new HttpsError("invalid-argument", e.message);
    throw e;
  });
});

// ---------------------------------------------------------------------------
// Monthly tenant invoices (PDF by SMS and email) and SMS to chosen tenants
// ---------------------------------------------------------------------------
function senders(): Senders {
  return { bucket: getStorage().bucket(), sms: smsProvider(), email: emailProvider() };
}
/** Someone else's phone, email or ID number: the app shows who, and offers "Same person". */
const clashErr = (e: unknown): never => {
  if (e instanceof ContactClashError) {
    throw new HttpsError("already-exists", e.message, { clashes: e.clashes, canTakeFromFormer: canTakeFromFormer(e.clashes) });
  }
  if (e instanceof TenantJoinError) throw new HttpsError("failed-precondition", e.message);
  throw e;
};

const invoiceErr = (e: unknown): never => {
  if (e instanceof ContactClashError || e instanceof TenantJoinError) clashErr(e);
  if (e instanceof InvoiceSettingError) throw new HttpsError("failed-precondition", e.message);
  throw e;
};

/** Admin: the day of the month (1 to 28) a landlord's tenants get their invoice. */
export const setLandlordInvoiceDay = onCall({ region: REGION }, async (req) => {
  const { agencyId, landlordId, invoiceDay } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  return setInvoiceDay(db, agencyId, String(landlordId), invoiceDay, uid).catch(invoiceErr);
});

/** Office: issue and send one landlord's invoices for a month now (already sent ones are skipped). */
export const issueInvoicesNow = onCall({ region: REGION, secrets: [atApiKey], timeoutSeconds: 300 }, async (req) => {
  const { agencyId, landlordId, period: p } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  if (!/^\d{4}-\d{2}$/.test(String(p))) throw new HttpsError("invalid-argument", "period must be YYYY-MM");
  const landlord = await db.doc(`agencies/${agencyId}/landlords/${landlordId}`).get();
  if (!landlord.exists) throw new HttpsError("not-found", "No such landlord");
  return issueInvoices(db, senders(), agencyId, String(landlordId), String(p), uid).catch(invoiceErr);
});

/** Office: send one invoice again, by SMS, email or both. */
export const resendInvoice = onCall({ region: REGION, secrets: [atApiKey] }, async (req) => {
  const { agencyId, invoiceId, channels } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  const ch = (Array.isArray(channels) ? channels : ["sms", "email"]).filter((c) => c === "sms" || c === "email");
  if (!ch.length) throw new HttpsError("invalid-argument", "channels: sms and/or email");
  const r = await deliverInvoice(db, senders(), agencyId, String(invoiceId), uid, { resend: true, channels: ch }).catch(invoiceErr);
  return { sms: r.sms, email: r.email };
});

/** Office: a tenant's phone number and email address. */
export const updateTenantContact = onCall({ region: REGION }, async (req) => {
  const { agencyId, leaseId, phone, email, takeFromFormer } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return setTenantContact(db, agencyId, String(leaseId), { phone, email, takeFromFormer }, uid, getAuth()).catch(invoiceErr);
});

/** Office: "Same person". A tenancy joins another tenant record, so one person has one record for all their units. */
export const joinTenants = onCall({ region: REGION }, async (req) => {
  const { agencyId, leaseId, intoTenantId } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin", "accounts"]);
  if (!leaseId || !intoTenantId) throw new HttpsError("invalid-argument", "leaseId and intoTenantId are needed");
  return joinTenantRecords(db, getAuth(), agencyId, String(leaseId), String(intoTenantId), uid).catch(clashErr);
});

/** Office: tenants (current or former) whose name, phone, email or ID number match, for "Same person" when letting a unit. */
export const findTenants = onCall({ region: REGION }, async (req) => {
  const { agencyId, q } = req.data ?? {};
  requireStaff(req, agencyId, ["admin", "accounts"]);
  return { tenants: await searchTenants(db, agencyId, String(q ?? "")) };
});

/** Office: one SMS to the tenants picked (by lease), with {name}, {unit}, {balance}, {paybill} filled in. */
export const sendSmsToTenants = onCall({ region: REGION, secrets: [atApiKey], timeoutSeconds: 300 }, async (req) => {
  const { agencyId, leaseIds, text } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return sendTenantSms(db, smsProvider(), agencyId, leaseIds, text, uid).catch(invoiceErr);
});

/** Office: a message to one tenant, by SMS and/or email; logged against their tenancy. */
export const sendTenantDirectMessage = onCall({ region: REGION, secrets: [atApiKey] }, async (req) => {
  const { agencyId, leaseId, text, channels, subject } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return sendTenantMessage(db, senders(), agencyId, { leaseId, text, channels, subject }, uid).catch(invoiceErr);
});

/** Daily 08:00 Nairobi: queue D-3 / D+1 / D+5 reminders, then send them. */
export const dailyReminders = onSchedule(
  { region: SCHEDULE_REGION, schedule: "0 8 * * *", timeZone: "Africa/Nairobi", secrets: [atApiKey], timeoutSeconds: 900 },
  async () => {
    const penalties = await applyPenalties(db, nairobiDate(new Date()));
    const queued = await queueReminders(db);
    const sent = await sendQueued(db, smsProvider());
    logger.info("reminders", { penalties, queued, sent });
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

// ---------------------------------------------------------------------------
// Demo controls. Only exist when DEMO_MODE=true (emulator / demo project):
// they let a presenter run a month of operations without real M-Pesa or SMS.
// ---------------------------------------------------------------------------
const demoMode = defineString("DEMO_MODE", { default: "false" });
function requireDemo(req: CallableRequest, agencyId: string) {
  if (demoMode.value() !== "true") throw new HttpsError("failed-precondition", "Demo controls are off (DEMO_MODE)");
  return requireStaff(req, agencyId, ["admin"]);
}
const nairobiTransTime = (d: Date) =>
  new Date(d.getTime() + 3 * 3_600_000).toISOString().replace(/[-:T]/g, "").slice(0, 14);

/**
 * Open the tenant app as any current tenant, or the caretaker app for any building,
 * and come back to the office (demoSignIn.ts). Demo numbers get no SMS code, so this
 * is how the demo reaches every tenant's screens.
 */
export const demoSignIn = onCall({ region: REGION }, async (req) => {
  if (demoMode.value() !== "true") throw new HttpsError("failed-precondition", "Demo controls are off (DEMO_MODE)");
  refuseEndedPass(req);
  if (!req.auth) throw new HttpsError("unauthenticated", "Sign in first");
  const { agencyId, ...input } = req.data ?? {};
  try {
    return await demoSignInAs(db, getAuth(), String(agencyId ?? ""), { ...(req.auth.token as object), uid: req.auth.uid } as CallerToken, input);
  } catch (e) {
    if (e instanceof DemoAsError) throw new HttpsError(e.code, e.message);
    throw e;
  }
});

/** Issue and send every landlord's rent invoices for a month now (normally each landlord's invoice day). */
export const demoRunInvoicing = onCall({ region: REGION, secrets: [atApiKey] }, async (req) => {
  const { agencyId, period: p } = req.data ?? {};
  const uid = requireDemo(req, agencyId);
  if (!/^\d{4}-\d{2}$/.test(String(p))) throw new HttpsError("invalid-argument", "period must be YYYY-MM");
  let issued = 0;
  for (const l of (await db.collection(`agencies/${agencyId}/landlords`).get()).docs) {
    issued += (await issueInvoices(db, senders(), agencyId, l.id, p, uid)).issued;
  }
  return { [agencyId]: issued };
});

/** Runs the invoice-day job as if it were the given day (only landlords whose day it is). */
export const demoRunInvoiceDay = onCall({ region: REGION, secrets: [atApiKey] }, async (req) => {
  const { agencyId, date } = req.data ?? {};
  requireDemo(req, agencyId);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(String(date))) throw new HttpsError("invalid-argument", "date must be YYYY-MM-DD");
  return { runs: await runInvoiceDay(db, senders(), String(date), { agencyId }) };
});

/** Runs the late-penalty check as if it were the given day. */
export const demoRunPenalties = onCall({ region: REGION }, async (req) => {
  const { agencyId, date } = req.data ?? {};
  requireDemo(req, agencyId);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(String(date))) throw new HttpsError("invalid-argument", "date must be YYYY-MM-DD");
  return applyPenalties(db, String(date), agencyId);
});

/** Bills water for a month's checked meter readings (normally done on the 1st). */
export const demoBillWater = onCall({ region: REGION }, async (req) => {
  const { agencyId, period: p } = req.data ?? {};
  requireDemo(req, agencyId);
  if (!/^\d{4}-\d{2}$/.test(String(p))) throw new HttpsError("invalid-argument", "period must be YYYY-MM");
  return billWater(db, agencyId, p);
});

/**
 * A tenant pays by M-Pesa: builds the callback Daraja would send and runs it
 * through the real validation and confirmation code, so unit matching, the
 * inbox and the duplicate guard all behave as in production.
 */
export const demoSimulateMpesa = onCall({ region: REGION }, async (req) => {
  const { agencyId, landlordId, accountTyped, amountKes, name, transId } = req.data ?? {};
  requireDemo(req, agencyId);
  const landlord = await db.doc(`agencies/${agencyId}/landlords/${landlordId}`).get();
  const shortcode = landlord.get("paybill.shortcode");
  if (!shortcode) throw new HttpsError("failed-precondition", "Landlord has no paybill shortcode");
  const cb = {
    TransactionType: "Pay Bill",
    TransID: String(transId || `SIM${Math.random().toString(36).slice(2, 9)}`).toUpperCase(),
    TransTime: nairobiTransTime(new Date()), TransAmount: String(amountKes), BusinessShortCode: String(shortcode),
    BillRefNumber: String(accountTyped ?? ""), MSISDN: "demo", FirstName: String(name ?? "DEMO TENANT"),
  };
  const validation = await validateC2B(db, cb);
  if (validation.ResultCode !== "0") return { stage: "validation", accepted: false, validation, transId: cb.TransID };
  const outcome = await confirmC2B(db, cb);
  return { stage: "confirmation", accepted: true, outcome, transId: cb.TransID };
});

/** Run the reminder job as if it were 08:00 on a given date, sending through the configured provider. */
export const demoRunReminders = onCall({ region: REGION, secrets: [atApiKey] }, async (req) => {
  const { agencyId, date } = req.data ?? {};
  requireDemo(req, agencyId);
  const at = date ? new Date(`${date}T05:00:00Z`) : new Date();
  const queued = await queueReminders(db, at);
  const sent = await sendQueued(db, smsProvider(), 500, at, 45_000);
  return { queued, sent, provider: smsProvider()?.name ?? "none" };
});

// Damage: billed with the rent while the tenant lives there; at move-out taken from the deposit.
const damageErr = (e: unknown): never => {
  if (e instanceof DamageError) throw new HttpsError("failed-precondition", e.message);
  throw e;
};
export const chargeTenantDamage = onCall({ region: REGION, secrets: [atApiKey] }, async (req) => {
  const { agencyId, leaseId, items } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return chargeDamage(db, agencyId, String(leaseId), items, uid).catch(damageErr);
});
export const previewDepositSettlement = onCall({ region: REGION }, async (req) => {
  const { agencyId, leaseId, items, deductUnpaid } = req.data ?? {};
  requireStaff(req, agencyId);
  const r = await previewSettlement(db, agencyId, String(leaseId), items, deductUnpaid === true).catch(damageErr);
  return { settlement: r.settlement, waterWaits: r.waterWaits };
});
export const settleTenantDeposit = onCall({ region: REGION, secrets: [atApiKey] }, async (req) => {
  const { agencyId, leaseId, items, deductUnpaid } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  const r = await settleDeposit(db, agencyId, String(leaseId), items, deductUnpaid === true, uid).catch(damageErr);
  // Tell the tenant what was deducted and what comes back to them.
  const rec = await db.doc(`agencies/${agencyId}/depositSettlements/${leaseId}`).get();
  if (rec.get("phone")) {
    const ref = db.doc(`agencies/${agencyId}/messages/deposit-${leaseId}`);
    await ref.create({
      leaseId, unitId: rec.get("unitId"), tenantId: rec.get("tenantId"), to: rec.get("phone"), kind: "deposit", channel: "sms",
      status: "queued", createdAt: new Date().toISOString(),
      text: settlementText({ firstName: firstName(rec.get("tenantName") ?? ""), unitCode: rec.get("unitId"), s: r.settlement }),
    }).then(() => sendNow(ref, smsProvider())).catch((e) => logger.warn("settlement sms", e));
  }
  return { settlement: r.settlement };
});
export const recordDepositRefund = onCall({ region: REGION }, async (req) => {
  const { agencyId, leaseId, method, reference } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return recordRefundPaid(db, agencyId, String(leaseId), method, reference, uid).catch(damageErr);
});

// ---------------------------------------------------------------------------
// Personal demo passes (see demoPass.ts): a link per prospect, one device, an
// end time, and its own copy of the sample data.
// ---------------------------------------------------------------------------
/** Where pass links open: the private demo site (set by scripts/deploy-demo.sh). */
const demoSiteUrl = defineString("DEMO_SITE_URL", { default: "" });
const passSite = () => demoSiteUrl.value() || `https://${process.env.GCLOUD_PROJECT}.web.app`;
const passError = (e: unknown) => {
  if (e instanceof PassError) return new HttpsError(e.code, e.message);
  return e;
};
function requirePassOwner(req: CallableRequest) {
  const t = req.auth?.token as { role?: string; passOwner?: boolean; demoUntil?: number } | undefined;
  if (!t || t.role !== "admin" || t.passOwner !== true || t.demoUntil != null) throw new HttpsError("permission-denied", "Only the demo owner can manage demo passes");
  return req.auth!.uid;
}

export const createDemoPass = onCall({ region: REGION, timeoutSeconds: 300, memory: "512MiB" }, async (req) => {
  const uid = requirePassOwner(req);
  try { return await createPass(db, uid, req.data ?? {}, passSite()); } catch (e) { throw passError(e); }
});

export const changeDemoPass = onCall({ region: REGION }, async (req) => {
  requirePassOwner(req);
  try { return await changePass(db, getAuth(), req.data ?? {}); } catch (e) { throw passError(e); }
});

/** Anyone with a pass's link (no sign-in yet). */
export const openDemoPass = onCall({ region: REGION }, async (req) => {
  try { return await openPass(db, getAuth(), req.data ?? {}); } catch (e) { throw passError(e); }
});

/** Daily 03:00 Nairobi: delete the sample data of passes that ended a week ago. */
export const sweepDemoPasses = onSchedule(
  { region: SCHEDULE_REGION, schedule: "0 3 * * *", timeZone: "Africa/Nairobi", timeoutSeconds: 540 },
  async () => logger.info("demo passes swept", await sweepPasses(db)),
);

// Users: office staff and caretakers, added by an agency admin (team.ts).
const appSiteUrl = defineString("APP_SITE_URL", { default: "" });
const appSite = () => appSiteUrl.value() || `https://${process.env.GCLOUD_PROJECT}.web.app`;
// The office's private link (staff only). Kept out of anything tenants or caretakers can read.
const officeSiteUrl = defineString("OFFICE_SITE_URL", { default: "" });
// The caretakers' own app (falls back to the shared tenant and caretaker app).
const caretakerSiteUrl = defineString("CARETAKER_SITE_URL", { default: "" });
const sites = () => ({ office: officeSiteUrl.value() || appSite(), resident: appSite(), caretaker: caretakerSiteUrl.value() || appSite() });
const teamError = (e: unknown) => (e instanceof TeamError ? new HttpsError(e.code, e.message) : e);
/** Admins of the agency, signed in for real (a demo pass cannot add real accounts). */
function requireTeamAdmin(req: CallableRequest, agencyId: string) {
  const uid = requireStaff(req, agencyId, ["admin"]);
  if ((req.auth?.token as { demoPass?: string }).demoPass) throw new HttpsError("permission-denied", "Adding users is turned off in a demo");
  return uid;
}
const teamSenders = () => ({ email: emailProvider(), sms: smsProvider() });

export const listAgencyUsers = onCall({ region: REGION }, async (req) => {
  const { agencyId } = req.data ?? {};
  requireTeamAdmin(req, agencyId);
  return { users: await listTeam(db, getAuth(), agencyId) };
});

export const inviteAgencyUser = onCall({ region: REGION, secrets: [atApiKey] }, async (req) => {
  const { agencyId, ...input } = req.data ?? {};
  const uid = requireTeamAdmin(req, agencyId);
  try { return await inviteMember(db, getAuth(), teamSenders(), uid, agencyId, input, sites()); } catch (e) { throw teamError(e); }
});

export const updateAgencyUser = onCall({ region: REGION }, async (req) => {
  const { agencyId, ...input } = req.data ?? {};
  const uid = requireTeamAdmin(req, agencyId);
  try { return await updateMember(db, getAuth(), uid, agencyId, input); } catch (e) { throw teamError(e); }
});

export const changeAgencyUserAccess = onCall({ region: REGION, secrets: [atApiKey] }, async (req) => {
  const { agencyId, ...input } = req.data ?? {};
  const uid = requireTeamAdmin(req, agencyId);
  try { return await changeAccess(db, getAuth(), teamSenders(), uid, agencyId, input, sites()); } catch (e) { throw teamError(e); }
});

// ---------------------------------------------------------------------------
// Expenses, landlord advances, payout steps and month-end checks
// ---------------------------------------------------------------------------
function moneyErr(e: unknown): never {
  if (e instanceof ExpenseError || e instanceof PayoutError) throw new HttpsError("failed-precondition", e.message);
  throw e;
}

/** Office records a cost paid for a building (deducted on that month's statement). repeat: true makes it monthly. */
export const addExpense = onCall({ region: REGION }, async (req) => {
  const { agencyId, repeat, ...input } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return (repeat === true ? addRecurringExpense(db, agencyId, input, uid) : recordExpense(db, agencyId, input, uid)).catch(moneyErr);
});

export const removeExpense = onCall({ region: REGION }, async (req) => {
  const { agencyId, expenseId, reason } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  return cancelExpense(db, agencyId, String(expenseId), String(reason ?? ""), uid).catch(moneyErr);
});

export const stopMonthlyExpense = onCall({ region: REGION }, async (req) => {
  const { agencyId, recurringId, fromPeriod } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return stopRecurringExpense(db, agencyId, String(recurringId), String(fromPeriod), uid).catch(moneyErr);
});

/** Admin: money the agency advanced a landlord, taken back from monthly payouts. */
export const addLandlordAdvance = onCall({ region: REGION }, async (req) => {
  const { agencyId, ...input } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  return recordAdvance(db, agencyId, input, uid).catch(moneyErr);
});

export const cancelLandlordAdvance = onCall({ region: REGION }, async (req) => {
  const { agencyId, advanceId } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  return cancelAdvance(db, agencyId, String(advanceId), uid).catch(moneyErr);
});

/** check / approve / pay / reopen a landlord's monthly payout. */
export const landlordPayoutStep = onCall({ region: REGION }, async (req) => {
  const { agencyId, landlordId, period: p, action, method, reference, paidOn, note } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  if (!["check", "approve", "pay", "reopen"].includes(action)) throw new HttpsError("invalid-argument", "action");
  const role = (req.auth?.token as { role?: string }).role ?? "";
  return payoutStep(db, agencyId, String(landlordId), String(p), action, role, uid, { method, reference, paidOn, note }).catch(moneyErr);
});

/** Month-end checks for the office (default: this month, Nairobi). */
export const getMonthChecks = onCall({ region: REGION }, async (req) => {
  const { agencyId, period: p } = req.data ?? {};
  requireStaff(req, agencyId);
  const today = nairobiDate(new Date());
  const month = p ? String(p) : today.slice(0, 7);
  if (!/^\d{4}-\d{2}$/.test(month)) throw new HttpsError("invalid-argument", "period must be YYYY-MM");
  return { period: month, today, checks: await agencyChecks(db, agencyId, month, today) };
});

// ---------------------------------------------------------------------------
// Landlords, properties and units, from the office app (property.ts)
// ---------------------------------------------------------------------------
function propertyErr(e: unknown): never {
  if (e instanceof PropertyError) throw new HttpsError(e.code, e.message);
  throw e;
}

/** Admin: add or edit a landlord (name, paybill). */
export const saveAgencyLandlord = onCall({ region: REGION }, async (req) => {
  const { agencyId, ...input } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  return saveLandlord(db, agencyId, input, uid).catch(propertyErr);
});

/** Admin: add or edit a building. */
export const saveAgencyProperty = onCall({ region: REGION }, async (req) => {
  const { agencyId, ...input } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  const r = await saveProperty(db, agencyId, input, uid).catch(propertyErr);
  if (!r.created) await syncAfterEdit(db, bucket, agencyId, { propertyId: r.propertyId });
  return r;
});

/** Admin: stop managing a building (all units empty), or bring it back. */
export const archiveAgencyProperty = onCall({ region: REGION }, async (req) => {
  const { agencyId, propertyId, restore } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  return (restore === true ? restoreProperty : archiveProperty)(db, agencyId, String(propertyId), uid).catch(propertyErr);
});

/** Office: add units to a building (a list, a range or an uploaded sheet). */
export const addPropertyUnits = onCall({ region: REGION }, async (req) => {
  const { agencyId, propertyId, units } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return addUnits(db, agencyId, String(propertyId), units, uid).catch(propertyErr);
});

/** Office: a new kind of monthly charge (security, parking…) the agency can put on units and leases. */
export const addAgencyChargeType = onCall({ region: REGION }, async (req) => {
  const { agencyId, name } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin", "accounts"]);
  return addChargeType(db, agencyId, name, uid).catch(propertyErr);
});

/** Office: edit a unit's label, floor, use, asking rent, deposit and usual monthly charges. */
export const editUnit = onCall({ region: REGION }, async (req) => {
  const { agencyId, unitId, ...input } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  const r = await updateUnit(db, agencyId, String(unitId), input, uid).catch(propertyErr);
  await syncAfterEdit(db, bucket, agencyId, { unitId: String(unitId) });
  return r;
});

/** Office: remove an empty unit (deleted if never used, otherwise archived), or restore an archived one. */
export const removeAgencyUnit = onCall({ region: REGION }, async (req) => {
  const { agencyId, unitId, restore } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return (restore === true ? restoreUnit : removeUnit)(db, agencyId, String(unitId), uid).catch(propertyErr);
});

// ---------------------------------------------------------------------------
// Tenant and unit statements (office staff and caretakers)
// ---------------------------------------------------------------------------
const statementErr = (e: unknown): never => {
  if (e instanceof TenantStatementError || e instanceof ExportError) throw new HttpsError("failed-precondition", e.message);
  throw e;
};

/** Office staff, or the caretaker of the unit's building. Returns who is asking. */
async function requireStatementAccess(req: CallableRequest, agencyId: string, unitId: string) {
  requireStaff(req, agencyId, ["admin", "accounts", "caretaker"]);
  if (!unitId) throw new HttpsError("invalid-argument", "Which unit?");
  await requireUnitAccess(req, agencyId, unitId);
  const t = req.auth!.token as { name?: string; email?: string; role?: string };
  return { uid: req.auth!.uid, name: t.name || t.email || (t.role === "caretaker" ? "the caretaker" : "the office"), role: t.role ?? "" };
}

/** A unit's tenancies, current and past, to choose whose statement to make. */
export const listUnitTenancies = onCall({ region: REGION }, async (req) => {
  const { agencyId, unitId } = req.data ?? {};
  await requireStatementAccess(req, agencyId, String(unitId ?? ""));
  return { tenancies: await unitTenancies(db, agencyId, String(unitId)).catch(statementErr) };
});

/** How many statements one tenant may download in an hour (each is a PDF made on the server). */
const TENANT_STATEMENTS_PER_HOUR = 20;

/**
 * The tenant's own statement as a PDF, an Excel file or a CSV, for any months. Only their own tenancy:
 * the unit and tenancy come from their sign-in, never from what the app sends.
 */
export const myTenantStatement = onCall({ region: REGION, memory: "512MiB" }, async (req) => {
  const { agencyId, from, to, format } = req.data ?? {};
  requireStaff(req, agencyId, ["tenant"]);
  const t = claims(req);
  if (!t.leaseId || !t.unitId) throw new HttpsError("permission-denied", "Your sign-in has no tenancy");
  const left = await takeTry(db, "tenant-statement", req.auth!.uid, TENANT_STATEMENTS_PER_HOUR, 60 * 60_000);
  if (!left.allowed) {
    throw new HttpsError("resource-exhausted", `You have downloaded many statements in the last hour. Try again in ${left.waitMinutes} minute${left.waitMinutes === 1 ? "" : "s"}.`);
  }
  try {
    const range = checkRange(from, to);
    const lease = await db.doc(`agencies/${agencyId}/leases/${t.leaseId}`).get();
    const name = (lease.get("tenantName") as string | undefined) ?? "the tenant";
    return await makeTenantStatement(
      db, agencyId, { unitId: t.unitId, leaseId: t.leaseId, scope: "tenancy", range },
      { uid: req.auth!.uid, name: `${name} (tenant app)`, role: "tenant" }, exportFormat(format),
    );
  } catch (e) {
    return statementErr(e);
  }
});

const complaintErr = (e: unknown) => {
  if (e instanceof ComplaintError) throw new HttpsError("failed-precondition", e.message);
  throw e;
};

/** Complaints one tenant may send in a day: enough for real problems, not a flood. */
const COMPLAINTS_PER_DAY = 10;

/** A tenant sends a complaint that is not a repair (noise, security, bills, staff...). */
export const fileTenantComplaint = onCall({ region: REGION }, async (req) => {
  const { agencyId, category, title, details, officeOnly, photoPaths } = req.data ?? {};
  requireStaff(req, agencyId, ["tenant"]);
  const left = await takeTry(db, "complaint", req.auth!.uid, COMPLAINTS_PER_DAY, 24 * 60 * 60_000);
  if (!left.allowed) throw new HttpsError("resource-exhausted", "You have sent many complaints today. Call the office if it is urgent.");
  return fileComplaint(db, agencyId, { uid: req.auth!.uid, ...claims(req), role: "tenant" }, { category, title, details, officeOnly, photoPaths })
    .catch(complaintErr);
});

/** The office or caretaker answers a complaint and/or moves it on. */
export const answerTenantComplaint = onCall({ region: REGION }, async (req) => {
  const { agencyId, complaintId, status, text } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin", "accounts", "caretaker"]);
  const tok = req.auth!.token as { name?: string; email?: string; role?: string };
  const role = claims(req).role!;
  const name = role === "caretaker" ? (tok.name || "The caretaker") : (tok.name || "The office");
  return answerComplaint(db, agencyId, { uid, ...claims(req), role, name }, String(complaintId ?? ""), { status, text }).catch(complaintErr);
});

/** The tenant adds to their complaint, confirms it is sorted, reopens or withdraws it. */
export const tenantComplaintReply = onCall({ region: REGION }, async (req) => {
  const { agencyId, complaintId, action, text } = req.data ?? {};
  requireStaff(req, agencyId, ["tenant"]);
  return tenantComplaintAction(db, agencyId, { uid: req.auth!.uid, ...claims(req), role: "tenant" }, String(complaintId ?? ""), { action, text })
    .catch(complaintErr);
});

/** A statement (PDF, Excel or CSV) for one tenancy (current or past) or for every tenant a unit has had. */
export const generateTenantStatement = onCall({ region: REGION, memory: "512MiB" }, async (req) => {
  const { agencyId, unitId, leaseId, scope, from, to, format } = req.data ?? {};
  const by = await requireStatementAccess(req, agencyId, String(unitId ?? ""));
  try {
    const range = checkRange(from, to);
    const s = scope === "unit" ? "unit" : "tenancy";
    if (s === "tenancy" && !leaseId) throw new TenantStatementError("Which tenancy?");
    return await makeTenantStatement(db, agencyId, { unitId: String(unitId), leaseId: leaseId ? String(leaseId) : undefined, scope: s, range }, by, exportFormat(format));
  } catch (e) {
    return statementErr(e);
  }
});

// ---- Agreements and tenancy notices --------------------------------------------

const noticeErr = (e: unknown): never => {
  if (e instanceof TenancyNoticeError || e instanceof AgreementError) throw new HttpsError("failed-precondition", e.message);
  throw e;
};
const callerName = (req: CallableRequest) => {
  const t = req.auth!.token as { name?: string; email?: string };
  return t.name || t.email || "the office";
};

/** Office admin: a notice to remedy a breach, or (after an unremedied one) a notice to vacate, on the landlord's instruction. */
export const issueTenancyNotice = onCall({ region: REGION, secrets: [atApiKey], memory: "512MiB" }, async (req) => {
  const { agencyId, ...input } = req.data ?? {};
  const uid = requireStaff(req, agencyId, ["admin"]);
  return issueNotice(db, senders(), agencyId, { ...input, today: undefined }, { uid, name: callerName(req) }).catch(noticeErr);
});

/** Office: the notice was also delivered by hand or by registered post. */
export const recordNoticeService = onCall({ region: REGION }, async (req) => {
  const { agencyId, noticeId, ...input } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return recordService(db, agencyId, String(noticeId), input, uid).catch(noticeErr);
});

/** Office: close a notice (remedied, moved out; admins also withdrawn or gone to court). */
export const closeTenancyNotice = onCall({ region: REGION, secrets: [atApiKey] }, async (req) => {
  const { agencyId, noticeId, outcome, note } = req.data ?? {};
  const uid = requireStaff(req, agencyId, outcome === "withdrawn" || outcome === "court" ? ["admin"] : ["admin", "accounts"]);
  return closeNotice(db, { sms: smsProvider() }, agencyId, String(noticeId), { outcome, note }, uid).catch(noticeErr);
});

/** Tenant: "I have received this notice". */
export const acknowledgeTenancyNotice = onCall({ region: REGION }, async (req) => {
  const { agencyId, noticeId } = req.data ?? {};
  const t = claims(req);
  if (t.role !== "tenant" || t.agencyId !== agencyId || !t.leaseId) throw new HttpsError("permission-denied", "Tenants only");
  return acknowledgeNotice(db, agencyId, String(noticeId), t.leaseId).catch(noticeErr);
});

/** Office: file an uploaded signed agreement (tenancy, landlord's, caretaker's, house rules). */
export const saveAgreementFile = onCall({ region: REGION }, async (req) => {
  const { agencyId, ...input } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return saveAgreement(db, getStorage().bucket(), agencyId, input, { uid, role: claims(req).role ?? "" }).catch(noticeErr);
});

/** Office: share a landlord's or caretaker's agreement with tenants (or stop), or retire one. */
export const updateAgreementFile = onCall({ region: REGION }, async (req) => {
  const { agencyId, id, ...input } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return updateAgreement(db, agencyId, String(id), input, { uid, role: claims(req).role ?? "" }).catch(noticeErr);
});

/** Office: a draft tenancy agreement made from the tenancy's figures (PDF to print and sign). */
export const makeTenancyAgreementDraft = onCall({ region: REGION, memory: "512MiB" }, async (req) => {
  const { agencyId, leaseId } = req.data ?? {};
  const uid = requireStaff(req, agencyId);
  return makeTenancyDraft(db, getStorage().bucket(), agencyId, String(leaseId), uid).catch(noticeErr);
});

/** Tenant or caretaker: the agreements they can open, and (tenants) who looks after their home. */
export const listMyAgreements = onCall({ region: REGION }, async (req) => {
  const { agencyId } = req.data ?? {};
  const t = claims(req);
  if (t.agencyId !== agencyId || (t.role !== "tenant" && t.role !== "caretaker")) throw new HttpsError("permission-denied", "Not allowed");
  return myAgreements(db, agencyId, { uid: req.auth!.uid, role: t.role, leaseId: t.leaseId, unitId: t.unitId, propertyIds: t.propertyIds }).catch(noticeErr);
});

/** Anyone in the agency allowed to see it: the agreement file. */
export const openAgreementFile = onCall({ region: REGION, memory: "512MiB" }, async (req) => {
  const { agencyId, id } = req.data ?? {};
  const t = claims(req);
  if (!req.auth || t.agencyId !== agencyId) throw new HttpsError("permission-denied", "Not allowed");
  return openAgreement(db, getStorage().bucket(), agencyId, String(id), { uid: req.auth.uid, role: t.role ?? "", leaseId: t.leaseId, unitId: t.unitId, propertyIds: t.propertyIds }).catch(noticeErr);
});
