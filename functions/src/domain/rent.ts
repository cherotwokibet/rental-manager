// A sitting tenant's rent over time, and lease renewals. Pure, no Firestore.
import type { Cents } from "./types";
import { formatKes } from "./ledger";
import type { Regime } from "./tenancyNotice";

/** The rent becomes rentCents with the bill for [from] (YYYY-MM); it was [wasCents] until then. */
export interface RentStep { from: string; rentCents: Cents; wasCents: Cents }

/** The rent for a month's bill: right for months before a change as well as after it. */
export function rentFor(lease: { rentCents: Cents; rentSteps?: RentStep[] | null }, period: string): Cents {
  const steps = [...(lease.rentSteps ?? [])].sort((a, b) => a.from.localeCompare(b.from));
  const started = steps.filter((s) => s.from <= period).pop();
  return started?.rentCents ?? steps[0]?.wasCents ?? lease.rentCents;
}

const DAY = 86_400_000;
const MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
export const longMonth = (p: string) => `${MONTHS[Number(p.slice(5, 7)) - 1]} ${p.slice(0, 4)}`;
export const longDay = (d: string) => `${Number(d.slice(8, 10))} ${longMonth(d)}`;

export const nextMonth = (p: string) => new Date(Date.UTC(Number(p.slice(0, 4)), Number(p.slice(5, 7)), 1)).toISOString().slice(0, 7);
export const dayAfter = (d: string) => new Date(Date.parse(d) + DAY).toISOString().slice(0, 10);

/** The same day two calendar months on, or that month's last day. */
function twoMonthsOn(d: string): string {
  const [y, m, day] = d.split("-").map(Number);
  const last = new Date(Date.UTC(y, m + 2, 0)).getUTCDate();
  return new Date(Date.UTC(y, m + 1, Math.min(day, last))).toISOString().slice(0, 10);
}

/**
 * What the office must be sure of before a higher rent, in the order to read it. Empty when the
 * rent goes down or the notice is long enough. The office may go on once the tenant has agreed.
 */
export function increaseCautions(i: {
  regime: Regime; today: string; from: string; nowCents: Cents; newCents: Cents;
  /** The end of the term the tenant is in now, when it has one. */
  termEnd?: string | null;
}): string[] {
  if (i.newCents <= i.nowCents) return [];
  const start = `${i.from}-01`;
  const out: string[] = [];
  if (i.regime === "rent_restriction") {
    out.push("Rent of KES 2,500 a month or less is controlled (Rent Restriction Act): a higher rent needs the Rent Restriction Tribunal's approval.");
  } else if (i.regime === "business_premises") {
    if (start < twoMonthsOn(i.today)) {
      out.push("Business premises (Cap 301) need at least two months' notice of a higher rent on the prescribed form, unless the tenant agrees in writing to less.");
    }
  } else if (Date.parse(start) - Date.parse(i.today) < 30 * DAY) {
    out.push(`${longMonth(i.from)} gives the tenant less than 30 days' notice.`);
  }
  if (i.termEnd && start <= i.termEnd) {
    out.push(`The lease runs to ${longDay(i.termEnd)}: the rent stays the same until then unless the agreement allows an increase.`);
  }
  return out;
}

export interface TermsChange { rent?: { nowCents: Cents; newCents: Cents; from: string }; renewed?: { endDate: string | null } }

export function termsText(c: TermsChange, p: { firstName: string; unitCode: string }): string {
  const s = [`Hello ${p.firstName},`];
  if (c.renewed) s.push(c.renewed.endDate ? `your lease for ${p.unitCode} is renewed to ${longDay(c.renewed.endDate)}.` : `your lease for ${p.unitCode} now runs month to month.`);
  if (c.rent) {
    s.push(`${c.renewed ? "The" : "the"} rent${c.renewed ? "" : ` for ${p.unitCode}`} changes from ${formatKes(c.rent.nowCents)} to ${formatKes(c.rent.newCents)} a month from ${longMonth(c.rent.from)}.`);
  }
  s.push("Questions? Please contact the office.");
  return s.join(" ");
}

export const rentKeptText = (p: { firstName: string; unitCode: string; rentCents: Cents; from: string }) =>
  `Hello ${p.firstName}, the change of rent for ${p.unitCode} from ${longMonth(p.from)} is cancelled. Your rent stays ${formatKes(p.rentCents)} a month.`;
