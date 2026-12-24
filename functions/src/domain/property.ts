// Checks for adding and editing landlords, properties (buildings) and units from
// the office app. Pure functions; Firestore work is in ../property.ts.
import { accountKey } from "./mpesa";
import type { UnitUse } from "./types";
import { ChargeError, chargesFromList, LeaseCharge } from "./charges";

export class PropertyError extends Error {
  constructor(message: string, readonly code: "invalid-argument" | "failed-precondition" | "already-exists" | "not-found" = "invalid-argument") {
    super(message);
  }
}

export const USES: UnitUse[] = ["residential", "commercial", "staff", "unknown"];
/** Statuses a unit may start in. Occupied units come from "Let this unit", which opens the lease. */
export const NEW_UNIT_STATUSES = ["vacant", "not_rented"] as const;
export type NewUnitStatus = (typeof NEW_UNIT_STATUSES)[number];
/** Most units added in one go (one Firestore transaction holds 500 writes). */
export const MAX_UNITS_PER_ADD = 400;

export const slug = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/(^-|-$)/g, "");
const text = (v: unknown, max = 120) => String(v ?? "").trim().replace(/\s+/g, " ").slice(0, max);

/** Shillings as typed ("12,500", "12500.50", 12500) to cents; null when blank. */
export function kesToCents(v: unknown, what: string): number | null {
  if (v == null || String(v).trim() === "") return null;
  const n = Number(String(v).replace(/[,\s]|KES|Ksh/gi, ""));
  if (!Number.isFinite(n) || n < 0) throw new PropertyError(`${what} should be an amount in shillings, like 12500`);
  if (n > 10_000_000) throw new PropertyError(`${what} looks too large (KES ${n})`);
  return Math.round(n * 100);
}

/** A paybill or till: 5 to 7 digits. */
export function paybillNumber(v: unknown): string | null {
  const s = String(v ?? "").replace(/\s/g, "");
  if (!s) return null;
  if (!/^\d{5,7}$/.test(s)) throw new PropertyError("A paybill number has 5 to 7 digits");
  return s;
}

export interface LandlordInput { name: string; paybill: string | null; residency: "resident" | "non_resident"; phone: string | null }

export function landlordInput(i: Record<string, unknown>): LandlordInput {
  const name = text(i.name);
  if (name.length < 2) throw new PropertyError("Type the landlord's name");
  const residency = i.residency === "non_resident" ? "non_resident" : "resident";
  const phone = text(i.phone, 30) || null;
  return { name, paybill: paybillNumber(i.paybill), residency, phone };
}

export interface PropertyInput { name: string; landlordId: string; prefix: string | null; location: string | null; waterRateCents: number | null;
  /** Who pays the water company for the building. agency: it keeps the tenants' water money and the landlord pays for empty units (domain/statement). */
  waterPaidBy: WaterPaidBy }
export type WaterPaidBy = "landlord" | "agency";

/** Prefix used in unit codes, e.g. KIL in KIL-B4. Letters and digits, 1 to 8. */
export function unitPrefix(v: unknown): string | null {
  const s = String(v ?? "").trim().toUpperCase().replace(/[-\s]+$/, "");
  if (!s) return null;
  if (!/^[A-Z0-9]{1,8}$/.test(s)) throw new PropertyError("The unit code prefix is 1 to 8 letters or digits, like KIL");
  return s;
}

export function propertyInput(i: Record<string, unknown>): PropertyInput {
  const name = text(i.name);
  if (name.length < 2) throw new PropertyError("Type the building's name");
  const landlordId = text(i.landlordId, 100);
  if (!landlordId) throw new PropertyError("Choose the landlord who owns the building");
  return {
    name, landlordId, prefix: unitPrefix(i.prefix), location: text(i.location, 160) || null,
    waterRateCents: kesToCents(i.waterRateKes, "Water price per unit"),
    waterPaidBy: i.waterPaidBy === "agency" ? "agency" : "landlord",
  };
}

/**
 * A unit code is what tenants type as the M-Pesa account, and the unit's id:
 * capital letters, digits and dashes, like KIL-B4. Spaces become dashes.
 */
