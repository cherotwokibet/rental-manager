/**
 * The agency's own people (pure rules, no Firestore): office staff and caretakers.
 * Tenants need no account set up: they sign in with the phone number on their
 * lease (tenantLogin.ts). Landlords have no sign-in yet.
 */
import { isEmail } from "./statementEmail";

export const TEAM_ROLES = ["admin", "accounts", "caretaker"] as const;
export type TeamRole = typeof TEAM_ROLES[number];

export const ROLE_LABEL: Record<TeamRole, string> = {
  admin: "Office admin",
  accounts: "Office accounts",
  caretaker: "Caretaker",
};
/** What each role can do, as the Users page and the invite say it. */
export const ROLE_SCOPE: Record<TeamRole, string> = {
  admin: "everything, including adding and removing users",
  accounts: "units, payments, statements and repairs, but not users or settings",
  caretaker: "units, repairs and water meters in their buildings, on their phone",
};

/** Roles that work in the office app, on its own private link (the rest use the tenant and caretaker app). */
export const OFFICE_ROLES: readonly TeamRole[] = ["admin", "accounts"];
export const OFFICE_NEEDS_EMAIL = "Office staff sign in with email and password on the office link: add their email address.";

/** Where each kind of user signs in: office staff on the private office link, everyone else on the public app. */
export interface Sites { office: string; resident: string; caretaker?: string }
export const siteFor = (role: TeamRole, sites: Sites) =>
  OFFICE_ROLES.includes(role) ? sites.office : role === "caretaker" ? sites.caretaker || sites.resident : sites.resident;

export class TeamError extends Error {
  constructor(public code: "invalid-argument" | "not-found" | "permission-denied" | "already-exists" | "failed-precondition", message: string) {
    super(message);
  }
}

/** 0712 345 678, 712345678, 254712345678 or +254 712… -> +254712345678; null if not a Kenyan mobile. */
export function kenyanMobile(input: unknown): string | null {
  const d = String(input ?? "").replace(/\D/g, "");
  if (/^254[17]\d{8}$/.test(d)) return `+${d}`;
  if (/^0[17]\d{8}$/.test(d)) return `+254${d.slice(1)}`;
  if (/^[17]\d{8}$/.test(d)) return `+254${d}`;
  return null;
}

/** +254712345678 -> 0712 345 678, as people write it. */
export function localPhone(e164: string): string {
  const d = e164.replace(/\D/g, "").slice(3);
  return `0${d.slice(0, 3)} ${d.slice(3, 6)} ${d.slice(6)}`;
}

export interface MemberInput {
  name: string;
  email: string | null;
  phone: string | null;
  role: TeamRole;
  propertyIds: string[];
}

/** Checks and tidies what the admin typed. Caretakers need at least one building. */
export function memberInput(input: { name?: unknown; email?: unknown; phone?: unknown; role?: unknown; propertyIds?: unknown }, knownProperties: string[]): MemberInput {
  const name = String(input.name ?? "").trim().replace(/\s+/g, " ");
  if (name.length < 2 || name.length > 80) throw new TeamError("invalid-argument", "Their name, please (2 to 80 letters).");
  const rawEmail = String(input.email ?? "").trim().toLowerCase();
  const rawPhone = String(input.phone ?? "").trim();
  if (rawEmail && !isEmail(rawEmail)) throw new TeamError("invalid-argument", "That email address does not look right.");
  const phone = rawPhone ? kenyanMobile(rawPhone) : null;
  if (rawPhone && !phone) throw new TeamError("invalid-argument", "Enter a Safaricom or Airtel number like 0712 345 678.");
  if (!rawEmail && !phone) throw new TeamError("invalid-argument", "Give an email address or a mobile number to sign in with.");
  const role = input.role as TeamRole;
  if (!TEAM_ROLES.includes(role)) throw new TeamError("invalid-argument", "Choose a role: office admin, office accounts or caretaker.");
  if (OFFICE_ROLES.includes(role) && !rawEmail) throw new TeamError("invalid-argument", OFFICE_NEEDS_EMAIL);
  const propertyIds = role === "caretaker" ? buildings(input.propertyIds, knownProperties) : [];
  return { name, email: rawEmail || null, phone, role, propertyIds };
}

