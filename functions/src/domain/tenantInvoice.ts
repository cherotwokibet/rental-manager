// Monthly tenant invoices (sent on each landlord's invoice day) and messages
// office staff send to chosen tenants. Pure, no Firestore.
import { formatKes } from "./ledger";
import { monthName } from "./statementEmail";
import { firstName } from "./reminders";
import type { Cents, InvoiceLine } from "./types";

export const DEFAULT_INVOICE_DAY = 1;

export class InvoiceSettingError extends Error {}

/** 1 to 28, so every month has the day. */
export function validateInvoiceDay(day: unknown): number {
  const n = Number(day);
  if (!Number.isInteger(n) || n < 1 || n > 28) throw new InvoiceSettingError("Invoice day must be a whole number from 1 to 28");
  return n;
}

const addMonths = (period: string, n: number) => {
  const [y, m] = period.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1 + n, 1)).toISOString().slice(0, 7);
};

/**
 * Which month an invoice sent on `invoiceDay` bills. Sent on or before the rent
 * due day, it bills the same month (sent 1 Dec, due 5 Dec). Sent after it, it
 * bills the next month in advance (sent 25 Dec for January, due 5 Jan).
 */
export function invoiceFor(issueDate: string, invoiceDay: number, dueDay: number): { period: string; dueDate: string } {
  const thisMonth = issueDate.slice(0, 7);
  const period = invoiceDay <= dueDay ? thisMonth : addMonths(thisMonth, 1);
  return { period, dueDate: `${period}-${String(dueDay).padStart(2, "0")}` };
}

/** Today (Nairobi date) is this landlord's invoice day: the month to bill, else null. */
export function invoiceDue(today: string, invoiceDay: number | null | undefined, dueDay: number) {
  const day = invoiceDay ?? DEFAULT_INVOICE_DAY;
  if (Number(today.slice(8, 10)) !== day) return null;
  return invoiceFor(today, day, dueDay);
}

const ordinal = (n: number) => {
  const s = n % 100 >= 11 && n % 100 <= 13 ? "th" : ({ 1: "st", 2: "nd", 3: "rd" } as Record<number, string>)[n % 10] ?? "th";
  return `${n}${s}`;
};

/** "Sent on the 25th for the next month's rent, due on the 5th". */
export function describeInvoiceDay(invoiceDay: number | null | undefined, dueDay: number): string {
  const day = invoiceDay ?? DEFAULT_INVOICE_DAY;
  return `Sent on the ${ordinal(day)} for ${day <= dueDay ? "that" : "the next"} month's rent, due on the ${ordinal(dueDay)}`;
}

export interface InvoiceView {
  invoiceId: string;
  agencyName: string;
  landlordName: string;
  tenantName: string;
  unitCode: string;
  buildingName: string;
  period: string;
  issuedOn: string; // YYYY-MM-DD
  dueDate: string; // YYYY-MM-DD
  lines: InvoiceLine[];
  broughtForwardCents: Cents; // balance before this invoice: + arrears, - credit
  totalDueCents: Cents; // brought forward + this invoice
  paybill: string | null;
  /** "A late fee of 10% of unpaid rent is added if rent is still unpaid on 8 Dec." or null. */
  lateFee?: string | null;
}

export const invoiceTotal = (v: Pick<InvoiceView, "lines">) => v.lines.reduce((s, l) => s + l.amountCents, 0);

const shortDay = (iso: string) =>
  new Date(`${iso.slice(0, 10)}T00:00:00Z`).toLocaleDateString("en-GB", { day: "numeric", month: "short", timeZone: "UTC" });

const firstOf = (full: string) => firstName(full);

/** The SMS that goes with the invoice. One or two SMS long. */
export function invoiceSmsText(v: InvoiceView, emailed: boolean): string {
  const month = monthName(v.period);
  const head = `Hello ${firstOf(v.tenantName)}, your ${month} invoice for ${v.unitCode}: ${formatKes(invoiceTotal(v))}`;
  const bf = v.broughtForwardCents > 0 ? ` plus ${formatKes(v.broughtForwardCents)} unpaid before`
    : v.broughtForwardCents < 0 ? ` less your credit of ${formatKes(-v.broughtForwardCents)}` : "";
  const mail = emailed ? " Invoice PDF sent to your email." : "";
  if (v.totalDueCents <= 0) {
    return `${head}${bf}. Your credit covers it, nothing to pay.${mail}`;
  }
  const pay = v.paybill ? ` Pay via M-Pesa Paybill ${v.paybill}, account ${v.unitCode}.` : ` Use account ${v.unitCode} when paying.`;
  const fee = v.lateFee ? ` ${v.lateFee}` : "";
  return `${head}${bf}. Total due ${formatKes(v.totalDueCents)} by ${shortDay(v.dueDate)}.${pay}${fee}${mail}`;
}

