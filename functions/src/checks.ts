// Gathers the month-end checks (see domain/checks.ts).
import type { Firestore } from "firebase-admin/firestore";
import { Check, monthChecks } from "./domain/checks";
import { previousPeriod } from "./domain/payouts";
import { commissionHistory } from "./commission";
import { sharedDetails } from "./domain/tenantIdentity";
import { tenantContactRows } from "./tenantIdentity";

export async function agencyChecks(db: Firestore, agencyId: string, period: string, today: string): Promise<Check[]> {
  const a = db.collection("agencies").doc(agencyId);
  const last = previousPeriod(period);
  const [leases, invoices, inbox, landlords, statements, payouts, vacant, failed, tenants, held, readings, outDue, inDue] = await Promise.all([
    a.collection("leases").where("status", "==", "active").get(),
    a.collection("invoices").where("period", "==", period).get(),
    a.collection("reconciliationInbox").where("status", "==", "open").get(),
    a.collection("landlords").get(),
    a.collection("landlordStatements").where("period", "==", last).get(),
    a.collection("payouts").where("period", "==", last).get(),
    a.collection("units").where("status", "==", "vacant").get(),
    a.collection("messages").where("status", "==", "failed").get(),
    a.collection("tenants").get(),
    a.collection("meterReadings").where("billingHold", "==", "tenant_changed").get(),
    a.collection("meterReadings").where("period", "in", [last, period]).get(),
    a.collection("units").where("meterDue.out.day", "<=", today).get(),
    a.collection("units").where("meterDue.in.day", "<=", today).get(),
  ]);
  const tenant = new Map(tenants.docs.map((t) => [t.id, t]));
  const withStatement = new Set(statements.docs.map((s) => s.get("landlordId") as string));
  const payout = new Map(payouts.docs.map((p) => [p.get("landlordId") as string, p.get("status") as string]));
  const lls = [];
  for (const l of landlords.docs) {
    const terms = await commissionHistory(l);
    const latest = terms.sort((x, y) => x.effectiveFrom.localeCompare(y.effectiveFrom)).at(-1);
    lls.push({ id: l.id, name: l.get("name") as string, commission: !latest ? "none" as const : latest.placeholder ? "placeholder" as const : "agreed" as const });
  }
  return monthChecks({
    period, today,
    leases: leases.docs.map((l) => {
      const t = tenant.get(l.get("tenantId"));
      return {
        leaseId: l.id, unitId: l.get("unitId"), rentCents: l.get("rentCents") ?? 0, billFrom: l.get("billFrom") ?? null,
        tenantName: (t?.get("name") as string) ?? null, hasPhone: ((t?.get("phones") as string[] | undefined) ?? []).length > 0,
      };
    }),
    invoicedLeaseIds: invoices.docs.map((d) => d.get("leaseId")),
    openInbox: inbox.docs.map((d) => ({
      id: d.id, amountCents: d.get("amountCents") ?? 0, account: d.get("accountAsTyped") ?? null,
      receivedAt: d.get("createdAt") ?? "",
    })),
    landlords: lls,
    lastMonth: landlords.docs.map((l) => ({ landlordId: l.id, hasStatement: withStatement.has(l.id), payout: payout.get(l.id) ?? null })),
    vacant: vacant.docs.map((u) => ({
      unitId: u.id, since: u.get("vacantSince") ?? u.get("statusChangedAt") ?? null, advertised: u.get("listing.live") === true,
    })),
    failedMessages: failed.docs.map((m) => ({ id: m.id, unitId: m.get("unitId") ?? "-", kind: m.get("kind") ?? "sms", at: m.get("createdAt") ?? "" })),
    heldWater: held.docs.map((r) => ({ unitId: r.get("unitId"), period: r.get("period"), usedM3: r.get("consumptionM3") ?? 0 })),
    metersDue: [
      ...outDue.docs.map((u) => ({ unitId: u.id, kind: "out" as const, day: u.get("meterDue.out.day") as string })),
      ...inDue.docs.map((u) => ({ unitId: u.id, kind: "in" as const, day: u.get("meterDue.in.day") as string })),
    ],
    waterChecks: readings.docs.filter((r) => r.get("status") === "check"
      && !readings.docs.some((o) => o.get("unitId") === r.get("unitId") && o.get("period") > r.get("period")))
      .map((r) => ({ unitId: r.get("unitId"), period: r.get("period"), reading: r.get("readingM3"), reason: r.get("reason") ?? "" })),
    shared: sharedDetails(await tenantContactRows(db, agencyId)),
  });
}
