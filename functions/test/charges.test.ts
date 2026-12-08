import { test } from "node:test";
import assert from "node:assert/strict";
import { monthlyLines, penaltyCents, penaltyDate, validatePenalty, PENALTY_OFF } from "../src/domain/charges";
import { buildStatement } from "../src/domain/statement";

test("monthly bill: rent then service charge and garbage", () => {
  const l = monthlyLines(800_000, [{ kind: "service", amountCents: 50_000 }, { kind: "garbage", amountCents: 20_000 }, { kind: "garbage", amountCents: 0 }], "2027-02");
  assert.deepEqual(l.map((x) => [x.account, x.amountCents, x.description]), [
    ["rent", 800_000, "Rent 2027-02"], ["service", 50_000, "Service charge 2027-02"], ["service", 20_000, "Garbage collection 2027-02"],
  ]);
});

test("penalty rule", () => {
  const on = { enabled: true, type: "percent" as const, value: 1000, graceDays: 2 };
  assert.equal(penaltyDate("2027-01", 5, 2), "2027-01-07");
  assert.equal(penaltyCents(on, 750_000), 75_000);
  assert.equal(penaltyCents({ ...on, type: "flat", value: 50_000 }, 1), 50_000);
  assert.equal(penaltyCents(PENALTY_OFF, 750_000), 0);
  assert.equal(penaltyCents(on, 0), 0);
  assert.deepEqual(validatePenalty(on), []);
  assert.equal(validatePenalty({ ...on, value: 2500 }).length, 1);
  assert.equal(validatePenalty({ ...on, graceDays: 40 }).length, 1);
});

test("statement: service charge and penalties go to the landlord without commission", () => {
  const s = buildStatement({
    landlord: { id: "x", name: "X", commission: { rateBps: 1000, basis: "rent_collected", flatMonthlyCents: 0, vatBps: 0, effectiveFrom: "2026-01", placeholder: false }, residency: "resident", mriWithholding: false },
    period: "2027-02", units: [{ code: "A", use: "residential", tenantName: null, balanceCents: 0 }], billed: [], expenses: [],
    collected: [{ unitId: "A", account: "rent", amountCents: 800_000 }, { unitId: "A", account: "service", amountCents: 70_000 }, { unitId: "A", account: "penalty", amountCents: 75_000 }],
  });
  assert.equal(s.totals.commissionCents, 80_000);
  assert.equal(s.totals.netPayoutCents, 800_000 + 70_000 + 75_000 - 80_000);
});
