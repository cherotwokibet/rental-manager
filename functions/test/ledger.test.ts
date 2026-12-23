import { test } from "node:test";
import assert from "node:assert/strict";
import { ageing, allocate, invoiceEntries, paymentEntry, project, reversalOf, toCents } from "../src/domain/ledger";
import type { LedgerEntry } from "../src/domain/types";

let n = 0;
const e = (p: Partial<LedgerEntry>): LedgerEntry => ({
  id: `e${n++}`, leaseId: "L", unitId: "KP-7", landlordId: "kcb", type: "invoice", account: "rent",
  amountCents: 0, period: "2026-11", effectiveAt: "2026-11-01", ...p,
});

test("toCents rounds and treats blanks as zero", () => {
  assert.equal(toCents(10000), 1_000_000);
  assert.equal(toCents(0.1 + 0.2), 30);
  assert.equal(toCents(null), 0);
});

test("balance = opening + rent - paid, matches the sheet (KP-7: 5000 + 10000 - 5000 = 10000)", () => {
  const p = project([
    e({ type: "opening_balance", amountCents: toCents(5000), period: "2026-10" }),
    e({ type: "invoice", amountCents: toCents(10000) }),
    e({ type: "payment", amountCents: -toCents(5000), effectiveAt: "2026-11-08" }),
  ]);
  assert.equal(p.totalCents, toCents(10000));
  assert.equal(p.oldestUnpaidPeriod, "2026-11"); // FIFO: payment cleared October first
  assert.equal(p.lastPaymentAt, "2026-11-08");
});

test("overpayment becomes credit (KP-10: 0 + 10000 - 20000 = -10000)", () => {
  const p = project([e({ amountCents: toCents(10000) }), e({ type: "payment", amountCents: -toCents(20000) })]);
  assert.equal(p.totalCents, -toCents(10000));
  assert.equal(p.oldestUnpaidPeriod, null);
  assert.equal(ageing(p, "2026-12-08"), "credit");
});

test("water is tracked separately from rent", () => {
  const p = project([
    e({ amountCents: toCents(5500) }), e({ account: "water", amountCents: toCents(350) }),
    e({ type: "payment", amountCents: -toCents(5500) }),
  ]);
  assert.equal(p.byAccount.rent, 0);
  assert.equal(p.byAccount.water, toCents(350));
});

test("FIFO allocation and ageing", () => {
  const entries = [
    e({ amountCents: 100, period: "2026-09" }), e({ amountCents: 100, period: "2026-10" }),
    e({ amountCents: 100, period: "2026-11" }), e({ type: "payment", amountCents: -150 }),
  ];
  const unpaid = allocate(entries).get("rent")!;
  assert.deepEqual(unpaid, [{ period: "2026-10", unpaidCents: 50 }, { period: "2026-11", unpaidCents: 100 }]);
  assert.equal(ageing(project(entries), "2026-12-08"), "60+"); // 1 Oct -> 8 Dec = 68 days
  assert.equal(ageing(project(entries), "2026-11-20"), "31-60");
});

test("a move-in bill is late only after its own due date, not that month's usual day", () => {
  const movein = invoiceEntries({
    id: "KS-7-L2-movein", leaseId: "L", unitId: "KS-7", landlordId: "l", period: "2026-12", issuedAt: "2026-12-22T21:05:00.000Z",
    dueDate: "2026-12-23", source: "manual", totalCents: 2_580_600,
    lines: [{ account: "rent", amountCents: 580_600, description: "" }, { account: "deposit", amountCents: 2_000_000, description: "" }],
  }).map((x, i) => ({ id: `m${i}`, ...x }));
  const p = project(movein);
  assert.equal(p.oldestUnpaidDue, "2026-12-23");
  assert.equal(ageing(p, "2026-12-23"), "current");
  assert.equal(ageing(p, "2026-12-24"), "1-30");
  // An older balance with no bill behind it still counts from its own month.
  const older = project([...movein, e({ type: "opening_balance", amountCents: 100, period: "2026-10" })]);
  assert.deepEqual([older.oldestUnpaidPeriod, older.oldestUnpaidDue], ["2026-10", null]);
  // Paid off: the next unpaid bill's date takes over, then none.
  const next = e({ amountCents: 2_000_000, period: "2027-01", dueDate: "2027-01-10" });
  const paid = [...movein, next, e({ type: "payment", amountCents: -580_600 }), e({ type: "payment", account: "deposit", amountCents: -2_000_000 })];
  assert.equal(project(paid).oldestUnpaidDue, "2027-01-10");
  assert.equal(project([...paid, e({ type: "payment", amountCents: -2_000_000 })]).oldestUnpaidDue, null);
});

test("invoice lines must add up; payments must be positive", () => {
  assert.throws(() => invoiceEntries({
    id: "i", leaseId: "L", unitId: "u", landlordId: "l", period: "2026-11", issuedAt: "x", dueDate: "x",
    source: "import", totalCents: 5, lines: [{ account: "rent", amountCents: 4, description: "" }],
  }));
  assert.throws(() => paymentEntry({
    id: "p", leaseId: "L", unitId: "u", landlordId: "l", amountCents: 0, account: "rent", method: "cash",
    mpesaReceipts: [], period: "2026-11", paidAt: "x", source: "manual", flags: [],
  }));
});

test("reversal cancels exactly and cannot itself be reversed", () => {
  const orig = e({ type: "payment", amountCents: -500 });
  const rev = reversalOf(orig, "wrong unit", "2026-12-01");
  assert.equal(rev.amountCents, 500);
  assert.equal(project([orig, { ...rev, id: "r" }]).totalCents, 0);
  assert.throws(() => reversalOf({ ...rev, id: "r" }, "again", "x"));
});

test("a reversed payment leaves nothing behind but the original charge", () => {
  const base = { leaseId: "L", unitId: "U", landlordId: "X", account: "rent" as const, period: "2026-11" };
  const entries: LedgerEntry[] = [
    { ...base, id: "a", type: "invoice", amountCents: 1_000, period: "2026-10", effectiveAt: "2026-10-01" },
    { ...base, id: "b", type: "payment", amountCents: -1_000, effectiveAt: "2026-11-05" },
    { ...base, id: "c", type: "reversal", amountCents: 1_000, effectiveAt: "2026-11-09", reversesEntryId: "b" },
  ];
  const p = project(entries);
  assert.equal(p.totalCents, 1_000);
  assert.equal(p.lastPaymentAt, null);
  assert.deepEqual(allocate(entries).get("rent"), [{ period: "2026-10", unpaidCents: 1_000 }]);
});
