/**
 * One person, one tenant record, end to end on the emulators:
 *   ./scripts/demo.sh, then: cd functions && npm run e2e:identity
 * A phone, email or ID number can belong to only one tenant; someone renting two
 * units is one record ("Same person"); a former tenant's old number can be handed on.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { findTenancies } from "../src/tenantLogin";
import { agencyChecks } from "../src/checks";

if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
initializeApp({ projectId: "demo-rental-manager" });
const db = getFirestore();
const FN = "http://127.0.0.1:5001/demo-rental-manager/africa-south1";
const AUTH = "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1";
const A = db.collection("agencies").doc("demo");

async function signIn(email: string, password = "pilot-dev-only") {
  const r = await fetch(`${AUTH}/accounts:signInWithPassword?key=demo`, {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ email, password, returnSecureToken: true }),
  });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.idToken as string;
}
type CallErr = Error & { status?: string; details?: { clashes: { tenantId: string; name: string; fields: string[]; units: string[]; sameName?: boolean }[]; canTakeFromFormer: boolean } };
async function call(fn: string, data: object, idToken: string) {
  const r = await fetch(`${FN}/${fn}`, {
    method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${idToken}` },
    body: JSON.stringify({ data }),
  });
  const j = await r.json();
  if (j.error) throw Object.assign(new Error(j.error.message), { status: j.error.status, details: j.error.details }) as CallErr;
  return j.result;
}
async function clash(p: Promise<unknown>): Promise<CallErr> {
  try { await p; } catch (e) { return e as CallErr; }
  throw new Error("expected a clash");
}
const stamp = Date.now() % 1_000_000;
const ph = (n: number) => `07${String(90_000_000 + stamp * 10 + n).slice(-8)}`;
let admin = "";
const tenantOf = async (leaseId: string) => (await A.collection("leases").doc(leaseId).get()).get("tenantId") as string;

async function twoTenancies() {
  const leases = (await A.collection("leases").where("status", "==", "active").get()).docs;
  const seen = new Set<string>();
  const out = [];
  for (const l of leases.sort(() => Math.random() - 0.5)) {
    if (seen.has(l.get("tenantId"))) continue;
    seen.add(l.get("tenantId"));
    out.push(l);
    if (out.length === 2) break;
  }
  return out;
}
async function vacantUnit() {
  const u = (await A.collection("units").where("status", "==", "vacant").get()).docs.find((d) => !d.get("currentLeaseId") || true);
  assert.ok(u, "a vacant unit");
  return u!.id;
}
const letData = (unitId: string, extra: object) => ({
  agencyId: "demo", unitId, tenantName: "New Person", rentKes: 10000, depositKes: 10000, startDate: "2026-12-21", ...extra,
});

test("another tenant's phone or email is refused, with who has it", async () => {
  admin = await signIn("admin@demo.test");
  const [x, y] = await twoTenancies();
  const yPhone = ph(1), yEmail = `y.${stamp}@example.com`;
  await call("updateTenantContact", { agencyId: "demo", leaseId: y.id, phone: yPhone, email: yEmail }, admin);
  const yName = (await A.collection("tenants").doc(y.get("tenantId")).get()).get("name");

  const e1 = await clash(call("updateTenantContact", { agencyId: "demo", leaseId: x.id, phone: yPhone, email: "" }, admin));
  assert.equal(e1.status, "ALREADY_EXISTS");
  assert.match(e1.message, new RegExp(`${yName.replace(/[()]/g, ".")} \\(${y.get("unitId")}\\) already has this phone`));
  assert.equal(e1.details!.clashes[0].tenantId, y.get("tenantId"));
  assert.equal(e1.details!.canTakeFromFormer, false);

  const e2 = await clash(call("updateTenantContact", { agencyId: "demo", leaseId: x.id, phone: ph(2), email: yEmail.toUpperCase() }, admin));
  assert.deepEqual(e2.details!.clashes[0].fields, ["email"]);
  // "+254" or "0": the same number.
  const e3 = await clash(call("updateTenantContact", { agencyId: "demo", leaseId: x.id, phone: `+254${yPhone.slice(1)}`, email: "" }, admin));
  assert.equal(e3.details!.clashes[0].tenantId, y.get("tenantId"));
  // Its own details are fine to save again.
  await call("updateTenantContact", { agencyId: "demo", leaseId: y.id, phone: yPhone, email: yEmail }, admin);
});

test("letting a unit: a stranger with someone's phone is refused; the same person gets one record for both units", async () => {
  const [y] = await twoTenancies();
  const yPhone = ph(3), yId = `ID${stamp}`;
  await call("updateTenantContact", { agencyId: "demo", leaseId: y.id, phone: yPhone, email: "" }, admin);
  await A.collection("tenants").doc(y.get("tenantId")).update({ idNumber: yId, idKey: yId.toUpperCase() });
  const unitId = await vacantUnit();

  const e = await clash(call("letUnit", letData(unitId, { phone: yPhone }), admin));
  assert.equal(e.details!.clashes[0].tenantId, y.get("tenantId"));
  // ID number typed differently is still the same ID.
  const e2 = await clash(call("letUnit", letData(unitId, { phone: ph(4), idNumber: ` ${yId.toLowerCase()} ` }), admin));
  assert.deepEqual(e2.details!.clashes[0].fields, ["idNumber"]);
  // Taking it from someone who rents now is never allowed.
  await clash(call("letUnit", letData(unitId, { phone: yPhone, takeFromFormer: true }), admin));
  assert.equal((await A.collection("units").doc(unitId).get()).get("status"), "vacant");

  // Same person needs the same name, and details already on their record.
  const name = (await A.collection("tenants").doc(y.get("tenantId")).get()).get("name") as string;
  const e3 = await clash(call("letUnit", letData(unitId, { phone: yPhone }), admin));
  assert.equal(e3.details!.clashes[0].sameName, false, "New Person is not " + name);
  assert.match(e3.message, /names are different/);
  await assert.rejects(call("letUnit", letData(unitId, { phone: yPhone, tenantId: y.get("tenantId") }), admin), /different person/);
  await assert.rejects(call("letUnit", letData(unitId, { tenantName: name, phone: ph(7), tenantId: y.get("tenantId") }), admin), /phone typed is not/);
  const e4 = await clash(call("letUnit", letData(unitId, { tenantName: name.toUpperCase(), phone: yPhone }), admin));
  assert.equal(e4.details!.clashes[0].sameName, true);

  const r = await call("letUnit", letData(unitId, { tenantName: name, phone: yPhone, tenantId: y.get("tenantId") }), admin);
  assert.equal(r.tenantId, y.get("tenantId"));
  const lease = await A.collection("leases").doc(r.leaseId).get();
  assert.equal(lease.get("tenantId"), y.get("tenantId"));
  assert.equal(lease.get("tenantName"), name);
  // Their phone finds both units, so the tenant app can switch between them.
  const mine = await findTenancies(db, `+254${yPhone.slice(1)}`);
  assert.deepEqual(mine.map((c) => c.leaseId).sort(), [y.id, r.leaseId].sort());
  // One contact change reaches both units.
  const res = await call("updateTenantContact", { agencyId: "demo", leaseId: r.leaseId, phone: yPhone, email: `both.${stamp}@example.com` }, admin);
  assert.equal(res.units, 2);
});

test("a former tenant's old number can be handed to a new tenant; their ID cannot", async () => {
  const unitId = await vacantUnit();
  const oldPhone = ph(5);
  const former = A.collection("tenants").doc(`former-${stamp}`);
  await former.set({ name: "Gone Away", phones: [`254${oldPhone.slice(1)}`], email: null, idNumber: `F${stamp}` });
  await A.collection("leases").doc(`former-${stamp}-L1`).set({ unitId: "OLD-1", tenantId: former.id, status: "ended" });

  const e = await clash(call("letUnit", letData(unitId, { phone: oldPhone }), admin));
  assert.equal(e.details!.canTakeFromFormer, true);
  assert.match(e.message, /Gone Away, a former tenant of OLD-1/);
  const eId = await clash(call("letUnit", letData(unitId, { phone: ph(6), idNumber: `F${stamp}`, takeFromFormer: true }), admin));
  assert.equal(eId.details!.canTakeFromFormer, false);

  const r = await call("letUnit", letData(unitId, { phone: oldPhone, takeFromFormer: true }), admin);
  assert.notEqual(r.tenantId, former.id);
  assert.deepEqual((await former.get()).get("phones"), []);
  assert.ok((await former.get()).get("contactReleasedBy"));
});

test("two records found to be one person are joined; month-end checks list shared details", async () => {
  const [x, y] = await twoTenancies();
  const shared = `shared.${stamp}@example.com`;
  // Written straight to the database, as old data or an import might have it.
  await A.collection("tenants").doc(x.get("tenantId")).update({ email: shared });
  await A.collection("tenants").doc(y.get("tenantId")).update({ email: shared });
  const checks = await agencyChecks(db, "demo", "2026-12", "2026-12-21");
  const c = checks.find((k) => k.id === "shared-contact")!;
  assert.ok(c.items.some((i) => i.detail.includes(shared)), "shared email listed");

  // Different names: two people, never joined.
  await assert.rejects(call("joinTenants", { agencyId: "demo", leaseId: x.id, intoTenantId: y.get("tenantId") }, admin), /names are different/);
  // Same name (as one person typed twice): joined.
  const yName = (await A.collection("tenants").doc(y.get("tenantId")).get()).get("name");
  await A.collection("tenants").doc(x.get("tenantId")).update({ name: yName, idNumber: null, idKey: null });
  await A.collection("tenants").doc(y.get("tenantId")).update({ idNumber: null, idKey: null });
  await call("joinTenants", { agencyId: "demo", leaseId: x.id, intoTenantId: y.get("tenantId") }, admin);
  assert.equal(await tenantOf(x.id), y.get("tenantId"));
  const old = await A.collection("tenants").doc(x.get("tenantId")).get();
  assert.equal(old.get("mergedInto"), y.get("tenantId"));
  const after = await agencyChecks(db, "demo", "2026-12", "2026-12-21");
  assert.ok(!after.find((k) => k.id === "shared-contact")!.items.some((i) => i.detail.includes(shared)));
  // Records with different ID numbers are two people.
  const [p, q] = await twoTenancies();
  const pName = (await A.collection("tenants").doc(q.get("tenantId")).get()).get("name");
  await A.collection("tenants").doc(p.get("tenantId")).update({ idNumber: `P${stamp}`, name: pName });
  await A.collection("tenants").doc(q.get("tenantId")).update({ idNumber: `Q${stamp}` });
  await assert.rejects(call("joinTenants", { agencyId: "demo", leaseId: p.id, intoTenantId: q.get("tenantId") }, admin), /different people/);
});

test("Same person search finds a tenant by name, phone or ID", async () => {
  const [y] = await twoTenancies();
  const t = await A.collection("tenants").doc(y.get("tenantId")).get();
  const byName = await call("findTenants", { agencyId: "demo", q: String(t.get("name")).slice(0, 5) }, admin);
  assert.ok(byName.tenants.some((m: { tenantId: string }) => m.tenantId === t.id));
  const phone = (t.get("phones") as string[])[0];
  const byPhone = await call("findTenants", { agencyId: "demo", q: `0${phone.replace(/\D/g, "").slice(3)}` }, admin);
  assert.equal(byPhone.tenants[0].tenantId, t.id);
  assert.ok(byPhone.tenants[0].units.includes(y.get("unitId")));
});
