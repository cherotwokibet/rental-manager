/**
 * Landlords, buildings and units added from the office app, end to end on the emulators:
 *   ./scripts/demo.sh, then: cd functions && npm run e2e:property
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
// Each run its own phone numbers and emails: one person's details can belong to only one tenant.
const RUN = String(Date.now()).slice(-4);
const tel = (n: string) => `07${RUN}${n}`;


if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
initializeApp({ projectId: "demo-rental-manager" });
const db = getFirestore();
const FN = "http://127.0.0.1:5001/demo-rental-manager/africa-south1";
const AUTH = "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1";

async function signIn(email: string) {
  const r = await fetch(`${AUTH}/accounts:signInWithPassword?key=demo`, {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ email, password: "pilot-dev-only", returnSecureToken: true }),
  });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.idToken as string;
}
async function call(fn: string, data: object, idToken: string) {
  const r = await fetch(`${FN}/${fn}`, {
    method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${idToken}` },
    body: JSON.stringify({ data: { agencyId: "demo", ...data } }),
  });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.result;
}
const stamp = Date.now().toString().slice(-6);
const PAYBILL = `9${stamp}`.slice(0, 7);
const PREFIX = `T${stamp.slice(-4)}`;
let admin = "", landlordId = "", propertyId = "";

test("an admin adds a landlord with a paybill no one else uses", async () => {
  admin = await signIn("admin@demo.test");
  const r = await call("saveAgencyLandlord", { name: `Test Owner ${stamp}`, paybill: PAYBILL, commissionPercent: "8" }, admin);
  landlordId = r.landlordId;
  const l = await db.doc(`agencies/demo/landlords/${landlordId}`).get();
  assert.equal(l.get("paybill.shortcode"), PAYBILL);
  assert.equal(l.get("commissionBps"), 800);
  assert.equal(l.get("commissionPlaceholder"), false);
  await assert.rejects(call("saveAgencyLandlord", { name: "Copycat", paybill: PAYBILL }, admin), /already set up/);
  await assert.rejects(call("saveAgencyLandlord", { name: "X", paybill: "1" }, await signIn("caretaker@demo.test")), /Not allowed/);
});

test("a building, then a range of units B1-B10 and one more", async () => {
  propertyId = (await call("saveAgencyProperty", { name: `Test Court ${stamp}`, landlordId, prefix: PREFIX }, admin)).propertyId;
  const codes = Array.from({ length: 10 }, (_, k) => `${PREFIX}-B${k + 1}`);
  const r = await call("addPropertyUnits", {
    propertyId, units: codes.map((code) => ({ code, rentKes: "12,000", depositKes: "12000", unitType: "1 bedroom" })),
  }, admin);
  assert.equal(r.added.length, 10);
  const u = await db.doc(`agencies/demo/units/${PREFIX}-B4`).get();
  assert.equal(u.get("status"), "vacant");
  assert.equal(u.get("baseRentCents"), 1_200_000);
  assert.equal(u.get("accountKey"), `${PREFIX}B4`);
  assert.equal(u.get("landlordName"), `Test Owner ${stamp}`);
  // Same M-Pesa account as B4 (dashes do not count): refused, and nothing in the batch is added.
  await assert.rejects(call("addPropertyUnits", { propertyId, units: [{ code: `${PREFIX}-S1`, rentKes: 1 }, { code: `${PREFIX}B4`, rentKes: 1 }] }, admin), /same paybill/);
  assert.equal((await db.doc(`agencies/demo/units/${PREFIX}-S1`).get()).exists, false);
});

test("renaming the building and landlord updates the units; asking rent edits", async () => {
  await call("saveAgencyProperty", { propertyId, name: `Renamed Court ${stamp}`, landlordId, prefix: PREFIX }, admin);
  await call("saveAgencyLandlord", { landlordId, name: `Renamed Owner ${stamp}`, paybill: PAYBILL }, admin);
  await call("editUnit", { unitId: `${PREFIX}-B1`, rentKes: "13500", floor: "1" }, admin);
  const u = await db.doc(`agencies/demo/units/${PREFIX}-B1`).get();
  assert.deepEqual([u.get("propertyName"), u.get("landlordName"), u.get("baseRentCents"), u.get("floor")],
    [`Renamed Court ${stamp}`, `Renamed Owner ${stamp}`, 1_350_000, "1"]);
});

test("a let unit cannot be removed; a never-used one is deleted; one with history is archived", async () => {
  await call("letUnit", { unitId: `${PREFIX}-B2`, tenantName: "Test Tenant", phone: tel("5678"), rentKes: 12000, depositKes: 12000, startDate: new Date().toISOString().slice(0, 10) }, admin);
  await assert.rejects(call("removeAgencyUnit", { unitId: `${PREFIX}-B2` }, admin), /has a tenant/);
  await assert.rejects(call("archiveAgencyProperty", { propertyId }, admin), /still has a tenant/);
  assert.deepEqual(await call("removeAgencyUnit", { unitId: `${PREFIX}-B10` }, admin), { deleted: [`${PREFIX}-B10`], archived: [] });
  assert.equal((await db.doc(`agencies/demo/units/${PREFIX}-B10`).get()).exists, false);
  await call("updateUnitStatus", { unitId: `${PREFIX}-B2`, to: "vacant", note: "moved out" }, admin);
  assert.deepEqual(await call("removeAgencyUnit", { unitId: `${PREFIX}-B2` }, admin), { deleted: [], archived: [`${PREFIX}-B2`] });
  assert.equal((await db.doc(`agencies/demo/units/${PREFIX}-B2`).get()).get("status"), "archived");
  await call("removeAgencyUnit", { unitId: `${PREFIX}-B2`, restore: true }, admin);
  assert.equal((await db.doc(`agencies/demo/units/${PREFIX}-B2`).get()).get("status"), "vacant");
});

test("custom charges: a new charge type, a unit's usual charges, copied to the lease and billed", async () => {
  const type = await call("addAgencyChargeType", { name: `Security ${stamp}` }, admin);
  assert.equal(type.name, `Security ${stamp}`);
  assert.deepEqual(await call("addAgencyChargeType", { name: `security ${stamp}` }, admin), type, "same name gives the same type");
  await assert.rejects(call("addAgencyChargeType", { name: "Deposit" }, admin), /own place/);
  await assert.rejects(call("addAgencyChargeType", { name: "Parking" }, await signIn("caretaker@demo.test")), /Not allowed/);

  const code = `${PREFIX}-C1`;
  await call("addPropertyUnits", {
    propertyId,
    units: [{ code, rentKes: 10000, charges: [{ kind: "service", amountKes: 1500 }, { kind: type.id, name: type.name, amountKes: "500" }] }],
  }, admin);
  const u = (await db.doc(`agencies/demo/units/${code}`).get()).data()!;
  assert.deepEqual(u.charges, [
    { kind: "service", name: "Service charge", amountCents: 150_000 },
    { kind: type.id, name: type.name, amountCents: 50_000 },
  ]);
  await call("editUnit", { unitId: code, charges: [{ kind: type.id, name: type.name, amountKes: 700 }] }, admin);
  assert.deepEqual((await db.doc(`agencies/demo/units/${code}`).get()).get("charges"), [{ kind: type.id, name: type.name, amountCents: 70_000 }]);

  const lease = await call("letUnit", {
    unitId: code, tenantName: "Charges Tenant", phone: "0712345679", rentKes: 10000, depositKes: 10000,
    startDate: new Date().toISOString().slice(0, 10), charges: [{ kind: type.id, name: type.name, amountKes: 700 }, { kind: "garbage", amountKes: 200 }],
  }, admin);
  const leaseId = lease.leaseId as string;
  assert.ok(leaseId);
  assert.deepEqual((await db.doc(`agencies/demo/leases/${leaseId}`).get()).get("charges"), [
    { kind: type.id, name: type.name, amountCents: 70_000 }, { kind: "garbage", name: "Garbage collection", amountCents: 20_000 },
  ]);
  await call("updateLeaseCharges", { leaseId, charges: [{ kind: "garbage", amountKes: 250 }] }, admin);
  assert.deepEqual((await db.doc(`agencies/demo/leases/${leaseId}`).get()).get("charges"), [{ kind: "garbage", name: "Garbage collection", amountCents: 25_000 }]);
  await call("updateUnitStatus", { unitId: code, to: "vacant", note: "test done" }, admin);
});

test("stopping management of the building archives it and its units", async () => {
  const r = await call("archiveAgencyProperty", { propertyId }, admin);
  assert.deepEqual([...r.archived].sort(), [`${PREFIX}-B2`, `${PREFIX}-C1`]);
  assert.equal(r.deleted.length, 8);
  assert.equal((await db.doc(`agencies/demo/properties/${propertyId}`).get()).get("archived"), true);
  await assert.rejects(call("addPropertyUnits", { propertyId, units: [{ code: `${PREFIX}-Z1`, rentKes: 1 }] }, admin), /in use/);
});

test("clean up: the test landlord, building and units leave the demo agency", async () => {
  const units = await db.collection("agencies/demo/units").where("propertyId", "==", propertyId).get();
  for (const u of units.docs) await db.recursiveDelete(u.ref);
  const leases = await db.collection("agencies/demo/leases").where("landlordId", "==", landlordId).get();
  for (const l of leases.docs) await db.recursiveDelete(l.ref);
  for (const coll of ["invoices", "payments"]) {
    for (const d of (await db.collection(`agencies/demo/${coll}`).where("landlordId", "==", landlordId).get()).docs) await d.ref.delete();
  }
  await db.doc(`agencies/demo/properties/${propertyId}`).delete();
  await db.recursiveDelete(db.doc(`agencies/demo/landlords/${landlordId}`));
  const types = ((await db.doc("agencies/demo").get()).get("chargeTypes") ?? []) as { name: string }[];
  await db.doc("agencies/demo").update({ chargeTypes: types.filter((t) => !t.name.endsWith(stamp)) });
});
