// Recurring monthly charges besides rent (service charge, garbage) and the late
// penalty rule. Pure, no Firestore. Penalties must be in the tenancy agreement:
// the rule is off until the agency sets it (advocate to confirm wording).
import type { Cents, InvoiceLine } from "./types";

export interface LeaseCharge { kind: "service" | "garbage"; amountCents: Cents }

export const CHARGE_LABEL: Record<LeaseCharge["kind"], string> = { service: "Service charge", garbage: "Garbage collection" };

/** Invoice lines for a month: rent first, then each recurring charge (both on the "service" account). */
export function monthlyLines(rentCents: Cents, charges: LeaseCharge[] | undefined, period: string): InvoiceLine[] {
  const lines: InvoiceLine[] = [{ account: "rent", amountCents: rentCents, description: `Rent ${period}` }];
  for (const c of charges ?? []) {
    if (c.amountCents > 0) lines.push({ account: "service", amountCents: c.amountCents, description: `${CHARGE_LABEL[c.kind]} ${period}` });
  }
  return lines;
}

export interface PenaltyRule {
  enabled: boolean;
  /** "percent": basis points of the unpaid rent for the month; "flat": a fixed amount. */
  type: "percent" | "flat";
  value: number;
  /** Extra days after the last day to pay before the penalty is charged. */
  graceDays: number;
}

export const PENALTY_OFF: PenaltyRule = { enabled: false, type: "percent", value: 0, graceDays: 0 };

export function validatePenalty(r: Partial<PenaltyRule>): string[] {
  const e: string[] = [];
  if (r.type !== "percent" && r.type !== "flat") e.push("type must be percent or flat");
  if (!Number.isInteger(r.value) || r.value! < 0) e.push("value must be a whole number, zero or more");
  if (r.type === "percent" && r.value! > 2000) e.push("percent penalty above 20% is not allowed");
  if (!Number.isInteger(r.graceDays) || r.graceDays! < 0 || r.graceDays! > 25) e.push("grace days must be 0 to 25");
  return e;
}

/**
 * The date (YYYY-MM-DD) a month's penalty is charged: the day after the last day
 * to pay and the grace days (last day the 5th, 2 grace days: charged on the 8th).
 */
export function penaltyDate(period: string, dueDay: number, graceDays: number): string {
  const d = new Date(Date.UTC(Number(period.slice(0, 4)), Number(period.slice(5, 7)) - 1, dueDay + graceDays + 1));
  return d.toISOString().slice(0, 10);
}

export function penaltyCents(rule: PenaltyRule, unpaidRentCents: Cents): Cents {
  if (!rule.enabled || unpaidRentCents <= 0) return 0;
  if (rule.type === "flat") return rule.value;
  return Math.round((unpaidRentCents * rule.value) / 10_000 / 100) * 100;
}

// ---------------------------------------------------------------------------
// Payment terms: the last day to pay each month and the late fee. The agency
// sets a default (settings.dueDay, settings.penalty); a landlord may have their
// own (landlords/{l}.dueDay, .penalty); a lease may be exempt from late fees
// (leases/{l}.penaltyExempt), e.g. when its signed agreement has no late-fee clause.
// ---------------------------------------------------------------------------
export interface PaymentTerms { dueDay: number; penalty: PenaltyRule; source: { dueDay: "agency" | "landlord"; penalty: "agency" | "landlord" | "lease" } }

export const DEFAULT_DUE_DAY = 5;

export function validateDueDay(day: unknown): string | null {
  const n = Number(day);
  return Number.isInteger(n) && n >= 1 && n <= 28 ? null : "last day to pay must be a whole number from 1 to 28";
}

export function paymentTerms(
  agency: { dueDay?: number | null; penalty?: Partial<PenaltyRule> | null } | undefined,
  landlord?: { dueDay?: number | null; penalty?: Partial<PenaltyRule> | null } | null,
  lease?: { penaltyExempt?: boolean | null } | null,
): PaymentTerms {
  const ownDay = landlord?.dueDay != null;
  const ownPenalty = landlord?.penalty != null;
  const base: PenaltyRule = { ...PENALTY_OFF, ...((ownPenalty ? landlord!.penalty : agency?.penalty) ?? {}) };
  const exempt = lease?.penaltyExempt === true;
  return {
    dueDay: Number(ownDay ? landlord!.dueDay : agency?.dueDay ?? DEFAULT_DUE_DAY),
    penalty: exempt ? { ...base, enabled: false } : base,
    source: { dueDay: ownDay ? "landlord" : "agency", penalty: exempt ? "lease" : ownPenalty ? "landlord" : "agency" },
  };
}

/** Reads the three levels from Firestore-shaped data. */
export function termsFromDocs(
  agency: { get(f: string): unknown }, landlord?: { get(f: string): unknown; exists?: boolean } | null, lease?: { get(f: string): unknown } | null,
): PaymentTerms {
  return paymentTerms(
    { dueDay: agency.get("settings.dueDay") as number | undefined, penalty: agency.get("settings.penalty") as PenaltyRule | undefined },
    landlord ? { dueDay: landlord.get("dueDay") as number | undefined, penalty: landlord.get("penalty") as PenaltyRule | undefined } : null,
    lease ? { penaltyExempt: lease.get("penaltyExempt") as boolean | undefined } : null,
  );
}

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const dayMonth = (iso: string) => `${Number(iso.slice(8, 10))} ${MONTHS[Number(iso.slice(5, 7)) - 1]}`;

/** "10% of unpaid rent" / "KES 500". */
export function describePenalty(rule: PenaltyRule): string {
  if (!rule.enabled) return "no late fee";
  return rule.type === "flat" ? `KES ${(rule.value / 100).toLocaleString("en-KE")}` : `${rule.value / 100}% of unpaid rent`;
}

/** One sentence for invoices and reminders, or null when there is no late fee. */
export function lateFeeText(rule: PenaltyRule, period: string, dueDay: number): string | null {
  if (!rule.enabled || !rule.value) return null;
  const on = penaltyDate(period, dueDay, rule.graceDays);
  return `A late fee of ${describePenalty(rule)} is added if rent is still unpaid on ${dayMonth(on)}.`;
}
