import { test } from "node:test";
import assert from "node:assert/strict";
import {
  checkSmsText, describeInvoiceDay, invoiceDue, invoiceEmail, invoiceFor, invoiceSmsText, InvoiceView,
  personalise, smsCount, smsParts, validateInvoiceDay,
} from "../src/domain/tenantInvoice";
import { isMonthlyInvoice, renderInvoicePdf } from "../src/tenantInvoices";

test("invoice on or before the due day bills that month; after it, next month in advance", () => {
  assert.deepEqual(invoiceFor("2026-12-01", 1, 5), { period: "2026-12", dueDate: "2026-12-05" });
  assert.deepEqual(invoiceFor("2026-12-05", 5, 5), { period: "2026-12", dueDate: "2026-12-05" });
  assert.deepEqual(invoiceFor("2026-12-25", 25, 5), { period: "2027-01", dueDate: "2027-01-05" });
});

test("invoice day: only on the landlord's day, default the 1st", () => {
  assert.deepEqual(invoiceDue("2026-12-01", undefined, 5), { period: "2026-12", dueDate: "2026-12-05" });
  assert.equal(invoiceDue("2026-12-02", undefined, 5), null);
  assert.equal(invoiceDue("2026-12-01", 25, 5), null);
  assert.deepEqual(invoiceDue("2026-11-25", 25, 5), { period: "2026-12", dueDate: "2026-12-05" });
});

test("invoice day must be 1 to 28", () => {
  assert.equal(validateInvoiceDay("25"), 25);
  for (const bad of [0, 29, 31, 2.5, "x", null]) assert.throws(() => validateInvoiceDay(bad));
  assert.equal(describeInvoiceDay(25, 5), "Sent on the 25th for the next month's rent, due on the 5th");
  assert.equal(describeInvoiceDay(undefined, 5), "Sent on the 1st for that month's rent, due on the 5th");
});

const view: InvoiceView = {
  invoiceId: "KIL-B4-L1-2027-01", agencyName: "Demo agency", landlordName: "Mary Wanjiku", tenantName: "JOHN otieno",
  unitCode: "KIL-B4", buildingName: "Kilimani Court", period: "2027-01", issuedOn: "2026-12-25", dueDate: "2027-01-05",
  lines: [{ account: "rent", amountCents: 1_500_000, description: "Rent 2027-01" }, { account: "service", amountCents: 30_000, description: "Garbage" }],
  broughtForwardCents: 200_000, totalDueCents: 1_730_000, paybill: "600100",
};

test("invoice SMS: month total, arrears, total due, how to pay", () => {
  const t = invoiceSmsText(view, true);
  assert.match(t, /^Hello John, your January 2027 invoice for KIL-B4: KES 15,300 plus KES 2,000 unpaid before\. Total due KES 17,300 by 5 Jan\./);
  assert.match(t, /Paybill 600100, account KIL-B4\. Invoice PDF sent to your email\.$/);
  assert.ok(smsParts(t) <= 2);
  const fee = invoiceSmsText({ ...view, lateFee: "A late fee of 10% of unpaid rent is added if rent is still unpaid on 8 Jan." }, false);
  assert.match(fee, /account KIL-B4\. A late fee of 10% of unpaid rent is added if rent is still unpaid on 8 Jan\.$/);
  assert.ok(smsParts(fee) <= 3);
  const covered = invoiceSmsText({ ...view, broughtForwardCents: -2_000_000, totalDueCents: -470_000 }, false);
  assert.match(covered, /less your credit of KES 20,000\. Your credit covers it, nothing to pay\.$/);
});

test("invoice email lists the lines and the total", () => {
  const e = invoiceEmail(view);
  assert.equal(e.subject, "January 2027 invoice for KIL-B4 (Demo agency)");
  assert.match(e.text, /Unpaid from before\s+KES 2,000/);
  assert.match(e.text, /Total due\s+KES 17,300/);
  assert.match(e.text, /Paybill 600100, account number KIL-B4/);
});

test("invoice PDF renders", async () => {
  const pdf = await renderInvoicePdf(view);
  assert.equal(pdf.subarray(0, 5).toString(), "%PDF-");
  assert.ok(pdf.length > 1000);
});

test("only {leaseId}-{period} is a monthly invoice", () => {
  assert.ok(isMonthlyInvoice("KIL-B4-L1-2026-12", "KIL-B4-L1", "2026-12"));
  assert.ok(!isMonthlyInvoice("KIL-B4-L1-2026-12-water", "KIL-B4-L1", "2026-12"));
  assert.ok(!isMonthlyInvoice("KIL-B4-L1-movein", "KIL-B4-L1", "2026-12"));
});

test("SMS to tenants: placeholders filled, unknown ones refused", () => {
  assert.equal(personalise("Hi {name}, {unit} owes {balance}. Paybill {paybill}.", { tenantName: "grace achieng", unitCode: "KIL-A1", balanceCents: 450_000, paybill: "600100" }),
    "Hi Grace, KIL-A1 owes KES 4,500. Paybill 600100.");
  assert.equal(personalise("{balance}", { tenantName: "A", unitCode: "X", balanceCents: -100, paybill: null }), "KES 0");
  assert.throws(() => checkSmsText("Hi {firstname}"), /Unknown placeholder \{firstname\}/);
  assert.throws(() => checkSmsText("  "), /Write the message/);
  assert.throws(() => checkSmsText("x".repeat(460)), /three SMS/);
});

test("SMS count: plain text 160/153, an emoji or curly quote makes it Unicode 70/67", () => {
  assert.deepEqual(smsCount("x".repeat(160)), { chars: 160, parts: 1, unicode: false });
  assert.deepEqual(smsCount("x".repeat(161)), { chars: 161, parts: 2, unicode: false });
  assert.equal(smsCount("a € b").chars, 6); // € counts as two
  assert.deepEqual(smsCount("Thank you 🙏"), { chars: 12, parts: 1, unicode: true });
  assert.equal(smsCount("It’s " + "x".repeat(70)).parts, 2);
  assert.equal(smsParts("Hello Grace, KES 4,500 is due. Paybill 600100, account KIL-A1."), 1);
});
