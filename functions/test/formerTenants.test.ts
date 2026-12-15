import { test } from "node:test";
import assert from "node:assert/strict";
import { formerState, keepUntil, payAccount } from "../src/domain/formerTenants";
import { personalise, checkSmsText } from "../src/domain/tenantInvoice";
import { buildDashboard } from "../src/domain/dashboard";

test("a current tenant pays to the unit code, a former tenant to their own tenancy number", () => {
  assert.equal(payAccount("KIL-B4-L2", "KIL-B4", "active"), "KIL-B4");
  assert.equal(payAccount("KIL-B4-L1", "KIL-B4", "ended"), "KIL-B4-L1");
});

test("records are kept five years after move-out (29 Feb moves to 28 Feb)", () => {
  assert.equal(keepUntil("2026-12-15"), "2031-12-15");
  assert.equal(keepUntil("2028-02-29T00:00:00Z"), "2033-02-28");
});

test("where a former tenancy stands", () => {
  assert.equal(formerState({ balanceCents: 100, depositSettled: true, depositHeldCents: 0 }), "owes");
  assert.equal(formerState({ balanceCents: 0, depositSettled: true, depositHeldCents: 5000, refundStatus: "due" }), "refund_due");
  assert.equal(formerState({ balanceCents: -100, depositSettled: false, depositHeldCents: 5000 }), "deposit_open");
  assert.equal(formerState({ balanceCents: 0, depositSettled: true, depositHeldCents: 5000, refundStatus: "paid" }), "closed");
  assert.equal(formerState({ balanceCents: 0, depositSettled: false, depositHeldCents: 0 }), "closed");
});

test("{account} in an SMS: the tenancy number for a former tenant, else the unit", () => {
  assert.equal(checkSmsText("Pay to {paybill} account {account}"), "Pay to {paybill} account {account}");
  const p = { tenantName: "Grace", unitCode: "KIL-B4", balanceCents: 100_00, paybill: "600100" };
  assert.equal(personalise("{account}", p), "KIL-B4");
  assert.equal(personalise("{account}", { ...p, account: "KIL-B4-L1" }), "KIL-B4-L1");
});

test("dashboard keeps what past tenants owe apart from current arrears", () => {
  const d = buildDashboard({
    period: "2026-12", today: "2026-12-15", billed: [], collected: [], units: [], payouts: [],
    leases: [{ leaseId: "A-L2", unitId: "A", tenantName: "New", balanceCents: 500_00, oldestUnpaidPeriod: "2026-12" }],
    formerBalancesCents: [1200_00, 0, -300_00, 800_00],
  });
  assert.equal(d.arrears.totalCents, 500_00);
  assert.deepEqual(d.formerArrears, { totalCents: 2000_00, tenants: 2 });
});
