// One person, one tenant record. A tenant's phone, email and ID number belong to
// that person alone; someone renting two units (or coming back later) keeps one
// record that all their tenancies point to. Pure logic; tenantIdentity.ts reads
// and writes Firestore.

export type ContactField = "phone" | "email" | "idNumber";

/** "12 345 678" / "a1234567" -> "12345678" / "A1234567": how ID and passport numbers are compared. */
export function idKey(raw: unknown): string | null {
  const k = String(raw ?? "").toUpperCase().replace(/[^0-9A-Z]/g, "");
  return k.length >= 4 ? k : null;
}

export function emailKey(raw: unknown): string | null {
  const e = String(raw ?? "").trim().toLowerCase();
  return e || null;
}

/** 254712345678 -> the ways a number may be stored: 254712345678, 0712345678, +254712345678. */
export function storedPhoneForms(phone254: string): string[] {
  const d = String(phone254 ?? "").replace(/\D/g, "");
  if (!/^254\d{9}$/.test(d)) return d ? [d] : [];
  return [d, `0${d.slice(3)}`, `+${d}`];
}

/** 254712345678 -> "0712 345 678". */
export function showPhone(p: string): string {
  const d = String(p).replace(/\D/g, "");
  const local = d.startsWith("254") ? `0${d.slice(3)}` : d;
  return local.length === 10 ? `${local.slice(0, 4)} ${local.slice(4, 7)} ${local.slice(7)}` : p;
}

/** Another tenant record that already has one of the details. */
export interface Clash {
  tenantId: string;
  name: string;
  fields: ContactField[];
  /** Units they rent now. Empty: a former tenant. */
  units: string[];
  /** Units they rented before (for former tenants). */
  formerUnits: string[];
}

const FIELD = { phone: "phone", email: "email", idNumber: "ID number" } as const;

function list(xs: string[]): string {
  return xs.length <= 1 ? xs.join("") : `${xs.slice(0, -1).join(", ")} and ${xs.at(-1)}`;
}

function who(c: Clash): string {
  if (c.units.length) return `${c.name} (${list(c.units)})`;
  return c.formerUnits.length ? `${c.name}, a former tenant of ${list(c.formerUnits)}` : c.name;
}

/** Plain words for the office: whose details these already are, and what to do. */
export function clashMessage(clashes: Clash[]): string {
  const parts = clashes.map((c) => `${who(c)} already has this ${list(c.fields.map((f) => FIELD[f]))}`);
  const one = clashes.length === 1 ? clashes[0] : null;
  const tail = one
    ? ` A phone, email or ID number can belong to only one tenant. If this is ${one.name}, choose "Same person"${one.units.length ? "" : " (a returning tenant)"}; otherwise enter this tenant's own details.`
    : " A phone, email or ID number can belong to only one tenant. Enter this tenant's own details.";
  return `${parts.join("; ")}.${tail}`;
}

/**
 * A former tenant's old phone or email may now be someone else's (Safaricom gives
 * unused numbers to new customers). Staff may move it to the new tenant then;
 * never an ID number, and never from someone who still rents a unit.
 */
export function canTakeFromFormer(clashes: Clash[]): boolean {
  return clashes.length > 0 && clashes.every((c) => c.units.length === 0 && !c.fields.includes("idNumber"));
}

/** Two records may be joined only if their ID numbers (when both are known) agree. */
export function joinProblem(a: { idNumber?: string | null }, b: { idNumber?: string | null }): string | null {
  const ka = idKey(a.idNumber), kb = idKey(b.idNumber);
  if (ka && kb && ka !== kb) return "Their ID numbers are different, so these are two different people.";
  return null;
}

/** Shared details among current tenants, for the month-end checks. */
export interface TenantContactRow { tenantId: string; name: string; units: string[]; phones: string[]; email: string | null; idNumber: string | null }
export interface SharedDetail { field: ContactField; value: string; tenants: { tenantId: string; name: string; units: string[] }[] }

export function sharedDetails(rows: TenantContactRow[]): SharedDetail[] {
  const groups = new Map<string, { field: ContactField; value: string; ids: Set<string> }>();
  const add = (field: ContactField, key: string | null, value: string, id: string) => {
    if (!key) return;
    const g = groups.get(`${field}:${key}`) ?? { field, value, ids: new Set<string>() };
    g.ids.add(id);
    groups.set(`${field}:${key}`, g);
  };
  for (const r of rows) {
    if (!r.units.length) continue;
    for (const p of r.phones) add("phone", p.replace(/\D/g, "").replace(/^0/, "254"), showPhone(p), r.tenantId);
    add("email", emailKey(r.email), emailKey(r.email) ?? "", r.tenantId);
    add("idNumber", idKey(r.idNumber), r.idNumber ?? "", r.tenantId);
  }
  const byId = new Map(rows.map((r) => [r.tenantId, r]));
  return [...groups.values()].filter((g) => g.ids.size > 1).map((g) => ({
    field: g.field, value: g.value,
    tenants: [...g.ids].map((id) => ({ tenantId: id, name: byId.get(id)!.name, units: byId.get(id)!.units })),
  }));
}
