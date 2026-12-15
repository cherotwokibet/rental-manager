// Former tenants: what happens to a tenancy after move-out. Pure logic, no Firestore.
// Nothing is deleted at move-out: the lease is marked "ended" and keeps its ledger,
// deposit settlement and messages, so the office can still see, chase and settle it.
import type { Cents } from "./types";

/**
 * The M-Pesa account a tenant pays to. A current tenant pays to the unit code; a
 * former tenant pays to the tenancy's own number (KIL-B4-L1), so money they send
 * after moving out lands on their own ledger, not on the next tenant's.
 */
export function payAccount(leaseId: string, unitId: string, status: string | undefined): string {
  return status === "ended" ? leaseId : unitId;
}

/**
 * Records kept for at least this many years after a tenancy ends: Kenya's Tax
 * Procedures Act (s.23) asks for five years of records behind a tax return, and the
 * Data Protection Act (s.39) allows keeping personal data as long as a law requires.
 */
export const KEEP_YEARS = 5;

/** The day a former tenancy's records may be reviewed for deletion (end date + KEEP_YEARS). */
export function keepUntil(endedAt: string): string {
  const [y, m, d] = endedAt.slice(0, 10).split("-").map(Number);
  const md = m === 2 && d === 29 ? "02-28" : `${String(m).padStart(2, "0")}-${String(d).padStart(2, "0")}`;
  return `${y + KEEP_YEARS}-${md}`;
}

export type FormerState = "owes" | "refund_due" | "deposit_open" | "closed";

/**
 * Where a former tenancy stands: still owes money, the agency owes a deposit refund,
 * the deposit has not been settled yet, or nothing is left to do.
 */
export function formerState(l: { balanceCents: Cents; depositSettled: boolean; depositHeldCents: Cents; refundStatus?: string | null }): FormerState {
  if (l.balanceCents > 0) return "owes";
  if (l.refundStatus === "due") return "refund_due";
  if (!l.depositSettled && l.depositHeldCents > 0) return "deposit_open";
  return "closed";
}
