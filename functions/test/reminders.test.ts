import { test } from "node:test";
import assert from "node:assert/strict";
import { firstName, nairobiDate, reminderDue, reminderText } from "../src/domain/reminders";

test("D-3, D+1, D+5 around a due day of the 5th", () => {
  assert.deepEqual(reminderDue("2026-12-02", 5), { kind: "due_soon", period: "2026-12" });
  assert.deepEqual(reminderDue("2026-12-06", 5), { kind: "overdue_1", period: "2026-12" });
  assert.deepEqual(reminderDue("2026-12-10", 5), { kind: "overdue_5", period: "2026-12" });
  assert.equal(reminderDue("2026-12-05", 5), null);
  assert.equal(reminderDue("2026-12-20", 5), null);
});

test("D-3 crosses a month boundary for a due day of the 1st", () => {
  assert.deepEqual(reminderDue("2026-11-28", 1), { kind: "due_soon", period: "2026-12" });
});

test("Nairobi date of a late-evening UTC instant", () => {
  assert.equal(nairobiDate(new Date("2026-12-01T22:00:00Z")), "2026-12-02");
});

test("first names from messy cells", () => {
  assert.equal(firstName("BETSY CHEPKOECH/GLADYS CHEPKEMOI"), "Betsy");
  assert.equal(firstName("Caren Rotich(WINNIE CHEROTICH)"), "Caren");
  assert.equal(firstName(null), "tenant");
});

test("reminder text names the unit, balance and paybill", () => {
  const t = reminderText("overdue_1", { tenantFirstName: "Betsy", unitCode: "KP-A4", balanceCents: 950_000, paybill: "600000", dueDate: "5 Dec" });
  assert.match(t, /KP-A4/);
  assert.match(t, /KES 9,500/);
  assert.match(t, /Paybill 600000, account KP-A4/);
});

test("reminder carries the late-fee warning when given", () => {
  const t = reminderText("due_soon", { tenantFirstName: "Betsy", unitCode: "KP-A4", balanceCents: 950_000, paybill: "600000", dueDate: "5 Dec",
    lateFee: "A late fee of 10% of unpaid rent is added if rent is still unpaid on 8 Dec." });
  assert.match(t, /due on 5 Dec\..*Paybill 600000.* A late fee of 10% of unpaid rent is added if rent is still unpaid on 8 Dec\.$/);
});
