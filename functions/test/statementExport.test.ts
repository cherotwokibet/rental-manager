import { test } from "node:test";
import assert from "node:assert/strict";
import { crc32, inflateRawSync } from "node:zlib";
import { buildStatement, Statement } from "../src/domain/statement";
import { emptyWaterNote, ExportError, exportFormat, landlordTables, tenantTables, toCsv, workings } from "../src/domain/statementExport";
import { statementEmail } from "../src/domain/statementEmail";
import type { TenancyStatement } from "../src/domain/tenantStatement";
import { renderStatementPdf } from "../src/statementPdf";
import { toXlsx } from "../src/xlsx";

const K = 100_000;
const statement = (): Statement => buildStatement({
  landlord: {
    id: "l", name: "Ngũgĩ & Sons, Ltd", residency: "resident", mriWithholding: true,
    commission: { rateBps: 850, basis: "rent_collected", flatMonthlyCents: 0, vatBps: 1600, effectiveFrom: "2026-01", placeholder: false },
  },
  period: "2026-11",
  units: [{ code: "A-1", use: "residential", tenantName: "Secret Name", balanceCents: 0 }, { code: "A-2", use: "commercial", tenantName: null, balanceCents: 0 }],
  billed: [{ unitId: "A-1", account: "rent", amountCents: 10 * K }, { unitId: "A-1", account: "water", amountCents: 120_050, waterUnits: 8 }],
  collected: [{ unitId: "A-1", account: "rent", amountCents: 7 * K }],
  carried: [{ item: { paymentId: "p", kind: "late", unitId: "A-1", period: "2026-10", amountCents: K }, collected: [{ account: "rent", amountCents: K }] }],
  tenancies: [{ unitId: "A-1", chargedCents: 10 * K + 120_050, closingCents: 5 * K + 120_050, ended: false }],
  expenses: [{ description: "Plumbing", unitId: "A-1", amountCents: 2 * K }],
  advances: [{ id: "a", description: "School fees", remainingCents: 3 * K, installmentCents: K }],
});
const info = { version: 2, agencyName: "Agency", made: "3 December 2026" };

/** Reads a zip back, checking each file's checksum. */
function unzip(b: Buffer): Record<string, string> {
  const out: Record<string, string> = {};
  const end = b.lastIndexOf(Buffer.from("PK\x05\x06", "latin1"));
  let at = b.readUInt32LE(end + 16);
  for (let n = b.readUInt16LE(end + 10); n > 0; n--) {
    const crc = b.readUInt32LE(at + 16), size = b.readUInt32LE(at + 20), nameLen = b.readUInt16LE(at + 28), local = b.readUInt32LE(at + 42);
    const name = b.subarray(at + 46, at + 46 + nameLen).toString();
    const raw = inflateRawSync(b.subarray(local + 30 + nameLen, local + 30 + nameLen + size));
    assert.equal(crc32(raw), crc, name);
    out[name] = raw.toString("utf8");
    at += 46 + nameLen;
  }
  return out;
}

test("the workings add up to the net due", () => {
  const s = statement(), w = workings(s);
  const rows = w.filter((x) => x.kind === "row").reduce((t, x) => t + x.cents, 0);
  assert.equal(rows, s.totals.netPayoutCents);
  assert.equal(w.at(-1)!.cents, s.totals.netPayoutCents);
  assert.equal(w.find((x) => x.kind === "total")!.cents, 8 * K);
  assert.deepEqual(w.filter((x) => x.kind === "item").map((x) => x.cents), [K, -2 * K, -K]);
});

test("a landlord statement as CSV: one plain table, amounts in shillings, no tenant names", () => {
  const csv = toCsv(landlordTables(statement(), info)[0]);
  assert.ok(csv.startsWith("\ufeffMonth,Landlord,Unit,"), "Excel needs the mark at the start to read ĩ");
  const lines = csv.trim().split("\r\n");
  assert.equal(lines.length, 3);
  assert.equal(lines[1], '2026-11,"Ngũgĩ & Sons, Ltd",A-1,Residential,3000,10000,8,1200.5,0,14200.5,8000,6200.5,0,');
  assert.doesNotMatch(csv, /Secret|Total/);
});

test("a landlord statement as Excel: numbers, dates and totals that calculate", () => {
  const files = unzip(toXlsx(landlordTables(statement(), info)));
  assert.match(files["xl/workbook.xml"], /name="Units".*name="Net due"/);
  const units = files["xl/worksheets/sheet1.xml"];
  assert.match(units, /<c r="F6"[^>]*><v>10000<\/v>/);
  assert.match(units, /<c r="A6"[^>]*><v>46327<\/v>/, "1 November 2026 as Excel counts days");
  assert.match(units, /<f>SUBTOTAL\(9,L6:L7\)<\/f><v>6200.5<\/v>/);
  assert.match(units, /Ngũgĩ &amp; Sons/);
  assert.doesNotMatch(Object.values(files).join(""), /Secret/);
});

test("an older statement, without the newer columns, still exports", () => {
  const s = statement();
  for (const l of s.lines) for (const k of ["broughtForwardCents", "otherBilledCents", "dueCents", "paidCents", "waterUnits", "waterBilledCents"] as const) delete l[k];
  const t = landlordTables(s, info);
  assert.match(toCsv(t[0]), /A-1,Residential,,10000,,,,,,6200.5,0/);
  assert.match(t[0].notes!.join(" "), /Make a new version/);
  assert.ok(toXlsx(t).length > 1000);
});

