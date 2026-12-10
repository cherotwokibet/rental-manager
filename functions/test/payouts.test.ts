import { test } from "node:test";
import assert from "node:assert/strict";
import {
  advancesDue, ExpenseError, nextStatus, PayoutError, previousPeriod, recoverAdvances, recurringFor, validateAdvance, validateExpense,
} from "../src/domain/payouts";
import { buildStatement } from "../src/domain/statement";
import { monthChecks } from "../src/domain/checks";

test("an expense is checked and turned into cents", () => {
  const e = validateExpense({ propertyId: "p1", category: "Security", description: " Night guard ", amountKes: 15000.5, period: "2026-12" });
  assert.equal(e.amountCents, 1_500_050);
  assert.equal(e.description, "Night guard");
  assert.equal(e.unitId, null);
  assert.throws(() => validateExpense({ propertyId: "p1", category: "Bribes", description: "x y z", amountKes: 1, period: "2026-12" }), ExpenseError);
  assert.throws(() => validateExpense({ propertyId: "p1", category: "Security", description: "Guard", amountKes: 0, period: "2026-12" }), /above zero/);
  assert.throws(() => validateExpense({ propertyId: "p1", category: "Security", description: "Guard", amountKes: 10, period: "Dec" }), /YYYY-MM/);
});

test("monthly expenses apply from their first month until stopped", () => {
  const rows = [
    { id: "a", description: "Caretaker wage", amountCents: 1_200_000, startPeriod: "2026-10", endPeriod: null },
    { id: "b", description: "Old guard", amountCents: 500_000, startPeriod: "2026-01", endPeriod: "2026-11" },
    { id: "c", description: "Future", amountCents: 100, startPeriod: "2027-01", endPeriod: null },
  ];
  assert.deepEqual(recurringFor("2026-12", rows).map((r) => r.description), ["Caretaker wage (monthly)"]);
  assert.equal(recurringFor("2026-11", rows).length, 2);
  assert.equal(previousPeriod("2027-01"), "2026-12");
});

test("advances are recovered oldest first, never pushing the payout below zero", () => {
  const due = advancesDue("2026-12", [
    { id: "a1", description: "Roof", amountCents: 10_000_000, installmentCents: 2_500_000, startPeriod: "2026-10", recoveries: { "2026-10": 2_500_000, "2026-11": 2_500_000 }, status: "active" },
    { id: "a2", description: "Tank", amountCents: 1_000_000, installmentCents: 1_000_000, startPeriod: "2026-12", recoveries: {}, status: "active" },
    { id: "a3", description: "Later", amountCents: 1_000_000, installmentCents: 1_000_000, startPeriod: "2027-02", recoveries: {}, status: "active" },
    { id: "a4", description: "Cancelled", amountCents: 1_000_000, installmentCents: 1_000_000, startPeriod: "2026-01", recoveries: {}, status: "cancelled" },
  ]);
  assert.deepEqual(due.map((d) => [d.id, d.remainingCents]), [["a1", 5_000_000], ["a2", 1_000_000]]);
  const r = recoverAdvances(3_000_000, due);
  assert.deepEqual(r.items.map((i) => i.amountCents), [2_500_000, 500_000]);
  assert.equal(r.items[1].remainingAfterCents, 500_000);
  assert.equal(recoverAdvances(-100, due).totalCents, 0);
  // Re-approving the same month does not count that month twice.
  const again = advancesDue("2026-11", [{ id: "a1", description: "Roof", amountCents: 10_000_000, installmentCents: 2_500_000, startPeriod: "2026-10", recoveries: { "2026-10": 2_500_000, "2026-11": 2_500_000 }, status: "active" }]);
  assert.equal(again[0].remainingCents, 7_500_000);
  assert.throws(() => validateAdvance({ landlordId: "l", description: "Roof", amountKes: 100, installmentKes: 200, startPeriod: "2026-12" }), /more than the advance/);
});

