// Tenant and unit statements as PDFs, for office staff and caretakers. The PDF
// goes straight back to the caller (nothing stored), and each one made is noted
// in statementLog so the office can see who printed what.
import type { Firestore } from "firebase-admin/firestore";
import type { LedgerEntry } from "./domain/types";
import {
  overlaps, Range, rangeLabel, statementFileName, TenancyInfo, TenancyStatement, tenancyStatement, TenantStatementError,
} from "./domain/tenantStatement";
import { ExportFormat, MIME, tenantTables, toCsv } from "./domain/statementExport";
import { renderTenantStatementPdf } from "./tenantStatementPdf";
import { toXlsx } from "./xlsx";
import { dayInKenya } from "./pdfKit";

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

/** Builds the statement as a PDF, an Excel file or a CSV, and notes who made it. */
export async function makeTenantStatement(
  db: Firestore, agencyId: string, r: StatementRequest, by: { uid: string; name: string; role: string }, format: ExportFormat = "pdf",
) {
  const s = await buildTenantStatement(db, agencyId, r);
  const now = new Date();
  const file = format === "pdf" ? await renderTenantStatementPdf(s, by.name, now)
    : format === "xlsx" ? toXlsx(tenantTables(s, dayInKenya(now.toISOString())))
      : Buffer.from(toCsv(tenantTables(s, "")[0]), "utf8");
  await db.collection("agencies").doc(agencyId).collection("statementLog").add({
    kind: "tenant_statement", scope: r.scope, unitId: r.unitId, leaseId: r.leaseId ?? null,
    format, from: r.range.from, to: r.range.to, by: by.uid, byName: by.name, role: by.role, at: now.toISOString(),
    tenancies: s.sections.length,
  });
  return {
    fileName: s.fileName.replace(/pdf$/, format), contentType: MIME[format], fileBase64: file.toString("base64"), bytes: file.length,
    // An app page opened before the last update still looks for the PDF here.
    ...(format === "pdf" ? { pdfBase64: file.toString("base64") } : {}),
    sections: s.sections.map((x) => ({
      leaseId: x.tenancy.leaseId, tenantName: x.tenancy.tenantName, openingCents: x.openingCents,
      chargedCents: x.chargedCents, paidCents: x.paidCents, closingCents: x.closingCents, lines: x.rows.length,
    })),
  };
}