export function invoiceEmail(v: InvoiceView): { subject: string; text: string } {
  const month = monthName(v.period);
  const row = (label: string, c: Cents) => `  ${label.padEnd(34)} ${formatKes(c)}`;
  const rows = [
    v.broughtForwardCents !== 0 ? row(v.broughtForwardCents > 0 ? "Unpaid from before" : "Credit from before", v.broughtForwardCents) : null,
    ...v.lines.map((l) => row(l.description, l.amountCents)),
    row("Total due", v.totalDueCents),
  ].filter(Boolean);
  const pay = v.totalDueCents <= 0
    ? "Your credit covers this invoice: there is nothing to pay."
    : v.paybill
      ? `Please pay by ${shortDay(v.dueDate)} via M-Pesa Paybill ${v.paybill}, account number ${v.unitCode}.`
      : `Please pay by ${shortDay(v.dueDate)}, quoting account ${v.unitCode}.`;
  return {
    subject: `${month} invoice for ${v.unitCode} (${v.agencyName})`,
    text: [
      `Dear ${firstOf(v.tenantName)},`, "",
      `Please find attached your invoice for ${month} for ${v.unitCode}, ${v.buildingName}.`, "",
      ...rows, "",
      pay, ...(v.lateFee && v.totalDueCents > 0 ? [v.lateFee] : []), "",
      `If you have already paid, thank you; the payment will show on your next invoice.`, "",
      v.agencyName, `On behalf of ${v.landlordName}`,
    ].join("\n"),
  };
}

// ---------------------------------------------------------------------------
// SMS to chosen tenants
// ---------------------------------------------------------------------------
export const SMS_MAX = 459; // three SMS
export const SMS_TOKENS = ["{name}", "{unit}", "{balance}", "{paybill}", "{account}"] as const;

export function checkSmsText(text: unknown): string {
  const t = String(text ?? "").trim();
  if (t.length < 3) throw new InvoiceSettingError("Write the message");
  const unknown = (t.match(/\{[^}]*\}/g) ?? []).filter((x) => !(SMS_TOKENS as readonly string[]).includes(x));
  if (unknown.length) throw new InvoiceSettingError(`Unknown placeholder ${unknown[0]}: use ${SMS_TOKENS.join(", ")}`);
  if (t.length > SMS_MAX) throw new InvoiceSettingError(`Keep the message under ${SMS_MAX} characters (three SMS)`);
  return t;
}

/**
 * Fills {name}, {unit}, {balance}, {paybill} and {account} for one tenant. The
 * account to pay to is the unit code for a current tenant, and the tenancy's own
 * number for a former tenant (so their money does not land on the new tenant).
 */
export function personalise(text: string, p: { tenantName: string; unitCode: string; balanceCents: Cents; paybill: string | null; account?: string }): string {
  return text
    .replaceAll("{account}", p.account ?? p.unitCode)
    .replaceAll("{name}", firstOf(p.tenantName))
    .replaceAll("{unit}", p.unitCode)
    .replaceAll("{balance}", formatKes(Math.max(0, p.balanceCents)))
    .replaceAll("{paybill}", p.paybill ?? "your paybill");
}

// GSM-7: the plain alphabet phones send 160 to an SMS. Any other character
// (an emoji, curly quotes) turns the whole message into Unicode: 70 to an SMS.
const GSM7 = "@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà";
const GSM7_EXT = "^{}\\[~]|€"; // these count as two

/** How an SMS is counted: characters as the network counts them, parts, and whether it went Unicode. */
export function smsCount(text: string): { chars: number; parts: number; unicode: boolean } {
  let units = 0, unicode = false;
  for (const ch of text) {
    if (GSM7.includes(ch)) units += 1;
    else if (GSM7_EXT.includes(ch)) units += 2;
    else { unicode = true; break; }
  }
  if (unicode) {
    const n = [...text].reduce((k, c) => k + (c.codePointAt(0)! > 0xffff ? 2 : 1), 0);
    return { chars: n, unicode, parts: n <= 70 ? 1 : Math.ceil(n / 67) };
  }
  return { chars: units, unicode, parts: units <= 160 ? 1 : Math.ceil(units / 153) };
}

/** SMS parts a message takes (GSM-7: 160 for one, 153 each when split; Unicode: 70, then 67). */
export const smsParts = (text: string) => smsCount(text).parts;
