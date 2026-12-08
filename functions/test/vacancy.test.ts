import { test } from "node:test";
import assert from "node:assert/strict";
import { canChange, daysVacant, isMoveOut, listable, rentLostCents, toListing } from "../src/domain/vacancy";

test("allowed status changes", () => {
  assert.ok(canChange("occupied", "notice"));
  assert.ok(canChange("notice", "occupied"));
  assert.ok(canChange("notice", "vacant"));
  assert.ok(canChange("vacant", "repair"));
  assert.ok(canChange("repair", "vacant"));
  assert.ok(!canChange("vacant", "occupied"), "move-in happens through a new lease");
  assert.ok(!canChange("occupied", "repair"));
  assert.ok(!canChange("vacant", "notice"));
  assert.ok(isMoveOut("notice", "vacant") && isMoveOut("occupied", "vacant") && !isMoveOut("repair", "vacant"));
  assert.ok(listable("vacant") && listable("notice") && !listable("repair") && !listable("occupied"));
});

test("days vacant and rent lost", () => {
  const asOf = new Date("2026-12-08T10:00:00Z");
  assert.equal(daysVacant("2026-11-08", asOf), 30);
  assert.equal(daysVacant(null, asOf), null);
  assert.equal(daysVacant("2026-12-20", asOf), 0);
  assert.equal(rentLostCents(1_500_000, 30), 1_500_000);
  assert.equal(rentLostCents(1_500_000, 10), 500_000);
  assert.equal(rentLostCents(1_500_000, null), 0);
});

test("a listing carries no tenant data", () => {
  const unit = {
    code: "SC-104", label: "SC-104", propertyName: "Sunrise Court", floor: "Floor 1", use: "residential" as const,
    baseRentCents: 800_000, status: "notice" as const, moveOutDate: "2026-12-31",
    tenantName: "Barasa Testa", balance: { totalCents: 780_000 }, phone: "0700000000",
  };
  const l = toListing(unit, "2026-12-08", { description: "Two rooms, water included" });
  assert.equal(l.availableFrom, "2026-12-31");
  assert.equal(l.title, "Rental unit SC-104 at Sunrise Court");
  const json = JSON.stringify(l);
  assert.doesNotMatch(json, /Barasa|0700000000|780000|balance|tenant/i);
  assert.equal(toListing({ ...unit, status: "vacant" }, "2026-12-08").availableFrom, "2026-12-08");
});
