import { test } from "node:test";
import assert from "node:assert/strict";
import { buildStatement } from "../src/domain/statement";
import { isEmail, monthName, statementEmail } from "../src/domain/statementEmail";
import { mockEmail, NO_EMAIL } from "../src/email";

const s = buildStatement({
  landlord: { id: "l1", name: "Baraka Estates", residency: "resident", mriWithholding: false,
    commission: { rateBps: 1000, basis: "rent_collected", flatMonthlyCents: 0, vatBps: 0, effectiveFrom: "2026-01", placeholder: false } },
  period: "2026-11",
  units: [{ code: "SC-101", use: "residential", tenantName: "Jane Tenant", balanceCents: 200_000 }],
  billed: [{ unitId: "SC-101", account: "rent", amountCents: 700_000 }],
  collected: [{ unitId: "SC-101", account: "rent", amountCents: 500_000 }],
  expenses: [],
});

test("statement email: subject, totals, no tenant names", () => {
  const e = statementEmail(s, 1, "Mwangaza Agency");
  assert.equal(e.subject, "Mwangaza Agency: rent statement for November 2026");
  assert.match(e.text, /Dear Baraka Estates,/);
  assert.match(e.text, /Rent collected\s+KES 5,000/);
  assert.match(e.text, /Net due to you\s+KES 4,500/);
  assert.doesNotMatch(e.text, /Jane Tenant|SC-101/);
  assert.doesNotMatch(e.text, /Water collected/); // zero lines are left out
});

test("statement email: a revised version says so", () => {
  const e = statementEmail(s, 2, "Mwangaza Agency");
  assert.match(e.subject, /revised, version 2/);
  assert.match(e.text, /replaces the earlier version/);
});

test("email checks and providers", async () => {
  assert.ok(isEmail("landlord@example.com"));
  for (const bad of ["", "a@b", "no at.com", "a b@c.com", null]) assert.ok(!isEmail(bad), String(bad));
  assert.equal(monthName("2027-01"), "January 2027");
  assert.match((await mockEmail.send({ to: "x@example.com", subject: "s", text: "t" })).id, /^MOCK-MAIL-/);
  await assert.rejects(mockEmail.send({ to: "nope", subject: "s", text: "t" }));
  await assert.rejects(NO_EMAIL.send({ to: "x@example.com", subject: "s", text: "t" }), /no email provider/);
});
