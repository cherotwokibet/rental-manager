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
  assert.equal(t, "Hello Grace, new bill for SC-309: Rent January 2027 KES 8,000. Due 5 Jan. Total to pay KES 8,000. Pay via M-Pesa Paybill 600100, account SC-309.");
});

test("bill covered by credit says nothing to pay", () => {
  const lines = [{ description: "Rent 2027-01", amountCents: 650_000 }];
  const base = { firstName: "Nekesa", unitCode: "SC-410", dueDate: "5 Jan", paybill: "600100", lines };
  assert.equal(billText({ ...base, balanceAfterCents: 0 }), "Hello Nekesa, new bill for SC-410: Rent January 2027 KES 6,500. Due 5 Jan. Your credit covers it, nothing to pay.");
  assert.match(billText({ ...base, balanceAfterCents: -120_000 }), /nothing to pay\. You are still KES 1,200 ahead\.$/);
  assert.doesNotMatch(billText({ ...base, balanceAfterCents: -1 }), /Paybill/);
});

test("notice carries the building name", () => {
  assert.equal(noticeText("Sunrise Court", " Water off Tuesday 9am-1pm. "), "Sunrise Court: Water off Tuesday 9am-1pm.");
});

test("a bill SMS to someone who left says the tenancy number to pay to, and that a wrong bill is cancelled", () => {
  const text = billText({
    firstName: "Faith", unitCode: "SC-203", dueDate: "26 Dec", balanceAfterCents: 120_000, paybill: "600100", account: "SC-203-L1", corrects: true,
    lines: [{ description: "Water December 2026: 8 units", amountCents: 120_000 }],
  });
  assert.match(text, /account SC-203-L1/i);
  assert.match(text, /your last bill was wrong and is cancelled/);
});

test("a bill SMS has no raw dates in it", () => {
  const text = billText({
    firstName: "Faith", unitCode: "SC-103", dueDate: "24 Dec", balanceAfterCents: 880_600, paybill: "600100",
    lines: [{ description: "Deposit", amountCents: 700_000 }, { description: "Rent 2026-12 from 2026-12-24 (part month)", amountCents: 180_600 }],
  });
  assert.match(text, /Rent December 2026 from 24 Dec \(part month\) KES 1,806/);
  assert.doesNotMatch(text, /\d{4}-\d{2}/);
});
