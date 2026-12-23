// Tenant and unit statements as PDFs, in the same design as the landlord statement.
import { rangeLabel, TenancyStatement } from "./domain/tenantStatement";
import type { TenantExport } from "./domain/statementExport";
import { amount, C, cell, day, dayInKenya, F, Figure, kes, L, R, Sheet, tone, W } from "./pdfKit";

const count = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;
const stay = (st: TenancyStatement) =>
  `${st.tenancy.startDate ? day(st.tenancy.startDate) : "?"} to ${st.tenancy.endedAt ? day(st.tenancy.endedAt) : "now"}`;
const owing = (c: number): Figure =>
  ({ label: c > 0 ? "Balance to pay" : c < 0 ? "Paid ahead" : "Balance", value: kes(Math.abs(c)), color: c > 0 ? C.red : C.green });

export function renderTenantStatementPdf(d: TenantExport, generatedBy: string, now = new Date()): Promise<Buffer> {
  const one = d.scope === "tenancy" ? d.sections[0] : undefined;
  const unit = [d.unitLabel !== d.unitId ? `${d.unitLabel} (${d.unitId})` : d.unitId, d.propertyName].filter(Boolean).join(", ");
  const name = one ? one.tenancy.tenantName : `Unit ${d.unitId}`;
  const when = rangeLabel(d.range, one ? "Whole tenancy" : "Whole history");
  const kind = one ? "Tenant statement" : "Unit statement, every tenant";
  const p = new Sheet(`${kind}, ${name}, ${when}`, d.agencyName);
  p.header({ agency: d.agencyName, name, under: one ? unit : [d.unitLabel !== d.unitId ? d.unitLabel : null, d.propertyName].filter(Boolean).join(", "), kind, when });

  if (one) {
    const t = one.tenancy;
    p.figures(
      { ...owing(one.closingCents), note: one.closingCents ? `At the end of ${d.range.to ? rangeLabel({ from: d.range.to, to: d.range.to }) : "this statement"}` : "Nothing to pay" },
      [
        { label: d.range.from ? "Owed at the start" : "Opening balance", value: kes(one.openingCents) },
        { label: "Charges", value: kes(one.chargedCents) },
        { label: "Payments", value: kes(one.paidCents), color: C.green },
        t.endedAt ? { label: "Moved out", value: day(t.endedAt) } : { label: "Moved in", value: day(t.startDate) || "-" },
      ],
    );
    if (t.endedAt && one.closingCents > 0) { p.callout(`To pay this balance, use account ${t.leaseId}.`); p.y += 18; }
    p.heading("Every charge and payment", "All amounts in KES");
    lines(p, one, d);
  } else if (!d.sections.length) {
    p.put("Nobody rented this unit in these months.", L, p.y, { size: 11, color: C.text });
    p.y += 24;
  } else {
    const sum = (f: (s: TenancyStatement) => number) => d.sections.reduce((n, s) => n + f(s), 0);
    p.figures(
      { ...owing(sum((s) => s.closingCents)), note: `${count(d.sections.length, "tenant", "tenants")} in this period` },
      [
        { label: "Owed at the start", value: kes(sum((s) => s.openingCents)) }, { label: "Charges", value: kes(sum((s) => s.chargedCents)) },
        { label: "Payments", value: kes(sum((s) => s.paidCents)), color: C.green }, { label: "Tenants", value: String(d.sections.length) },
      ],
    );
    p.heading("Tenants in this period", "All amounts in KES");
    p.rule(p.y - 4, L, R, C.maroon, 1);
    for (const s of d.sections) {
      p.room(18);
      p.put(s.tenancy.tenantName, L + 5, p.y + 4, { font: F.bold, w: 200 });
      p.put(stay(s), L + 220, p.y + 4, { color: C.muted, w: 170 });
      p.put(s.closingCents > 0 ? `owes ${amount(s.closingCents)}` : s.closingCents < 0 ? `paid ahead ${amount(-s.closingCents)}` : "paid up",
        R - 125, p.y + 4, { font: F.bold, color: s.closingCents ? tone(s.closingCents) : C.green, w: 120, align: "right" });
      p.y += 18;
      p.rule(p.y);
    }
    p.y += 24;
    for (const s of d.sections) {
      p.room(130);
      p.heading(s.tenancy.tenantName, stay(s));
      if (s.tenancy.endedAt && s.closingCents > 0) { p.para(`Pays to account ${s.tenancy.leaseId}`); p.y += 6; }
      lines(p, s, d);
      p.y += 12;
    }
  }
  p.para("Balance is what was owed after each line. A minus means the tenant has paid ahead.");
  return p.finish(`Made ${dayInKenya(now.toISOString())} by ${generatedBy}`, `${name}, ${when}`);
}

