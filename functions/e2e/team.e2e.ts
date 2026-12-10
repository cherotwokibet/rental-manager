/**
 * Users (office staff and caretakers), end to end on the emulators, through the callables:
 *   ./scripts/demo.sh, then: cd functions && npm run e2e:team
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { getAuth } from "firebase-admin/auth";

if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
initializeApp({ projectId: "demo-rental-manager" });
const db = getFirestore();
const FN = "http://127.0.0.1:5001/demo-rental-manager/africa-south1";
const AUTH = "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1";
const FS = "http://127.0.0.1:8080/v1/projects/demo-rental-manager/databases/(default)/documents";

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
const read = (path: string, idToken: string) => fetch(`${FS}/${path}`, { headers: { authorization: `Bearer ${idToken}` } }).then((r) => r.status);
const stamp = Date.now().toString(36);
const EMAIL = `jane.${stamp}@example.com`;
const PHONE = `07${String(Date.now()).slice(-8)}`;
let admin = "", janeUid = "", caretakerUid = "", props: string[] = [];

test("only an agency admin sees and adds users", async () => {
  admin = await signIn("admin@demo.test");
  props = (await db.collection("agencies/demo/properties").get()).docs.map((d) => d.id).sort();
  const r = await call("listAgencyUsers", { agencyId: "demo" }, admin);
  assert.ok(r.users.some((u: { email: string }) => u.email === "admin@demo.test"));
  assert.ok(r.users.every((u: { role: string }) => u.role !== "tenant"), "tenants are not listed");
  await assert.rejects(call("listAgencyUsers", { agencyId: "demo" }, await signIn("caretaker@demo.test")), /Not allowed/);
  await assert.rejects(call("inviteAgencyUser", { agencyId: "demo", name: "X Y", email: "x@example.com", role: "admin" }, await signIn("tenant@demo.test")), /Not allowed/);
});

test("adding office staff by email: account, claims, invite sent by (mock) email", async () => {
  const r = await call("inviteAgencyUser", { agencyId: "demo", name: "Jane Wanjiku", email: EMAIL, role: "accounts" }, admin);
  janeUid = r.uid;
  assert.match(r.invite, /as office accounts\./);
  assert.deepEqual(r.sent.map((s: { via: string; ok: boolean }) => [s.via, s.ok]), [["email", true]]);
  const u = await getAuth().getUser(janeUid);
  assert.deepEqual(u.customClaims, { agencyId: "demo", role: "accounts" });
  assert.equal(u.displayName, "Jane Wanjiku");
  const m = await db.doc(`agencies/demo/members/${janeUid}`).get();
  assert.equal(m.get("invitesSent"), 1);
  const listed = (await call("listAgencyUsers", { agencyId: "demo" }, admin)).users.find((x: { uid: string }) => x.uid === janeUid);
  assert.equal(listed.status, "invited");
  await assert.rejects(call("inviteAgencyUser", { agencyId: "demo", name: "Jane Again", email: EMAIL, role: "admin" }, admin), /already has access here/);
});

test("she sets a password, signs in, and sees the office but not the users list", async () => {
  await getAuth().updateUser(janeUid, { password: "jane-test-pass" }); // what the set-password email does
  const jane = await signIn(EMAIL, "jane-test-pass");
  assert.equal(await read("agencies/demo/units/" + (await db.collection("agencies/demo/units").limit(1).get()).docs[0].id, jane), 200);
  await assert.rejects(call("listAgencyUsers", { agencyId: "demo" }, jane), /Not allowed/);
  assert.equal(await read(`agencies/demo/members/${janeUid}`, jane), 403);
  assert.equal(await read(`agencies/demo/members/${janeUid}`, admin), 200);
  const listed = (await call("listAgencyUsers", { agencyId: "demo" }, admin)).users.find((x: { uid: string }) => x.uid === janeUid);
  assert.equal(listed.status, "active");
});

test("adding a caretaker by phone for chosen buildings; invite by (mock) SMS", async () => {
  await assert.rejects(call("inviteAgencyUser", { agencyId: "demo", name: "Otieno", phone: PHONE, role: "caretaker" }, admin), /Pick the buildings/);
  const r = await call("inviteAgencyUser", { agencyId: "demo", name: "Otieno Juma", phone: PHONE, role: "caretaker", propertyIds: [props[0]] }, admin);
  caretakerUid = r.uid;
  assert.deepEqual(r.sent.map((s: { via: string; ok: boolean }) => [s.via, s.ok]), [["sms", true]]);
  assert.match(r.invite, /Sign in with your phone/);
  const u = await getAuth().getUser(caretakerUid);
  assert.deepEqual(u.customClaims, { agencyId: "demo", role: "caretaker", propertyIds: [props[0]] });
  assert.equal(u.phoneNumber, `+254${PHONE.slice(1)}`);
});

test("changing buildings and role, resending, turning access off and on, removing", async () => {
  await call("updateAgencyUser", { agencyId: "demo", uid: caretakerUid, propertyIds: props.slice(0, 2) }, admin);
  assert.deepEqual((await getAuth().getUser(caretakerUid)).customClaims?.propertyIds, props.slice(0, 2));
  await call("updateAgencyUser", { agencyId: "demo", uid: janeUid, role: "admin" }, admin);
  assert.equal((await getAuth().getUser(janeUid)).customClaims?.role, "admin");
  const again = await call("changeAgencyUserAccess", { agencyId: "demo", uid: caretakerUid, action: "resend" }, admin);
  assert.equal(again.status, "resent");
  assert.equal((await db.doc(`agencies/demo/members/${caretakerUid}`).get()).get("invitesSent"), 2);

  await call("changeAgencyUserAccess", { agencyId: "demo", uid: janeUid, action: "disable" }, admin);
  await assert.rejects(signIn(EMAIL, "jane-test-pass"), /USER_DISABLED/);
  await call("changeAgencyUserAccess", { agencyId: "demo", uid: janeUid, action: "enable" }, admin);
  await signIn(EMAIL, "jane-test-pass");

  await call("changeAgencyUserAccess", { agencyId: "demo", uid: caretakerUid, action: "remove" }, admin);
  await assert.rejects(getAuth().getUser(caretakerUid));
  assert.ok((await db.doc(`agencies/demo/members/${caretakerUid}`).get()).get("removedAt"), "the record stays");
});

test("nobody changes their own access or the owner's", async () => {
  const me = (await getAuth().getUserByEmail("admin@demo.test")).uid;
  await assert.rejects(call("changeAgencyUserAccess", { agencyId: "demo", uid: me, action: "disable" }, admin), /your own access/);
  await assert.rejects(call("updateAgencyUser", { agencyId: "demo", uid: me, role: "accounts" }, admin), /your own access/);
  const jane = await signIn(EMAIL, "jane-test-pass"); // now an admin
  await getAuth().setCustomUserClaims(me, { agencyId: "demo", role: "admin", owner: true });
  try {
    await assert.rejects(call("changeAgencyUserAccess", { agencyId: "demo", uid: me, action: "remove" }, jane), /owner/);
  } finally {
    await getAuth().setCustomUserClaims(me, { agencyId: "demo", role: "admin" });
  }
  await call("changeAgencyUserAccess", { agencyId: "demo", uid: janeUid, action: "remove" }, admin);
});