test("a tenant's statement: opening balance, then each line; names cannot run as formulas", () => {
  const section: TenancyStatement = {
    tenancy: { leaseId: "A-1-L1", tenantName: '=HYPERLINK("x")', unitId: "A-1", unitLabel: "A1", propertyName: "Court", startDate: "2026-10-01", endedAt: null, status: "active" },
    openingCents: 50_000,
    rows: [{ date: "2026-11-05", period: "2026-11", title: "Payment · Rent", detail: "", chargeCents: 0, paidCents: 70_000, balanceCents: -20_000 }],
    chargedCents: 0, paidCents: 70_000, closingCents: -20_000,
  };
  const t = tenantTables({ agencyName: "Agency", unitId: "A-1", unitLabel: "A1", propertyName: "Court", scope: "tenancy", range: { from: "2026-11", to: null }, sections: [section] }, "today");
  const lines = toCsv(t[0]).trim().split("\r\n");
  assert.equal(lines[1], `,2026-11,A-1,"'=HYPERLINK(""x"")",Balance brought forward,,,,500`);
  assert.equal(lines[2], `2026-11-05,2026-11,A-1,"'=HYPERLINK(""x"")",Payment · Rent,,,700,-200`);
  const sheet = unzip(toXlsx(t))["xl/worksheets/sheet1.xml"];
  assert.match(sheet, /t="inlineStr"><is><t[^>]*>=HYPERLINK/, "Excel keeps it as text");
});

test("only the three file types", () => {
  assert.equal(exportFormat(undefined), "pdf");
  assert.equal(exportFormat("csv"), "csv");
  assert.throws(() => exportFormat("exe"), ExportError);
});

test("the landlord PDF draws for a long list, no units and a month that lost money", async () => {
  const s = statement(), empty = { ...s, lines: [] };
  const long = { ...s, lines: Array.from({ length: 120 }, () => s.lines[0]) };
  const loss = { ...s, totals: { ...s.totals, netPayoutCents: -5 * K } };
  const i = { version: 1, generatedAt: "2026-12-03T05:00:00Z", agencyName: "Agency" };
  const [a, b] = await Promise.all([long, empty, loss].map((x) => renderStatementPdf(x, i)));
  const pages = (p: Buffer) => (p.toString("latin1").match(/\/Type \/Page\b/g) ?? []).length;
  assert.ok(pages(a) >= 4 && pages(b) === 1, `${pages(a)} and ${pages(b)}`);
});

test("water used while a unit was empty is shown to the landlord and changes no money", () => {
  const base = { landlord: { id: "l", name: "L", commission: null, residency: "resident" as const, mriWithholding: false }, period: "2026-10",
    units: [{ code: "A-1", use: "residential" as const, tenantName: null, balanceCents: 0 }], billed: [], collected: [], expenses: [] };
  const plain = buildStatement(base);
  const s = buildStatement({ ...base, emptyWater: [{ unitId: "A-1", units: 3, parts: [{ from: 112, to: 115 }], amountCents: 45_000 }] });
  assert.deepEqual(s.totals, plain.totals);
  assert.equal(s.emptyWater![0].deducted, false);
  assert.deepEqual(emptyWaterNote(plain), []);
  assert.match(emptyWaterNote(s)[0], /A-1 3 units \(meter 112 to 115, KES 450\)/);
  assert.equal(landlordTables(s, { version: 1, agencyName: "X", made: "today" })[0].rows[0].at(-1), 3);
  assert.match(statementEmail(s, 1, "X").text, /while units were empty: A-1 3 units/);
});

test("the agency pays the water bill: it keeps the tenants' water money and empty units come off the payout", () => {
  const base = { landlord: { id: "l", name: "L", commission: null, residency: "resident" as const, mriWithholding: false }, period: "2026-10",
    units: ["A-1", "B-1"].map((code) => ({ code, use: "residential" as const, tenantName: null, balanceCents: 0 })), billed: [], expenses: [],
    collected: [{ unitId: "A-1", account: "rent" as const, amountCents: 1_000_000 }, { unitId: "A-1", account: "water" as const, amountCents: 180_000 }, { unitId: "B-1", account: "water" as const, amountCents: 30_000 }],
    emptyWater: ["A-1", "B-1"].map((unitId) => ({ unitId, units: 3, parts: [{ from: 112, to: 115 }], amountCents: 45_000 })) };
  assert.equal(buildStatement(base).totals.netPayoutCents, 1_210_000, "the landlord pays it: everything passes on");
  const s = buildStatement({ ...base, agencyWaterUnitIds: ["A-1"], waterBillTwice: ["Alpha"] });
  assert.deepEqual([s.totals.waterCollectedCents, s.totals.waterKeptCents, s.totals.emptyWaterCents, s.totals.netPayoutCents], [210_000, 180_000, 45_000, 985_000]);
  const rows = workings(s).filter((w) => w.kind === "row" || w.kind === "net");
  assert.equal(rows.filter((w) => w.kind === "row").reduce((n, w) => n + w.cents, 0), rows.at(-1)!.cents, "the workings add up to the net");
  assert.equal(emptyWaterNote(s).length, 2, "one building of each kind");
  assert.ok(s.warnings.some((w) => /Alpha: the water bill is also in the expenses/.test(w)));
});
