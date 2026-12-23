// Recurring monthly charges besides rent (service charge, garbage) and the late
// penalty rule. Pure, no Firestore. Penalties must be in the tenancy agreement:
// the rule is off until the agency sets it (advocate to confirm wording).
import type { Cents, InvoiceLine } from "./types";

/**
 * A recurring monthly charge on a lease (or a unit's usual charges, copied to
 * the lease when it is let). [kind] is the charge type's id: "service" and
 * "garbage" are built in; agencies add their own (security, parking…), kept on
 * the agency doc as chargeTypes. [name] is what invoices and statements show.
 */
export interface LeaseCharge { kind: string; name?: string; amountCents: Cents }

export interface ChargeType { id: string; name: string }

export const BUILT_IN_CHARGE_TYPES: ChargeType[] = [
  { id: "service", name: "Service charge" },
  { id: "garbage", name: "Garbage collection" },
];

export const CHARGE_LABEL: Record<string, string> = Object.fromEntries(BUILT_IN_CHARGE_TYPES.map((t) => [t.id, t.name]));

export const MAX_CHARGES = 12;
export const MAX_CHARGE_TYPES = 40;

export class ChargeError extends Error {}

/** What a charge is called on bills: its own name, else the built-in label, else its id. */
export function chargeName(c: { kind: string; name?: string }): string {
  return (c.name && c.name.trim()) || CHARGE_LABEL[c.kind] || c.kind;
}

/** A charge type's id from the name staff typed: "Security & CCTV" gives "security-cctv". */
export function chargeTypeId(name: string): string {
  return name.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 40);
}

/** A new charge type's name, tidied, or an error message for staff. */
export function chargeTypeName(raw: unknown): string {
  const name = String(raw ?? "").trim().replace(/\s+/g, " ");
  if (name.length < 2) throw new ChargeError("Type a name for the charge, e.g. Security");
  if (name.length > 40) throw new ChargeError("Keep the charge name under 40 letters");
  if (!chargeTypeId(name)) throw new ChargeError("Use letters or numbers in the charge name");
  if (/^rent$|deposit|penalty|late fee|^water$/i.test(name)) {
    throw new ChargeError(`${name} has its own place in the app; pick another name`);
  }
  return name;
}

/**
 * Monthly charges typed by staff: [{kind, name, amountKes}]. Zero amounts are
 * dropped; a type may appear once.
 */
export function chargesFromList(raw: unknown, what = "Charge"): LeaseCharge[] {
  if (raw == null) return [];
  if (!Array.isArray(raw)) throw new ChargeError(`${what}s must be a list`);
  const out: LeaseCharge[] = [];
  const seen = new Set<string>();
  for (const r of raw as Record<string, unknown>[]) {
    const kind = String(r?.kind ?? "").trim();
    if (!/^[a-z0-9][a-z0-9-]{0,39}$/.test(kind)) throw new ChargeError(`${what}: choose a charge type`);
    const name = String(r?.name ?? CHARGE_LABEL[kind] ?? "").trim().replace(/\s+/g, " ").slice(0, 40) || kind;
    if (seen.has(kind)) throw new ChargeError(`${name} is in the list twice`);
    seen.add(kind);
    const v = r?.amountKes;
    const n = typeof v === "string" ? Number(v.replace(/,/g, "")) : Number(v ?? 0);
    if (!Number.isFinite(n) || n < 0 || n > 1_000_000) throw new ChargeError(`${name} must be zero or more (at most KES 1,000,000)`);
    if (n > 0) out.push({ kind, name, amountCents: Math.round(n * 100) });
  }
  if (out.length > MAX_CHARGES) throw new ChargeError(`At most ${MAX_CHARGES} monthly charges`);
  return out;
}

/** Invoice lines for a month: rent first, then each recurring charge (all on the "service" account). */
export function monthlyLines(rentCents: Cents, charges: LeaseCharge[] | undefined, period: string): InvoiceLine[] {
  const lines: InvoiceLine[] = [{ account: "rent", amountCents: rentCents, description: `Rent ${period}` }];
  for (const c of charges ?? []) {
    if (c.amountCents > 0) lines.push({ account: "service", amountCents: c.amountCents, description: `${chargeName(c)} ${period}` });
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

/**
 * The date a late fee is charged on one unpaid bill. Never before the bill's own last day to pay
 * plus the grace days: someone who moves in after the monthly day still gets their grace days.
 */
export function billPenaltyDate(period: string, terms: { dueDay: number; penalty: { graceDays: number } }, billDueDate?: string | null): string {
  const usual = penaltyDate(period, terms.dueDay, terms.penalty.graceDays);
  if (!billDueDate) return usual;
  const own = penaltyDate(billDueDate.slice(0, 7), Number(billDueDate.slice(8, 10)), terms.penalty.graceDays);
  return own > usual ? own : usual;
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
