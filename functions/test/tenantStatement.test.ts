import { test } from "node:test";
import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
import {
  checkRange, lineTitle, overlaps, rangeLabel, statementFileName, TenancyInfo, tenancyStatement, TenantStatementError,
} from "../src/domain/tenantStatement";
import { renderTenantStatementPdf } from "../src/tenantStatementPdf";
import type { LedgerEntry } from "../src/domain/types";

const t: TenancyInfo = {
  leaseId: "KIL-B4-L1", tenantName: "Wanjiru Kamau", unitId: "KIL-B4", unitLabel: "B4", propertyName: "Kilimani Court",
  startDate: "2026-01-01", endedAt: "2026-04-30", status: "ended",
};
let n = 0;
const e = (period: string, type: LedgerEntry["type"], account: LedgerEntry["account"], kes: number, day = "05", description?: string): LedgerEntry => ({
  id: `e${++n}`, leaseId: t.leaseId, unitId: t.unitId, landlordId: "L1", type, account, amountCents: kes * 100,
  period, effectiveAt: `${period}-${day}T09:00:00Z`, description,
});
const lines = [
  e("2026-01", "invoice", "deposit", 10000, "01", "Deposit"),
  e("2026-01", "invoice", "rent", 10000, "01", "Rent January 2026"),
  e("2026-01", "payment", "rent", -20000, "03"),
  e("2026-02", "invoice", "rent", 10000, "01"),
  e("2026-02", "payment", "rent", -6000, "10"),
  e("2026-03", "invoice", "rent", 10000, "01"),
  e("2026-03", "invoice", "penalty", 500, "11"),
  e("2026-04", "invoice", "rent", 10000, "01"),
  e("2026-04", "payment", "rent", -10000, "02"),
];

test("whole tenancy: every line, running balance, totals", () => {
  const s = tenancyStatement(t, lines, { from: null, to: null });
  assert.equal(s.openingCents, 0);
  assert.equal(s.rows.length, 9);
  assert.equal(s.chargedCents, 50500_00);
  assert.equal(s.paidCents, 36000_00);
  assert.equal(s.closingCents, 14500_00);
  assert.equal(s.rows.at(-1)!.balanceCents, s.closingCents);
  assert.equal(s.rows[2].balanceCents, 0);
  assert.equal(s.rows[1].detail, "", "the month in the description is not repeated");
  assert.equal(s.rows[0].detail, "Deposit");
});

test("an invoice issued before its month says which month it bills", () => {
  const early: LedgerEntry = { ...e("2026-05", "invoice", "rent", 10000), effectiveAt: "2026-04-25T09:00:00Z" };
  const s = tenancyStatement(t, [early, e("2026-04", "invoice", "rent", 10000, "01")], { from: null, to: null });
  assert.equal(s.rows.find((r) => r.period === "2026-05")!.detail, "For May 2026");
  assert.equal(s.rows.find((r) => r.period === "2026-04")!.detail, "");
});

test("a month range starts from what was owed before it", () => {
  const s = tenancyStatement(t, [...lines].reverse(), { from: "2026-03", to: "2026-03" });
  assert.equal(s.openingCents, 4000_00);
  assert.deepEqual(s.rows.map((r) => r.title), ["Rent invoice", "Late fee"]);
  assert.equal(s.closingCents, 14500_00);
  assert.equal(s.chargedCents, 10500_00);
});

test("a balance brought forward at import opens the statement, not counted as paid", () => {
  const imported = [
    e("2026-10", "opening_balance", "rent", -500, "31", "Balance brought forward"),
    e("2026-11", "invoice", "rent", 12000, "01"),
    e("2026-11", "payment", "rent", -4800, "15"),
    e("2026-11", "payment", "rent", -4800, "16"),
  ];
  const s = tenancyStatement(t, imported, { from: null, to: null });
  assert.equal(s.openingCents, -50000);
  assert.equal(s.rows.length, 3);
  assert.equal(s.chargedCents, 1200000);
  assert.equal(s.paidCents, 960000);
  assert.equal(s.closingCents, 190000);
});

