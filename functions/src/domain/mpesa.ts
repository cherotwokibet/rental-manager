// Pure helpers for Daraja C2B callbacks. No Firestore here.

/** What Daraja posts to the validation and confirmation URLs (C2B v2). */
export interface C2BCallback {
  TransactionType?: string;
  TransID: string;
  TransTime: string; // YYYYMMDDHHmmss, Nairobi time
  TransAmount: string | number;
  BusinessShortCode: string | number;
  BillRefNumber?: string;
  MSISDN?: string; // hashed in newer Daraja versions
  FirstName?: string;
  MiddleName?: string;
  LastName?: string;
}

/**
 * Normalise what the tenant typed as the account number so that
 * "kp 109", "KP-109" and "Kp109" all match unit KP-109.
 */
export const accountKey = (typed: string | undefined | null): string =>
  String(typed ?? "").toUpperCase().replace(/[^A-Z0-9]/g, "");

/** "20261115143005" (Nairobi, UTC+3, no DST) -> ISO string in UTC. */
export function parseTransTime(t: string): string {
  const m = /^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})$/.exec(String(t ?? ""));
  if (!m) return new Date().toISOString();
  const [, y, mo, d, h, mi, s] = m.map(Number);
  return new Date(Date.UTC(y, mo - 1, d, h - 3, mi, s)).toISOString();
}

/** Nairobi calendar month of an ISO instant, e.g. a payment at 23:30 UTC on 31 Oct is November. */
export const nairobiPeriod = (iso: string): string =>
  new Date(new Date(iso).getTime() + 3 * 3_600_000).toISOString().slice(0, 7);

export const amountCents = (v: string | number): number => {
  const n = Number(v);
  if (!Number.isFinite(n) || n <= 0) throw new Error(`bad TransAmount ${v}`);
  return Math.round(n * 100);
};

export const ACCEPT = { ResultCode: "0", ResultDesc: "Accepted" } as const;
export const REJECT_ACCOUNT = { ResultCode: "C2B00012", ResultDesc: "Rejected" } as const;
export const REJECT_AMOUNT = { ResultCode: "C2B00013", ResultDesc: "Rejected" } as const;
