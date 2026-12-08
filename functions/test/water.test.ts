import { test } from "node:test";
import assert from "node:assert/strict";
import { checkReading, waterChargeCents } from "../src/domain/water";

test("first reading is a baseline", () => {
  assert.deepEqual(checkReading(120.5, null).status, "baseline");
});

test("normal use is billed; a lower reading or a big jump is held for checking", () => {
  const ok = checkReading(128.5, 120.5, [7, 9]);
  assert.equal(ok.status, "ok");
  assert.equal(ok.consumptionM3, 8);
  assert.equal(checkReading(110, 120.5).status, "check");
  const leak = checkReading(170, 120.5, [7, 9]);
  assert.equal(leak.status, "check");
  assert.match(leak.reason!, /usual 8/);
  assert.equal(checkReading(150, 120.5).status, "ok", "no history: nothing to compare against");
});

test("water charge rounds to the shilling", () => {
  assert.equal(waterChargeCents(8, 15_000), 120_000);
  assert.equal(waterChargeCents(2.345, 15_000), 35_200);
});
