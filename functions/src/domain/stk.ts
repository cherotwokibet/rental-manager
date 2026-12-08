// M-Pesa Express (STK push): the tenant gets a PIN prompt on their phone for
// the landlord's paybill, with the unit code as the account. Pure helpers.
// Daraja docs: POST /mpesa/stkpush/v1/processrequest; the result arrives later
// on the CallBackURL as Body.stkCallback.
import { amountCents } from "./mpesa";

/** yyyyMMddHHmmss in Nairobi time, as Daraja expects. */
export function darajaTimestamp(d: Date): string {
  return new Date(d.getTime() + 3 * 3_600_000).toISOString().replace(/[-:T]/g, "").slice(0, 14);
}

/** base64(shortcode + passkey + timestamp). */
export const stkPassword = (shortcode: string, passkey: string, timestamp: string) =>
  Buffer.from(`${shortcode}${passkey}${timestamp}`).toString("base64");

/** 2547XXXXXXXX / 07… / +2547… / 01… -> 2547XXXXXXXX or 2541XXXXXXXX, as STK push wants. */
export function stkPhone(phone: string): string | null {
  const d = String(phone ?? "").replace(/\D/g, "");
  if (d.length === 12 && /^254[17]/.test(d)) return d;
  if (d.length === 10 && /^0[17]/.test(d)) return `254${d.slice(1)}`;
  if (d.length === 9 && /^[17]/.test(d)) return `254${d}`;
  return null;
}

export interface StkInput { shortcode: string; passkey: string; amountKes: number; phone: string; account: string; callbackUrl: string; at: Date }

export function stkRequestBody(i: StkInput) {
  const ts = darajaTimestamp(i.at);
  return {
    BusinessShortCode: i.shortcode, Password: stkPassword(i.shortcode, i.passkey, ts), Timestamp: ts,
    TransactionType: "CustomerPayBillOnline", Amount: Math.round(i.amountKes),
    PartyA: i.phone, PartyB: i.shortcode, PhoneNumber: i.phone, CallBackURL: i.callbackUrl,
    AccountReference: i.account.slice(0, 12), TransactionDesc: "Rent",
  };
}

export function validateStkAmount(kes: unknown): string | null {
  const n = Number(kes);
  if (!Number.isInteger(n)) return "Enter a whole number of shillings";
  if (n < 1) return "The amount must be at least KES 1";
  if (n > 250_000) return "M-Pesa allows at most KES 250,000 in one payment"; // per-transaction limit
  return null;
}

/** What a result code means, in words a tenant understands. */
export function stkResultText(code: number): string {
  switch (code) {
    case 0: return "Paid";
    case 1: return "Not enough money in M-Pesa";
    case 1032: return "Cancelled on the phone";
    case 1037: return "No response from the phone (it may be off or out of network)";
    case 2001: return "Wrong M-Pesa PIN";
    case 1025: case 9999: return "M-Pesa could not send the prompt; try again";
    default: return `M-Pesa did not complete the payment (code ${code})`;
  }
}

export interface StkResult {
  checkoutRequestId: string; resultCode: number; resultDesc: string;
  amountCents: number | null; receipt: string | null; phone: string | null; paidAt: string | null;
}

/** Daraja's callback: { Body: { stkCallback: { CheckoutRequestID, ResultCode, ResultDesc, CallbackMetadata: { Item: [...] } } } } */
export function parseStkCallback(body: any): StkResult | null {
  const cb = body?.Body?.stkCallback;
  if (!cb?.CheckoutRequestID) return null;
  const items: { Name: string; Value?: unknown }[] = cb.CallbackMetadata?.Item ?? [];
  const get = (n: string) => items.find((i) => i.Name === n)?.Value;
  const date = get("TransactionDate"); // 20261208143012, Nairobi time
  const ds = date ? String(date) : null;
  return {
    checkoutRequestId: String(cb.CheckoutRequestID), resultCode: Number(cb.ResultCode), resultDesc: String(cb.ResultDesc ?? ""),
    amountCents: get("Amount") !== undefined ? amountCents(get("Amount") as number) : null,
    receipt: get("MpesaReceiptNumber") ? String(get("MpesaReceiptNumber")).toUpperCase() : null,
    phone: get("PhoneNumber") ? String(get("PhoneNumber")) : null,
    paidAt: ds && ds.length === 14
      ? new Date(`${ds.slice(0, 4)}-${ds.slice(4, 6)}-${ds.slice(6, 8)}T${ds.slice(8, 10)}:${ds.slice(10, 12)}:${ds.slice(12, 14)}+03:00`).toISOString()
      : null,
  };
}
