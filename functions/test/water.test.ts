import { test } from "node:test";
import assert from "node:assert/strict";
import { checkReading, splitWater, waterChargeCents } from "../src/domain/water";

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

const T = (leaseId: string, start: string, end: string | null, inM3: number | null = null, outM3: number | null = null) => ({ leaseId, start, end, inM3, outM3 });
const from = { m3: 100, day: "2026-09-28" }, to = { m3: 120, day: "2026-10-28" };

test("one tenant all month pays all of it", () => {
  assert.deepEqual(splitWater(from, to, [T("L1", "2025-01-01", null)]), [{ leaseId: "L1", usedM3: 20, final: false }]);
});

test("a change of tenant: each pays their own part, and the empty days are nobody's", () => {
  assert.deepEqual(splitWater(from, to, [T("L1", "2025-01-01", "2026-10-10", null, 108), T("L2", "2026-10-15", null, 110)]), [
    { leaseId: "L1", usedM3: 8, final: true }, { leaseId: "L2", usedM3: 10, final: false },
  ]);
  // Only one of the two readings: it stands for both.
  assert.deepEqual(splitWater(from, to, [T("L1", "2025-01-01", "2026-10-10"), T("L2", "2026-10-15", null, 110)]), [
    { leaseId: "L1", usedM3: 10, final: true }, { leaseId: "L2", usedM3: 10, final: false },
  ]);
});

test("a change of tenant with no reading waits for the office", () => {
  assert.equal(splitWater(from, to, [T("L1", "2025-01-01", "2026-10-10"), T("L2", "2026-10-15", null)]), null);
  assert.equal(splitWater(from, to, [T("L1", "2025-01-01", "2026-10-10")]), null, "left, nobody in yet");
  assert.equal(splitWater(from, to, [T("L1", "2025-01-01", "2026-10-10", null, 112), T("L2", "2026-10-15", null, 109)]), null, "readings that go backwards");
});

test("tenancies outside the two readings do not matter", () => {
  assert.deepEqual(splitWater(from, to, [T("L0", "2024-01-01", "2026-09-01"), T("L1", "2026-09-05", null), T("L2", "2026-11-02", null)]),
    [{ leaseId: "L1", usedM3: 20, final: false }]);
  // Moved out the same day as the reading: the meter says whether they left before or after it.
  assert.deepEqual(splitWater(from, to, [T("L1", "2025-01-01", "2026-10-28", null, 123)]), [{ leaseId: "L1", usedM3: 20, final: false }]);
  assert.deepEqual(splitWater(from, to, [T("L1", "2025-01-01", "2026-10-28", null, 118)]), [{ leaseId: "L1", usedM3: 18, final: true }]);
});
