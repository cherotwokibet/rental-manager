// Landlord statements: gather the month's ledger documents, calculate, store
// a versioned snapshot and a PDF. Statements are never edited; regenerating
// creates the next version.
import type { DocumentSnapshot, Firestore } from "firebase-admin/firestore";
import type { Bucket } from "@google-cloud/storage";
import PDFDocument from "pdfkit";
import { buildStatement, Statement, StatementInputs, TenancyMonth, tenancyMonth } from "./domain/statement";
import { formatKes } from "./domain/ledger";
import type { Account, LedgerEntry, UnitUse } from "./domain/types";
import { commissionFor } from "./commission";
import { advancesDue, recurringFor } from "./domain/payouts";
import { monthName as monthOf, waterBilledLabel } from "./domain/statementEmail";
import { Alloc, PaymentRow, pickPayments, Picked } from "./domain/statementCarry";
import { assertStatementOpen, closedStatements, payoutForStatement, statementExtras } from "./payouts";

/** Split at posting (deposit first); older payments carry a single account. */
export const allocationOf = (d: DocumentSnapshot): Alloc[] =>
  (d.get("allocation") as Alloc[] | undefined) ?? [{ account: d.get("account"), amountCents: d.get("amountCents") }];

/**
 * The payments this landlord's statement for `period` counts: the month's own, what was recorded
 * for closed months since, and what has to be taken back (see domain/statementCarry).
 */
async function statementPayments(db: Firestore, agencyId: string, landlordId: string, period: string): Promise<Picked> {
  const a = db.collection("agencies").doc(agencyId);
  const closed = (await closedStatements(db, agencyId, landlordId)).filter((s) => s.period !== period);
  const mine = a.collection("payments").where("landlordId", "==", landlordId);
  // A few minutes early, so a payment saved while the statement was being made is looked at too.
  const since = (s: { generatedAt: string }) => new Date(new Date(s.generatedAt).getTime() - 10 * 60_000).toISOString();
  const leftOut = [...new Set(closed.flatMap((s) => s.leftOutPaymentIds ?? []))].map((id) => a.collection("payments").doc(id));
  const found = await Promise.all([
    mine.where("period", "==", period).get(),
    mine.where("reversed", "==", true).get(),
    ...closed.filter((s) => s.period < period).map((s) => mine.where("period", "==", s.period).where("createdAt", ">", since(s)).get()),
  ]);
  const docs = new Map(found.flatMap((q) => q.docs as DocumentSnapshot[]).map((d) => [d.id, d]));
  if (leftOut.length) for (const d of await db.getAll(...leftOut)) if (d.exists) docs.set(d.id, d);
  const rows: PaymentRow[] = [...docs.values()].sort((x, y) => x.id.localeCompare(y.id)).map((d) => ({
    id: d.id, unitId: d.get("unitId"), period: d.get("period"), createdAt: d.get("createdAt") ?? "",
    reversed: d.get("reversed") === true, collected: allocationOf(d),
  }));
  return pickPayments(period, rows, closed);
}

export async function gatherInputs(
  db: Firestore, agencyId: string, landlordId: string, period: string,
): Promise<StatementInputs & { payments: Picked }> {
  const a = db.collection("agencies").doc(agencyId);
  const [landlord, units, invoices, payments, expenses, extras] = await Promise.all([
    a.collection("landlords").doc(landlordId).get(),
    a.collection("units").where("landlordId", "==", landlordId).get(),
    a.collection("invoices").where("landlordId", "==", landlordId).where("period", "==", period).get(),
    statementPayments(db, agencyId, landlordId, period),
    a.collection("expenses").where("landlordId", "==", landlordId).where("period", "==", period).get(),
    statementExtras(db, agencyId, landlordId),
  ]);
  if (!landlord.exists) throw new Error(`no landlord ${landlordId}`);
  return {
    payments,
    landlord: {
      id: landlord.id, name: landlord.get("name"), commission: await commissionFor(landlord, period),
      residency: landlord.get("residency") ?? "resident", mriWithholding: landlord.get("mriWithholding") === true,
    },
    period,
    // An archived unit stays on statements only while it still carries a balance.
    units: units.docs.filter((u) => u.get("status") !== "archived" || (u.get("balance.totalCents") ?? 0) !== 0).map((u) => ({
      code: u.id, use: (u.get("use") ?? "unknown") as UnitUse, tenantName: u.get("tenantName") ?? null,
      balanceCents: u.get("balance.totalCents") ?? 0,
    })),
    billed: invoices.docs.flatMap((d) =>
      (d.get("lines") as { account: Account; amountCents: number }[]).map((l) => ({ 
        unitId: d.get("unitId"), account: l.account, amountCents: l.amountCents,
        ...(l.account === "water" && d.get("water") ? { waterUnits: d.get("water.units") as number } : {}),
      }))),
    collected: payments.own.flatMap((p) => p.collected.map((c) => ({ unitId: p.unitId, ...c }))),
    carried: payments.carried,
    expenses: [
      ...expenses.docs.filter((d) => d.get("cancelled") !== true)
        .map((d) => ({ description: d.get("description"), unitId: d.get("unitId") ?? undefined, amountCents: d.get("amountCents") })),
      ...recurringFor(period, extras.recurring),
    ],
    advances: advancesDue(period, extras.advances),
  };
}

