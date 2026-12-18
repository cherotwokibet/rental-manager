// Tenant and unit statements as PDFs, for office staff and caretakers. The PDF
// goes straight back to the caller (nothing stored), and each one made is noted
// in statementLog so the office can see who printed what.
import type { Firestore } from "firebase-admin/firestore";
import PDFDocument from "pdfkit";
import type { LedgerEntry } from "./domain/types";
import { formatKes } from "./domain/ledger";
import {
  overlaps, Range, rangeLabel, statementFileName, TenancyInfo, TenancyStatement, tenancyStatement, TenantStatementError,
} from "./domain/tenantStatement";

export interface UnitTenancy extends TenancyInfo { balanceCents: number; current: boolean }

/** Every tenancy a unit has had, current first, then newest move-in first. */
export async function unitTenancies(db: Firestore, agencyId: string, unitId: string): Promise<UnitTenancy[]> {
  const a = db.collection("agencies").doc(agencyId);
  const unit = await a.collection("units").doc(unitId).get();
  if (!unit.exists) throw new TenantStatementError(`No unit ${unitId}`);
  const q = await a.collection("leases").where("unitId", "==", unitId).get();
  const out: UnitTenancy[] = [];
  for (const d of q.docs) {
    let name = d.get("tenantName") as string | null | undefined;
    if (!name && d.get("tenantId")) name = (await a.collection("tenants").doc(d.get("tenantId")).get()).get("name");
    out.push({
      leaseId: d.id, tenantName: name || "Tenant", unitId,
      unitLabel: d.get("unitLabel") ?? unit.get("label") ?? unitId,
      propertyName: d.get("propertyName") ?? unit.get("propertyName") ?? null,
      startDate: d.get("startDate") ?? null, endedAt: d.get("endedAt") ?? null,
      status: d.get("status") ?? "active", balanceCents: d.get("balance.totalCents") ?? 0,
      current: d.get("status") !== "ended",
    });
  }
  return out.sort((x, y) => Number(y.current) - Number(x.current) || (y.startDate ?? "").localeCompare(x.startDate ?? ""));
}

export interface StatementRequest {
  unitId: string;
  /** One tenancy; leave out (with scope "unit") for every tenancy of the unit. */
  leaseId?: string;
  scope: "tenancy" | "unit";
  range: Range;
}

export async function buildTenantStatement(db: Firestore, agencyId: string, r: StatementRequest) {
  const a = db.collection("agencies").doc(agencyId);
  const all = await unitTenancies(db, agencyId, r.unitId);
  let chosen: UnitTenancy[];
  if (r.scope === "unit") {
    // Oldest first reads like the unit's history.
    chosen = all.filter((t) => overlaps(t, r.range)).reverse();
  } else {
    const t = all.find((x) => x.leaseId === r.leaseId);
    if (!t) throw new TenantStatementError(`No tenancy ${r.leaseId} on unit ${r.unitId}`);
    chosen = [t];
  }
  const sections: TenancyStatement[] = [];
  for (const t of chosen) {
    const q = await a.collection("leases").doc(t.leaseId).collection("ledgerEntries").get();
    sections.push(tenancyStatement(t, q.docs.map((d) => ({ id: d.id, ...d.data() }) as LedgerEntry), r.range));
  }
  const agency = await a.get();
  const unit = await a.collection("units").doc(r.unitId).get();
  return {
    agencyName: (agency.get("name") as string | undefined) ?? "Rental office",
    unitId: r.unitId, unitLabel: unit.get("label") ?? r.unitId, propertyName: unit.get("propertyName") ?? null,
    scope: r.scope, range: r.range, sections,
    fileName: statementFileName(r.scope, r.unitId, chosen[0]?.tenantName ?? null, r.range),
  };
}
export type TenantStatementDoc = Awaited<ReturnType<typeof buildTenantStatement>>;

