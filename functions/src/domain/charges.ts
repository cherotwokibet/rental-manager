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
  /** Days after the due day before the penalty applies. */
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

/** The date (YYYY-MM-DD) a month's penalty applies: due day + grace days. */
export function penaltyDate(period: string, dueDay: number, graceDays: number): string {
  const d = new Date(Date.UTC(Number(period.slice(0, 4)), Number(period.slice(5, 7)) - 1, dueDay + graceDays));
  return d.toISOString().slice(0, 10);
}

export function penaltyCents(rule: PenaltyRule, unpaidRentCents: Cents): Cents {
  if (!rule.enabled || unpaidRentCents <= 0) return 0;
  if (rule.type === "flat") return rule.value;
  return Math.round((unpaidRentCents * rule.value) / 10_000 / 100) * 100;
}