/** Every tenancy of the landlord, past ones too: a tenant who left may still owe, or have paid that month. */
async function tenancyMonths(db: Firestore, agencyId: string, landlordId: string, period: string): Promise<TenancyMonth[]> {
  // One snapshot, so a payment landing meanwhile is in both the balance and the entries, or in neither.
  return db.runTransaction(async (tx) => {
    const leases = await tx.get(db.collection("agencies").doc(agencyId).collection("leases").where("landlordId", "==", landlordId));
    return Promise.all(leases.docs.map(async (l) => {
      const q = await tx.get(l.ref.collection("ledgerEntries").where("period", ">=", period));
      return tenancyMonth(
        { unitId: l.get("unitId"), balanceCents: l.get("balance.totalCents") ?? 0, ended: l.get("status") === "ended" },
        q.docs.map((d) => ({ id: d.id, ...d.data() }) as LedgerEntry), period,
      );
    }));
  }, { readOnly: true });
}

export async function generateStatement(
  db: Firestore, bucket: Bucket | null, agencyId: string, landlordId: string, period: string, by: string,
): Promise<{ id: string; statement: Statement; pdfPath: string | null }> {
  await assertStatementOpen(db, agencyId, landlordId, period);
  const generatedAt = new Date().toISOString(); // before reading, so nothing saved meanwhile is taken as counted
  const [inputs, tenancies] = await Promise.all([
    gatherInputs(db, agencyId, landlordId, period), tenancyMonths(db, agencyId, landlordId, period),
  ]);
  const statement = buildStatement({ ...inputs, tenancies });
  const col = db.collection("agencies").doc(agencyId).collection("landlordStatements");
  const prior = await col.where("landlordId", "==", landlordId).where("period", "==", period).get();
  const version = prior.size + 1;
  const id = `${landlordId}-${period}-v${version}`;
  let pdfPath: string | null = null;
  if (bucket) {
    pdfPath = `statements/${agencyId}/${id}.pdf`;
    await bucket.file(pdfPath).save(await renderPdf(statement, version), { contentType: "application/pdf" });
  }
  await col.doc(id).create({
    ...statement, version, pdfPath, generatedAt, generatedBy: by,
    countedPaymentIds: inputs.payments.own.map((p) => p.id), leftOutPaymentIds: inputs.payments.leftOut,
  });
  await payoutForStatement(db, agencyId, id, statement, version, by);
  return { id, statement, pdfPath };
}