test("statement deducts the advance after everything else and shows what is left", () => {
  const s = buildStatement({
    landlord: { id: "l", name: "L", commission: { rateBps: 1000, basis: "rent_collected", flatMonthlyCents: 0, vatBps: 0, effectiveFrom: "2026-01", placeholder: false }, residency: "resident", mriWithholding: false },
    period: "2026-12",
    units: [{ code: "U1", use: "residential", tenantName: "T", balanceCents: 0 }],
    billed: [{ unitId: "U1", account: "rent", amountCents: 2_000_000 }],
    collected: [{ unitId: "U1", account: "rent", amountCents: 2_000_000 }],
    expenses: [{ description: "Guard (monthly)", amountCents: 300_000 }],
    advances: [{ id: "a1", description: "Roof", remainingCents: 5_000_000, installmentCents: 2_500_000 }],
  });
  // 20,000 - 2,000 commission - 3,000 expense = 15,000 available; instalment 25,000 is capped.
  assert.equal(s.totals.advanceRecoveredCents, 1_500_000);
  assert.equal(s.totals.netPayoutCents, 0);
  assert.equal(s.advanceItems[0].remainingAfterCents, 3_500_000);
  assert.ok(s.warnings.some((w) => w.includes("advance")));
});

test("payout steps: check, approve (admin only), pay; reopen before paid only", () => {
  assert.equal(nextStatus("draft", "check", "accounts"), "checked");
  assert.throws(() => nextStatus("checked", "approve", "accounts"), PayoutError);
  assert.equal(nextStatus("checked", "approve", "admin"), "approved");
  assert.throws(() => nextStatus("draft", "approve", "admin"), /Check the statement/);
  assert.throws(() => nextStatus("checked", "pay", "admin"), /Approve/);
  assert.equal(nextStatus("approved", "pay", "accounts"), "paid");
  assert.equal(nextStatus("approved", "reopen", "admin"), "draft");
  assert.throws(() => nextStatus("paid", "reopen", "admin"), /already paid/);
});

test("month-end checks find unbilled leases, unmatched money, missing commission and unfinished payouts", () => {
  const checks = monthChecks({
    period: "2026-12", today: "2026-12-12",
    leases: [
      { leaseId: "L1", unitId: "U1", rentCents: 1_000_000, billFrom: null, tenantName: "Ann", hasPhone: true },
      { leaseId: "L2", unitId: "U2", rentCents: 1_000_000, billFrom: null, tenantName: "Ben", hasPhone: false },
      { leaseId: "L3", unitId: "U3", rentCents: 1_000_000, billFrom: "2027-01", tenantName: "New", hasPhone: true },
    ],
    invoicedLeaseIds: ["L1"],
    openInbox: [{ id: "QX1", amountCents: 500_000, account: "B 4", receivedAt: "2026-12-05T10:00:00Z" }],
    landlords: [{ id: "a", name: "Agreed", commission: "agreed" }, { id: "b", name: "Placeholder", commission: "placeholder" }],
    lastMonth: [{ landlordId: "a", hasStatement: true, payout: "paid" }, { landlordId: "b", hasStatement: true, payout: "checked" }],
    vacant: [{ unitId: "V1", since: "2026-11-01", advertised: false }, { unitId: "V2", since: "2026-12-10", advertised: false }],
    failedMessages: [{ id: "m", unitId: "U1", kind: "receipt", at: "2026-12-01T00:00:00Z" }],
  });
  const by = Object.fromEntries(checks.map((c) => [c.id, c]));
  assert.deepEqual(by["no-invoice"].items.map((i) => i.label), ["U2"]);
  assert.equal(by["unmatched"].items.length, 1);
  assert.deepEqual(by["commission"].items.map((i) => i.label), ["Placeholder"]);
  assert.equal(by["payouts"].severity, "fix");
  assert.equal(by["payouts"].items[0].detail, "Checked, waiting for approval");
  assert.deepEqual(by["no-phone"].items.map((i) => i.label), ["U2"]);
  assert.deepEqual(by["not-advertised"].items.map((i) => i.label), ["V1"]);
  assert.equal(by["sms-failed"].items.length, 1);
  // On the 1st, bills may not be out yet: no "no bill" check.
  assert.ok(!monthChecks({ ...{ period: "2026-12", today: "2026-12-01", leases: [], invoicedLeaseIds: [], openInbox: [], landlords: [], lastMonth: [], vacant: [], failedMessages: [] } }).some((c) => c.id === "no-invoice"));
});
