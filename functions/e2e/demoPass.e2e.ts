/**
 * Personal demo passes, end to end on the emulators, through the callables:
 *   ./scripts/demo.sh, then: cd functions && npm run e2e:pass
 * A pass gets its own copy of the sample data, opens on one device only,
 * signs in as office, tenant or caretaker there, and stops working when it ends.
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

async function password(email: string) {
  const r = await fetch(`${AUTH}/accounts:signInWithPassword?key=demo`, {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ email, password: "pilot-dev-only", returnSecureToken: true }),
  });
  return (await r.json()).idToken as string;
}
async function custom(token: string) {
  const r = await fetch(`${AUTH}/accounts:signInWithCustomToken?key=demo`, {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ token, returnSecureToken: true }),
  });
  return (await r.json()).idToken as string;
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
const DEVICE_A = "device-aaaaaaaaaaaaaaaa", DEVICE_B = "device-bbbbbbbbbbbbbbbb";
let owner = "", code = "", officeToken = "";

test("only the demo owner can make a pass", async () => {
  const admin = await getAuth().getUserByEmail("admin@demo.test");
  await getAuth().setCustomUserClaims(admin.uid, { ...admin.customClaims, passOwner: true });
  owner = await password("admin@demo.test");
  await assert.rejects(call("createDemoPass", { name: "Nobody" }, await password("caretaker@demo.test")), /Only the demo owner/);
});

test("a pass gets a link, an invite and its own copy of the sample data", async () => {
  const r = await call("createDemoPass", { name: "Collins Otieno", agency: "Collins Homes", hours: 5, product: "Realtime Estates Rental Manager" }, owner);
  code = r.code;
  assert.match(r.link, new RegExp(`/demo/${code}$`));
  assert.match(r.invite, /^Hello Collins, here is your personal demo of Realtime Estates Rental Manager\./);
  const [mine, sample] = await Promise.all([
    db.collection(`agencies/pass-${code}/units`).count().get(), db.collection("agencies/demo/units").count().get(),
  ]);
  assert.ok(mine.data().count > 0);
  const tmpl = (await db.doc("agencies/template").get()).exists ? (await db.collection("agencies/template/units").count().get()).data().count : sample.data().count;
  assert.equal(mine.data().count, tmpl);
  const a = await db.doc(`agencies/pass-${code}`).get();
  assert.equal(a.get("name"), "Collins Homes (sample data)");
  const l = (await db.collection(`agencies/pass-${code}/landlords`).get()).docs.map((d) => d.get("paybill.shortcode"));
  assert.ok(l.every((s) => !["600100", "600200"].includes(s)), "own paybill numbers");
});

test("the first device opens it as the office; another device is refused", async () => {
  const r = await call("openDemoPass", { code, device: DEVICE_A, view: "office" });
  assert.equal(r.view, "office");
  officeToken = await custom(r.token);
  assert.equal(await read(`agencies/pass-${code}/units/KS-1`, officeToken), 200);
  assert.equal(await read("agencies/demo/units/KS-1", officeToken), 403, "never the shared demo");
  const dash = await call("getDashboard", { agencyId: `pass-${code}`, period: "2026-12" }, officeToken);
  assert.ok(dash);
  await assert.rejects(call("openDemoPass", { code, device: DEVICE_B }), /another phone or computer/);
  await assert.rejects(call("createDemoPass", { name: "Someone" }, officeToken), /Only the demo owner/);
});

test("the same device switches to the tenant and caretaker apps", async () => {
  const t = await call("openDemoPass", { code, device: DEVICE_A, view: "tenant" });
  const c = await call("openDemoPass", { code, device: DEVICE_A, view: "caretaker" });
  assert.equal(t.view, "tenant");
  assert.equal(c.view, "caretaker");
  const tenant = await custom(t.token);
  const pass = await db.doc(`demoPasses/${code}`).get();
  assert.equal(await read(`agencies/pass-${code}/units/${pass.get("sandbox.tenantUnitId")}`, tenant), 200);
  assert.equal(pass.get("visits"), 3);
});

test("a moved pass opens on the new device only, and the old device loses access at once", async () => {
  assert.equal(await read(`agencies/pass-${code}/units/KS-1`, officeToken), 200);
  await call("changeDemoPass", { code, action: "newDevice" }, owner);
  assert.equal(await read(`agencies/pass-${code}/units/KS-1`, officeToken), 403);
  await call("openDemoPass", { code, device: DEVICE_B });
  await assert.rejects(call("openDemoPass", { code, device: DEVICE_A }), /another phone or computer/);
});

test("an ended pass opens nowhere, and its old sign-in has no rights", async () => {
  const b = await custom((await call("openDemoPass", { code, device: DEVICE_B })).token);
  assert.equal(await read(`agencies/pass-${code}/units/KS-1`, b), 200);
  await call("changeDemoPass", { code, action: "end" }, owner);
  assert.equal(await read(`agencies/pass-${code}/units/KS-1`, b), 403, "ended at once");
  await assert.rejects(call("openDemoPass", { code, device: DEVICE_B }), /ended/);
  const stale = await custom(await getAuth().createCustomToken(`pass-${code}-office`, { agencyId: `pass-${code}`, role: "admin", demoUntil: Date.now() - 1000 }));
  assert.equal(await read(`agencies/pass-${code}/units/KS-1`, stale), 403);
  await assert.rejects(call("getDashboard", { agencyId: `pass-${code}`, period: "2026-12" }, stale), /ended/);
  const more = await call("changeDemoPass", { code, action: "extend", hours: 24 }, owner);
  assert.ok(new Date(more.until).getTime() > Date.now() + 23 * 3_600_000);
  await call("openDemoPass", { code, device: DEVICE_B });
});

test("bad links are refused plainly", async () => {
  await assert.rejects(call("openDemoPass", { code: "NOPENOPENOPE", device: DEVICE_A }), /not valid/);
});
