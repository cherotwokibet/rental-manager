// Keeps each tenant's phone, email and ID number their own (see domain/tenantIdentity.ts).
// Checks run inside the same transaction as the write, so two offices typing the
// same number at once cannot both save it.
import type { DocumentReference, Firestore, Transaction } from "firebase-admin/firestore";
import type { Auth } from "firebase-admin/auth";
import { Clash, clashMessage, ContactField, emailKey, idKey, joinProblem, sameName, storedPhoneForms } from "./domain/tenantIdentity";
import { retireTenantEmail } from "./tenantLogin";

export class ContactClashError extends Error {
  constructor(public clashes: Clash[]) { super(clashMessage(clashes)); }
}
export class TenantJoinError extends Error {}

export interface ContactDetails { phone?: string | null; email?: string | null; idNumber?: string | null; name?: string | null }

/**
 * Other tenant records (not [exceptTenantId], not ones joined into another) that
 * already have this phone, email or ID number. All reads: call before any write
 * in the transaction.
 */
export async function findClashes(
  tx: Transaction, agency: DocumentReference, d: ContactDetails, exceptTenantId?: string | null,
): Promise<Clash[]> {
  const tenants = agency.collection("tenants");
  const hits = new Map<string, { name: string; fields: Set<ContactField> }>();
  const note = (docs: FirebaseFirestore.QueryDocumentSnapshot[], f: ContactField) => {
    for (const t of docs) {
      if (t.id === exceptTenantId || t.get("mergedInto")) continue;
      const h = hits.get(t.id) ?? { name: (t.get("name") as string) ?? "A tenant", fields: new Set<ContactField>() };
      h.fields.add(f);
      hits.set(t.id, h);
    }
  };
  const phoneForms = d.phone ? storedPhoneForms(d.phone) : [];
  if (phoneForms.length) note((await tx.get(tenants.where("phones", "array-contains-any", phoneForms))).docs, "phone");
  const email = emailKey(d.email);
  if (email) note((await tx.get(tenants.where("email", "==", email))).docs, "email");
  const key = idKey(d.idNumber);
  if (key) {
    note((await tx.get(tenants.where("idKey", "==", key))).docs, "idNumber");
    // Records saved before idKey existed (tools/import-pilot backfill-tenant-keys adds it).
    const forms = [...new Set([String(d.idNumber).trim(), key])].slice(0, 10);
    note((await tx.get(tenants.where("idNumber", "in", forms))).docs, "idNumber");
  }
  const out: Clash[] = [];
  for (const [tenantId, h] of hits) {
    const leases = await tx.get(agency.collection("leases").where("tenantId", "==", tenantId));
    const units = leases.docs.filter((l) => l.get("status") === "active").map((l) => l.get("unitId") as string).sort();
    const formerUnits = [...new Set(leases.docs.filter((l) => l.get("status") !== "active").map((l) => l.get("unitId") as string))].sort();
    out.push({ tenantId, name: h.name, fields: [...h.fields], units, formerUnits, ...(d.name != null ? { sameName: sameName(d.name, h.name) } : {}) });
  }
  return out.sort((a, b) => a.name.localeCompare(b.name));
}

/** Takes a phone/email off former tenants' records (the number now belongs to someone else). Writes only. */
export function takeFromFormer(tx: Transaction, agency: DocumentReference, clashes: Clash[], d: ContactDetails, snaps: Map<string, FirebaseFirestore.DocumentSnapshot>, by: string) {
  const forms = new Set(d.phone ? storedPhoneForms(d.phone) : []);
  for (const c of clashes) {
    const t = snaps.get(c.tenantId);
    if (!t) continue;
    const update: Record<string, unknown> = { contactReleasedBy: by, contactReleasedAt: new Date().toISOString() };
    if (c.fields.includes("phone")) update.phones = ((t.get("phones") as string[] | undefined) ?? []).filter((p) => !forms.has(p));
    if (c.fields.includes("email")) update.email = null;
    tx.update(agency.collection("tenants").doc(c.tenantId), update);
  }
}

/**
 * Office: "Same person". The tenancy [leaseId] (and every other tenancy on its
 * tenant record) moves to the record [intoTenantId]; phones are combined, the
 * email and ID number are kept where only one record has them. The old record
 * stays, marked mergedInto, with no contact details, so nothing finds it again.
 */
