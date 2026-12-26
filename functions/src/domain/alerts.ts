// Wording for receipts, new-bill alerts and building notices. Pure, no Firestore.
// First drafts: have an advocate approve the wording before wider rollout.
import { formatKes } from "./ledger";
import { monthName } from "./statementEmail";
import type { Cents } from "./types";

const balanceLine = (b: Cents) =>
  b > 0 ? `Balance now ${formatKes(b)}.` : b < 0 ? `You are ${formatKes(-b)} ahead.` : "You are fully paid up.";

export function receiptText(p: {
  firstName: string; unitCode: string; amountCents: Cents; receipt: string | null; paidOn: string; balanceAfterCents: Cents;
}): string {
  return `Hello ${p.firstName}, we have received ${formatKes(p.amountCents)} for ${p.unitCode} on ${p.paidOn}`
    + `${p.receipt ? ` (M-Pesa ${p.receipt})` : ""}. ${balanceLine(p.balanceAfterCents)} Thank you.`;
}

export function billText(p: {
  firstName: string; unitCode: string; lines: { description: string; amountCents: Cents }[];
  dueDate: string; balanceAfterCents: Cents; paybill: string | null;
  /** The M-Pesa account to pay to: the unit, or a former tenant's own tenancy number. */
  account?: string;
  /** It takes the place of a bill that was wrong. */
  corrects?: boolean;
}): string {
  const account = p.account ?? p.unitCode;
  const items = p.lines.map((l) => `${plainDates(l.description)} ${formatKes(l.amountCents)}`).join(", ");
  const head = `Hello ${p.firstName}, ${p.corrects ? "your last bill was wrong and is cancelled. The right bill" : "new bill"} for ${p.unitCode}: ${items}. Due ${p.dueDate}.`;
  // Credit already covers the bill: say so, and do not ask them to pay.
  if (p.balanceAfterCents <= 0) {
    return `${head} Your credit covers it, nothing to pay.${p.balanceAfterCents < 0 ? ` You are still ${formatKes(-p.balanceAfterCents)} ahead.` : ""}`;
  }
  const pay = p.paybill ? ` Pay via M-Pesa Paybill ${p.paybill}, account ${account}.` : ` Use account ${account} when paying.`;
  return `${head} Total to pay ${formatKes(p.balanceAfterCents)}.${pay}`;
}

export const NOTICE_MAX = 300;

/** Building notices go out as typed, with the building's name in front. */
export function noticeText(buildingName: string, text: string): string {
  return `${buildingName}: ${text.trim()}`.slice(0, NOTICE_MAX + buildingName.length + 2);
}

/** "2026-12-05" -> "5 Dec". */
export const shortDate = (iso: string) =>
  new Date(`${iso.slice(0, 10)}T00:00:00Z`).toLocaleDateString("en-GB", { day: "numeric", month: "short", timeZone: "UTC" });

/** Bill lines keep "2026-12" and "2026-12-24"; an SMS says "December 2026" and "24 Dec". */
export const plainDates = (s: string) =>
  s.replace(/\b\d{4}-\d{2}-\d{2}\b/g, shortDate).replace(/\b\d{4}-\d{2}\b/g, monthName);
