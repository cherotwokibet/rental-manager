import { test } from "node:test";
import assert from "node:assert/strict";
import { daysToEnd, moveInLines, nextPeriod, normalisePhone, proratedRentCents, validateLease } from "../src/domain/lease";

test("phone numbers", () => {
  assert.equal(normalisePhone("0712 345 678"), "254712345678");
  assert.equal(normalisePhone("+254 712-345-678"), "254712345678");
  assert.equal(normalisePhone("0110345678"), "254110345678");
  assert.equal(normalisePhone("712345678"), "254712345678");
  assert.equal(normalisePhone("0201234567"), null, "landline");
  assert.equal(normalisePhone("12345"), null);
});

test("first month is prorated from the start date", () => {
  assert.equal(proratedRentCents(1_000_000, "2026-12-01"), 1_000_000);
  assert.equal(proratedRentCents(1_000_000, "2026-12-17"), 483_900); // 15 of 31 days, to the shilling
  assert.equal(proratedRentCents(900_000, "2027-02-15"), 450_000); // 14 of 28
  assert.equal(nextPeriod("2026-12-17"), "2027-01");
});

test("move-in bill: deposit then part-month rent", () => {
  const lines = moveInLines({ tenantName: "A", phone: "0712345678", rentCents: 1_000_000, depositCents: 1_000_000, startDate: "2026-12-17" });
  assert.deepEqual(lines.map((l) => [l.account, l.amountCents]), [["deposit", 1_000_000], ["rent", 483_900]]);
  assert.match(lines[1].description, /part month/);
  assert.equal(moveInLines({ tenantName: "A", phone: "0712345678", rentCents: 5, depositCents: 0, startDate: "2026-12-01" }).length, 1);
});

test("lease input is checked", () => {
  const ok = { tenantName: "Jane", phone: "0712345678", rentCents: 800_000, depositCents: 0, startDate: "2026-12-10" };
  assert.deepEqual(validateLease(ok), []);
  assert.equal(validateLease({ ...ok, phone: "020" }).length, 1);
  assert.equal(validateLease({ ...ok, rentCents: 0 }).length, 1);
  assert.equal(validateLease({ ...ok, endDate: "2026-12-01" }).length, 1);
  assert.equal(validateLease({ ...ok, tenantName: " " }).length, 1);
  assert.equal(daysToEnd("2027-01-07", "2026-12-08"), 30);
  assert.equal(daysToEnd(null, "2026-12-08"), null);
});
