// Statements as tables, for Excel and CSV. Pure: no Firestore and no file format here.
// The workings of a landlord statement live here too, so the PDF and the spreadsheet agree.
import type { Cents } from "./types";
import type { Statement } from "./statement";
import { unitsText } from "./water";
import { monthName } from "./statementEmail";
import { rangeLabel, Range, TenancyStatement } from "./tenantStatement";

export type ExportFormat = "pdf" | "xlsx" | "csv";
export class ExportError extends Error {}
export function exportFormat(v: unknown): ExportFormat {
  if (v == null || v === "") return "pdf";
  if (v === "pdf" || v === "xlsx" || v === "csv") return v;
  throw new ExportError("Choose PDF, Excel or CSV");
}
export const MIME: Record<ExportFormat, string> = {
  pdf: "application/pdf", csv: "text/csv",
  xlsx: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
};

export type ColumnKind = "text" | "money" | "number" | "date" | "month";
/** Text, cents for money, YYYY-MM-DD for dates, YYYY-MM for months; null is an empty cell. */
export type Value = string | number | null;
export interface TableColumn { head: string; kind: ColumnKind; width?: number; /** Added up under the table. */ sum?: boolean }
export interface Table {
  /** The sheet's tab. */
  name: string;
  /** Lines above the table in Excel. A CSV holds the table only. */
  title: string[];
  columns: TableColumn[];
  rows: Value[][];
  /** Row numbers (in `rows`) shown in bold: totals inside the table. */
  bold?: number[];
  notes?: string[];
}

export const OTHER_NOTE = "Other: late fees, service charge, damage, deposits and corrections.";

/** Water used while units stood empty, for the landlord to see. Empty when there was none. */
export function emptyWaterNote(s: Statement): string[] {
  const kes = (c: Cents) => `KES ${(c / 100).toLocaleString("en-KE", { maximumFractionDigits: 2 })}`;
  const list = (deducted: boolean) => (s.emptyWater ?? []).filter((e) => !!e.deducted === deducted)
    .map((e) => `${e.unitId} ${unitsText(e.units)} (meter ${e.parts.map((p) => `${p.from} to ${p.to}`).join(", ")}, ${kes(e.amountCents)})`).join("; ");
  const shown = list(false), taken = list(true);
  return [
    ...(shown ? [`Water used while units were empty: ${shown}. No tenant is billed for it, so it is yours as part of the building's water bill. Nothing is taken off this payout for it.`] : []),
    ...(taken ? [`Water used while units were empty: ${taken}. No tenant is billed for it, and the agency pays the building's water bill, so it is taken off this payout.`] : []),
  ];
}

export interface Working { kind: "row" | "item" | "total" | "net"; label: string; cents: Cents; sub?: string }

/** Collected, less costs, down to the net. `item` rows explain the row above them and are not added again. */
export function workings(s: Statement): Working[] {
  const t = s.totals, out: Working[] = [];
  const kesText = (c: Cents) => (c / 100).toLocaleString("en-KE", { maximumFractionDigits: 2 });
  const row = (label: string, cents: Cents, sub?: string) => out.push({ kind: "row", label, cents, sub });
  const units = t.waterUnits ? `, ${t.waterUnits.toLocaleString("en-KE")} unit${t.waterUnits === 1 ? "" : "s"}` : "";
  row("Rent collected", t.rentCollectedCents, `billed ${kesText(t.rentBilledCents)}`);
  if (t.waterCollectedCents || t.waterBilledCents) row("Water collected", t.waterCollectedCents, `billed ${kesText(t.waterBilledCents ?? 0)}${units}`);
  if (t.serviceCollectedCents) row("Service and other charges collected", t.serviceCollectedCents);
  if (t.penaltiesCollectedCents) row("Late fees collected", t.penaltiesCollectedCents);
  if (t.damageCollectedCents) row("Damage paid for by tenants", t.damageCollectedCents);
  for (const c of s.carriedItems ?? []) {
    const what = c.kind === "late" ? "payment recorded after that statement was closed" : "payment counted then, reversed since";
    out.push({ kind: "item", label: `Includes ${c.unitId}, ${monthName(c.period)}: ${what}`, cents: c.amountCents });
  }
  out.push({
    kind: "total", label: "Total collected for you",
    cents: t.rentCollectedCents + t.waterCollectedCents + (t.serviceCollectedCents ?? 0) + (t.penaltiesCollectedCents ?? 0) + (t.damageCollectedCents ?? 0),
  });
  row("Management commission", -t.commissionCents, s.commission?.label);
  if (t.commissionVatCents) row("VAT on commission", -t.commissionVatCents, `${(s.commission?.vatBps ?? 0) / 100}%`);
  if (t.taxWithheldCents) row("Tax withheld", -t.taxWithheldCents, `${s.tax.rateBps / 100}%`);
  if (t.waterKeptCents) row("Water money kept to pay the water bill", -t.waterKeptCents, "the agency pays it");
  if (t.emptyWaterCents) {
    row("Water used while units were empty", -t.emptyWaterCents);
    for (const e of (s.emptyWater ?? []).filter((x) => x.deducted)) out.push({ kind: "item", label: `${e.unitId}: ${unitsText(e.units)}`, cents: -e.amountCents });
  }
  if (t.expensesCents) row("Expenses", -t.expensesCents);
  for (const e of s.expenseItems ?? []) out.push({ kind: "item", label: `${e.unitId ? `${e.unitId}: ` : ""}${e.description}`, cents: -e.amountCents });
  if (t.advanceRecoveredCents) row("Advance recovered", -t.advanceRecoveredCents);
  for (const a of s.advanceItems ?? []) {
    out.push({ kind: "item", label: `${a.description}, ${kesText(a.remainingAfterCents)} still to recover`, cents: -a.amountCents });
  }
  out.push({ kind: "net", label: "Net due to landlord", cents: t.netPayoutCents });
  return out;
}

