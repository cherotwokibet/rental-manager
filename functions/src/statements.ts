// Landlord statements: gather the month's ledger documents, calculate, store
// a versioned snapshot and a PDF. Statements are never edited; regenerating
// creates the next version.
import type { DocumentSnapshot, Firestore } from "firebase-admin/firestore";
import type { Bucket } from "@google-cloud/storage";
import { buildStatement, Statement, StatementInputs, TenancyMonth, tenancyMonth } from "./domain/statement";
import type { Account, LedgerEntry, UnitUse } from "./domain/types";
import { commissionFor } from "./commission";
import { advancesDue, recurringFor } from "./domain/payouts";
import { Alloc, PaymentRow, pickPayments, Picked } from "./domain/statementCarry";
import { ExportFormat, landlordTables, MIME, toCsv } from "./domain/statementExport";
import { dayInKenya } from "./pdfKit";
import { renderStatementPdf } from "./statementPdf";
import { toXlsx } from "./xlsx";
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
  const [landlord, units, invoices, payments, expenses, extras, empty, properties] = await Promise.all([
    a.collection("landlords").doc(landlordId).get(),
    a.collection("units").where("landlordId", "==", landlordId).get(),
    a.collection("invoices").where("landlordId", "==", landlordId).where("period", "==", period).get(),
    statementPayments(db, agencyId, landlordId, period),
    a.collection("expenses").where("landlordId", "==", landlordId).where("period", "==", period).get(),
    statementExtras(db, agencyId, landlordId),
    a.collection("meterReadings").where("emptyWater.landlordId", "==", landlordId).where("emptyWater.period", "==", period).get(),
    a.collection("properties").where("landlordId", "==", landlordId).get(),
  ]);
  if (!landlord.exists) throw new Error(`no landlord ${landlordId}`);
  const agencyPays = new Map(properties.docs.filter((p) => p.get("waterPaidBy") === "agency").map((p) => [p.id, p.get("name") as string]));
  // The agency pays that bill out of the tenants' water money: as an expense it would count twice.
  const waterBills = [
    ...expenses.docs.filter((d) => d.get("cancelled") !== true).map((d) => ({ category: d.get("category"), propertyId: d.get("propertyId") as string })),
    ...extras.recurring.filter((r) => r.startPeriod <= period && (r.endPeriod == null || r.endPeriod >= period)),
  ].filter((e) => e.category === "Water bill" && agencyPays.has(e.propertyId));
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
    billed: invoices.docs.filter((d) => d.get("cancelled") !== true).flatMap((d) =>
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
    agencyWaterUnitIds: units.docs.filter((u) => agencyPays.has(u.get("propertyId"))).map((u) => u.id),
    waterBillTwice: [...new Set(waterBills.map((e) => agencyPays.get(e.propertyId)!))],
    emptyWater: empty.docs.map((d) => ({
      unitId: d.get("unitId"), units: d.get("emptyWater.units"), parts: d.get("emptyWater.parts"), amountCents: d.get("emptyWater.amountCents"),
    })).sort((x, y) => x.unitId.localeCompare(y.unitId, "en", { numeric: true })),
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
    const agency = await db.collection("agencies").doc(agencyId).get();
    pdfPath = `statements/${agencyId}/${id}.pdf`;
    await bucket.file(pdfPath).save(await renderStatementPdf(statement, {
      version, generatedAt, agencyName: agency.get("name") ?? "Your letting agent", agencyPhone: agency.get("phone") ?? null,
    }), { contentType: "application/pdf" });
  }
  await col.doc(id).create({
    ...statement, version, pdfPath, generatedAt, generatedBy: by,
    countedPaymentIds: inputs.payments.own.map((p) => p.id), leftOutPaymentIds: inputs.payments.leftOut,
  });
  await payoutForStatement(db, agencyId, id, statement, version, by);
  return { id, statement, pdfPath };
}

export class StatementExportError extends Error {}

/** A stored statement as an Excel file or a CSV, with the figures of its PDF: nothing is worked out again. */
export async function exportStatement(db: Firestore, agencyId: string, statementId: string, format: Exclude<ExportFormat, "pdf">) {
  const a = db.collection("agencies").doc(agencyId);
  const [st, agency] = await Promise.all([a.collection("landlordStatements").doc(statementId).get(), a.get()]);
  if (!st.exists) throw new StatementExportError("No such statement");
  const s = st.data() as Statement & { version: number; generatedAt: string };
  const tables = landlordTables(s, { version: s.version, agencyName: agency.get("name") ?? "Your letting agent", made: dayInKenya(s.generatedAt) });
  const file = format === "xlsx" ? toXlsx(tables) : Buffer.from(toCsv(tables[0]), "utf8");
  return { fileName: `landlord-statement-${st.id}.${format}`, contentType: MIME[format], fileBase64: file.toString("base64"), bytes: file.length };
}
