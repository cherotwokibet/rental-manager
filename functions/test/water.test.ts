import { test } from "node:test";
import assert from "node:assert/strict";
import { checkReading, emptyWater, meterParts, mostUnits, onNewMeter, runningM3, splitWater as split, unitsText, waterChargeCents, waterDetail, waterLine } from "../src/domain/water";

// Most cases are about who pays for how much; the meter numbers have their own test.
const splitWater = (...a: Parameters<typeof split>) => split(...a)?.map(({ leaseId, usedM3, final }) => ({ leaseId, usedM3, final })) ?? null;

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
  assert.match(checkReading(120_456, 120).reason!, /120,336 units used is a lot/, "red numbers typed too");
});

test("only whole units count, and the litres left over are billed with the next reading", () => {
  const a = checkReading(128.9, 120.5), b = checkReading(137.1, 128.9);
  assert.equal(a.consumptionM3, 8);
  assert.equal(b.consumptionM3, 9);
  assert.equal(a.consumptionM3! + b.consumptionM3!, 137 - 120);
});

test("bills and statements say units, never m3", () => {
  assert.equal(unitsText(1), "1 unit");
  assert.equal(unitsText(8), "8 units");
  const w = { units: 8, from: 120, to: 128, rateCents: 15_000 };
  assert.equal(waterLine("2026-11", w), "Water November 2026: 8 units at KES 150 each (meter 120 to 128)");
  assert.equal(waterDetail(waterLine("2026-11", w)), "8 units at KES 150 each (meter 120 to 128)");
  assert.match(waterLine("2026-11", w, true), /up to moving out/);
  assert.equal(waterDetail("Water 2026-10: 12.5 m³ at KES 150/m³"), "12.5 units at KES 150 each");
  assert.equal(waterDetail("Water 2026-10: 1 m³ at KES 150/m³"), "1 unit at KES 150 each");
  assert.equal(waterDetail("Water 2026-11"), "", "imported with no reading");
});

test("water charge rounds to the shilling", () => {
  assert.equal(waterChargeCents(8, 15_000), 120_000);
  assert.equal(waterChargeCents(3, 8_750), 26_300);
});

const T = (leaseId: string, start: string, end: string | null, inM3: number | null = null, outM3: number | null = null) => ({ leaseId, start, end, inM3, outM3 });
const from = { m3: 100, day: "2026-09-28" }, to = { m3: 120, day: "2026-10-28" };

test("one tenant all month pays all of it", () => {
  assert.deepEqual(splitWater(from, to, [T("L1", "2025-01-01", null)]), [{ leaseId: "L1", usedM3: 20, final: false }]);
});

test("a change of tenant: each pays their own part, and the empty days are the landlord's", () => {
  assert.deepEqual(splitWater(from, to, [T("L1", "2025-01-01", "2026-10-10", null, 108), T("L2", "2026-10-15", null, 110)]), [
    { leaseId: "L1", usedM3: 8, final: true }, { leaseId: "L2", usedM3: 10, final: false },
  ]);
  assert.deepEqual(emptyWater(100, 120, split(from, to, [T("L1", "2025-01-01", "2026-10-10", null, 108), T("L2", "2026-10-15", null, 110)])!),
    { units: 2, parts: [{ from: 108, to: 110 }] });
  // Straight after: one of the two readings stands for both.
  for (const pair of [[T("L1", "2025-01-01", "2026-10-10"), T("L2", "2026-10-11", null, 110)], [T("L1", "2025-01-01", "2026-10-10", null, 110), T("L2", "2026-10-10", null)]]) {
    assert.deepEqual(splitWater(from, to, pair), [{ leaseId: "L1", usedM3: 10, final: true }, { leaseId: "L2", usedM3: 10, final: false }]);
  }
});

