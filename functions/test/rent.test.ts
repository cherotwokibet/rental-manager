import { test } from "node:test";
import assert from "node:assert/strict";
import { dayAfter, increaseCautions, rentFor, termsText } from "../src/domain/rent";

const steps = [{ from: "2027-03", rentCents: 13_000_00, wasCents: 12_000_00 }, { from: "2028-01", rentCents: 14_000_00, wasCents: 13_000_00 }];

test("each month is billed at its own rent, before and after the lease shows the new one", () => {
  for (const rentCents of [12_000_00, 13_000_00, 14_000_00]) {
    const at = (p: string) => rentFor({ rentCents, rentSteps: steps }, p) / 100_00;
    assert.deepEqual([at("2026-12"), at("2027-02"), at("2027-03"), at("2027-12"), at("2028-01")], [120, 120, 130, 130, 140]);
  }
  assert.equal(rentFor({ rentCents: 5 }, "2027-01"), 5);
});

test("what the office must be sure of before a higher rent", () => {
  const base = { regime: "land_act" as const, today: "2026-12-23", from: "2027-02", nowCents: 10, newCents: 11, termEnd: null };
  assert.deepEqual(increaseCautions(base), []);
  assert.match(increaseCautions({ ...base, from: "2027-01" })[0], /January 2027 gives the tenant less than 30 days/);
  assert.deepEqual(increaseCautions({ ...base, from: "2027-01", newCents: 9 }), [], "a lower rent needs nothing");
  assert.match(increaseCautions({ ...base, regime: "business_premises" })[0], /two months/);
  assert.deepEqual(increaseCautions({ ...base, regime: "business_premises", from: "2027-03" }), []);
  assert.deepEqual(increaseCautions({ ...base, regime: "business_premises", today: "2026-12-31", from: "2027-03" }), []);
  assert.match(increaseCautions({ ...base, regime: "rent_restriction" })[0], /Tribunal/);
  assert.match(increaseCautions({ ...base, termEnd: "2027-02-28" })[0], /runs to 28 February 2027/);
  assert.deepEqual(increaseCautions({ ...base, termEnd: "2027-01-31" }), []);
});

test("the SMS says what changed", () => {
  const p = { firstName: "Asha", unitCode: "KS-7" };
  const rent = { nowCents: 12_000_00, newCents: 13_000_00, from: "2027-03" };
  assert.equal(termsText({ rent }, p), "Hello Asha, the rent for KS-7 changes from KES 12,000 to KES 13,000 a month from March 2027. Questions? Please contact the office.");
  assert.equal(termsText({ rent, renewed: { endDate: "2028-02-29" } }, p),
    "Hello Asha, your lease for KS-7 is renewed to 29 February 2028. The rent changes from KES 12,000 to KES 13,000 a month from March 2027. Questions? Please contact the office.");
  assert.equal(dayAfter("2026-12-31"), "2027-01-01");
});
