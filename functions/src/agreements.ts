// Agreements on file: tenancy (per tenancy), management (per landlord), caretaker
// (per caretaker) and house rules (per building). The office uploads the signed copy
// to Storage at agreements/{agencyId}/{agreementId}/{file} and then calls saveAgreement;
// or drafts a tenancy agreement from the tenancy's figures (makeTenancyDraft).
// Tenants and caretakers list and open theirs through myAgreements / openAgreement,
// so the rules for who sees what live here in one place.
//   agencies/{a}/agreements/{id}   staff read; only functions write
import type { Firestore } from "firebase-admin/firestore";
import type { Bucket } from "@google-cloud/storage";
import PDFDocument from "pdfkit";
import {
  AgreementError, AgreementKind, checkAgreement, checkFile, Clause, KIND_LABELS, tenancyClauses, TenancyTerms,
} from "./domain/agreement";
import { lateFeeText, termsFromDocs } from "./domain/charges";
import { regimeFor } from "./domain/tenancyNotice";
import { nairobiDate } from "./domain/reminders";

export { AgreementError };

export interface Caller { uid: string; role: string; leaseId?: string; unitId?: string; propertyIds?: string[] }

/** Office: record an uploaded signed copy. Replaces the earlier one of the same party. */
export async function saveAgreement(db: Firestore, bucket: Bucket | null, agencyId: string, raw: Record<string, unknown>, by: { uid: string; role: string }) {
  const a = db.collection("agencies").doc(agencyId);
  const input = checkAgreement(raw);
  if ((input.kind === "management" || input.kind === "caretaker") && by.role !== "admin") {
    throw new AgreementError("Only an admin can file landlord and caretaker agreements");
  }
  const id = String(raw.id ?? "");
  if (!/^[A-Za-z0-9]{10,40}$/.test(id)) throw new AgreementError("Upload the file first");
  const fileName = checkFile(raw.fileName, raw.contentType, raw.size);
  const path = `agreements/${agencyId}/${id}/${fileName}`;
  if (bucket) {
    const [exists] = await bucket.file(path).exists();
    if (!exists) throw new AgreementError("The file did not upload; try again");
  }
  const party = await partyOf(db, agencyId, input);
  const now = new Date().toISOString();
  const doc = {
    ...input, ...party, id, path, fileName, contentType: String(raw.contentType), size: raw.size,
    source: "upload", signed: true, status: "active", createdAt: now, createdBy: by.uid,
  };
  await replaceEarlier(db, agencyId, doc, id);
  await a.collection("agreements").doc(id).set(doc);
  return doc;
}

/** Names shown in lists, and the building(s) an agreement belongs to. */
async function partyOf(db: Firestore, agencyId: string, i: ReturnType<typeof checkAgreement>) {
  const a = db.collection("agencies").doc(agencyId);
  if (i.kind === "tenancy") {
    const l = await a.collection("leases").doc(i.leaseId!).get();
    if (!l.exists) throw new AgreementError("No such tenancy");
    const u = await a.collection("units").doc(l.get("unitId")).get();
    const t = l.get("tenantName") ?? (await a.collection("tenants").doc(l.get("tenantId") ?? "-").get()).get("name");
    return { partyName: t ?? "Tenant", unitId: l.get("unitId"), landlordId: l.get("landlordId") ?? null, propertyIds: [u.get("propertyId")].filter(Boolean) };
  }
  if (i.kind === "management") {
    const l = await a.collection("landlords").doc(i.landlordId!).get();
    if (!l.exists) throw new AgreementError("No such landlord");
    const props = await a.collection("properties").where("landlordId", "==", l.id).get();
    return { partyName: l.get("name") ?? l.id, propertyIds: props.docs.map((d) => d.id) };
  }
  if (i.kind === "caretaker") {
    const m = await a.collection("members").doc(i.memberUid!).get();
    if (!m.exists || m.get("role") !== "caretaker") throw new AgreementError("No such caretaker");
    return { partyName: m.get("name") ?? "Caretaker", propertyIds: (m.get("propertyIds") as string[]) ?? [] };
  }
  const p = await a.collection("properties").doc(i.propertyIds![0]).get();
  if (!p.exists) throw new AgreementError("No such building");
  return { partyName: p.get("name") ?? p.id };
}