export async function joinTenantRecords(
  db: Firestore, auth: Auth | undefined, agencyId: string, leaseId: string, intoTenantId: string, by: string,
): Promise<{ tenantId: string; leaseIds: string[] }> {
  const agency = db.collection("agencies").doc(agencyId);
  const r = await db.runTransaction(async (tx) => {
    const lease = await tx.get(agency.collection("leases").doc(leaseId));
    if (!lease.exists) throw new TenantJoinError(`No tenancy ${leaseId}`);
    const fromId = lease.get("tenantId") as string;
    if (fromId === intoTenantId) throw new TenantJoinError("These tenancies are already on one tenant record.");
    const [from, into] = await Promise.all([tx.get(agency.collection("tenants").doc(fromId)), tx.get(agency.collection("tenants").doc(intoTenantId))]);
    if (!into.exists || into.get("mergedInto")) throw new TenantJoinError("That tenant record no longer exists.");
    const problem = joinProblem({ name: from.get("name"), idNumber: from.get("idNumber") }, { name: into.get("name"), idNumber: into.get("idNumber") });
    if (problem) throw new TenantJoinError(problem);
    const fromEmail = emailKey(from.get("email")), intoEmail = emailKey(into.get("email"));
    const email = intoEmail ?? fromEmail;
    const idNumber = (into.get("idNumber") as string | null) ?? (from.get("idNumber") as string | null) ?? null;
    const phones = [...new Set([...((into.get("phones") as string[] | undefined) ?? []), ...((from.get("phones") as string[] | undefined) ?? [])])];
    // The joined details must not belong to a third person.
    const others = (await findClashes(tx, agency, { email: fromEmail, idNumber: from.get("idNumber") }, intoTenantId))
      .filter((c) => c.tenantId !== fromId);
    const phoneOthers = [];
    for (const p of (from.get("phones") as string[] | undefined) ?? []) {
      phoneOthers.push(...(await findClashes(tx, agency, { phone: p }, intoTenantId)).filter((c) => c.tenantId !== fromId));
    }
    const third = [...others, ...phoneOthers];
    if (third.length) throw new ContactClashError(third);
    const moved = await tx.get(agency.collection("leases").where("tenantId", "==", fromId));
    const now = new Date().toISOString();
    tx.update(into.ref, {
      phones, email: email ?? null, idNumber, idKey: idKey(idNumber),
      joined: [...((into.get("joined") as string[] | undefined) ?? []), fromId], contactUpdatedBy: by, contactUpdatedAt: now,
    });
    tx.update(from.ref, { mergedInto: intoTenantId, mergedBy: by, mergedAt: now, phones: [], email: null, idKey: null });
    for (const l of moved.docs) tx.update(l.ref, { tenantId: intoTenantId, previousTenantIds: [...((l.get("previousTenantIds") as string[] | undefined) ?? []), fromId] });
    return { leaseIds: moved.docs.map((l) => l.id), oldEmail: fromEmail !== email ? fromEmail : null };
  });
  // An account made for the old email stops opening the moved tenancies.
  if (auth && r.oldEmail) for (const id of r.leaseIds) await retireTenantEmail(auth, r.oldEmail, agencyId, id);
  return { tenantId: intoTenantId, leaseIds: r.leaseIds };
}

/** Each tenant record's details with the units it rents now, for the month-end check. */
export async function tenantContactRows(db: Firestore, agencyId: string) {
  const a = db.collection("agencies").doc(agencyId);
  const [tenants, leases] = await Promise.all([a.collection("tenants").get(), a.collection("leases").where("status", "==", "active").get()]);
  const units = new Map<string, string[]>();
  for (const l of leases.docs) units.set(l.get("tenantId"), [...(units.get(l.get("tenantId")) ?? []), l.get("unitId")]);
  return tenants.docs.filter((t) => !t.get("mergedInto")).map((t) => ({
    tenantId: t.id, name: (t.get("name") as string) ?? "Tenant", units: (units.get(t.id) ?? []).sort(),
    phones: (t.get("phones") as string[] | undefined) ?? [], email: (t.get("email") as string | null) ?? null,
    idNumber: (t.get("idNumber") as string | null) ?? null,
  }));
}

export interface TenantMatch { tenantId: string; name: string; phone: string | null; email: string | null; idNumber: string | null; units: string[]; formerUnits: string[] }

/** "Same person" picker: tenants whose name, phone, email or ID number contain [q]. At most 10. */
export async function searchTenants(db: Firestore, agencyId: string, q: string): Promise<TenantMatch[]> {
  const text = q.trim().toLowerCase();
  if (text.length < 2) return [];
  const digits = text.replace(/\D/g, "");
  const phoneNeedle = digits.length >= 4 ? digits.replace(/^0/, "") : null;
  const a = db.collection("agencies").doc(agencyId);
  const [tenants, leases] = await Promise.all([a.collection("tenants").get(), a.collection("leases").get()]);
  const out: TenantMatch[] = [];
  for (const t of tenants.docs) {
    if (t.get("mergedInto")) continue;
    const name = String(t.get("name") ?? "");
    const phones = ((t.get("phones") as string[] | undefined) ?? []);
    const email = (t.get("email") as string | null) ?? null;
    const id = (t.get("idNumber") as string | null) ?? null;
    const hit = name.toLowerCase().includes(text) || (email ?? "").includes(text) ||
      (!!phoneNeedle && phones.some((p) => p.replace(/\D/g, "").includes(phoneNeedle))) ||
      (!!idKey(text) && idKey(id) === idKey(text));
    if (!hit) continue;
    const mine = leases.docs.filter((l) => l.get("tenantId") === t.id);
    out.push({
      tenantId: t.id, name, phone: phones[0] ?? null, email, idNumber: id,
      units: mine.filter((l) => l.get("status") === "active").map((l) => l.get("unitId") as string).sort(),
      formerUnits: [...new Set(mine.filter((l) => l.get("status") !== "active").map((l) => l.get("unitId") as string))].sort(),
    });
    if (out.length >= 10) break;
  }
  return out.sort((x, y) => x.name.localeCompare(y.name));
}
