/**
 * Demo only: an office admin opens the tenant app as any current tenant, or the
 * caretaker app for any building, to test what they see. Real tenants sign in
 * with an SMS code; demo numbers (07000000xx) get no SMS, so this is how the
 * demo reaches every tenant's screens.
 *
 * - Refused unless the backend has DEMO_MODE=true (the caller checks that).
 * - The sign-in is a custom token for a made-up account (demo-tenant-…,
 *   demo-caretaker-…), never a real person's account, with the same claims a
 *   real tenant or caretaker gets. It also carries `demoAsBy`, the admin who
 *   opened it, so "Back to the office" can sign that admin in again.
 * - Inside a demo pass the pass's own claims (demoUntil, demoPass, demoDevice)
 *   travel along, so ending the pass still cuts the access.
 */
import type { Firestore } from "firebase-admin/firestore";

export class DemoAsError extends Error {
  constructor(public code: "invalid-argument" | "not-found" | "permission-denied" | "failed-precondition", message: string) {
    super(message);
  }
}

interface TokenAuth { createCustomToken(uid: string, claims?: object): Promise<string> }

/** What the caller's sign-in carries (decoded ID token claims). */
export interface CallerToken {
  uid: string;
  agencyId?: string;
  role?: string;
  demoAsBy?: string;
  demoPass?: string;
  demoUntil?: number;
  demoDevice?: string;
  demoName?: string;
}

const PASS_KEYS = ["demoPass", "demoUntil", "demoDevice", "demoName"] as const;
const passClaims = (t: CallerToken) => Object.fromEntries(PASS_KEYS.filter((k) => t[k] != null).map((k) => [k, t[k]]));
/** Firebase uids are at most 128 characters. */
const uidOf = (...parts: string[]) => parts.join("-").replace(/[^A-Za-z0-9_-]/g, "_").slice(0, 128);

export type DemoAsInput = { as?: unknown; leaseId?: unknown; propertyIds?: unknown };

export async function demoSignInAs(db: Firestore, auth: TokenAuth, agencyId: string, caller: CallerToken, input: DemoAsInput) {
  const agency = db.collection("agencies").doc(agencyId);
  const as = String(input.as ?? "");

  if (as === "office") {
    // Only from a sign-in this tool made: back to the admin who opened it.
    if (!caller.demoAsBy || caller.agencyId !== agencyId) throw new DemoAsError("permission-denied", "This sign-in did not come from the office");
    if (caller.demoPass) {
      // A pass's office has no account of its own: its claims travel in the token.
      return { token: await auth.createCustomToken(`pass-${caller.demoPass}-office`, { ...passClaims(caller), agencyId, role: "admin" }), as: "office" };
    }
    // A real admin account: its own claims (role, agency) come with it.
    return { token: await auth.createCustomToken(caller.demoAsBy), as: "office" };
  }

  // An admin, or a tenant/caretaker sign-in an admin opened here (to go straight to another one).
  if ((caller.role !== "admin" && !caller.demoAsBy) || caller.agencyId !== agencyId) throw new DemoAsError("permission-denied", "Only an office admin can open the tenant and caretaker apps");
  const base = { ...passClaims(caller), agencyId, demoAsBy: caller.demoAsBy ?? caller.uid };

  if (as === "tenant") {
    const leaseId = String(input.leaseId ?? "");
    if (!leaseId) throw new DemoAsError("invalid-argument", "Pick a tenant");
    const l = await agency.collection("leases").doc(leaseId).get();
    if (!l.exists) throw new DemoAsError("not-found", `No tenancy ${leaseId}`);
    if (l.get("status") === "ended") throw new DemoAsError("failed-precondition", "That tenant has moved out. Pick a current tenant.");
    const unitId = String(l.get("unitId") ?? "");
    if (!unitId) throw new DemoAsError("failed-precondition", `Tenancy ${leaseId} has no unit`);
    const name = (l.get("tenantName") as string | undefined) ?? (await agency.collection("units").doc(unitId).get()).get("tenantName") ?? null;
    const claims = { ...base, role: "tenant", leaseId, unitId, demoAsName: name ?? unitId };
    return { token: await auth.createCustomToken(uidOf("demo-tenant", agencyId, leaseId), claims), as: "tenant", name: name ?? unitId };
  }

  if (as === "caretaker") {
    const props = await agency.collection("properties").get();
    const known = new Map(props.docs.map((d) => [d.id, String(d.get("name") ?? d.id)]));
    const asked = Array.isArray(input.propertyIds) ? input.propertyIds.map(String) : [];
    const propertyIds = asked.length ? asked : [...known.keys()];
    const unknown = propertyIds.filter((p) => !known.has(p));
    if (unknown.length) throw new DemoAsError("not-found", `No building ${unknown.join(", ")}`);
    if (!propertyIds.length) throw new DemoAsError("failed-precondition", "This agency has no buildings yet");
    const label = asked.length === 1 ? String(known.get(propertyIds[0])) : "all buildings";
    const uid = uidOf("demo-caretaker", agencyId, asked.length === 1 ? propertyIds[0] : "all");
    // Claims must stay under 1000 bytes: an agency with very many buildings gets the first 40.
    const claims = { ...base, role: "caretaker", propertyIds: propertyIds.slice(0, 40), demoAsName: label };
    return { token: await auth.createCustomToken(uid, claims), as: "caretaker", name: label };
  }

  throw new DemoAsError("invalid-argument", "as must be tenant, caretaker or office");
}