/** The newest agreement of a party is the one in force; earlier ones are kept, marked replaced. */
async function replaceEarlier(db: Firestore, agencyId: string, d: Record<string, unknown>, keep: string) {
  const col = db.collection(`agencies/${agencyId}/agreements`);
  const key = d.kind === "tenancy" ? ["leaseId", d.leaseId] : d.kind === "management" ? ["landlordId", d.landlordId]
    : d.kind === "caretaker" ? ["memberUid", d.memberUid] : null;
  const q = key ? await col.where(key[0] as string, "==", key[1]).get() : await col.where("kind", "==", "house_rules").where("propertyIds", "array-contains", (d.propertyIds as string[])[0]).get();
  await Promise.all(q.docs.filter((x) => x.id !== keep && x.get("kind") === d.kind && x.get("status") === "active").map((x) => x.ref.update({ status: "replaced", replacedBy: keep })));
}

/** Office: change who can see a landlord's or caretaker's agreement, or retire one. */
export async function updateAgreement(db: Firestore, agencyId: string, id: string, raw: Record<string, unknown>, by: { uid: string; role: string }) {
  const ref = db.doc(`agencies/${agencyId}/agreements/${id}`);
  const d = await ref.get();
  if (!d.exists) throw new AgreementError("No such agreement");
  if ((d.get("kind") === "management" || d.get("kind") === "caretaker") && by.role !== "admin") throw new AgreementError("Only an admin can change this agreement");
  const patch: Record<string, unknown> = { updatedAt: new Date().toISOString(), updatedBy: by.uid };
  if (typeof raw.sharedWithTenants === "boolean" && (d.get("kind") === "management" || d.get("kind") === "caretaker")) patch.sharedWithTenants = raw.sharedWithTenants;
  if (raw.status === "replaced" || raw.status === "active") patch.status = raw.status;
  await ref.update(patch);
  return { ok: true };
}

/** Office: draft a tenancy agreement from the tenancy's figures, as a PDF to print and sign. */
export async function makeTenancyDraft(db: Firestore, bucket: Bucket | null, agencyId: string, leaseId: string, by: string) {
  const a = db.collection("agencies").doc(agencyId);
  const lease = await a.collection("leases").doc(leaseId).get();
  if (!lease.exists) throw new AgreementError("No such tenancy");
  const [unit, tenant, landlord, agency] = await Promise.all([
    a.collection("units").doc(lease.get("unitId")).get(),
    a.collection("tenants").doc(lease.get("tenantId") ?? "-").get(),
    a.collection("landlords").doc(lease.get("landlordId") ?? "-").get(),
    a.get(),
  ]);
  const terms = termsFromDocs(agency, landlord.exists ? landlord : null, lease);
  const period = String(lease.get("startDate") ?? nairobiDate(new Date())).slice(0, 7);
  const t: TenancyTerms = {
    agencyName: agency.get("name") ?? "The agent", landlordName: landlord.get("name") ?? "The landlord",
    tenantName: tenant.get("name") ?? lease.get("tenantName") ?? "Tenant", tenantId: tenant.get("idNumber") ?? null,
    tenantPhone: (tenant.get("phones") as string[] | undefined)?.[0] ?? null,
    unitCode: lease.get("unitId"), unitLabel: unit.get("label") ?? null, buildingName: unit.get("propertyName") ?? "",
    use: unit.get("use") ?? "residential", startDate: lease.get("termStart") ?? lease.get("startDate") ?? null, endDate: lease.get("endDate") ?? null,
    rentCents: lease.get("rentCents") ?? 0, depositCents: lease.get("depositHeldCents") ?? unit.get("depositCents") ?? 0,
    charges: ((lease.get("charges") as { name?: string; label?: string; amountCents: number }[] | undefined) ?? []).map((c) => ({ name: c.name ?? c.label ?? "Charge", amountCents: c.amountCents })),
    dueDay: terms.dueDay, lateFee: lateFeeText(terms.penalty, period, terms.dueDay), paybill: landlord.get("paybill.shortcode") ?? null,
    regime: regimeFor({ use: unit.get("use") }, { rentCents: lease.get("rentCents") ?? 0, startDate: lease.get("termStart") ?? lease.get("startDate"), endDate: lease.get("endDate") }),
  };
  const clauses = tenancyClauses(t);
  const pdf = await renderAgreementPdf(t, clauses);
  const ref = a.collection("agreements").doc();
  const fileName = `tenancy-agreement-${t.unitCode}-draft.pdf`;
  const path = `agreements/${agencyId}/${ref.id}/${fileName}`;
  if (bucket) await bucket.file(path).save(pdf, { contentType: "application/pdf" });
  const doc = {
    id: ref.id, kind: "tenancy", leaseId, unitId: t.unitCode, landlordId: lease.get("landlordId") ?? null,
    propertyIds: [unit.get("propertyId")].filter(Boolean), partyName: t.tenantName, title: null, signedOn: null,
    sharedWithTenants: false, path: bucket ? path : null, fileName, contentType: "application/pdf", size: pdf.length,
    source: "template", signed: false, status: "active", clauses: clauses.map((c) => ({ n: c.n, title: c.title })),
    createdAt: new Date().toISOString(), createdBy: by,
  };
  // A draft does not replace a signed agreement already on file.
  const signed = (await a.collection("agreements").where("leaseId", "==", leaseId).get()).docs.some((d) => d.get("status") === "active" && d.get("signed"));
  if (signed) (doc as Record<string, unknown>).status = "draft";
  else await replaceEarlier(db, agencyId, doc, ref.id);
  await ref.set(doc);
  return { ...doc, pdfBase64: pdf.toString("base64") };
}

