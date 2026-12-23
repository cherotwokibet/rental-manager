// Tenant and unit statements that office staff and caretakers print or send:
// one tenancy (current or past), or every tenancy a unit has had, over any
// range of months. Pure: no Firestore, so it is easy to test.
import type { Cents, LedgerEntry } from "./types";
import { monthName } from "./statementEmail";
import { waterDetail } from "./water";

export class TenantStatementError extends Error {}

/** What a statement needs to know about a tenancy (from its lease document). */
export interface TenancyInfo {
  leaseId: string;
  tenantName: string;
  unitId: string;
  unitLabel: string;
  propertyName: string | null;
  startDate: string | null;
  endedAt: string | null;
  status: string;
}

export interface StatementRow {
  /** ISO day the line took effect. */
  date: string;
  period: string;
  title: string;
  detail: string;
  chargeCents: Cents;
  paidCents: Cents;
  /** What was owed after this line (minus: in credit). */
  balanceCents: Cents;
}

export interface TenancyStatement {
  tenancy: TenancyInfo;
  /** Owed before the first month shown (0 when the statement starts at move-in). */
  openingCents: Cents;
  rows: StatementRow[];
  chargedCents: Cents;
  paidCents: Cents;
  closingCents: Cents;
}

export interface Range { from: string | null; to: string | null }

const PERIOD = /^\d{4}-(0[1-9]|1[0-2])$/;

/** Checks a month range: either end may be left open ("" or null). */
export function checkRange(from: unknown, to: unknown): Range {
  const f = from == null || from === "" ? null : String(from);
  const t = to == null || to === "" ? null : String(to);
  for (const p of [f, t]) if (p != null && !PERIOD.test(p)) throw new TenantStatementError(`Not a month: ${p} (use YYYY-MM)`);
  if (f && t && f > t) throw new TenantStatementError("The first month is after the last month");
  return { from: f, to: t };
}

const ACCOUNT: Record<string, string> = {
  rent: "Rent", water: "Water", penalty: "Late fee", deposit: "Deposit", damage: "Damage",
  garbage: "Garbage", service: "Service charge",
};
const accountLabel = (a: string) => ACCOUNT[a] ?? (a ? a[0].toUpperCase() + a.slice(1) : "");

/** Same words as the app's statement (app/lib/ledger_view.dart ledgerLineTitle). */
export function lineTitle(e: Pick<LedgerEntry, "type" | "account" | "amountCents">): string {
  const acc = accountLabel(e.account);
  switch (e.type) {
    case "invoice": return e.account === "penalty" ? "Late fee" : `${acc} invoice`;
    case "payment": return acc ? `Payment · ${acc}` : "Payment";
    case "opening_balance": return "Balance brought forward";
    case "adjustment": return e.amountCents < 0 ? `${acc} credit` : `${acc} adjustment`;
    case "reversal": return "Reversal";
    default: return String(e.type);
  }
}

const order = (e: LedgerEntry) => `${e.period}|${e.effectiveAt}|${e.id}`;

/** One tenancy's lines within the range, with a running balance. */
export function tenancyStatement(tenancy: TenancyInfo, entries: LedgerEntry[], range: Range): TenancyStatement {
  const sorted = [...entries].sort((a, b) => order(a).localeCompare(order(b)));
  let running = 0;
  let opening = 0;
  const rows: StatementRow[] = [];
  for (const e of sorted) {
    if (range.to && e.period > range.to) break;
    running += e.amountCents;
    if (range.from && e.period < range.from) { opening = running; continue; }
    // A balance brought forward at import is where the tenancy started, not a charge or a payment:
    // it goes into the opening balance (else "Payments" counts a carried-over credit as money paid).
    if (e.type === "opening_balance" && rows.length === 0) { opening = running; continue; }
    const said = (e.description ?? "").trim();
    // Water says its units, price and meter numbers; the month is already on the line.
    const desc = e.account === "water" && e.type === "invoice" ? waterDetail(said) : said;
    const date = (e.effectiveAt ?? "").slice(0, 10);
    // "Rent November 2026" under a November rent invoice says nothing new.
    let detail = desc && desc !== lineTitle(e) && !desc.includes(monthName(e.period)) && !desc.includes(e.period) ? desc : "";
    // An invoice issued in another month (on the 25th for next month's rent): say which month it bills.
    if (!detail && e.type === "invoice" && e.period && date.slice(0, 7) !== e.period) detail = `For ${monthName(e.period)}`;
    rows.push({
      date,
      period: e.period,
      title: lineTitle(e),
      detail,
      chargeCents: e.amountCents > 0 ? e.amountCents : 0,
      paidCents: e.amountCents < 0 ? -e.amountCents : 0,
      balanceCents: running,
    });
  }
  return {
    tenancy, openingCents: opening, rows,
    chargedCents: rows.reduce((s, r) => s + r.chargeCents, 0),
    paidCents: rows.reduce((s, r) => s + r.paidCents, 0),
    closingCents: running,
  };
}

/** Did the tenancy run during the range? (A unit statement leaves out tenants from other years.) */
export function overlaps(t: TenancyInfo, range: Range): boolean {
  const start = (t.startDate ?? "").slice(0, 7);
  const end = (t.endedAt ?? "").slice(0, 7);
  if (range.to && start && start > range.to) return false;
  if (range.from && end && end < range.from) return false;
  return true;
}

/** "January 2026 to March 2026", "Whole tenancy", "From May 2025", "Up to June 2026". */
export function rangeLabel(r: Range, whole = "Whole tenancy"): string {
  if (r.from && r.to) return r.from === r.to ? monthName(r.from) : `${monthName(r.from)} to ${monthName(r.to)}`;
  if (r.from) return `From ${monthName(r.from)}`;
  if (r.to) return `Up to ${monthName(r.to)}`;
  return whole;
}

/** A file name people can find again: statement-KIL-B4-wanjiru-kamau-2026-01-to-2026-12.pdf */
export function statementFileName(kind: "tenancy" | "unit", unitId: string, tenantName: string | null, r: Range): string {
  const slug = (s: string) => s.toLowerCase().normalize("NFKD").replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
  const who = kind === "unit" ? "all-tenants" : slug(tenantName ?? "") || "tenant";
  const when = r.from || r.to ? `-${r.from ?? "start"}-to-${r.to ?? "now"}` : "";
  return `statement-${slug(unitId)}-${who}${when}.pdf`;
}