/** What tenants' payments were for. */
export function paidParts(s: Statement): [string, Cents][] {
  const t = s.totals;
  const all: [string, Cents][] = [
    ["rent", t.rentCollectedCents], ["water", t.waterCollectedCents], ["service charge", t.serviceCollectedCents ?? 0],
    ["late fees", t.penaltiesCollectedCents ?? 0], ["damage", t.damageCollectedCents ?? 0], ["deposits", t.depositsReceivedCents ?? 0],
  ];
  return all.filter(([, c]) => c);
}

const money = (head: string, width = 14): TableColumn => ({ head, kind: "money", width, sum: true });
const cap = (s: string) => (s ? s[0].toUpperCase() + s.slice(1) : s);

/**
 * A landlord statement: the units first (the table a CSV holds), then the workings. Tenant names
 * stay out, as on the PDF. Month and landlord are on every line, so files can be put together.
 */
export function landlordTables(s: Statement, info: { version: number; agencyName: string; made: string }): Table[] {
  const month = monthName(s.period);
  const title = [info.agencyName, `Landlord statement: ${s.landlordName}`, `${month}, version ${info.version}, made ${info.made}`];
  // Statements made before each line added up hold neither what was owed before nor all that was paid.
  const old = s.lines.some((l) => l.dueCents === undefined);
  return [
    {
      name: "Units", title,
      columns: [
        { head: "Month", kind: "month", width: 11 }, { head: "Landlord", kind: "text", width: 26 }, { head: "Unit", kind: "text", width: 12 },
        { head: "Use", kind: "text", width: 13 }, money("Brought forward", 16), money("Rent"), { head: "Water units", kind: "number", width: 12, sum: true },
        money("Water"), money("Other charges"), money("To be paid"), money("Paid"), money("Balance"), { ...money("Of balance: moved-out tenants", 18) },
        { head: "Water units while empty", kind: "number", width: 16, sum: true },
      ],
      rows: s.lines.map((l) => [
        s.period, s.landlordName, l.unitId, l.use === "unknown" ? null : cap(l.use), l.broughtForwardCents ?? null, l.rentBilledCents,
        l.waterUnits || null, l.waterBilledCents ?? null, l.otherBilledCents ?? null, l.dueCents ?? null, l.paidCents ?? null, l.balanceCents,
        l.pastTenantsCents ?? 0, s.emptyWater?.find((e) => e.unitId === l.unitId)?.units ?? null,
      ]),
      notes: [
        "Amounts in KES. Brought forward + rent + water + other charges = to be paid. To be paid less paid = balance. A minus balance is money paid ahead.",
        OTHER_NOTE,
        ...emptyWaterNote(s),
        ...(old ? ["This statement was made before every column was kept. Make a new version of it to fill the empty ones."] : []),
      ],
    },
    {
      name: "Net due", title,
      columns: [{ head: "Item", kind: "text", width: 48 }, { head: "Detail", kind: "text", width: 34 }, { head: "Of which", kind: "money", width: 14 }, { head: "Amount", kind: "money", width: 16 }],
      rows: workings(s).map((w) => [w.kind === "item" ? `    ${w.label}` : w.label, w.sub ?? null, w.kind === "item" ? w.cents : null, w.kind === "item" ? null : w.cents]),
      bold: workings(s).flatMap((w, n) => (w.kind === "total" || w.kind === "net" ? [n] : [])),
      notes: ["Amounts in KES.", `${s.tax.note}.`, ...s.warnings.map((w) => `${w}.`)],
    },
  ];
}

