/**
 * Demo "Sign in as": an office admin opens any tenant's or caretaker's app and comes back, on the emulators:
 *   ./scripts/demo.sh, then: cd functions && npm run e2e:as
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";

if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
initializeApp({ projectId: "demo-rental-manager" });
const db = getFirestore();
const A = db.doc("agencies/demo");
const FN = "http://127.0.0.1:5001/demo-rental-manager/africa-south1";
const AUTH = "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1";

async function idp(path: string, body: object) {
  const r = await fetch(`${AUTH}/${path}?key=demo`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ ...body, returnSecureToken: true }) });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.idToken as string;
}
const signIn = (email: string) => idp("accounts:signInWithPassword", { email, password: "pilot-dev-only" });
const withToken = (token: string) => idp("accounts:signInWithCustomToken", { token });
const claimsOf = (id: string) => JSON.parse(Buffer.from(id.split(".")[1], "base64url").toString());

async function call(as: string, fn: string, data: object) {
  const r = await fetch(`${FN}/${fn}`, {
    method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${as}` },
    body: JSON.stringify({ data: { agencyId: "demo", ...data } }),
  });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.result;
}

test("an admin opens every current tenant's app; each sees only their own tenancy", async () => {
  const admin = await signIn("admin@demo.test");
  const leases = await A.collection("leases").where("status", "==", "active").get();
  assert.ok(leases.size > 10, "demo data has tenants");
  for (const l of leases.docs) {
    const { token, as } = await call(admin, "demoSignIn", { as: "tenant", leaseId: l.id });
    assert.equal(as, "tenant");
    const tenant = await withToken(token);
    const c = claimsOf(tenant);
    assert.equal(c.role, "tenant");
    assert.equal(c.leaseId, l.id);
    assert.equal(c.unitId, l.get("unitId"));
    // The tenant app's own calls work for them.
    const info = await call(tenant, "tenantPaymentInfo", {});
    assert.equal(info.account, l.get("unitId"));
    // And office calls are refused.
    await assert.rejects(call(tenant, "getDashboard", {}), /Not allowed/);
  }
});

test("caretaker of one building or all, and back to the office", async () => {
  const admin = await signIn("admin@demo.test");
  const props = await A.collection("properties").get();
  const one = props.docs[0].id;
  const c1 = claimsOf(await withToken((await call(admin, "demoSignIn", { as: "caretaker", propertyIds: [one] })).token));
  assert.equal(c1.role, "caretaker");
  assert.deepEqual(c1.propertyIds, [one]);
  const all = await withToken((await call(admin, "demoSignIn", { as: "caretaker" })).token);
  // Every building is ["*"]: a list of ids would not fit in the 1,000-byte claims.
  assert.deepEqual(claimsOf(all).propertyIds, ["*"]);

  // From the caretaker app straight to a tenant, then back to the office as the same admin.
  const lease = (await A.collection("leases").where("status", "==", "active").limit(1).get()).docs[0];
  const tenant = await withToken((await call(all, "demoSignIn", { as: "tenant", leaseId: lease.id })).token);
  const back = await withToken((await call(tenant, "demoSignIn", { as: "office" })).token);
  const cb = claimsOf(back);
  assert.equal(cb.role, "admin");
  assert.equal(cb.agencyId, "demo");
  assert.equal(cb.user_id, claimsOf(admin).user_id);
});

test("refused: tenants and caretakers who signed in themselves, office from a real sign-in, moved-out tenants", async () => {
  const tenant = await signIn("tenant@demo.test");
  await assert.rejects(call(tenant, "demoSignIn", { as: "caretaker" }), /Only an office admin/);
  const caretaker = await signIn("caretaker@demo.test");
  await assert.rejects(call(caretaker, "demoSignIn", { as: "office" }), /did not come from the office/);
  const admin = await signIn("admin@demo.test");
  await assert.rejects(call(admin, "demoSignIn", { as: "tenant", leaseId: "NO-SUCH-L9" }), /No tenancy/);
  const ended = (await A.collection("leases").where("status", "==", "ended").limit(1).get()).docs[0];
  if (ended) await assert.rejects(call(admin, "demoSignIn", { as: "tenant", leaseId: ended.id }), /moved out/);
});