const MAROON = "#5E0202"; // brand maroon (app/lib/ui/theme.dart)
const day = (iso: string) => iso.length >= 10
  ? new Date(`${iso.slice(0, 10)}T00:00:00Z`).toLocaleDateString("en-GB", { day: "numeric", month: "short", year: "numeric", timeZone: "UTC" })
  : "";
const bal = (c: number) => (c < 0 ? `${formatKes(-c)} CR` : formatKes(c));

export function renderTenantStatementPdf(s: TenantStatementDoc, generatedBy: string, now = new Date()): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    const doc = new PDFDocument({ size: "A4", margin: 48, bufferPages: true });
    const chunks: Buffer[] = [];
    doc.on("data", (c: Buffer) => chunks.push(c));
    doc.on("end", () => resolve(Buffer.concat(chunks)));
    doc.on("error", reject);
    const L = 48, R = 547, BOTTOM = 770;
    const col = { date: [L + 6, 62], desc: [L + 72, 196], charge: [L + 272, 70], paid: [L + 346, 70], bal: [L + 420, 73] } as const;

    // Header
    doc.rect(0, 0, 595, 6).fill(MAROON);
    doc.fillColor("#111").font("Helvetica-Bold").fontSize(18).text(s.agencyName, L, 36, { width: 300 });
    doc.font("Helvetica-Bold").fontSize(20).fillColor(MAROON).text("STATEMENT", 330, 36, { width: R - 330, align: "right" });
    doc.font("Helvetica").fontSize(9.5).fillColor("#333")
      .text(s.scope === "unit" ? "Unit statement, every tenant" : "Tenant statement", 330, 62, { width: R - 330, align: "right" })
      .text(rangeLabel(s.range, s.scope === "unit" ? "Whole history" : "Whole tenancy"), { width: R - 330, align: "right" })
      .text(`Made ${day(now.toISOString())}`, { width: R - 330, align: "right" });
    doc.moveTo(L, 112).lineTo(R, 112).strokeColor("#ddd").stroke();

    const one = s.scope === "tenancy" ? s.sections[0] : undefined;
    doc.fillColor("#777").fontSize(8.5).text(one ? "TENANT" : "UNIT", L, 124);
    doc.fillColor("#111").font("Helvetica-Bold").fontSize(12).text(one ? one.tenancy.tenantName : s.unitLabel, L, 136, { width: 280 });
    doc.font("Helvetica").fontSize(9.5).fillColor("#333")
      .text([s.unitLabel !== s.unitId ? `${s.unitLabel} (${s.unitId})` : s.unitId, s.propertyName].filter(Boolean).join(", "), { width: 280 });
    if (one) {
      const t = one.tenancy;
      doc.text([t.startDate ? `Moved in ${day(t.startDate)}` : null, t.endedAt ? `moved out ${day(t.endedAt)}` : "current tenant"]
        .filter(Boolean).join(", "), { width: 280 });
      if (t.endedAt) doc.text(`Pays to account ${t.leaseId}`, { width: 280 });
    } else {
      doc.text(`${s.sections.length} tenanc${s.sections.length === 1 ? "y" : "ies"} in this period`, { width: 280 });
    }

    let y = Math.max(doc.y, 190) + 12;
    const newPage = () => { doc.addPage(); y = 48; };
    const need = (h: number) => { if (y + h > BOTTOM) { newPage(); return true; } return false; };

    // Summary box: one tenancy's totals, or one line per tenancy for a unit.
    const summary = (st: TenancyStatement) => {
      const box = (label: string, value: string, x: number, w: number, color = "#111") => {
        doc.font("Helvetica").fontSize(8.5).fillColor("#666").text(label, x, y + 8, { width: w });
        doc.font("Helvetica-Bold").fontSize(12).fillColor(color).text(value, x, y + 21, { width: w });
      };
      doc.rect(L, y, R - L, 46).fill("#f4f1ee");
      const w = (R - L - 24) / 4;
      box(s.range.from ? "Owed at the start" : "Opening balance", bal(st.openingCents), L + 12, w);
      box("Charges", formatKes(st.chargedCents), L + 12 + w, w);
      box("Payments", formatKes(st.paidCents), L + 12 + 2 * w, w, "#15803D");
      box(st.closingCents > 0 ? "Owed at the end" : st.closingCents < 0 ? "In credit at the end" : "Balance at the end",
        formatKes(Math.abs(st.closingCents)), L + 12 + 3 * w, w, st.closingCents > 0 ? "#B91C1C" : st.closingCents < 0 ? "#1D5FBF" : "#15803D");
      y += 58;
    };

    const tableHead = () => {
      doc.rect(L, y, R - L, 20).fill("#f4f1ee");
      doc.font("Helvetica-Bold").fontSize(8.5).fillColor("#555");
      doc.text("Date", col.date[0], y + 6, { width: col.date[1] });
      doc.text("Description", col.desc[0], y + 6, { width: col.desc[1] });
      doc.text("Charges", col.charge[0], y + 6, { width: col.charge[1], align: "right" });
      doc.text("Payments", col.paid[0], y + 6, { width: col.paid[1], align: "right" });
      doc.text("Balance", col.bal[0], y + 6, { width: col.bal[1], align: "right" });
      y += 24;
    };

    const table = (st: TenancyStatement) => {
      tableHead();
      const plain = (date: string, title: string, amount: string, bold = true) => {
        need(18) && tableHead();
        doc.font(bold ? "Helvetica-Bold" : "Helvetica").fontSize(9).fillColor("#111");
        doc.text(date, col.date[0], y, { width: col.date[1] });
        doc.text(title, col.desc[0], y, { width: col.desc[1] });
        doc.text(amount, col.bal[0], y, { width: col.bal[1], align: "right" });
        y += 16;
      };
      const first = st.rows[0];
      plain(first ? day(first.date) : "", s.range.from ? "Balance brought forward" : "Opening balance", bal(st.openingCents));
      if (!st.rows.length) {
        doc.font("Helvetica-Oblique").fontSize(9).fillColor("#666").text("Nothing was charged or paid in these months.", col.desc[0], y, { width: 400 });
        y += 16;
      }
      let shade = false;
      for (const r of st.rows) {
        doc.font("Helvetica").fontSize(9);
        const h = 6 + doc.heightOfString(r.title, { width: col.desc[1] }) + (r.detail ? doc.fontSize(8).heightOfString(r.detail, { width: col.desc[1] }) : 0);
        if (need(h + 2)) tableHead();
        if ((shade = !shade)) doc.rect(L, y - 3, R - L, h).fill("#fbfaf9");
        doc.font("Helvetica").fontSize(9).fillColor("#111");
        doc.text(day(r.date), col.date[0], y, { width: col.date[1] });
        doc.text(r.title, col.desc[0], y, { width: col.desc[1] });
        if (r.detail) doc.fontSize(8).fillColor("#777").text(r.detail, col.desc[0], doc.y, { width: col.desc[1] });
        doc.fontSize(9).fillColor("#111");
        if (r.chargeCents) doc.text(formatKes(r.chargeCents), col.charge[0], y, { width: col.charge[1], align: "right" });
        if (r.paidCents) doc.fillColor("#15803D").text(formatKes(r.paidCents), col.paid[0], y, { width: col.paid[1], align: "right" });
        doc.fillColor(r.balanceCents >= 0 ? "#111" : "#1D5FBF").text(bal(r.balanceCents), col.bal[0], y, { width: col.bal[1], align: "right" });
        y += h;
      }
      doc.moveTo(L, y).lineTo(R, y).strokeColor("#ccc").stroke();
      y += 6;
      doc.font("Helvetica-Bold").fontSize(9).fillColor("#111");
      need(18);
      doc.text("Totals", col.desc[0], y, { width: col.desc[1] });
      doc.text(formatKes(st.chargedCents), col.charge[0], y, { width: col.charge[1], align: "right" });
      doc.fillColor("#15803D").text(formatKes(st.paidCents), col.paid[0], y, { width: col.paid[1], align: "right" });
      doc.fillColor(st.closingCents > 0 ? "#B91C1C" : "#1D5FBF").text(bal(st.closingCents), col.bal[0], y, { width: col.bal[1], align: "right" });
      y += 22;
    };

    if (one) {
      summary(one);
      table(one);
    } else if (!s.sections.length) {
      doc.font("Helvetica").fontSize(11).fillColor("#333").text("Nobody rented this unit in these months.", L, y);
    } else {
      // Unit: a short list of tenancies first, then each one's lines.
      doc.font("Helvetica-Bold").fontSize(11).fillColor("#111").text("Tenants in this period", L, y);
      y += 18;
      for (const st of s.sections) {
        need(16);
        const t = st.tenancy;
        doc.font("Helvetica").fontSize(9).fillColor("#111").text(t.tenantName, L + 6, y, { width: 170 });
        doc.fillColor("#555").text(`${t.startDate ? day(t.startDate) : "?"} to ${t.endedAt ? day(t.endedAt) : "now"}`, L + 180, y, { width: 170 });
        doc.fillColor(st.closingCents > 0 ? "#B91C1C" : "#111")
          .text(st.closingCents > 0 ? `owes ${formatKes(st.closingCents)}` : st.closingCents < 0 ? `credit ${formatKes(-st.closingCents)}` : "paid up",
            col.bal[0] - 60, y, { width: col.bal[1] + 60, align: "right" });
        y += 15;
      }
      y += 10;
      for (const st of s.sections) {
        const t = st.tenancy;
        need(150);
        doc.font("Helvetica-Bold").fontSize(12).fillColor(MAROON).text(t.tenantName, L, y, { width: 330 });
        doc.font("Helvetica").fontSize(9).fillColor("#555")
          .text(`${t.startDate ? day(t.startDate) : "?"} to ${t.endedAt ? day(t.endedAt) : "now"}${t.endedAt ? ` · account ${t.leaseId}` : ""}`,
            330, y + 2, { width: R - 330, align: "right" });
        y += 20;
        summary(st);
        table(st);
        y += 6;
      }
    }

    // Footer on every page.
    const range = doc.bufferedPageRange();
    for (let i = range.start; i < range.start + range.count; i++) {
      doc.switchToPage(i);
      doc.page.margins.bottom = 0;
      doc.font("Helvetica").fontSize(7.5).fillColor("#888").text(
        `Made by ${generatedBy} on ${day(now.toISOString())}. CR means in credit (paid ahead). Page ${i - range.start + 1} of ${range.count}.`,
        L, 800, { width: R - L, align: "center", lineBreak: false },
      );
    }
    doc.end();
  });
}

/** Builds the PDF and notes who made it. */
export async function makeTenantStatement(
  db: Firestore, agencyId: string, r: StatementRequest, by: { uid: string; name: string; role: string },
) {
  const s = await buildTenantStatement(db, agencyId, r);
  const pdf = await renderTenantStatementPdf(s, by.name);
  await db.collection("agencies").doc(agencyId).collection("statementLog").add({
    kind: "tenant_statement", scope: r.scope, unitId: r.unitId, leaseId: r.leaseId ?? null,
    from: r.range.from, to: r.range.to, by: by.uid, byName: by.name, role: by.role, at: new Date().toISOString(),
    tenancies: s.sections.length,
  });
  return {
    fileName: s.fileName, pdfBase64: pdf.toString("base64"), bytes: pdf.length,
    sections: s.sections.map((x) => ({
      leaseId: x.tenancy.leaseId, tenantName: x.tenancy.tenantName, openingCents: x.openingCents,
      chargedCents: x.chargedCents, paidCents: x.paidCents, closingCents: x.closingCents, lines: x.rows.length,
    })),
  };
}
