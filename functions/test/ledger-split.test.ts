import { test } from "node:test";
import assert from "node:assert/strict";
import { splitPayment } from "../src/domain/ledger";
import type { LedgerEntry } from "../src/domain/types";

const e = (account: LedgerEntry["account"], amountCents: number, period: string, effectiveAt = `${period}-01`): LedgerEntry => ({
  id: `${account}${period}${amountCents}`, leaseId: "L", unitId: "U", landlordId: "LL", type: amountCents > 0 ? "invoice" : "payment",
  account, amountCents, period, effectiveAt,
});

test("deposit is paid first, then the oldest bills, the rest is rent in advance", () => {
  const ledger = [e("deposit", 700_000, "2026-12", "2026-12-17"), e("rent", 338_700, "2026-12", "2026-12-17")];
  assert.deepEqual(splitPayment(ledger, 500_000), [{ account: "deposit", amountCents: 500_000 }]);
  assert.deepEqual(splitPayment(ledger, 1_100_000), [
    { account: "deposit", amountCents: 700_000 }, { account: "rent", amountCents: 400_000 },
  ]);
});

test("older water bill is paid before newer rent", () => {
  const ledger = [e("rent", 800_000, "2026-11"), e("rent", -800_000, "2026-11", "2026-11-05"), e("water", 120_000, "2026-11", "2026-12-01"), e("rent", 800_000, "2026-12")];
  assert.deepEqual(splitPayment(ledger, 500_000), [{ account: "water", amountCents: 120_000 }, { account: "rent", amountCents: 380_000 }]);
});

test("nothing owed: all rent", () => {
  assert.deepEqual(splitPayment([], 100), [{ account: "rent", amountCents: 100 }]);
});
