import { test } from "node:test";
import assert from "node:assert/strict";
import { buildStatement, mriScope, StatementInputs } from "../src/domain/statement";
import { CommissionTerms, computeCommission, describeTerms, termsForPeriod, validateTerms } from "../src/domain/commission";
import { accountKey, amountCents, nairobiPeriod, parseTransTime } from "../src/domain/mpesa";

const TEN: CommissionTerms = { rateBps: 1000, basis: "rent_collected", flatMonthlyCents: 0, vatBps: 0, effectiveFrom: "2026-01", placeholder: false };
const base = (over: Partial<StatementInputs["landlord"]> = {}): StatementInputs => ({
  landlord: { id: "kcb-group", name: "KCB Group", commission: TEN, residency: "resident", mriWithholding: false, ...over },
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

test("water billed: units and amount for each unit and in all", () => {
  const i = base();
  i.billed.push({ unitId: "KP-7", account: "water", amountCents: 120_000, waterUnits: 8 }, { unitId: "KP-10", account: "water", amountCents: 15_000, waterUnits: 1 });
  const s = buildStatement(i);
  assert.deepEqual(s.lines.map((l) => [l.unitId, l.waterUnits, l.waterBilledCents]), [["KP-7", 8, 120_000], ["KP-10", 1, 15_000], ["KP-SHOP", 0, 0]]);
  assert.equal(s.totals.waterUnits, 9);
  assert.equal(s.totals.waterBilledCents, 135_000);
  assert.equal(s.totals.netPayoutCents, buildStatement(base()).totals.netPayoutCents, "billed, not yet collected: the payout does not move");
  i.billed.push({ unitId: "KP-SHOP", account: "water", amountCents: 35_000 });
  assert.equal(buildStatement(i).totals.waterUnits, 0, "no total of units when some water was billed without a meter");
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
  const s = buildStatement(base({ commission: null }));
  assert.equal(s.totals.commissionCents, 0);
  assert.match(s.warnings[0], /Commission rate not set/);
});

test("placeholder commission is charged but flagged", () => {
  const s = buildStatement(base({ commission: { ...TEN, placeholder: true } }));
  assert.equal(s.totals.commissionCents, 1_100_000);
  assert.match(s.warnings[0], /placeholder rate of 10%/);
});

test("commission on rent billed, with a flat fee and VAT", () => {
  const s = buildStatement(base({ commission: { ...TEN, basis: "rent_billed", flatMonthlyCents: 200_000, vatBps: 1600 } }));
  // 10% of 105,000 billed + 2,000 flat = 12,500; VAT 16% = 2,000
  assert.equal(s.totals.commissionCents, 1_250_000);
  assert.equal(s.totals.commissionVatCents, 200_000);
  assert.equal(s.totals.netPayoutCents, 11_000_000 + 35_000 - 1_250_000 - 200_000 - 150_000);
  assert.equal(s.commission?.label, "10% of rent billed + KES 2,000 a month");
});

test("terms for a month: latest that started on or before it", () => {
  const h = [{ ...TEN, effectiveFrom: "2026-01" }, { ...TEN, rateBps: 800, effectiveFrom: "2026-11" }];
  assert.equal(termsForPeriod(h, "2025-12"), null);
  assert.equal(termsForPeriod(h, "2026-10")?.rateBps, 1000);
  assert.equal(termsForPeriod(h, "2026-11")?.rateBps, 800);
  assert.equal(termsForPeriod(h, "2027-03")?.rateBps, 800);
});

test("commission terms are checked", () => {
  assert.deepEqual(validateTerms(TEN), []);
  assert.equal(validateTerms({ ...TEN, rateBps: 3500 }).length, 1);
  assert.equal(validateTerms({ ...TEN, rateBps: 7.5 }).length, 1);
  assert.equal(validateTerms({ ...TEN, vatBps: 1400 }).length, 1);
  assert.equal(validateTerms({ ...TEN, effectiveFrom: "2026-13" }).length, 1);
  assert.equal(validateTerms({ ...TEN, basis: "water" as never }).length, 1);
  assert.equal(computeCommission({ ...TEN, rateBps: 750 }, 3_333_333, 0).commissionCents, 250_000);
  assert.equal(describeTerms({ ...TEN, rateBps: 850 }), "8.5% of rent collected");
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

test("deposits received are shown but are not rent or payout", () => {
  const i = base();
  i.collected.push({ unitId: "KP-10", account: "deposit", amountCents: 1_000_000 });
  const s = buildStatement(i);
  assert.equal(s.totals.depositsReceivedCents, 1_000_000);
  assert.equal(s.totals.rentCollectedCents, 11_000_000);
  assert.equal(s.totals.netPayoutCents, buildStatement(base()).totals.netPayoutCents);
});
