// Gathers one month's figures for the agency dashboard. Payouts use the same
// statement calculation as landlord statements, run live (nothing is stored).
import type { Firestore } from "firebase-admin/firestore";
import { buildDashboard } from "./domain/dashboard";
import { buildStatement } from "./domain/statement";
import { gatherInputs } from "./statements";
import type { Account } from "./domain/types";

type Alloc = { account: Account; amountCents: number };

export async function agencyDashboard(db: Firestore, agencyId: string, period: string, now = new Date()) {
  const a = db.collection("agencies").doc(agencyId);
  const [invoices, payments, units, leases, landlords, tenants, ended] = await Promise.all([
    a.collection("invoices").where("period", "==", period).get(),
    a.collection("payments").where("period", "==", period).get(),
    a.collection("units").get(),
    a.collection("leases").where("status", "==", "active").get(),
    a.collection("landlords").get(),
    a.collection("tenants").get(),
    a.collection("leases").where("status", "==", "ended").select("balance.totalCents").get(),
  ]);
  const names = new Map(tenants.docs.map((t) => [t.id, t.get("name") as string]));
  const payouts = [];
  for (const l of landlords.docs) {
    const s = buildStatement(await gatherInputs(db, agencyId, l.id, period));
    payouts.push({
      landlordId: l.id, landlordName: l.get("name"), netPayoutCents: s.totals.netPayoutCents,
      placeholderCommission: s.commission?.placeholder === true,
    });
  }
  return buildDashboard({
    period, today: now.toISOString().slice(0, 10),
    billed: invoices.docs.flatMap((d) => d.get("lines") as Alloc[]),
    collected: payments.docs.flatMap((d) => (d.get("allocation") as Alloc[] | undefined) ?? [{ account: d.get("account"), amountCents: d.get("amountCents") }]),
    units: units.docs.map((u) => ({
      code: u.id, status: u.get("status"), baseRentCents: u.get("baseRentCents") ?? 0, vacantSince: u.get("vacantSince") ?? null,
      propertyName: u.get("propertyName"),
    })),
    leases: leases.docs.map((l) => ({
      leaseId: l.id, unitId: l.get("unitId"), tenantName: names.get(l.get("tenantId")) ?? null,
      balanceCents: l.get("balance.totalCents") ?? 0, oldestUnpaidPeriod: l.get("balance.oldestUnpaidPeriod") ?? null,
    })),
    payouts,
    formerBalancesCents: ended.docs.map((l) => (l.get("balance.totalCents") as number | undefined) ?? 0),
  });
}