export interface TenantExport {
  agencyName: string; unitId: string; unitLabel: string; propertyName: string | null;
  scope: "tenancy" | "unit"; range: Range; sections: TenancyStatement[];
}

/** A tenant's or a unit's statement: every charge and payment, then one line per tenancy. */
export function tenantTables(d: TenantExport, made: string): Table[] {
  const when = rangeLabel(d.range, d.scope === "unit" ? "Whole history" : "Whole tenancy");
  const who = d.scope === "unit" ? `Unit statement: ${d.unitId}, every tenant` : `Tenant statement: ${d.sections[0]?.tenancy.tenantName ?? "Tenant"}, ${d.unitId}`;
  const title = [d.agencyName, who, [d.propertyName, when, `made ${made}`].filter(Boolean).join(", ")];
  return [
    {
      name: "Statement", title,
      columns: [
        { head: "Date", kind: "date", width: 13 }, { head: "Month", kind: "month", width: 11 }, { head: "Unit", kind: "text", width: 12 },
        { head: "Tenant", kind: "text", width: 24 }, { head: "Description", kind: "text", width: 26 }, { head: "Detail", kind: "text", width: 44 },
        money("Charge"), money("Payment"), { ...money("Balance"), sum: false },
      ],
      rows: d.sections.flatMap((st) => [
        [st.tenancy.startDate && !d.range.from ? st.tenancy.startDate.slice(0, 10) : null, d.range.from, d.unitId, st.tenancy.tenantName,
          d.range.from ? "Balance brought forward" : "Opening balance", null, null, null, st.openingCents] as Value[],
        ...st.rows.map((r): Value[] => [r.date || null, r.period || null, d.unitId, st.tenancy.tenantName, r.title, r.detail || null,
          r.chargeCents || null, r.paidCents || null, r.balanceCents]),
      ]),
      notes: ["Amounts in KES. A minus balance is money paid ahead."],
    },
    {
      name: "Summary", title,
      columns: [
        { head: "Tenant", kind: "text", width: 26 }, { head: "Unit", kind: "text", width: 12 }, { head: "Moved in", kind: "date", width: 13 },
        { head: "Moved out", kind: "date", width: 13 }, money("Owed at the start", 17), money("Charges"), money("Payments"), money("Owed at the end", 17),
      ],
      rows: d.sections.map((st) => [
        st.tenancy.tenantName, d.unitId, st.tenancy.startDate?.slice(0, 10) ?? null, st.tenancy.endedAt?.slice(0, 10) ?? null,
        st.openingCents, st.chargedCents, st.paidCents, st.closingCents,
      ]),
    },
  ];
}

/** Text that a spreadsheet would run as a formula ("=...", "+...") is kept as text. */
const safe = (t: string) => (/^[=+\-@\t\r]/.test(t) ? `'${t}` : t);
const csvCell = (v: Value, kind: ColumnKind): string => {
  if (v == null) return "";
  if (typeof v === "number") return kind === "money" ? String(v / 100) : String(v);
  const t = safe(v.replace(/[\r\n]+/g, " "));
  return /[",]/.test(t) ? `"${t.replace(/"/g, '""')}"` : t;
};

/** One plain table: a single heading row, then a line per record. Starts with a mark that makes Excel read names like Ngũgĩ correctly. */
export function toCsv(t: Table): string {
  return "\ufeff" + [t.columns.map((c) => csvCell(c.head, "text")), ...t.rows.map((r) => r.map((v, n) => csvCell(v, t.columns[n].kind)))]
    .map((r) => r.join(",")).join("\r\n") + "\r\n";
}
