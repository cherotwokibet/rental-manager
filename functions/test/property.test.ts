import { test } from "node:test";
import assert from "node:assert/strict";
import { clashes, codeRange, kesToCents, landlordInput, paybillNumber, propertyInput, unitCode, unitInput, unitPrefix } from "../src/domain/property";

test("unit codes are tidied to what tenants type at M-Pesa", () => {
  assert.equal(unitCode(" kil b4 "), "KIL-B4");
  assert.equal(unitCode("mg/12"), "MG-12");
  assert.equal(unitCode("KIL--A1"), "KIL-A1");
  assert.throws(() => unitCode(""), /needs a code/);
  assert.throws(() => unitCode("KIL#4"), /letters, digits and dashes/);
  assert.throws(() => unitCode("A".repeat(21)), /at most 20/);
});

test("a range makes one code per number, optionally zero-padded", () => {
  assert.deepEqual(codeRange("KIL-B", 1, 3), ["KIL-B1", "KIL-B2", "KIL-B3"]);
  assert.deepEqual(codeRange("KIL-", 9, 10, 2), ["KIL-09", "KIL-10"]);
  assert.throws(() => codeRange("X", 5, 1), /smaller to a larger/);
  assert.throws(() => codeRange("X", 1, 1000), /At most/);
});

test("amounts in shillings as people type them", () => {
  assert.equal(kesToCents("12,500", "Rent"), 1_250_000);
  assert.equal(kesToCents("KES 8000.50", "Rent"), 800_050);
  assert.equal(kesToCents("", "Rent"), null);
  assert.throws(() => kesToCents("-5", "Rent"), /amount in shillings/);
  assert.throws(() => kesToCents("abc", "Rent"), /amount in shillings/);
});

test("landlords, paybills and buildings", () => {
  assert.equal(paybillNumber("600 100"), "600100");
  assert.equal(paybillNumber(""), null);
  assert.throws(() => paybillNumber("12"), /5 to 7 digits/);
  assert.deepEqual(landlordInput({ name: "  Mary  Wanjiru ", paybill: "522522" }),
    { name: "Mary Wanjiru", paybill: "522522", residency: "resident", phone: null });
  assert.throws(() => landlordInput({ name: "" }), /landlord's name/);
  assert.equal(unitPrefix("kil-"), "KIL");
  assert.throws(() => unitPrefix("K I L"), /prefix/);
  assert.deepEqual(propertyInput({ name: "Kilimani Heights", landlordId: "mary", prefix: "kil", waterRateKes: "150" }),
    { name: "Kilimani Heights", landlordId: "mary", prefix: "KIL", location: null, waterRateCents: 15_000, waterPaidBy: "landlord" });
  assert.throws(() => propertyInput({ name: "Kilimani Heights" }), /Choose the landlord/);
});

test("a new unit is vacant or not rented, with rent unless not rented", () => {
  const u = unitInput({ code: "kil-b4", rentKes: "15000", depositKes: "15,000", use: "Commercial", floor: "1st" });
  assert.deepEqual(u, { code: "KIL-B4", label: "KIL-B4", floor: "1st", use: "commercial", unitType: null, baseRentCents: 1_500_000, depositCents: 1_500_000, status: "vacant", charges: [] });
  assert.equal(unitInput({ code: "KIL-S1", status: "not rented" }).baseRentCents, 0);
  assert.deepEqual(unitInput({ code: "B1", rentKes: 1, charges: [{ kind: "security", name: "Security", amountKes: 500 }] }).charges, [{ kind: "security", name: "Security", amountCents: 50_000 }]);
  assert.throws(() => unitInput({ code: "B1", rentKes: 1, charges: [{ kind: "service", amountKes: -5 }] }), /B1: Service charge must be zero/);
  assert.throws(() => unitInput({ code: "KIL-B5" }), /type the monthly rent/);
  assert.throws(() => unitInput({ code: "KIL-B5", rentKes: 1, status: "occupied" }), /Let it afterwards/);
});

test("clashes: existing codes, repeats, and accounts M-Pesa would confuse", () => {
  const taken = { codes: new Set(["KIL-B1"]), keysForLandlord: new Map([["KILB2", "KIL-B2"]]) };
  assert.deepEqual(clashes([{ code: "KIL-B1" }, { code: "KILB2" }, { code: "KIL-B3" }, { code: "KIL-B3" }, { code: "KILB3" }], taken), [
    "KIL-B1 already exists",
    "KILB2 would take M-Pesa payments meant for KIL-B2 (same paybill)",
    "KIL-B3 is in the list twice",
    "KILB3 and KIL-B3 are the same M-Pesa account",
  ]);
  assert.deepEqual(clashes([{ code: "KIL-B9" }], taken), []);
});