export function unitCode(v: unknown): string {
  const s = String(v ?? "").trim().toUpperCase().replace(/[\s_/]+/g, "-").replace(/-+/g, "-").replace(/^-|-$/g, "");
  if (!s) throw new PropertyError("Every unit needs a code, like KIL-B4");
  if (!/^[A-Z0-9-]{1,20}$/.test(s)) throw new PropertyError(`Unit code ${s} may only use letters, digits and dashes (at most 20)`);
  if (!/[A-Z0-9]/.test(s)) throw new PropertyError(`Unit code ${s} needs a letter or digit`);
  return s;
}

export interface UnitInput {
  code: string; label: string; floor: string | null; use: UnitUse;
  /** What kind of unit: bedsitter, 1 bedroom, shop… (free text, shown on listings). */
  unitType: string | null;
  baseRentCents: number; depositCents: number | null; status: NewUnitStatus;
  /** The unit's usual monthly charges besides rent; copied to the lease when it is let. */
  charges: LeaseCharge[];
}

/** A unit's usual monthly charges, from [{kind, name, amountKes}]. */
export function unitCharges(raw: unknown, code?: string): LeaseCharge[] {
  try {
    return chargesFromList(raw);
  } catch (e) {
    if (e instanceof ChargeError) throw new PropertyError(code ? `${code}: ${e.message}` : e.message);
    throw e;
  }
}

export function unitInput(i: Record<string, unknown>, opts: { requireRent?: boolean } = {}): UnitInput {
  const code = unitCode(i.code);
  const use = (USES.includes(String(i.use ?? "").toLowerCase() as UnitUse) ? String(i.use).toLowerCase() : "residential") as UnitUse;
  const status = String(i.status ?? "vacant").toLowerCase().replace(/\s+/g, "_");
  if (!(NEW_UNIT_STATUSES as readonly string[]).includes(status)) {
    throw new PropertyError(`${code}: a new unit is vacant or not rented. Let it afterwards to add the tenant.`);
  }
  const rent = kesToCents(i.rentKes, `${code}: rent`);
  if (rent == null && opts.requireRent !== false && status !== "not_rented") throw new PropertyError(`${code}: type the monthly rent`);
  return {
    code, label: text(i.label, 60) || code, floor: text(i.floor, 30) || null, use, unitType: text(i.unitType, 40) || null,
    baseRentCents: rent ?? 0, depositCents: kesToCents(i.depositKes, `${code}: deposit`), status: status as NewUnitStatus,
    charges: unitCharges(i.charges, code),
  };
}

/**
 * Codes from a range: ("KIL-B", 1, 10) gives KIL-B1 … KIL-B10.
 * pad 2 gives KIL-B01 … KIL-B10.
 */
export function codeRange(stem: string, from: number, to: number, pad = 0): string[] {
  if (!Number.isInteger(from) || !Number.isInteger(to) || from < 0 || to < from) throw new PropertyError("The range should go from a smaller to a larger number");
  if (to - from + 1 > MAX_UNITS_PER_ADD) throw new PropertyError(`At most ${MAX_UNITS_PER_ADD} units at a time`);
  return Array.from({ length: to - from + 1 }, (_, k) => unitCode(`${stem}${String(from + k).padStart(pad, "0")}`));
}

/**
 * Why each new unit cannot be added. M-Pesa matches a payment by the landlord's
 * paybill and the account typed with only letters and digits, so two units of
 * one landlord may not differ only by dashes (KIL-B4 and KILB4).
 */
export function clashes(
  rows: { code: string }[], taken: { codes: Set<string>; keysForLandlord: Map<string, string> },
): string[] {
  const errs: string[] = [];
  const seen = new Map<string, string>();
  for (const r of rows) {
    const key = accountKey(r.code);
    if (taken.codes.has(r.code)) errs.push(`${r.code} already exists`);
    else if (taken.keysForLandlord.has(key)) errs.push(`${r.code} would take M-Pesa payments meant for ${taken.keysForLandlord.get(key)} (same paybill)`);
    else if (seen.has(key)) errs.push(seen.get(key) === r.code ? `${r.code} is in the list twice` : `${r.code} and ${seen.get(key)} are the same M-Pesa account`);
    seen.set(key, r.code);
  }
  return errs;
}