test("empty for some days with only one number: nobody pays for water that may be the landlord's", () => {
  assert.equal(splitWater(from, to, [T("L1", "2025-01-01", "2026-10-10"), T("L2", "2026-10-15", null, 110)]), null);
  assert.equal(splitWater(from, to, [T("L1", "2025-01-01", "2026-10-10", null, 108), T("L2", "2026-10-15", null)]), null);
  assert.equal(splitWater(from, to, [T("L2", "2026-10-15", null)]), null, "empty at the last reading, then let with no number");
  assert.deepEqual(splitWater(from, to, [T("L2", "", null)]), [{ leaseId: "L2", usedM3: 20, final: false }], "move-in day not known: they were there");
});

test("empty all along, or before and after a tenant: every empty stretch is the landlord's", () => {
  assert.deepEqual(emptyWater(100, 120, split(from, to, [])!), { units: 20, parts: [{ from: 100, to: 120 }] });
  assert.deepEqual(emptyWater(100, 120, split(from, to, [T("L1", "2026-10-02", "2026-10-20", 103, 115)])!), { units: 8, parts: [{ from: 100, to: 103 }, { from: 115, to: 120 }] });
  assert.deepEqual(emptyWater(100, 120, split(from, to, [T("L1", "2025-01-01", null)])!), { units: 0, parts: [] });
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

test("each part carries the meter numbers it was worked out from", () => {
  assert.deepEqual(split(from, to, [T("L1", "2025-01-01", "2026-10-10", null, 108), T("L2", "2026-10-15", null, 110)])!.map((x) => [x.fromM3, x.toM3]),
    [[100, 108], [110, 120]]);
});

test("the most units that pass without asking: three times the usual, 100 with no history", () => {
  assert.deepEqual(mostUnits([]), { most: 100, usual: null });
  assert.deepEqual(mostUnits([8]), { most: 100, usual: null });
  assert.deepEqual(mostUnits([8, 0, 12]), { most: 30, usual: 10 });
  assert.deepEqual(mostUnits([1, 3]), { most: 12, usual: 2 });
});

const swap = { day: "2026-10-10", oldM3: 130, newM3: 0 };
test("a replaced meter: units on the old and the new one add up, and people see the real numbers", () => {
  assert.equal(runningM3(120, "2026-09-28", [swap]), 120);
  assert.equal(runningM3(5, "2026-10-28", [swap]), 135);
  assert.deepEqual(meterParts(120, 135, [swap]), [{ from: 120, to: 130 }, { from: 0, to: 5 }]);
  assert.deepEqual(meterParts(100, 120, [swap]), [{ from: 100, to: 120 }], "all on the old one");
  assert.deepEqual(meterParts(130, 135, [swap]), [{ from: 0, to: 5 }], "from the day it was replaced");
  assert.deepEqual(meterParts(135, 140, [swap]), [{ from: 5, to: 10 }], "all on the new one");
  const second = { day: "2026-11-20", oldM3: 12, newM3: 500 };
  assert.equal(runningM3(503, "2026-11-28", [swap, second]), 145);
  assert.deepEqual(meterParts(120, 145, [swap, second]), [{ from: 120, to: 130 }, { from: 0, to: 12 }, { from: 500, to: 503 }]);
  assert.equal(waterLine("2026-10", { units: 15, from: 120, to: 5, rateCents: 15_000, parts: meterParts(120, 135, [swap]) }),
    "Water October 2026: 15 units at KES 150 each (old meter 120 to 130, new meter 0 to 5)");
});

test("read on the day the meter was replaced: the number says which meter it was", () => {
  assert.equal(onNewMeter(130, "2026-10-10", swap), false);
  assert.equal(onNewMeter(127, "2026-10-10", swap), false);
  assert.equal(onNewMeter(1, "2026-10-10", swap), true);
  assert.equal(onNewMeter(5000, "2026-10-10", { ...swap, newM3: 5000 }), true, "a second-hand meter starting higher");
  assert.equal(onNewMeter(130, "2026-10-10", { ...swap, newM3: 5000 }), false);
});
