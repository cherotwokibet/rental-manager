import { test } from "node:test";
import assert from "node:assert/strict";
import { buildDashboard } from "../src/domain/dashboard";

test("dashboard figures", () => {
  const d = buildDashboard({
    period: "2026-12", today: "2026-12-08",
    billed: [{ account: "rent", amountCents: 1_000_000 }, { account: "rent", amountCents: 1_000_000 }, { account: "water", amountCents: 50_000 }],
    collected: [{ account: "rent", amountCents: 1_500_000 }, { account: "deposit", amountCents: 700_000 }],
    units: [
      { code: "A", status: "occupied", baseRentCents: 1 }, { code: "B", status: "notice", baseRentCents: 1 },
      { code: "C", status: "vacant", baseRentCents: 1, vacantSince: "2026-10-01" }, { code: "D", status: "vacant", baseRentCents: 1, vacantSince: "2026-12-01" },
      { code: "E", status: "not_rented", baseRentCents: 1 },
    ],
    leases: [
      { leaseId: "1", unitId: "A", tenantName: "a", balanceCents: 500_000, oldestUnpaidPeriod: "2026-12" },
      { leaseId: "2", unitId: "B", tenantName: "b", balanceCents: -100, oldestUnpaidPeriod: null },
    ],
    payouts: [{ landlordId: "x", landlordName: "X", netPayoutCents: 1_200_000, placeholderCommission: true }],
  });
  assert.deepEqual(d.occupancy, { occupied: 2, rentable: 4, pct: 50 });
  assert.equal(d.rent.collectionRatePct, 75);
  assert.equal(d.depositsReceivedCents, 700_000);
  assert.equal(d.arrears.tenants, 1);
  assert.deepEqual(d.vacantOver30.map((v) => v.unitId), ["C"]);
  assert.equal(d.payouts.totalCents, 1_200_000);
});