/** A caretaker who looks after every building, new ones included: propertyIds is ["*"]. */
export const ALL_BUILDINGS = "*";

/**
 * Picked buildings travel in the sign-in token (custom claims, at most 1,000
 * bytes in all), so a list one by one has a size limit: about 30 buildings
 * with ids like "landlord-sunrise-court". Past that, All buildings.
 */
export const MAX_BUILDING_IDS_BYTES = 800;

/** A caretaker with these propertyIds may work in this building. */
export function coversBuilding(propertyIds: string[] | undefined, propertyId: unknown): boolean {
  const ids = propertyIds ?? [];
  return ids.includes(ALL_BUILDINGS) || (typeof propertyId === "string" && ids.includes(propertyId));
}

export function buildings(ids: unknown, knownProperties: string[]): string[] {
  const list = Array.isArray(ids) ? [...new Set(ids.map(String))] : [];
  if (!list.length) throw new TeamError("invalid-argument", "Pick the buildings this caretaker looks after.");
  if (list.includes(ALL_BUILDINGS)) return [ALL_BUILDINGS];
  if (JSON.stringify(list).length > MAX_BUILDING_IDS_BYTES) {
    throw new TeamError("invalid-argument", `That is too many buildings to pick one by one (${list.length}). Choose "All buildings" for this caretaker instead.`);
  }
  const unknown = list.filter((id) => !knownProperties.includes(id));
  if (unknown.length) throw new TeamError("invalid-argument", `Unknown building: ${unknown.join(", ")}`);
  return list.sort();
}

/**
 * The invite the admin sends (and the mock email or SMS carries). It says how to
 * sign in; it holds no password or one-time link, so it can go by WhatsApp.
 */
export function inviteText(o: { name: string; agencyName: string; role: TeamRole; email: string | null; phone: string | null; appUrl: string; buildings?: string[] }): string {
  const first = o.name.trim().split(/\s+/)[0] || o.name.trim();
  const b = o.buildings ?? [];
  const where = o.role !== "caretaker" || !b.length ? ""
    : b.includes(ALL_BUILDINGS) ? " for all our buildings"
    : b.length > 6 ? ` for ${b.length} buildings, including ${listAnd(b.slice(0, 3))}`
    : ` for ${listAnd(b)}`;
  const office = OFFICE_ROLES.includes(o.role);
  const how = o.email
    ? `Open ${o.appUrl} and tap "First time? Set your password". Enter ${o.email} and we will email you a link to choose your password.`
      + (o.phone && !office ? ` Or tap "Sign in with your phone" and use ${localPhone(o.phone)}: we send a code by SMS.` : "")
    : `Open ${o.appUrl}, tap "Sign in with your phone" and enter ${localPhone(o.phone!)}. We send you a code by SMS; no password needed.`;
  // The office link is private: it is only for staff, and tenants and caretakers have their own app.
  const keep = office ? `\n\nThis link is for ${o.agencyName} office staff only. Bookmark it and do not share it.` : "";
  return `Hello ${first}, you have been added to ${o.agencyName} on the rental manager as ${ROLE_LABEL[o.role].toLowerCase()}${where}.\n\n${how}${keep}`;
}

function listAnd(xs: string[]): string {
  return xs.length <= 1 ? xs.join("") : `${xs.slice(0, -1).join(", ")} and ${xs[xs.length - 1]}`;
}

export interface Actor { uid: string }
export interface Target { uid: string; owner?: boolean }

/** Nobody changes their own access (no locking yourself out), and the owner's access is not changed here. */
export function checkChange(actor: Actor, target: Target, what: "role" | "disable" | "remove" | "edit" | "resend") {
  if (target.owner && what !== "resend" && what !== "edit") {
    throw new TeamError("permission-denied", "The owner's access cannot be changed here.");
  }
  if (actor.uid === target.uid && (what === "role" || what === "disable" || what === "remove")) {
    throw new TeamError("permission-denied", "You cannot change your own access. Ask another admin.");
  }
}

/** Shown on the Users page. */
export type MemberStatus = "invited" | "active" | "disabled";
export function memberStatus(u: { disabled: boolean; lastSignIn: string | null }): MemberStatus {
  return u.disabled ? "disabled" : u.lastSignIn ? "active" : "invited";
}
