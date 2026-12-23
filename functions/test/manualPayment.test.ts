import { test } from "node:test";
import assert from "node:assert/strict";
import { checkManualPayment } from "../src/domain/manualPayment";

const today = "2026-12-23";
const ok = { unitId: "A-1", amountKes: 1500.5, method: "bank" as const, reference: " FT123 ", paidOn: "2026-12-20" };

test("a bank payment keeps its reference", () => {
  const p = checkManualPayment(ok, today);
  assert.equal(p.amountCents, 150_050);
  assert.equal(p.reference, "FT123");
});

test("what the office must fix before it is saved", () => {
  const bad = (over: object, msg: RegExp) => assert.throws(() => checkManualPayment({ ...ok, ...over }, today), msg);
  bad({ amountKes: 0 }, /amount/);
  bad({ amountKes: Number.NaN }, /amount/);
  bad({ amountKes: 20_000_000 }, /too large/);
  bad({ reference: "" }, /bank reference/);
  bad({ paidOn: "2026-12-24" }, /future/);
  bad({ paidOn: "2024-12-24" }, /over a year/);
  bad({ paidOn: "yesterday" }, /day it was paid/);
  bad({ method: "mpesa", reference: "ABC" }, /M-Pesa code/);
  bad({ method: "cheque" }, /How was it paid/);
});

test("cash needs no reference; an M-Pesa code is tidied", () => {
  assert.equal(checkManualPayment({ ...ok, method: "cash", reference: null }, today).reference, null);
  assert.equal(checkManualPayment({ ...ok, method: "mpesa", reference: "tla0000001" }, today).reference, "TLA0000001");
});
