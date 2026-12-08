/**
 * Demo flow on the synthetic dataset (agency "demo"), through the demo
 * callables a presenter uses. Run after scripts/demo.sh has loaded the data:
 *   cd functions && npm run e2e:demo
 * Emulator only; needs DEMO_MODE=true and AT_ENV=mock in functions/.env.local.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";

if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
initializeApp({ projectId: "demo-rental-manager" });
const db = getFirestore();
const A = db.collection("agencies").doc("demo");
const FN = "http://127.0.0.1:5001/demo-rental-manager/africa-south1";
const LANDLORD = "baraka-estates-demo";

async function idToken(): Promise<string> {
  const r = await fetch("http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo", {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ email: "admin@demo.test", password: "pilot-dev-only", returnSecureToken: true }),
  });
  return (await r.json()).idToken;
}
const call = async (fn: string, data: object) => {
  const r = await fetch(`${FN}/${fn}`, {
    method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${await idToken()}` },
    body: JSON.stringify({ data: { agencyId: "demo", ...data } }),
  });
  const j = await r.json();
  if (j.error) throw new Error(JSON.stringify(j.error));
  return j.result;
};
const unit = async (code: string) => (await A.collection("units").doc(code).get()).data()!;
let letUnit = "";

test("mock data is loaded and balances exist", async () => {
  const units = await A.collection("units").where("landlordId", "==", LANDLORD).where("status", "==", "occupied").limit(1).get();
  assert.ok(units.size === 1, "run scripts/demo.sh first");
  letUnit = units.docs[0].id;
});

test("issuing December invoices adds a month's rent to every lease, once", async () => {
  const before = await unit(letUnit);
  const r1 = await call("demoRunInvoicing", { period: "2026-12" });
  const r2 = await call("demoRunInvoicing", { period: "2026-12" });
  assert.ok(r1.demo > 0);
  assert.equal(r2.demo, 0);
  assert.equal((await unit(letUnit)).balance.byAccount.rent, before.balance.byAccount.rent + before.baseRentCents);
});

test("a simulated M-Pesa payment typed loosely is matched to the unit; a repeat is not double counted", async () => {
  const before = (await unit(letUnit)).balance.totalCents;
  const typed = letUnit.toLowerCase().replace("-", " ");
  const r = await call("demoSimulateMpesa", { landlordId: LANDLORD, accountTyped: typed, amountKes: 1000, transId: "SIMDEMO001" });
  assert.equal(r.outcome.kind, "posted", JSON.stringify(r));
  const again = await call("demoSimulateMpesa", { landlordId: LANDLORD, accountTyped: typed, amountKes: 1000, transId: "SIMDEMO001" });
  assert.equal(again.outcome.kind, "duplicate");
  assert.equal((await unit(letUnit)).balance.totalCents, before - 100_000);
});

test("a wrong account is refused at the paybill", async () => {
  const r = await call("demoSimulateMpesa", { landlordId: LANDLORD, accountTyped: "room 7", amountKes: 500 });
  assert.equal(r.accepted, false);
});

test("reminders on D+1 are queued and sent through the mock SMS sender", async () => {
  const r = await call("demoRunReminders", { date: "2026-12-06" });
  assert.equal(r.provider, "mock");
  assert.ok(r.queued.demo > 0);
  assert.ok(r.sent >= r.queued.demo);
  const m = await A.collection("messages").where("status", "==", "sent").limit(1).get();
  assert.match(m.docs[0].get("providerId"), /^MOCK-/);
});

test("statement uses the placeholder commission and says so", async () => {
  const r = await call("generateLandlordStatement", { landlordId: LANDLORD, period: "2026-12" });
  assert.match(r.warnings.join(" "), /placeholder rate of 10%/);
});

test("admin sets agreed commission from a month; earlier months keep the placeholder", async () => {
  const before = await call("generateLandlordStatement", { landlordId: LANDLORD, period: "2026-11" });
  await assert.rejects(call("setLandlordCommission", { landlordId: LANDLORD, rateBps: 4000, basis: "rent_collected", effectiveFrom: "2026-12" }), /30%/);
  const r = await call("setLandlordCommission", {
    landlordId: LANDLORD, rateBps: 850, basis: "rent_collected", flatMonthlyCents: 0, vatBps: 1600, effectiveFrom: "2026-12",
  });
  assert.equal(r.terms.rateBps, 850);
  const l = (await A.collection("landlords").doc(LANDLORD).get()).data()!;
  assert.equal(l.commissionPlaceholder, false);
  assert.equal(l.commission.rateBps, 850);
  const terms = await A.collection("landlords").doc(LANDLORD).collection("commissionTerms").doc("2026-12").get();
  assert.ok(terms.get("setBy"), "who set it is recorded");

  const dec = await call("generateLandlordStatement", { landlordId: LANDLORD, period: "2026-12" });
  assert.doesNotMatch(dec.warnings.join(" "), /placeholder/);
  const s = (await A.collection("landlordStatements").doc(dec.id).get()).data()!;
  assert.equal(s.commission.rateBps, 850);
  assert.equal(s.totals.commissionCents, Math.round(s.totals.rentCollectedCents * 0.085));
  assert.equal(s.totals.commissionVatCents, Math.round(s.totals.commissionCents * 0.16));

  const nov = await call("generateLandlordStatement", { landlordId: LANDLORD, period: "2026-11" });
  assert.match(nov.warnings.join(" "), /placeholder rate of 10%/);
  assert.equal(nov.netPayoutCents, before.netPayoutCents);
});

test("the app cannot change commission directly", async () => {
  const url = "http://127.0.0.1:8080/v1/projects/demo-rental-manager/databases/(default)/documents/agencies/demo/landlords/"
    + `${LANDLORD}?updateMask.fieldPaths=commissionBps`;
  const r = await fetch(url, {
    method: "PATCH", headers: { "content-type": "application/json", authorization: `Bearer ${await idToken()}` },
    body: JSON.stringify({ fields: { commissionBps: { integerValue: "1" } } }),
  });
  assert.equal(r.status, 403);
});

// --- vacancies -----------------------------------------------------------------
test("notice, move-out, listing: the old tenant's balance stays on their lease", async () => {
  const occ = await A.collection("units").where("landlordId", "==", LANDLORD).where("status", "==", "occupied").limit(5).get();
  const u = occ.docs.find((d) => d.id !== letUnit)!;
  const leaseId = u.get("currentLeaseId");
  const owed = (await A.collection("leases").doc(leaseId).get()).get("balance.totalCents");

  await assert.rejects(call("updateUnitStatus", { unitId: u.id, to: "notice" }), /move-out date/);
  await call("updateUnitStatus", { unitId: u.id, to: "notice", moveOutDate: "2026-12-31", note: "Moving to Eldoret" });
  assert.equal((await unit(u.id)).status, "notice");

  const pub = await call("publishUnitListing", { unitId: u.id, description: "Bright unit near the gate" });
  const ad = (await A.collection("mockListingApp").doc(pub.externalId).get()).data()!;
  assert.equal(ad.live, true);
  assert.equal(ad.availableFrom, "2026-12-31");
  assert.doesNotMatch(JSON.stringify(ad), new RegExp(String(u.get("tenantName")).split(" ")[0]));

  await call("updateUnitStatus", { unitId: u.id, to: "vacant", note: "Keys returned" });
  const after = await unit(u.id);
  assert.equal(after.status, "vacant");
  assert.equal(after.currentLeaseId, null);
  assert.equal(after.tenantName, null);
  assert.equal(after.balance, undefined);
  assert.ok(after.vacantSince);
  assert.equal(after.listing.live, true, "a vacant unit stays advertised");
  const lease = (await A.collection("leases").doc(leaseId).get()).data()!;
  assert.equal(lease.status, "ended");
  assert.equal(lease.balance.totalCents, owed);

  const hist = await A.collection("units").doc(u.id).collection("statusHistory").get();
  assert.equal(hist.size, 2);

  await call("updateUnitStatus", { unitId: u.id, to: "repair", note: "Repaint" });
  assert.equal((await unit(u.id)).listing.live, false, "under repair: withdrawn automatically");
  assert.equal((await A.collection("mockListingApp").doc(pub.externalId).get()).get("live"), false);
  await assert.rejects(call("publishUnitListing", { unitId: u.id }), /Only vacant units/);
  await assert.rejects(call("updateUnitStatus", { unitId: u.id, to: "occupied" }), /cannot go from repair to occupied/);
});

test("the app cannot change a unit's status directly", async () => {
  const any = (await A.collection("units").limit(1).get()).docs[0];
  const url = "http://127.0.0.1:8080/v1/projects/demo-rental-manager/databases/(default)/documents/agencies/demo/units/"
    + `${any.id}?updateMask.fieldPaths=status`;
  const r = await fetch(url, {
    method: "PATCH", headers: { "content-type": "application/json", authorization: `Bearer ${await idToken()}` },
    body: JSON.stringify({ fields: { status: { stringValue: "vacant" } } }),
  });
  assert.equal(r.status, 403);
});
