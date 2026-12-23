import { test } from "node:test";
import assert from "node:assert/strict";
import { ClosedStatement, countedTwice, openMonth, PaymentRow, pickPayments } from "../src/domain/statementCarry";

const pay = (id: string, period: string, over: Partial<PaymentRow> = {}): PaymentRow => ({
  id, unitId: "A-1", period, createdAt: `${period}-05T08:00:00.000Z`, reversed: false,
  collected: [{ account: "rent", amountCents: 100_000 }], ...over,
});
const oct: ClosedStatement = { period: "2026-10", generatedAt: "2026-11-02T08:00:00.000Z", countedPaymentIds: ["P1"], carriedItems: [] };
const ids = (r: ReturnType<typeof pickPayments>) => ({
  own: r.own.map((p) => p.id), carried: r.carried.map((c) => `${c.item.kind}:${c.item.paymentId}:${c.item.amountCents}`), leftOut: r.leftOut,
});

test("open months count their own payments, never reversed ones", () => {
  assert.deepEqual(ids(pickPayments("2026-11", [pay("P2", "2026-11"), pay("P3", "2026-11", { reversed: true })], [])),
    { own: ["P2"], carried: [], leftOut: [] });
});

test("a payment recorded for a closed month goes on the first open one, once", () => {
  const rows = [pay("P1", "2026-10"), pay("LATE", "2026-10"), pay("P2", "2026-11")];
  assert.deepEqual(ids(pickPayments("2026-11", rows, [oct])), { own: ["P2"], carried: ["late:LATE:100000"], leftOut: [] });
  // Not on December as well while November is still open to be made...
  assert.equal(pickPayments("2026-12", rows, [{ ...oct, countedPaymentIds: ["P1"] }]).carried.length, 0);
  // ...nor after November counted it.
  const nov: ClosedStatement = { period: "2026-11", generatedAt: "2026-12-02T08:00:00.000Z", countedPaymentIds: ["P2"], carriedItems: [{ paymentId: "LATE", kind: "late" }] };
  assert.equal(pickPayments("2026-12", rows, [oct, nov]).carried.length, 0);
  // October reopened: it leaves out what November already paid the landlord.
  assert.deepEqual(ids(pickPayments("2026-10", rows, [nov])), { own: ["P1"], carried: [], leftOut: ["LATE"] });
});

test("a payment reversed after its month closed is taken back on the next one, once", () => {
  const rows = [pay("P1", "2026-10", { reversed: true })];
  assert.deepEqual(ids(pickPayments("2026-11", rows, [oct])).carried, ["reversed:P1:-100000"]);
  const nov: ClosedStatement = { period: "2026-11", generatedAt: "2026-12-02T08:00:00.000Z", countedPaymentIds: [], carriedItems: [{ paymentId: "P1", kind: "reversed" }] };
  assert.equal(pickPayments("2026-12", rows, [oct, nov]).carried.length, 0);
  // Reversed before the month closed: it was never counted, so there is nothing to take back.
  assert.equal(pickPayments("2026-11", [pay("P9", "2026-10", { reversed: true })], [oct]).carried.length, 0);
});

test("statements from before payments were listed: whatever was recorded by then was counted", () => {
  const old: ClosedStatement = { period: "2026-10", generatedAt: "2026-11-02T08:00:00.000Z" };
  const rows = [pay("P1", "2026-10"), pay("LATE", "2026-10", { createdAt: "2026-11-20T08:00:00.000Z" })];
  assert.deepEqual(ids(pickPayments("2026-11", rows, [old])).carried, ["late:LATE:100000"]);
});

test("a draft that would count a payment twice is caught at approval", () => {
  const nov: ClosedStatement = { period: "2026-11", generatedAt: "x", countedPaymentIds: ["P2"], carriedItems: [{ paymentId: "LATE", kind: "late" }] };
  assert.deepEqual(countedTwice(nov, [{ ...oct, countedPaymentIds: ["P1", "LATE"] }]), ["LATE"]);
  assert.deepEqual(countedTwice(nov, [oct]), []);
  assert.deepEqual(countedTwice({ ...oct, countedPaymentIds: ["P1", "LATE"] }, [nov]), ["LATE"]);
});

test("the first open month", () => {
  assert.equal(openMonth("2026-11", new Set(["2026-11", "2026-12"])), "2027-01");
  assert.equal(openMonth("2026-11", new Set(["2026-12"])), "2026-11");
});