/** What [c] may see, and why. */
async function visibleTo(db: Firestore, agencyId: string, c: Caller) {
  const a = db.collection("agencies").doc(agencyId);
  const col = a.collection("agreements");
  const active = (d: FirebaseFirestore.QueryDocumentSnapshot) => d.get("status") === "active";
  if (c.role === "tenant") {
    const unit = await a.collection("units").doc(c.unitId ?? "-").get();
    const propertyId = unit.get("propertyId") as string | undefined;
    const lease = await a.collection("leases").doc(c.leaseId ?? "-").get();
    const [own, building, landlord] = await Promise.all([
      col.where("leaseId", "==", c.leaseId ?? "-").get(),
      propertyId ? col.where("propertyIds", "array-contains", propertyId).get() : null,
      lease.get("landlordId") ? col.where("landlordId", "==", lease.get("landlordId")).where("kind", "==", "management").get() : null,
    ]);
    const shared = [...(building?.docs ?? []), ...(landlord?.docs ?? [])]
      .filter((d) => d.get("kind") !== "tenancy" && d.get("sharedWithTenants") === true);
    return { docs: dedupe([...own.docs.filter(active), ...shared.filter(active)]), propertyId, landlordId: lease.get("landlordId") as string | undefined };
  }
  if (c.role === "caretaker") {
    const own = await col.where("memberUid", "==", c.uid).get();
    const rules = (c.propertyIds ?? []).length ? await col.where("kind", "==", "house_rules").where("propertyIds", "array-contains-any", (c.propertyIds ?? []).slice(0, 30)).get() : null;
    return { docs: dedupe([...own.docs, ...(rules?.docs ?? [])].filter(active)) };
  }
  throw new AgreementError("Not allowed");
}

const dedupe = <T extends { id: string }>(xs: T[]) => [...new Map(xs.map((x) => [x.id, x])).values()];

