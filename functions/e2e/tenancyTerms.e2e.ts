/**
 * A sitting tenant's rent changed from a chosen month, and a lease renewed. Works on its own
 * agency; only the Firestore emulator is needed:  cd functions && npm run e2e:terms
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { generateInvoices } from "../src/invoicing";
import { startLease } from "../src/leases";
import { NO_LISTING_APP } from "../src/listings";
import { cancelRentChange, changeTerms, NeedsAgreement, startDueRents } from "../src/tenancyTerms";
import { changeUnitStatus } from "../src/vacancy";

if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
initializeApp({ projectId: "demo-rental-manager" });
const db = getFirestore();
const AG = `terms-${Date.now().toString(36)}`;
const A = db.collection("agencies").doc(AG);
const NOW = new Date("2026-12-10T09:00:00Z");

let phone = 700_200_000;
async function let_(unitId: string, endDate: string | null = null, use = "residential") {
  await A.collection("units").doc(unitId).set({ label: unitId, use, landlordId: "L", propertyId: "P", propertyName: "P", status: "vacant", currentLeaseId: null, baseRentCents: 10_000_00 });
  return (await startLease(db, NO_LISTING_APP, AG, unitId, {
    tenantName: `Asha ${phone}`, phone: `0${phone++}`, rentCents: 10_000_00, depositCents: 0, startDate: "2026-01-01", endDate,
  }, "me", new Date("2026-01-01T06:00:00Z"))).leaseId;
}
const lease = async (id: string) => (await A.collection("leases").doc(id).get()).data()!;
const unit = async (id: string) => (await A.collection("units").doc(id).get()).data()!;
const billed = async (id: string, p: string) => (await A.collection("invoices").doc(`${id}-${p}`).get()).get("totalCents") / 100;
const change = (id: string, i: object, now = NOW) => changeTerms(db, AG, id, i, "me", now);

test("setup", async () => {
  await A.set({ name: "Terms test", settings: { dueDay: 5 } });
  // Another agency's waiting rent, which this agency's counts must leave alone.
  await db.doc(`agencies/${AG}-other`).set({ name: "Other" });
  await db.doc(`agencies/${AG}-other/leases/X`).set({ status: "ended", unitId: "X", rentCents: 1, nextRentFrom: "2027-01" });
  await A.collection("landlords").doc("L").set({ name: "L", paybill: { shortcode: "600100" }, commissionBps: 1000 });
});

test("a new rent is billed from its month, not before; the unit follows when the month comes", async () => {
  const id = await let_("A-1");
  await generateInvoices(db, "2026-12", { agencyId: AG });
  await assert.rejects(change(id, { rentKes: 12000, rentFrom: "2026-12" }), /December 2026 is already billed at the old rent. Pick January 2027/);
  await assert.rejects(change(id, { rentKes: 12000, rentFrom: "2026-11" }), /has passed/);
  await assert.rejects(change(id, { rentKes: "10,000", rentFrom: "2027-02" }), /That is the rent now/);
  await assert.rejects(change(id, { rentKes: 12000, rentFrom: "2027-01" }), NeedsAgreement);
  const r = await change(id, { rentKes: "11,000", rentFrom: "2027-02" });
  assert.match((await r.message!.get()).get("text"), /from KES 10,000 to KES 11,000 a month from February 2027/);
  assert.deepEqual([(await lease(id)).rentCents, (await unit("A-1")).baseRentCents, (await unit("A-1")).nextRent], [10_000_00, 10_000_00, { from: "2027-02", rentCents: 11_000_00 }]);
  // A second change takes the place of the one still waiting.
  await change(id, { rentKes: 12000, rentFrom: "2027-03", tellTenant: false });
  for (const p of ["2027-01", "2027-02"]) await generateInvoices(db, p, { agencyId: AG });
  assert.equal(await startDueRents(db, "2027-02-28", { agencyId: AG }), 0);
  await generateInvoices(db, "2027-03", { agencyId: AG }); // billed ahead of its month
  assert.deepEqual([await billed(id, "2027-01"), await billed(id, "2027-02"), await billed(id, "2027-03")], [10000, 10000, 12000]);
  await assert.rejects(cancelRentChange(db, AG, id, "me"), /already billed at the new rent/);
  assert.equal(await startDueRents(db, "2027-03-01", { agencyId: AG }), 1);
  assert.equal(await startDueRents(db, "2027-03-02", { agencyId: AG }), 0);
  assert.deepEqual([(await lease(id)).rentCents, (await unit("A-1")).baseRentCents, (await unit("A-1")).nextRent], [12_000_00, 12_000_00, undefined]);
  // A later change starts from the rent in force; an old month still bills at its own rent.
  await change(id, { rentKes: 13000, rentFrom: "2027-06" }, new Date("2027-04-01T09:00:00Z"));
  assert.deepEqual((await lease(id)).rentSteps.map((s: { wasCents: number; rentCents: number }) => [s.wasCents, s.rentCents]), [[10_000_00, 12_000_00], [12_000_00, 13_000_00]]);
});

test("a change waiting to start can be cancelled", async () => {
  const id = await let_("A-2");
  await change(id, { rentKes: 12000, rentFrom: "2027-02" });
  const r = await cancelRentChange(db, AG, id, "me", true, NOW);
  assert.match((await r.message!.get()).get("text"), /stays KES 10,000/);
  await generateInvoices(db, "2027-02", { agencyId: AG });
  assert.equal(await billed(id, "2027-02"), 10000);
  assert.equal((await unit("A-2")).nextRent, undefined);
  await assert.rejects(cancelRentChange(db, AG, id, "me"), /No change of rent is waiting/);
});

test("a lease is renewed, with a new rent from the new term", async () => {
  const id = await let_("A-3", "2026-12-31");
  await assert.rejects(change(id, { renew: true, endDate: "2026-12-31" }), /after 31 December 2026/);
  await assert.rejects(change(id, { renew: true, endDate: "2027-02-30" }), /Pick the day/);
  await assert.rejects(change(id, { renew: true, endDate: "2027-12-31", rentKes: 11000, rentFrom: "2027-01" }), NeedsAgreement);
  assert.equal((await lease(id)).endDate, "2026-12-31", "nothing saved until it is agreed");
  const r = await change(id, { renew: true, endDate: "2027-12-31", rentKes: 11000, rentFrom: "2027-01", agreed: true });
  assert.match((await r.message!.get()).get("text"), /renewed to 31 December 2027. The rent changes/);
  const l = await lease(id);
  assert.deepEqual([l.startDate, l.termStart, l.endDate, l.nextRentFrom], ["2026-01-01", "2027-01-01", "2027-12-31", "2027-01"]);
  await change(id, { renew: true, endDate: null, tellTenant: false });
  assert.equal((await lease(id)).endDate, null);
  await assert.rejects(change(id, { renew: true, endDate: null }), /already runs month to month/);
  assert.equal((await A.collection("leaseChanges").where("leaseId", "==", id).get()).size, 2);
});

test("a tenant who is leaving or has left: no change, and the waiting rent does not reach the next tenant", async () => {
  const id = await let_("A-4", "2027-01-31");
  await change(id, { rentKes: 12000, rentFrom: "2027-02" });
  await changeUnitStatus(db, NO_LISTING_APP, AG, "A-4", { to: "notice", moveOutDate: "2027-01-15" }, "me");
  await assert.rejects(change(id, { renew: true, endDate: "2028-01-31" }), /given notice to leave/);
  await changeUnitStatus(db, NO_LISTING_APP, AG, "A-4", { to: "vacant" }, "me");
  assert.equal(await startDueRents(db, "2027-02-01", { agencyId: AG }), 1, "A-3 only");
  assert.deepEqual([(await unit("A-4")).baseRentCents, (await unit("A-4")).nextRent], [10_000_00, undefined]);
  await assert.rejects(change(id, { rentKes: 9000, rentFrom: "2027-03" }), /has ended/);
});