test("line titles match the app", () => {
  assert.equal(lineTitle({ type: "payment", account: "rent", amountCents: -1 }), "Payment · Rent");
  assert.equal(lineTitle({ type: "adjustment", account: "water", amountCents: -1 }), "Water credit");
  assert.equal(lineTitle({ type: "opening_balance", account: "rent", amountCents: 1 }), "Balance brought forward");
});

test("month ranges are checked", () => {
  assert.deepEqual(checkRange("", null), { from: null, to: null });
  assert.deepEqual(checkRange("2026-01", "2026-06"), { from: "2026-01", to: "2026-06" });
  assert.throws(() => checkRange("2026-13", null), TenantStatementError);
  assert.throws(() => checkRange("2026-06", "2026-01"), /after/);
});

test("a unit statement leaves out tenancies outside the months", () => {
  assert.equal(overlaps(t, { from: "2026-05", to: null }), false);
  assert.equal(overlaps(t, { from: "2026-04", to: "2026-12" }), true);
  assert.equal(overlaps({ ...t, startDate: "2027-01-01", endedAt: null }, { from: null, to: "2026-12" }), false);
  assert.equal(overlaps({ ...t, endedAt: null }, { from: "2030-01", to: null }), true);
});

test("labels and file names people can read", () => {
  assert.equal(rangeLabel({ from: "2026-01", to: "2026-03" }), "January 2026 to March 2026");
  assert.equal(rangeLabel({ from: null, to: null }), "Whole tenancy");
  assert.equal(statementFileName("tenancy", "KIL-B4", "Wanjiru Kamau", { from: "2026-01", to: null }),
    "statement-kil-b4-wanjiru-kamau-2026-01-to-now.pdf");
  assert.equal(statementFileName("unit", "KIL-B4", null, { from: null, to: null }), "statement-kil-b4-all-tenants.pdf");
});

test("the PDF renders, long statements run onto more pages", async () => {
  const many: LedgerEntry[] = [];
  for (let y = 2022; y <= 2026; y++) for (let m = 1; m <= 12; m++) {
    const p = `${y}-${String(m).padStart(2, "0")}`;
    many.push(e(p, "invoice", "rent", 10000, "01"), e(p, "invoice", "water", 450, "02", "Water 12 m³"), e(p, "payment", "rent", -10000, "04"));
  }
  const doc = {
    agencyName: "Graneko Agencies", unitId: "KIL-B4", unitLabel: "B4", propertyName: "Kilimani Court",
    scope: "unit" as const, range: { from: null, to: null }, fileName: "x.pdf",
    sections: [tenancyStatement({ ...t, startDate: "2022-01-01", endedAt: "2025-12-31" }, many.filter((x) => x.period < "2026"), { from: null, to: null }),
      tenancyStatement({ ...t, leaseId: "KIL-B4-L2", tenantName: "Otieno Ouma", startDate: "2026-01-01", endedAt: null }, lines, { from: null, to: null })],
  };
  const pdf = await renderTenantStatementPdf(doc, "Mary (office)", new Date("2026-12-18T08:00:00Z"));
  assert.equal(pdf.subarray(0, 5).toString(), "%PDF-");
  const pages = (pdf.toString("latin1").match(/\/Type \/Page\b/g) ?? []).length;
  assert.ok(pages >= 4, `pages: ${pages}`);
  const one = await renderTenantStatementPdf({ ...doc, scope: "tenancy", sections: [doc.sections[1]] }, "Juma (caretaker)");
  if (process.env.STATEMENT_PDF_OUT) {
    writeFileSync(`${process.env.STATEMENT_PDF_OUT}/unit.pdf`, pdf);
    writeFileSync(`${process.env.STATEMENT_PDF_OUT}/tenant.pdf`, one);
  }
});