export function renderPdf(s: Statement, version: number): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    const doc = new PDFDocument({ size: "A4", margin: 40 });
    const chunks: Buffer[] = [];
    doc.on("data", (c: Buffer) => chunks.push(c));
    doc.on("end", () => resolve(Buffer.concat(chunks)));
    doc.on("error", reject);
    const k = (c: number) => formatKes(c);
    const less = (c: number) => (c ? `-${k(c)}` : k(0));
    const monthName = new Date(`${s.period}-01T00:00:00Z`).toLocaleString("en-GB", { month: "long", year: "numeric", timeZone: "UTC" });

    doc.fontSize(18).text(`Landlord statement: ${s.landlordName}`);
    doc.fontSize(11).fillColor("#555").text(`${monthName} · version ${version} · generated ${new Date().toISOString().slice(0, 10)}`);
    doc.moveDown();
    doc.fillColor("#000").fontSize(12);
    const rows: [string, string][] = [
      ["Rent billed", k(s.totals.rentBilledCents)],
      ["Rent collected", k(s.totals.rentCollectedCents)],
      ...(s.totals.waterBilledCents ? [[waterBilledLabel(s.totals), k(s.totals.waterBilledCents)] as [string, string]] : []),
      ["Water collected", k(s.totals.waterCollectedCents)],
      ...(s.totals.serviceCollectedCents ? [["Service charge and other charges collected", k(s.totals.serviceCollectedCents)] as [string, string]] : []),
      ...(s.totals.penaltiesCollectedCents ? [["Late penalties collected", k(s.totals.penaltiesCollectedCents)] as [string, string]] : []),
      ...(s.totals.damageCollectedCents ? [["Damage recovered from tenants", k(s.totals.damageCollectedCents)] as [string, string]] : []),
      ...(s.totals.depositsReceivedCents ? [["Deposits received (held, not paid out)", k(s.totals.depositsReceivedCents)] as [string, string]] : []),
      [`Management commission${s.commission ? ` (${s.commission.label})` : ""}`, less(s.totals.commissionCents)],
      ...(s.totals.commissionVatCents ? [[`VAT on commission (${s.commission!.vatBps / 100}%)`, less(s.totals.commissionVatCents)] as [string, string]] : []),
      [`Tax withheld${s.tax.rateBps ? ` (${s.tax.rateBps / 100}%)` : ""}`, less(s.totals.taxWithheldCents)],
      ["Expenses", less(s.totals.expensesCents)],
      ...(s.totals.advanceRecoveredCents ? [["Advance recovered", less(s.totals.advanceRecoveredCents)] as [string, string]] : []),
    ];
    for (const [label, v] of rows) {
      const y = doc.y;
      doc.text(label, 40, y);
      doc.text(v, 360, y, { width: 190, align: "right" });
    }
    doc.moveTo(40, doc.y + 4).lineTo(550, doc.y + 4).stroke();
    doc.moveDown(0.6).font("Helvetica-Bold");
    const y = doc.y;
    doc.text("Net due to landlord", 40, y);
    doc.text(k(s.totals.netPayoutCents), 360, y, { width: 190, align: "right" });
    doc.font("Helvetica").fontSize(9).fillColor("#555").moveDown(0.5)
      .text(`Tenants, up to ${monthName}: owing ${k(s.totals.arrearsCents)}, paid ahead ${k(-s.totals.creditCents)}.`, 40)
      .text(s.tax.note, 40);
    for (const w of s.warnings) doc.fillColor("#b45309").text(`Note: ${w}`, 40);
    doc.moveDown().fillColor("#000").fontSize(9);

    if (s.carriedItems?.length) {
      doc.font("Helvetica-Bold").text("From earlier months (included above)", 40).font("Helvetica");
      for (const c of s.carriedItems) {
        const yy = doc.y;
        const what = c.kind === "late" ? "payment recorded after that statement was closed" : "payment counted on that statement, since reversed";
        doc.text(`${c.unitId} · ${monthOf(c.period)}: ${what}`, 40, yy, { width: 400 });
        doc.text(k(c.amountCents), 450, yy, { width: 100, align: "right" });
      }
      doc.moveDown();
    }

    if (s.expenseItems?.length) {
      doc.font("Helvetica-Bold").text("Expenses deducted", 40).font("Helvetica");
      for (const e of s.expenseItems) {
        const yy = doc.y;
        doc.text(`${e.unitId ? `${e.unitId} · ` : ""}${e.description}`, 40, yy, { width: 400 });
        doc.text(k(e.amountCents), 450, yy, { width: 100, align: "right" });
      }
      doc.moveDown();
    }

    if (s.advanceItems?.length) {
      doc.font("Helvetica-Bold").text("Advances recovered", 40).font("Helvetica");
      for (const a of s.advanceItems) {
        const yy = doc.y;
        doc.text(`${a.description} · still owed after this month ${k(a.remainingAfterCents)}`, 40, yy, { width: 400 });
        doc.text(k(a.amountCents), 450, yy, { width: 100, align: "right" });
      }
      doc.moveDown();
    }

    unitTable(doc, s, monthName);
    doc.end();
  });
}

/** Money in the unit table: the currency is said once above it, and nothing shows as a dash. */
const cell = (c: number) => (c ? formatKes(c).replace("KES ", "") : "-");

/**
 * One line per unit that adds up from left to right: what was owed before, the month's charges,
 * what was to be paid, what was paid, and the balance. Tenant names are left out: the landlord
 * sees units and amounts only (data minimisation).
 */
