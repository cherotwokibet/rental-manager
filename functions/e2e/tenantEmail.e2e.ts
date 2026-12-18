/**
 * Tenants sign in with the contact email office staff put on their tenancy, end to end on the emulators:
 *   ./scripts/demo.sh, then: cd functions && npm run e2e:tenantEmail
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { getAuth } from "firebase-admin/auth";

if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
initializeApp({ projectId: "demo-rental-manager" });
const db = getFirestore();
const auth = getAuth();
const FN = "http://127.0.0.1:5001/demo-rental-manager/africa-south1";
const AUTH = "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1";

async function signIn(email: string, password = "pilot-dev-only") {
  const r = await fetch(`${AUTH}/accounts:signInWithPassword?key=demo`, {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ email, password, returnSecureToken: true }),
  });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.idToken as string;
}
async function call(fn: string, data: object, idToken?: string) {
  const r = await fetch(`${FN}/${fn}`, {
    method: "POST", headers: { "content-type": "application/json", ...(idToken ? { authorization: `Bearer ${idToken}` } : {}) },
    body: JSON.stringify({ data }),
  });
  const j = await r.json();
  if (j.error) throw Object.assign(new Error(j.error.message), { status: j.error.status });
  return j.result;
}
const claimsOf = (idToken: string) => JSON.parse(Buffer.from(idToken.split(".")[1], "base64url").toString());
const stamp = Date.now().toString(36);
const EMAIL = `tenant.${stamp}@example.com`;
const EMAIL2 = `tenant2.${stamp}@example.com`;
let leaseId = "", unitId = "", phone = "", admin = "";

test("office sets a tenant's email; Set your password gives that email a tenant account", async () => {
  admin = await signIn("admin@demo.test");
  const lease = (await db.collection("agencies/demo/leases").where("status", "==", "active").limit(1).get()).docs[0];
  leaseId = lease.id; unitId = lease.get("unitId");
  phone = ((await db.doc(`agencies/demo/tenants/${lease.get("tenantId")}`).get()).get("phones") as string[])[0];
  await call("updateTenantContact", { agencyId: "demo", leaseId, phone, email: EMAIL.toUpperCase() }, admin);

  // Before: no account, so a reset email would go nowhere.
  await assert.rejects(auth.getUserByEmail(EMAIL));
  // Anyone may call it (signed out), and the answer never says who is a tenant.
  assert.deepEqual(await call("prepareTenantPassword", { email: ` ${EMAIL} ` }), { ok: true });
  assert.deepEqual(await call("prepareTenantPassword", { email: `nobody.${stamp}@example.com` }), { ok: true });
  await assert.rejects(auth.getUserByEmail(`nobody.${stamp}@example.com`));

  const u = await auth.getUserByEmail(EMAIL);
  assert.deepEqual(u.customClaims, { agencyId: "demo", role: "tenant", leaseId, unitId });
  // Firebase's reset link is how the tenant picks a password; here we set one as the link would.
  await auth.updateUser(u.uid, { password: "tenant-pass-1" });
  const tok = await signIn(EMAIL, "tenant-pass-1");
  assert.equal(claimsOf(tok).role, "tenant");
  assert.equal(claimsOf(tok).leaseId, leaseId);
  // Same tenancy data as a phone sign-in: the tenant's own payment info.
  const info = await call("tenantPaymentInfo", { agencyId: "demo" }, tok);
  assert.ok(info);
  // Asking again changes nothing.
  assert.deepEqual(await call("prepareTenantPassword", { email: EMAIL }), { ok: true });
  assert.equal((await auth.getUserByEmail(EMAIL)).uid, u.uid);
});

test("a staff email is never turned into a tenant", async () => {
  const lease = (await db.collection("agencies/demo/leases").where("status", "==", "active").get()).docs.find((d) => d.id !== leaseId)!;
  const tphone = ((await db.doc(`agencies/demo/tenants/${lease.get("tenantId")}`).get()).get("phones") as string[])[0];
  const before = (await auth.getUserByEmail("caretaker@demo.test")).customClaims;
  await call("updateTenantContact", { agencyId: "demo", leaseId: lease.id, phone: tphone, email: "caretaker@demo.test" }, admin);
  await call("prepareTenantPassword", { email: "caretaker@demo.test" });
  assert.deepEqual((await auth.getUserByEmail("caretaker@demo.test")).customClaims, before);
  await call("updateTenantContact", { agencyId: "demo", leaseId: lease.id, phone: tphone, email: "" }, admin);
  assert.deepEqual((await auth.getUserByEmail("caretaker@demo.test")).customClaims, before);
});

test("when the office changes the email, the old one stops opening the tenancy", async () => {
  const old = await auth.getUserByEmail(EMAIL);
  await call("updateTenantContact", { agencyId: "demo", leaseId, phone, email: EMAIL2 }, admin);
  assert.equal((await auth.getUserByEmail(EMAIL)).customClaims?.role, undefined);
  await assert.rejects(call("tenantPaymentInfo", { agencyId: "demo" }, await signIn(EMAIL, "tenant-pass-1")), /Not allowed|permission/i);
  await call("prepareTenantPassword", { email: EMAIL });
  assert.equal((await auth.getUserByEmail(EMAIL)).customClaims?.role, undefined, "old email gets nothing back");
  await call("prepareTenantPassword", { email: EMAIL2 });
  assert.equal((await auth.getUserByEmail(EMAIL2)).customClaims?.leaseId, leaseId);
  // Clean up the demo data: the tenant keeps no test email.
  await call("updateTenantContact", { agencyId: "demo", leaseId, phone, email: "" }, admin);
  await auth.deleteUsers([old.uid, (await auth.getUserByEmail(EMAIL2)).uid]);
});
