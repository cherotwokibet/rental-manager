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
): Promise<{ status: "linked"; choice: TenancyChoice } | { status: "choose"; choices: TenancyChoice[] }> {
  if (!verifiedPhone) throw new TenancyError("Sign in with your phone number first");
  if (currentRole && currentRole !== "tenant") throw new TenancyError("This account is a staff account");
  const choices = await findTenancies(db, verifiedPhone);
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