/** One tenancy's lines: opening balance, then every charge and payment with the balance after it. */
function lines(p: Sheet, st: TenancyStatement, d: TenantExport): void {
  const PAD = 5, num = 72;
  const col = { date: [L + PAD, 62], desc: [L + 72, W - 72 - 3 * num - PAD], charge: [R - 3 * num, num - PAD], paid: [R - 2 * num, num - PAD], bal: [R - num, num - PAD] } as const;
  const right = (t: string, c: readonly [number, number], y: number, color: string, font = F.body) => p.put(t, c[0], y, { size: 8.75, font, color, w: c[1], align: "right" });
  const head = () => {
    p.doc.roundedRect(L, p.y, W, 24, 6).fill(C.maroon);
    const o = { font: F.bold, size: 8, color: C.white };
    p.put("Date", col.date[0], p.y + 7.5, o);
    p.put("Description", col.desc[0], p.y + 7.5, o);
    for (const [t, c] of [["Charges", col.charge], ["Payments", col.paid], ["Balance", col.bal]] as const) p.put(t, c[0], p.y + 7.5, { ...o, w: c[1], align: "right" });
    p.y += 26;
  };
  p.room(26 + 3 * 18);
  head();
  p.put(d.range.from ? "Balance brought forward" : "Opening balance", col.desc[0], p.y + 4, { font: F.medium, size: 8.75, w: col.desc[1] });
  right(cell(st.openingCents), col.bal, p.y + 4, tone(st.openingCents), F.bold);
  p.y += 18;
  if (!st.rows.length) {
    p.put("Nothing was charged or paid in these months.", col.desc[0], p.y + 4, { size: 8.75, color: C.muted, w: col.desc[1] });
    p.y += 18;
  }
  st.rows.forEach((r, i) => {
    const detail = r.detail ? p.doc.font(F.body).fontSize(7.75).heightOfString(r.detail, { width: col.desc[1] }) : 0;
    const h = 18 + (detail ? detail + 1 : 0);
    p.room(h, head);
    if (i % 2 === 0) p.doc.rect(L, p.y, W, h).fill(C.stripe);
    const y = p.y + 4;
    p.put(day(r.date), col.date[0], y, { size: 8.5, color: C.muted, w: col.date[1] });
    p.put(r.title, col.desc[0], y, { size: 8.75, w: col.desc[1] });
    if (r.detail) p.doc.font(F.body).fontSize(7.75).fillColor(C.muted).text(r.detail, col.desc[0], y + 12, { width: col.desc[1] });
    if (r.chargeCents) right(amount(r.chargeCents), col.charge, y, C.ink);
    if (r.paidCents) right(amount(r.paidCents), col.paid, y, C.green);
    right(cell(r.balanceCents), col.bal, y, tone(r.balanceCents), F.bold);
    p.y += h;
  });
  p.room(24, head);
  p.y += 2;
  p.doc.roundedRect(L, p.y, W, 22, 6).fill(C.maroonSoft);
  p.put("Total", col.desc[0], p.y + 6.5, { font: F.bold, size: 8.75, color: C.maroon });
  right(cell(st.chargedCents), col.charge, p.y + 6.5, C.maroon, F.bold);
  right(cell(st.paidCents), col.paid, p.y + 6.5, C.maroon, F.bold);
  right(cell(st.closingCents), col.bal, p.y + 6.5, C.maroon, F.bold);
  p.y += 30;
}