/** Tenant or caretaker: their agreements, and who looks after the building. */
export async function myAgreements(db: Firestore, agencyId: string, c: Caller) {
  const a = db.collection("agencies").doc(agencyId);
  const v = await visibleTo(db, agencyId, c);
  const order: AgreementKind[] = ["tenancy", "house_rules", "management", "caretaker"];
  const agreements = v.docs
    .map((d) => ({ id: d.id, kind: d.get("kind") as AgreementKind, label: d.get("title") || KIND_LABELS[d.get("kind") as AgreementKind],
      partyName: d.get("partyName") ?? null, signedOn: d.get("signedOn") ?? null, signed: d.get("signed") !== false,
      fileName: d.get("fileName"), contentType: d.get("contentType"), createdAt: d.get("createdAt") }))
    .sort((x, y) => order.indexOf(x.kind) - order.indexOf(y.kind));
  let contacts: Record<string, unknown> | null = null;
  if (c.role === "tenant") {
    const [agency, landlord, caretakers] = await Promise.all([
      a.get(),
      v.landlordId ? a.collection("landlords").doc(v.landlordId).get() : null,
      v.propertyId ? a.collection("members").where("role", "==", "caretaker").where("propertyIds", "array-contains", v.propertyId).get() : null,
    ]);
    contacts = {
      agencyName: agency.get("name") ?? null, agencyPhone: agency.get("phone") ?? null,
      landlordName: landlord?.get("name") ?? null,
      caretakers: (caretakers?.docs ?? []).filter((d) => !d.get("disabled")).map((d) => ({ name: d.get("name") ?? "Caretaker", phone: d.get("phone") ?? null })),
    };
  }
  return { agreements, contacts };
}

/** Anyone allowed: the file itself, as base64 (files are at most 8 MB). */
export async function openAgreement(db: Firestore, bucket: Bucket, agencyId: string, id: string, c: Caller) {
  const d = await db.doc(`agencies/${agencyId}/agreements/${id}`).get();
  if (!d.exists || !d.get("path")) throw new AgreementError("No such agreement");
  if (c.role !== "admin" && c.role !== "accounts") {
    const v = await visibleTo(db, agencyId, c);
    if (!v.docs.some((x) => x.id === id)) throw new AgreementError("Not allowed");
  }
  const [content] = await bucket.file(d.get("path")).download();
  await db.collection(`agencies/${agencyId}/agreements/${id}/opens`).add({ uid: c.uid, role: c.role, at: new Date().toISOString() });
  return { fileName: d.get("fileName"), contentType: d.get("contentType"), base64: content.toString("base64") };
}

export function renderAgreementPdf(t: TenancyTerms, clauses: Clause[]): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    const doc = new PDFDocument({ size: "A4", margin: 56, info: { Title: `Tenancy agreement ${t.unitCode}` } });
    const chunks: Buffer[] = [];
    doc.on("data", (c: Buffer) => chunks.push(c));
    doc.on("end", () => resolve(Buffer.concat(chunks)));
    doc.on("error", reject);
    const maroon = "#5E0202";
    doc.rect(0, 0, 595, 6).fill(maroon);
    doc.font("Helvetica-Bold").fontSize(18).fillColor(maroon).text("TENANCY AGREEMENT", 56, 40, { width: 483, align: "center" });
    doc.font("Helvetica").fontSize(9).fillColor("#888").text("Draft made from the tenancy's details. Read, sign and keep a signed copy; upload it to the app.", { width: 483, align: "center" });
    doc.moveDown(1.2).fontSize(10.5).fillColor("#111");
    const party = (label: string, name: string, extra?: string | null) => {
      doc.font("Helvetica-Bold").text(`${label}: `, { continued: true }).font("Helvetica").text(`${name}${extra ? `, ${extra}` : ""}`);
    };
    party("Landlord", t.landlordName, `acting through ${t.agencyName} (the agent)`);
    party("Tenant", t.tenantName, [t.tenantId ? `ID ${t.tenantId}` : null, t.tenantPhone].filter(Boolean).join(", ") || null);
    party("Premises", `${t.unitLabel || t.unitCode}, ${t.buildingName}`);
    doc.moveDown(0.8);
    for (const c of clauses) {
      doc.font("Helvetica-Bold").fontSize(10.5).fillColor("#111").text(`${c.n}. ${c.title}`);
      doc.font("Helvetica").fontSize(10).fillColor("#222").text(c.text, { lineGap: 1.5 });
      doc.moveDown(0.5);
    }
    if (doc.y > 640) doc.addPage();
    doc.moveDown(1).font("Helvetica-Bold").fontSize(10).fillColor("#111").text("Signed");
    doc.font("Helvetica").moveDown(1.2);
    for (const who of [`For the landlord (${t.agencyName}, agent)`, `Tenant (${t.tenantName})`, "Witness"]) {
      doc.text(`${who}: ______________________________   Date: ______________`);
      doc.moveDown(1.1);
    }
    doc.end();
  });
}