function unitTable(doc: PDFKit.PDFDocument, s: Statement, monthName: string): void {
  const L = 40, R = 550, BOTTOM = 780, PAD = 4;
  type Line = Statement["lines"][number];
  const t = s.totals;
  const cols: { head: string; w: number; of: (l: Line) => string; total: string; left?: boolean; group?: boolean; strong?: boolean }[] = [
    { head: "Unit", w: 56, left: true, of: (l) => `${l.unitId}${l.pastTenantsCents ? " *" : ""}`, total: "Total" },
    { head: "Use", w: 58, left: true, of: (l) => l.use, total: "" },
    { head: "Brought\nforward", w: 61, of: (l) => cell(l.broughtForwardCents ?? 0), total: cell(t.broughtForwardCents ?? 0) },
    { head: "Rent", w: 57, group: true, of: (l) => cell(l.rentBilledCents), total: cell(t.rentBilledCents) },
    { head: "Water\nunits", w: 35, group: true, of: (l) => (l.waterUnits ? String(l.waterUnits) : "-"), total: t.waterUnits ? t.waterUnits.toLocaleString("en-KE") : "-" },
    { head: "Water", w: 48, group: true, of: (l) => cell(l.waterBilledCents ?? 0), total: cell(t.waterBilledCents ?? 0) },
    { head: "Other", w: 48, group: true, of: (l) => cell(l.otherBilledCents ?? 0), total: cell(t.otherBilledCents ?? 0) },
    { head: "To be\npaid", w: 61, strong: true, of: (l) => cell(l.dueCents ?? 0), total: cell(t.dueCents ?? 0) },
    { head: "Paid", w: 57, of: (l) => cell(l.paidCents ?? 0), total: cell(t.paidCents ?? 0) },
    { head: "Balance", w: 61, strong: true, of: (l) => cell(l.balanceCents), total: cell(t.balanceCents ?? 0) },
  ];
  const scale = (R - L) / cols.reduce((w, c) => w + c.w, 0);
  let x = L;
  const at = cols.map((c) => { const p = { x, w: c.w * scale }; x += p.w; return p; });
  const put = (text: string, n: number, y: number, bold = false) => doc.font(bold ? "Helvetica-Bold" : "Helvetica")
    .text(text, at[n].x + PAD, y, { width: at[n].w - 2 * PAD, align: cols[n].left ? "left" : "right", lineBreak: text.includes("\n") });
  const rule = (y: number, from = L, to = R, color = "#111", width = 0.8) =>
    doc.moveTo(from, y).lineTo(to, y).lineWidth(width).strokeColor(color).stroke();

  let y = doc.y;
  const head = () => {
    const first = cols.findIndex((c) => c.group), last = cols.length - 1 - [...cols].reverse().findIndex((c) => c.group);
    const from = at[first].x + PAD, to = at[last].x + at[last].w - PAD;
    doc.fontSize(8.5).fillColor("#111").font("Helvetica-Bold").text(`Charges for ${monthName}`, from, y, { width: to - from, align: "center", lineBreak: false });
    rule(y + 12, from, to, "#999", 0.5);
    y += 16;
    cols.forEach((c, n) => put(c.head, n, c.head.includes("\n") ? y : y + 10, true));
    y += 23;
    rule(y);
    y += 1;
  };
  const room = (h: number) => {
    if (y + h <= BOTTOM) return;
    doc.addPage();
    y = 40;
    head();
  };

  if (y + 90 > BOTTOM) { doc.addPage(); y = 40; }
  doc.font("Helvetica-Bold").fontSize(11).fillColor("#111").text("Unit by unit", L, y, { lineBreak: false });
  doc.font("Helvetica").fontSize(8.5).fillColor("#555").text("All amounts in KES", L, y + 2, { width: R - L, align: "right" });
  y += 20;
  head();
  const H = 15;
  s.lines.forEach((l, i) => {
    room(H);
    if (i % 2) doc.rect(L, y, R - L, H).fill("#f5f3f0");
    doc.fontSize(8.5).fillColor("#111");
    cols.forEach((c, n) => put(c.of(l), n, y + 4, c.strong));
    y += H;
  });
  room(H + 3); // never the totals alone without their headings
  rule(y);
  doc.fontSize(8.5).fillColor("#111");
  cols.forEach((c, n) => put(c.total, n, y + 5, true));
  y += H + 3;
  rule(y);

  const kes = (c: number) => formatKes(c);
  const split: [string, number][] = [
    ["rent", t.rentCollectedCents], ["water", t.waterCollectedCents], ["service charge", t.serviceCollectedCents],
    ["late fees", t.penaltiesCollectedCents], ["damage", t.damageCollectedCents], ["deposits", t.depositsReceivedCents],
  ];
  const notes = [
    "Brought forward + charges = to be paid. To be paid - paid = balance. A minus means the tenant has paid ahead.",
    `Paid is made up of ${split.filter(([, c]) => c).map(([n, c]) => `${n} ${kes(c)}`).join(", ") || "nothing this month"}.`,
    ...(s.lines.some((l) => l.otherBilledCents) ? ["Other: late fees, service charge, damage, deposits and corrections."] : []),
    ...(s.lines.some((l) => l.pastTenantsCents) ? ["* Part of this balance belongs to a tenant who has moved out."] : []),
  ];
  if (y + 8 + notes.length * 12 > BOTTOM) { doc.addPage(); y = 40; }
  doc.font("Helvetica").fontSize(8.5).fillColor("#555");
  doc.text(notes.join("\n"), L, y + 8, { width: R - L, lineGap: 2 });
}
