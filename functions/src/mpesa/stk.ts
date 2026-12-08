// STK push requests from the tenant app, and Daraja's result callback.
// Each request is agencies/{a}/stkRequests/{CheckoutRequestID}. A successful
// result posts the payment keyed by the M-Pesa receipt, the same key C2B uses,
// so if the paybill's confirmation URL also reports it, it is counted once.
import type { Firestore } from "firebase-admin/firestore";
import { logger } from "firebase-functions";
import { AlreadyPosted, postPayment } from "../ledger/post";
import { nairobiPeriod } from "../domain/mpesa";
import { parseStkCallback, stkPhone, stkResultText, validateStkAmount } from "../domain/stk";
import type { Payment } from "../domain/types";

export class StkError extends Error {}

export interface StkPushRequest { shortcode: string; landlordId: string; amountKes: number; phone: string; account: string }
export interface StkProvider {
  name: string;
  push(r: StkPushRequest): Promise<{ checkoutRequestId: string; merchantRequestId: string }>;
}

let n = 0;
/** Pretends the prompt was sent. The result comes from demo tooling or a test calling the callback. */
export const mockStk: StkProvider = {
  name: "mock",
  async push() {
    n += 1;
    const id = `ws_CO_MOCK_${Date.now()}_${n}`;
    return { checkoutRequestId: id, merchantRequestId: `MOCK-${n}` };
  },
};
export const NO_STK: StkProvider = {
  name: "none",
  async push() { throw new StkError("Paying from the app is not switched on yet. Use the paybill and account number shown."); },
};

/** A tenant asks for a PIN prompt for their own unit. */
export async function requestStk(
  db: Firestore, provider: StkProvider, agencyId: string,
  who: { uid: string; leaseId?: string; unitId?: string }, input: { amountKes?: unknown; phone?: unknown },
) {
  const bad = validateStkAmount(input.amountKes);
  if (bad) throw new StkError(bad);
  const a = db.collection("agencies").doc(agencyId);
  const unit = await a.collection("units").doc(String(who.unitId)).get();
  if (!unit.exists || unit.get("currentLeaseId") !== who.leaseId) throw new StkError("Your tenancy for this unit is not active");
  const landlord = await a.collection("landlords").doc(unit.get("landlordId")).get();
  const shortcode = landlord.get("paybill.shortcode");
  if (!shortcode) throw new StkError("This building has no paybill set up yet");
  let phone = input.phone ? stkPhone(String(input.phone)) : null;
  if (input.phone && !phone) throw new StkError("Enter a Safaricom number like 0712 345 678");
  if (!phone) {
    const lease = await a.collection("leases").doc(String(who.leaseId)).get();
    const tenant = lease.get("tenantId") ? await a.collection("tenants").doc(lease.get("tenantId")).get() : null;
    phone = stkPhone(((tenant?.get("phones") as string[] | undefined) ?? [])[0] ?? "");
  }
  if (!phone) throw new StkError("Enter the M-Pesa number to send the prompt to");

  // At most one prompt in flight per lease: a second tap must not send a second prompt.
  const recent = await a.collection("stkRequests").where("leaseId", "==", who.leaseId).where("status", "==", "pending").get();
  const fresh = recent.docs.filter((d) => Date.now() - Date.parse(d.get("requestedAt")) < 2 * 60_000);
  if (fresh.length) throw new StkError("A payment prompt was just sent. Check your phone, or wait two minutes to try again.");

  const amountKes = Number(input.amountKes);
  const r = await provider.push({ shortcode, landlordId: landlord.id, amountKes, phone, account: unit.id });
  // Daraja's callback carries only the CheckoutRequestID: a top-level pointer finds the agency.
  await db.collection("stkIndex").doc(r.checkoutRequestId).create({ agencyId });
  await a.collection("stkRequests").doc(r.checkoutRequestId).create({
    leaseId: who.leaseId, unitId: unit.id, landlordId: landlord.id, shortcode, phone, amountCents: amountKes * 100,
    status: "pending", provider: provider.name, merchantRequestId: r.merchantRequestId,
    requestedBy: who.uid, requestedAt: new Date().toISOString(),
  });
  return { checkoutRequestId: r.checkoutRequestId, phone: `${phone.slice(0, 6)}***${phone.slice(-3)}` };
}

