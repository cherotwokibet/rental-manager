// Landlord statements: gather the month's ledger documents, calculate, store
// a versioned snapshot and a PDF. Statements are never edited; regenerating
// creates the next version.
import type { DocumentSnapshot, Firestore } from "firebase-admin/firestore";
import type { Bucket } from "@google-cloud/storage";
import PDFDocument from "pdfkit";
import { buildStatement, Statement, StatementInputs } from "./domain/statement";
import { formatKes } from "./domain/ledger";
import type { Account, UnitUse } from "./domain/types";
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

export async function generateStatement(
  db: Firestore, bucket: Bucket | null, agencyId: string, landlordId: string, period: string, by: string,
): Promise<{ id: string; statement: Statement; pdfPath: string | null }> {
  await assertStatementOpen(db, agencyId, landlordId, period);
  const generatedAt = new Date().toISOString(); // before reading, so nothing saved meanwhile is taken as counted
  const inputs = await gatherInputs(db, agencyId, landlordId, period);
  const statement = buildStatement(inputs);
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
      .text(`Tenant balances when generated: arrears ${k(s.totals.arrearsCents)}, in credit ${k(-s.totals.creditCents)}.`, 40)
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

    // Unit table. Tenant names are omitted: the landlord sees units and amounts only (data minimisation).
    const cols = [40, 95, 155, 222, 292, 352, 419, 487];
    const head = ["Unit", "Use", "Rent billed", "Rent paid", "Water units", "Water billed", "Water paid", "Balance"];
    const row = (cells: string[], bold = false) => {
      if (doc.y > 780) doc.addPage();
      const yy = doc.y;
      doc.font(bold ? "Helvetica-Bold" : "Helvetica");
      cells.forEach((c, i) => doc.text(c, cols[i], yy, { width: i < 2 ? 53 : i === 4 ? 57 : 65, align: i < 2 ? "left" : "right", lineBreak: false }));
      doc.moveDown(0.4);
    };
    row(head, true);
    for (const l of s.lines) {
      row([l.unitId, l.use, k(l.rentBilledCents), k(l.rentCollectedCents), l.waterUnits ? String(l.waterUnits) : "-", k(l.waterBilledCents ?? 0), k(l.waterCollectedCents), k(l.balanceCents)]);
    }
    doc.end();
  });
}
