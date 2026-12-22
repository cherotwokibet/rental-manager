// Tenants sign in with their phone number (Firebase phone auth, SMS code).
// Afterwards the app calls claimTenancy: the verified number in the ID token
// (never a number the app sends) is looked up among tenants, and an active
// lease gives the account its tenant claims.
import type { Firestore } from "firebase-admin/firestore";
import type { Auth } from "firebase-admin/auth";

export class TenancyError extends Error {}

/** +254712345678 -> the ways the number may be stored: 254712345678, 0712345678, +254712345678. */
export function phoneVariants(e164: string): string[] {
  const d = String(e164 ?? "").replace(/\D/g, "");
  if (!/^254[17]\d{8}$/.test(d)) return [];
  return [d, `0${d.slice(3)}`, `+${d}`];
}

export interface TenancyChoice { agencyId: string; agencyName: string | null; leaseId: string; unitId: string }

export async function findTenancies(db: Firestore, verifiedPhone: string): Promise<TenancyChoice[]> {
  const variants = phoneVariants(verifiedPhone);
  if (!variants.length) throw new TenancyError("Sign in with a Kenyan mobile number");
  const tenants = await db.collectionGroup("tenants").where("phones", "array-contains-any", variants).get();
  const out: TenancyChoice[] = [];
  for (const t of tenants.docs) {
    const agency = t.ref.parent.parent!;
    const leases = await agency.collection("leases").where("tenantId", "==", t.id).where("status", "==", "active").get();
    if (!leases.size) continue;
    const name = (await agency.get()).get("name") ?? null;
    for (const l of leases.docs) out.push({ agencyId: agency.id, agencyName: name, leaseId: l.id, unitId: l.get("unitId") });
  }
  return out.sort((a, b) => a.unitId.localeCompare(b.unitId));
}

/**
 * Give a phone-verified account its tenant claims. With several active tenancies
 * (two units, or two agencies) the app asks which one and passes leaseId.
 * Staff accounts are never changed here.
 */
export async function claimTenancy(
  db: Firestore, auth: Auth, uid: string, verifiedPhone: string | undefined, currentRole: string | undefined, leaseId?: string,
  opts: { email?: string; list?: boolean } = {},
): Promise<{ status: "linked"; choice: TenancyChoice } | { status: "choose" | "list"; choices: TenancyChoice[] }> {
  if (!verifiedPhone && !opts.email) throw new TenancyError("Sign in with your phone number first");
  if (currentRole && currentRole !== "tenant") throw new TenancyError("This account is a staff account");
  // A person renting several units has one tenant record, so their phone or email finds them all.
  const choices = verifiedPhone ? await findTenancies(db, verifiedPhone) : await findTenanciesByEmail(db, opts.email!.toLowerCase());
  if (opts.list) return { status: "list", choices };
  if (!choices.length) {
    throw new TenancyError("We could not find a current tenancy for this number. Ask the agency office to check the phone number they have for you.");
  }
  const pick = leaseId ? choices.find((c) => c.leaseId === leaseId) : choices.length === 1 ? choices[0] : undefined;
  if (!pick) {
    if (leaseId) throw new TenancyError("That tenancy is not linked to this number");
    return { status: "choose", choices };
  }
  await auth.setCustomUserClaims(uid, { agencyId: pick.agencyId, role: "tenant", leaseId: pick.leaseId, unitId: pick.unitId });
  return { status: "linked", choice: pick };
}

// ---------------------------------------------------------------------------
// Email sign-in for tenants. The email is the contact email that office staff
// set on the tenancy (tenants/{id}.email); a tenant cannot set it themselves.
// "Set your password" first calls prepareTenantEmail, which makes sure an
// account exists for that email with the tenant's claims; then Firebase emails
// the reset link. The answer is the same whether or not the email is on file.

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;

export async function findTenanciesByEmail(db: Firestore, email: string): Promise<TenancyChoice[]> {
  const tenants = await db.collectionGroup("tenants").where("email", "==", email).get();
  const out: TenancyChoice[] = [];
  for (const t of tenants.docs) {
    const agency = t.ref.parent.parent!;
    const leases = await agency.collection("leases").where("tenantId", "==", t.id).where("status", "==", "active").get();
    if (!leases.size) continue;
    const name = (await agency.get()).get("name") ?? null;
    for (const l of leases.docs) out.push({ agencyId: agency.id, agencyName: name, leaseId: l.id, unitId: l.get("unitId") });
  }
  return out.sort((a, b) => a.unitId.localeCompare(b.unitId));
}

export type PrepareResult = "created" | "linked" | "unchanged" | "staff" | "none";

/**
 * Before the password email: give the tenant whose tenancy carries this email an
 * account (created if missing) with tenant claims. Staff accounts are never touched.
 * With two current tenancies on one email, the first unit (by code) is used.
 */
export async function prepareTenantEmail(db: Firestore, auth: Auth, rawEmail: unknown): Promise<PrepareResult> {
  const email = String(rawEmail ?? "").trim().toLowerCase();
  if (!EMAIL_RE.test(email) || email.length > 200) return "none";
  const choices = await findTenanciesByEmail(db, email);
  if (!choices.length) return "none";
  const pick = choices[0];
  const claims = { agencyId: pick.agencyId, role: "tenant", leaseId: pick.leaseId, unitId: pick.unitId };
  const existing = await auth.getUserByEmail(email).catch((e) => {
    if ((e as { code?: string }).code === "auth/user-not-found") return null;
    throw e;
  });
  if (!existing) {
    const u = await auth.createUser({ email, emailVerified: false });
    await auth.setCustomUserClaims(u.uid, claims);
    return "created";
  }
  const c = (existing.customClaims ?? {}) as Record<string, unknown>;
  if (c.role && c.role !== "tenant") return "staff";
  if (c.role === "tenant" && c.agencyId === claims.agencyId && c.leaseId === claims.leaseId && c.unitId === claims.unitId) return "unchanged";
  await auth.setCustomUserClaims(existing.uid, claims);
  return "linked";
}

/**
 * When the office changes or removes a tenant's email, the account for the old
 * email stops opening that tenancy (its tenant claims go, sessions end).
 */
export async function retireTenantEmail(auth: Auth, oldEmail: string | null | undefined, agencyId: string, leaseId: string): Promise<boolean> {
  if (!oldEmail) return false;
  const u = await auth.getUserByEmail(oldEmail).catch(() => null);
  if (!u) return false;
  const c = (u.customClaims ?? {}) as Record<string, unknown>;
  if (c.role !== "tenant" || c.agencyId !== agencyId || c.leaseId !== leaseId) return false;
  await auth.setCustomUserClaims(u.uid, null);
  await auth.revokeRefreshTokens(u.uid);
  return true;
}