/** Daraja's result. Always acknowledged by the caller; unknown requests are logged, never dropped silently. */
export async function handleStkCallback(db: Firestore, body: unknown) {
  const r = parseStkCallback(body);
  if (!r) return { kind: "ignored" as const };
  const idx = await db.collection("stkIndex").doc(r.checkoutRequestId).get();
  const found = idx.exists
    ? await db.collection("agencies").doc(idx.get("agencyId")).collection("stkRequests").doc(r.checkoutRequestId).get()
    : null;
  if (!found?.exists) {
    logger.error("STK result for an unknown request", { checkoutRequestId: r.checkoutRequestId, receipt: r.receipt });
    await db.collection("unroutedPayments").doc(`stk-${r.checkoutRequestId}`).set({ ...r, receivedAt: new Date().toISOString(), status: "open" });
    return { kind: "unknown" as const };
  }
  const agencyId = found.ref.parent.parent!.id;
  if (found.get("status") !== "pending") return { kind: "duplicate" as const };
  const now = new Date().toISOString();
  if (r.resultCode !== 0 || !r.receipt || !r.amountCents) {
    await found.ref.update({ status: r.resultCode === 1032 ? "cancelled" : "failed", resultCode: r.resultCode,
      resultText: stkResultText(r.resultCode), resultDesc: r.resultDesc, completedAt: now });
    return { kind: "failed" as const, resultCode: r.resultCode };
  }
  const paidAt = r.paidAt ?? now;
  const p: Payment = {
    id: r.receipt, leaseId: found.get("leaseId"), unitId: found.get("unitId"), landlordId: found.get("landlordId"),
    amountCents: r.amountCents, account: "rent", method: "mpesa", mpesaReceipts: [r.receipt],
    period: nairobiPeriod(paidAt), paidAt, source: "stk", flags: [`stk:${r.checkoutRequestId}`],
  };
  let duplicate = false;
  try { await postPayment(db, agencyId, p); } catch (e) { if (!(e instanceof AlreadyPosted)) throw e; duplicate = true; }
  await found.ref.update({ status: "paid", receipt: r.receipt, paidCents: r.amountCents, resultCode: 0, resultText: "Paid", completedAt: now });
  return { kind: duplicate ? "already_posted" as const : "posted" as const, agencyId, paymentId: r.receipt };
}

/** For the mock: the callback Daraja would send. */
export function mockStkCallback(checkoutRequestId: string, outcome: "paid" | "cancelled" | "wrong_pin", amountKes: number, phone: string, receipt: string) {
  const code = outcome === "paid" ? 0 : outcome === "cancelled" ? 1032 : 2001;
  return {
    Body: { stkCallback: {
      MerchantRequestID: "MOCK", CheckoutRequestID: checkoutRequestId, ResultCode: code, ResultDesc: stkResultTextRaw(code),
      ...(code === 0 ? { CallbackMetadata: { Item: [
        { Name: "Amount", Value: amountKes }, { Name: "MpesaReceiptNumber", Value: receipt },
        { Name: "TransactionDate", Value: Number(new Date(Date.now() + 3 * 3_600_000).toISOString().replace(/[-:T]/g, "").slice(0, 14)) },
        { Name: "PhoneNumber", Value: Number(phone) },
      ] } } : {}),
    } },
  };
}
const stkResultTextRaw = (c: number) => (c === 0 ? "The service request is processed successfully." : c === 1032 ? "Request cancelled by user" : "The initiator information is invalid.");
