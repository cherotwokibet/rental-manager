import { test } from "node:test";
import assert from "node:assert/strict";
import { billText, noticeText, receiptText, shortDate } from "../src/domain/alerts";

test("receipt says what was paid and what is left", () => {
  const t = receiptText({ firstName: "Grace", unitCode: "SC-309", amountCents: 900_000, receipt: "SIMMOVEIN1", paidOn: "8 Dec", balanceAfterCents: 519_400 });
  assert.match(t, /received KES 9,000 for SC-309 on 8 Dec \(M-Pesa SIMMOVEIN1\)/);
  assert.match(t, /Balance now KES 5,194/);
  assert.match(receiptText({ firstName: "G", unitCode: "U", amountCents: 1, receipt: null, paidOn: "x", balanceAfterCents: -50_000 }), /500 ahead/);
  assert.match(receiptText({ firstName: "G", unitCode: "U", amountCents: 1, receipt: null, paidOn: "x", balanceAfterCents: 0 }), /fully paid up/);
});

test("bill lists the lines and how to pay", () => {
  const t = billText({
    firstName: "Grace", unitCode: "SC-309", dueDate: shortDate("2027-01-05"), balanceAfterCents: 800_000, paybill: "600100",
    lines: [{ description: "Rent 2027-01", amountCents: 800_000 }],
  });
  assert.equal(t, "Hello Grace, new bill for SC-309: Rent 2027-01 KES 8,000. Due 5 Jan. Total to pay KES 8,000. Pay via M-Pesa Paybill 600100, account SC-309.");
});

test("notice carries the building name", () => {
  assert.equal(noticeText("Sunrise Court", " Water off Tuesday 9am-1pm. "), "Sunrise Court: Water off Tuesday 9am-1pm.");
});
