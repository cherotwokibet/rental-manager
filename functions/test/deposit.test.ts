import { test } from "node:test";
import assert from "node:assert/strict";
import { damageItems, depositHeld, settle, settlementText, validateItems } from "../src/domain/deposit";
import { nextDueDate } from "../src/damage";
import type { LedgerEntry } from "../src/domain/types";

let n = 0;
const e = (account: LedgerEntry["account"], amountCents: number, period: string, type: LedgerEntry["type"] = amountCents > 0 ? "invoice" : "payment"): LedgerEntry =>
  ({ id: `e${n++}`, leaseId: "L", unitId: "U", landlordId: "X", type, account, amountCents, period, effectiveAt: `${period}-05T00:00:00Z` });

test("deposit held: billed deposit minus what is unpaid; sheet value for imported leases", () => {
  assert.equal(depositHeld([e("deposit", 1_000_000, "2026-10"), e("deposit", -600_000, "2026-10")], 0), 600_000);
  assert.equal(depositHeld([e("deposit", 1_000_000, "2026-10"), e("deposit", -1_000_000, "2026-10")], 0), 1_000_000);
  assert.equal(depositHeld([e("rent", 700_000, "2026-11")], 500_000), 500_000);
});

test("damage comes off the deposit, the rest is refunded; unpaid rent only when chosen", () => {
  const ledger = [e("deposit", 1_000_000, "2026-10"), e("deposit", -1_000_000, "2026-10"), e("rent", 700_000, "2026-12")];
  const items = damageItems([{ description: "Broken window", amountKes: 2500 }, { description: "Door lock", amountKes: 1500 }]);
  const a = settle(ledger, 1_000_000, items, false);
  assert.equal(a.damageCents, 400_000);
  assert.equal(a.refundCents, 600_000);
  assert.deepEqual(a.applied, [{ account: "damage", amountCents: 400_000 }]);
  assert.equal(a.stillOwedCents, 700_000, "December rent still owed");
  const b = settle(ledger, 1_000_000, items, true);
  assert.deepEqual(b.applied, [{ account: "damage", amountCents: 400_000 }, { account: "rent", amountCents: 600_000 }]);
  assert.equal(b.refundCents, 0);
  assert.equal(b.stillOwedCents, 100_000);
});

test("unpaid damage billed while living there is settled too; damage above the deposit stays owed", () => {
  const ledger = [e("damage", 300_000, "2026-11")];
  const s = settle(ledger, 500_000, damageItems([{ description: "Wall", amountKes: 4000 }]), false);
  assert.equal(s.damageCents, 700_000);
  assert.equal(s.appliedCents, 500_000);
  assert.equal(s.refundCents, 0);
  assert.equal(s.stillOwedCents, 200_000);
  assert.match(settlementText({ firstName: "Jane", unitCode: "SC-101", s }), /Refund to you: KES 0\. Still owed: KES 2,000/);
});

test("item checks and due dates", () => {
  assert.deepEqual(validateItems([], true), []);
  assert.match(validateItems([], false)[0], /at least one/);
  assert.match(validateItems(damageItems([{ description: "", amountKes: 10 }]), false)[0], /what was damaged/);
  assert.match(validateItems(damageItems([{ description: "x", amountKes: -1 }]), false)[0], /cost in shillings/);
  assert.equal(nextDueDate("2026-12-03", 5), "2026-12-05");
  assert.equal(nextDueDate("2026-12-08", 5), "2027-01-05");
});

test("money paid ahead comes back with the deposit, after it has covered what is owed", () => {
  const ahead = [e("deposit", 1_000_000, "2026-10"), e("deposit", -1_000_000, "2026-10"), e("rent", 1_000_000, "2026-10"), e("rent", -2_000_000, "2026-10")];
  const a = settle(ahead, 1_000_000, [], false);
  assert.equal(a.creditCents, 1_000_000);
  assert.equal(a.refundCents, 2_000_000);
  assert.match(settlementText({ firstName: "Jane", unitCode: "A-1", s: a }), /Deposit KES 10,000, money you had paid ahead KES 10,000\. Refund to you: KES 20,000\./);

  // KES 1,500 of water and KES 2,000 of damage come out of the credit, not the deposit.
  const b = settle([...ahead, e("water", 150_000, "2026-11")], 1_000_000, damageItems([{ description: "Lock", amountKes: 2000 }]), false);
  assert.equal(b.appliedCents, 0);
  assert.equal(b.creditRefundCents, 650_000);
  assert.equal(b.refundCents, 1_650_000);
  assert.equal(b.stillOwedCents, 0);
  assert.deepEqual(b.creditMoves, [
    { account: "rent", amountCents: -1_000_000 }, { account: "damage", amountCents: 200_000 }, { account: "water", amountCents: 150_000 },
  ]);
  assert.match(settlementText({ firstName: "Jane", unitCode: "A-1", s: b }), /damage KES 2,000, unpaid rent and bills KES 1,500\. Refund to you: KES 16,500/);
});
