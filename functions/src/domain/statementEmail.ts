// The email a landlord receives with a monthly statement. Totals only: tenant
// names stay out of email, as they stay out of the statement PDF.
import type { Statement } from "./statement";
import { formatKes } from "./ledger";
import { emptyWaterNote } from "./statementExport";

/** A plain check: something@domain.tld, no spaces, one @. */
export function isEmail(s: unknown): s is string {
  return typeof s === "string" && s.length <= 254 && /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(s);
}

const MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
export function monthName(period: string): string {
  const [y, m] = period.split("-").map(Number);
  return `${MONTHS[m - 1]} ${y}`;
}

/** "Water billed (120 units)". */
export const waterBilledLabel = (t: { waterUnits?: number }) =>
  `Water billed${t.waterUnits ? ` (${t.waterUnits.toLocaleString("en-KE")} unit${t.waterUnits === 1 ? "" : "s"})` : ""}`;

export function statementEmail(s: Statement, version: number, agencyName: string): { subject: string; text: string } {
  const t = s.totals;
  const line = (label: string, cents: number) => `  ${label.padEnd(28)} ${formatKes(cents)}`;
  const rows = [
    line("Rent billed", t.rentBilledCents),
    line("Rent collected", t.rentCollectedCents),
    t.waterBilledCents ? line(waterBilledLabel(t), t.waterBilledCents) : null,
    t.waterCollectedCents ? line("Water collected", t.waterCollectedCents) : null,
    t.serviceCollectedCents ? line("Service charge collected", t.serviceCollectedCents) : null,
    t.penaltiesCollectedCents ? line("Late penalties collected", t.penaltiesCollectedCents) : null,
    t.damageCollectedCents ? line("Damage recovered", t.damageCollectedCents) : null,
    line("Commission", -t.commissionCents),
    t.commissionVatCents ? line("VAT on commission", -t.commissionVatCents) : null,
    t.taxWithheldCents ? line("Tax withheld", -t.taxWithheldCents) : null,
    t.waterKeptCents ? line("Kept to pay the water bill", -t.waterKeptCents) : null,
    t.emptyWaterCents ? line("Water while units were empty", -t.emptyWaterCents) : null,
    t.expensesCents ? line("Expenses", -t.expensesCents) : null,
    t.advanceRecoveredCents ? line("Advance recovered", -t.advanceRecoveredCents) : null,
    line("Net due to you", t.netPayoutCents),
    t.depositsReceivedCents ? line("Deposits received (held)", t.depositsReceivedCents) : null,
    line("Owed by tenants", t.arrearsCents),
  ].filter((r): r is string => r !== null);
  const month = monthName(s.period);
  const subject = `${agencyName}: rent statement for ${month}${version > 1 ? ` (revised, version ${version})` : ""}`;
  const text = [
    `Dear ${s.landlordName},`,
    "",
    `Your rent statement for ${month} is attached as a PDF. In summary:`,
    "",
    ...rows,
    "",
    ...(version > 1 ? ["This revised statement replaces the earlier version for this month.", ""] : []),
    ...emptyWaterNote(s).flatMap((n) => [n, ""]),
    ...(s.warnings.length ? ["Notes:", ...s.warnings.map((w) => `  - ${w}`), ""] : []),
    "Please reply to this email if anything looks wrong.",
    "",
    agencyName,
  ].join("\n");
  return { subject, text };
}
