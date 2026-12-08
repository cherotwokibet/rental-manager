// Management commission terms agreed with each landlord. Pure logic, no Firestore.
// Terms are kept as a history (one entry per month they take effect from), so a
// rate change in March never alters January's statement when it is regenerated.
import type { Cents } from "./types";

export type CommissionBasis = "rent_collected" | "rent_billed";

export interface CommissionTerms {
  /** Basis points of the basis (1000 = 10%). */
  rateBps: number;
  /** Rent collected (default, common in Kenya) or rent billed. Water is never included. */
  basis: CommissionBasis;
  /** Fixed monthly management fee on top of the rate, in cents. 0 for most landlords. */
  flatMonthlyCents: Cents;
  /** VAT charged on the commission: 0, or 1600 (16%) when the agency is VAT-registered. */
  vatBps: number;
  /** First month (YYYY-MM) these terms apply to. */
  effectiveFrom: string;
  /** True while the rate is a stand-in, not one agreed with the landlord. */
  placeholder: boolean;
}

export const MAX_RATE_BPS = 3000; // 30%: anything higher is almost certainly a typing mistake
export const VAT_BPS = 1600;

const PERIOD = /^\d{4}-(0[1-9]|1[0-2])$/;

/** Checks admin input; returns a list of problems (empty when valid). */
export function validateTerms(t: Partial<CommissionTerms>): string[] {
  const errs: string[] = [];
  if (!Number.isInteger(t.rateBps) || t.rateBps! < 0 || t.rateBps! > MAX_RATE_BPS) {
    errs.push(`rate must be a whole number of basis points from 0 to ${MAX_RATE_BPS} (0% to 30%)`);
  }
  if (t.basis !== "rent_collected" && t.basis !== "rent_billed") errs.push("basis must be rent_collected or rent_billed");
  if (!Number.isInteger(t.flatMonthlyCents) || t.flatMonthlyCents! < 0) errs.push("flat monthly fee must be zero or more");
  if (t.vatBps !== 0 && t.vatBps !== VAT_BPS) errs.push("VAT on commission must be 0 or 16%");
  if (!PERIOD.test(String(t.effectiveFrom))) errs.push("effective month must be YYYY-MM");
  return errs;
}

/** The terms in force for a statement month: the latest entry that starts on or before it. */
export function termsForPeriod(history: CommissionTerms[], period: string): CommissionTerms | null {
  let best: CommissionTerms | null = null;
  for (const t of history) {
    if (t.effectiveFrom <= period && (!best || t.effectiveFrom > best.effectiveFrom)) best = t;
  }
  return best;
}

const pct = (base: Cents, bps: number) => Math.round((base * bps) / 10_000);

export interface CommissionAmounts {
  baseCents: Cents;
  commissionCents: Cents;
  vatCents: Cents;
}

export function computeCommission(t: CommissionTerms, rentCollectedCents: Cents, rentBilledCents: Cents): CommissionAmounts {
  const baseCents = t.basis === "rent_billed" ? rentBilledCents : rentCollectedCents;
  const commissionCents = pct(Math.max(baseCents, 0), t.rateBps) + t.flatMonthlyCents;
  return { baseCents, commissionCents, vatCents: pct(commissionCents, t.vatBps) };
}

/** Short label for statements, e.g. "10% of rent collected + KES 2,000 a month". VAT is shown on its own line. */
export function describeTerms(t: CommissionTerms): string {
  const parts = [`${t.rateBps / 100}% of ${t.basis === "rent_billed" ? "rent billed" : "rent collected"}`];
  if (t.flatMonthlyCents) parts.push(`KES ${(t.flatMonthlyCents / 100).toLocaleString("en-KE")} a month`);
  return parts.join(" + ");
}
