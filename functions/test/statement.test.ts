import { test } from "node:test";
import assert from "node:assert/strict";
import { buildStatement, mriScope, StatementInputs } from "../src/domain/statement";
import { accountKey, amountCents, nairobiPeriod, parseTransTime } from "../src/domain/mpesa";

const base = (over: Partial<StatementInputs["landlord"]> = {}): StatementInputs => ({
  landlord: { id: "kcb-group", name: "KCB Group", commissionBps: 1000, residency: "resident", mriWithholding: false, ...over },
  period: "2026-11",
  units: [
    { code: "KP-7", use: "residential", tenantName: "A", balanceCents: 1_000_000 },
    { code: "KP-SHOP", use: "commercial", tenantName: "Shop", balanceCents: 0 },
    { code: "KP-10", use: "residential", tenantName: "B", balanceCents: -1_000_000 },
  ],
  billed: [
    { unitId: "KP-7", account: "rent", amountCents: 1_000_000 },
    { unitId: "KP-SHOP", account: "rent", amountCents: 8_500_000 },
    { unitId: "KP-10", account: "rent", amountCents: 1_000_000 },
  ],
  collected: [
    { unitId: "KP-7", account: "rent", amountCents: 500_000 },
    { unitId: "KP-SHOP", account: "rent", amountCents: 8_500_000 },
    { unitId: "KP-10", account: "rent", amountCents: 2_000_000 },
    { unitId: "KP-7", account: "water", amountCents: 35_000 },
  ],
  expenses: [{ description: "Plumbing", amountCents: 150_000 }],
});

test("statement totals, commission on rent only, no tax when not an agent", () => {
  const s = buildStatement(base());
  assert.equal(s.totals.rentCollectedCents, 11_000_000);
  assert.equal(s.totals.commissionCents, 1_100_000);
  assert.equal(s.totals.taxWithheldCents, 0);
  assert.equal(s.totals.netPayoutCents, 11_000_000 + 35_000 - 1_100_000 - 150_000);
  assert.equal(s.totals.arrearsCents, 1_000_000);
  assert.equal(s.totals.creditCents, -1_000_000);
  assert.deepEqual(s.warnings, []);
});

test("MRI switch on: 7.5% of residential rent only", () => {
  const s = buildStatement(base({ mriWithholding: true }));
  assert.equal(s.tax.baseCents, 2_500_000); // 5,000 + 20,000 residential
  assert.equal(s.totals.taxWithheldCents, 187_500);
});

test("non-resident: 30% of all rent", () => {
  const s = buildStatement(base({ mriWithholding: true, residency: "non_resident" }));
  assert.equal(s.totals.taxWithheldCents, 3_300_000);
});

test("missing commission rate is a warning, not a guess", () => {
  const s = buildStatement(base({ commissionBps: null }));
  assert.equal(s.totals.commissionCents, 0);
  assert.match(s.warnings[0], /Commission rate not set/);
});

test("placeholder commission is charged but flagged", () => {
  const s = buildStatement(base({ commissionPlaceholder: true }));
  assert.equal(s.totals.commissionCents, 1_100_000);
  assert.match(s.warnings[0], /placeholder rate of 10%/);
});

test("MRI scope thresholds", () => {
  assert.equal(mriScope(287_999_99), "exempt");
  assert.equal(mriScope(288_000_00), "in_scope");
  assert.equal(mriScope(15_000_000_01), "over_limit");
});

test("M-Pesa helpers", () => {
  assert.equal(accountKey(" kp-109 "), "KP109");
  assert.equal(accountKey("Kp 109"), "KP109");
  assert.equal(parseTransTime("20261115143005"), "2026-11-15T11:30:05.000Z");
  assert.equal(nairobiPeriod("2026-10-31T22:30:00.000Z"), "2026-11");
  assert.equal(amountCents("5500.00"), 550_000);
  assert.throws(() => amountCents("0"));
});
