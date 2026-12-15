// Agency dashboard figures for one month. Pure, no Firestore.
import type { Account, Cents, UnitStatus } from "./types";
import { daysVacant } from "./vacancy";

export interface DashboardInputs {
  period: string;
  today: string;
  billed: { account: Account; amountCents: Cents }[];
  collected: { account: Account; amountCents: Cents }[];
  units: { code: string; status: UnitStatus; baseRentCents: Cents; vacantSince?: string | null; propertyName?: string }[];
  leases: { leaseId: string; unitId: string; tenantName: string | null; balanceCents: Cents; oldestUnpaidPeriod: string | null }[];
  payouts: { landlordId: string; landlordName: string; netPayoutCents: Cents; placeholderCommission: boolean }[];
  /** Balances of tenancies that have ended (moved-out tenants). Optional for older callers. */
  formerBalancesCents?: Cents[];
}

export function buildDashboard(i: DashboardInputs) {
  const sum = (xs: { account: Account; amountCents: Cents }[], acct?: Account) =>
    xs.filter((x) => !acct || x.account === acct).reduce((s, x) => s + x.amountCents, 0);
  const rentBilled = sum(i.billed, "rent");
  const rentCollected = sum(i.collected, "rent");
  const rentable = i.units.filter((u) => u.status !== "not_rented" && u.status !== "archived");
  const occupied = rentable.filter((u) => u.status === "occupied" || u.status === "notice").length;
  const asOf = new Date(`${i.today}T12:00:00Z`);
  const longVacant = i.units
    .filter((u) => u.status === "vacant" || u.status === "repair")
    .map((u) => ({ unitId: u.code, propertyName: u.propertyName ?? null, status: u.status, days: daysVacant(u.vacantSince, asOf) }))
    .filter((u) => (u.days ?? 0) > 30)
    .sort((a, b) => (b.days ?? 0) - (a.days ?? 0));
  const debtors = i.leases.filter((l) => l.balanceCents > 0).sort((a, b) => b.balanceCents - a.balanceCents);
  return {
    period: i.period,
    occupancy: { occupied, rentable: rentable.length, pct: rentable.length ? Math.round((occupied * 1000) / rentable.length) / 10 : 0 },
    rent: {
      billedCents: rentBilled, collectedCents: rentCollected,
      collectionRatePct: rentBilled ? Math.round((rentCollected * 1000) / rentBilled) / 10 : null,
    },
    waterCollectedCents: sum(i.collected, "water"),
    depositsReceivedCents: sum(i.collected, "deposit"),
    arrears: {
      totalCents: debtors.reduce((t, d) => t + d.balanceCents, 0),
      tenants: debtors.length,
      top10: debtors.slice(0, 10),
    },
    /** Still owed by tenants who have moved out: kept apart from current arrears. */
    formerArrears: {
      totalCents: (i.formerBalancesCents ?? []).filter((c) => c > 0).reduce((t, c) => t + c, 0),
      tenants: (i.formerBalancesCents ?? []).filter((c) => c > 0).length,
    },
    vacantOver30: longVacant,
    payouts: {
      totalCents: i.payouts.reduce((t, p) => t + Math.max(p.netPayoutCents, 0), 0),
      byLandlord: [...i.payouts].sort((a, b) => b.netPayoutCents - a.netPayoutCents),
    },
  };
}
export type Dashboard = ReturnType<typeof buildDashboard>;
