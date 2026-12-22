/**
 * A tenant moves out and nothing is lost, end to end on the emulators:
 *   ./scripts/demo.sh, then: cd functions && npm run e2e:past
 * Adds its own landlord, building and unit (unique per run) to the demo agency.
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
const A = db.doc("agencies/demo");
const FN = "http://127.0.0.1:5001/demo-rental-manager/africa-south1";
const AUTH = "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1";
const TOKEN = "local-dev-token"; // functions/.secret.local

async function signIn(email: string) {
  const r = await fetch(`${AUTH}/accounts:signInWithPassword?key=demo`, {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ email, password: "pilot-dev-only", returnSecureToken: true }),
  });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.idToken as string;
}
let admin = "";
async function call(fn: string, data: object) {
  const r = await fetch(`${FN}/${fn}`, {
    method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${admin}` },
    body: JSON.stringify({ data: { agencyId: "demo", ...data } }),
  });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.result;
}
const stamp = Date.now().toString().slice(-6);
const PAYBILL = `8${stamp}`.slice(0, 7);
const PREFIX = `P${stamp.slice(-4)}`;
const UNIT = `${PREFIX}-A1`;
const pay = (id: string, account: string, kes: number) =>
  fetch(`${FN}/darajaConfirmation?token=${TOKEN}`, {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({
      TransactionType: "Pay Bill", TransID: id, TransTime: "20261215101500", TransAmount: `${kes}.00`,
      BusinessShortCode: PAYBILL, BillRefNumber: account, MSISDN: "hashed", FirstName: "TEST",
    }),
  });
const lease = (id: string) => A.collection("leases").doc(id).get();
const today = new Date(Date.now() + 3 * 3_600_000).toISOString().slice(0, 10);

test("setup: a landlord, a building and one unit let to Wanjiru", async () => {
  admin = await signIn("admin@demo.test");
  const { landlordId } = await call("saveAgencyLandlord", { name: `Past Test ${stamp}`, paybill: PAYBILL });
  const { propertyId } = await call("saveAgencyProperty", { name: `Past Court ${stamp}`, landlordId, prefix: PREFIX });
  await call("addPropertyUnits", { propertyId, units: [{ code: UNIT, rentKes: "10000", depositKes: "10000" }] });
  await call("letUnit", { unitId: UNIT, tenantName: "Wanjiru Kamau", phone: tel("0111"), rentKes: 10000, depositKes: 10000, startDate: "2026-11-01" });
  const l = await lease(`${UNIT}-L1`);
  assert.equal(l.get("tenantName"), "Wanjiru Kamau");
  assert.equal(l.get("balance.totalCents"), 2_000_000); // deposit + November rent
});

test("she pays part, gives notice and moves out: the tenancy is closed, not lost", async () => {
  assert.equal((await pay(`PT${stamp}A`, UNIT, 13000)).status, 200);
  await call("updateUnitStatus", { unitId: UNIT, to: "notice", moveOutDate: today });
  await call("updateUnitStatus", { unitId: UNIT, to: "vacant" });
  const l = await lease(`${UNIT}-L1`);
  assert.equal(l.get("status"), "ended");
  assert.equal(l.get("endedAt"), new Date().toISOString().slice(0, 10));
  assert.equal(l.get("tenantName"), "Wanjiru Kamau");
  assert.equal(l.get("balance.totalCents"), 700_000);
  assert.equal(l.get("balanceAtMoveOutCents"), 700_000);
  const entries = await A.collection("leases").doc(`${UNIT}-L1`).collection("ledgerEntries").get();
  assert.ok(entries.size >= 3, "ledger kept");
  const u = await A.collection("units").doc(UNIT).get();
  assert.equal(u.get("lastLeaseId"), `${UNIT}-L1`);
  assert.equal(u.get("tenantName"), null);
});

test("the unit is let to Otieno; what Wanjiru owes stays on her tenancy", async () => {
  await call("letUnit", { unitId: UNIT, tenantName: "Otieno Ouma", phone: tel("0222"), rentKes: 11000, depositKes: 11000, startDate: today });
  const u = await A.collection("units").doc(UNIT).get();
  assert.equal(u.get("currentLeaseId"), `${UNIT}-L2`);
  assert.equal((await lease(`${UNIT}-L1`)).get("balance.totalCents"), 700_000);
});

test("Wanjiru pays to her tenancy number: it lands on her old ledger, not Otieno's", async () => {
  const before = (await lease(`${UNIT}-L2`)).get("balance.totalCents");
  await pay(`PT${stamp}B`, `${UNIT}-L1`.toLowerCase(), 4000);
  assert.equal((await lease(`${UNIT}-L1`)).get("balance.totalCents"), 300_000);
  assert.equal((await lease(`${UNIT}-L2`)).get("balance.totalCents"), before);
  const u = await A.collection("units").doc(UNIT).get();
  assert.equal(u.get("balanceLeaseId"), `${UNIT}-L2`, "the unit card still shows Otieno");
  // Paying to the unit code is Otieno's.
  await pay(`PT${stamp}C`, UNIT, 1000);
  assert.equal((await lease(`${UNIT}-L2`)).get("balance.totalCents"), before - 100_000);
  // A tenancy number that does not exist goes to the inbox.
  await pay(`PT${stamp}D`, `${UNIT}-L9`, 500);
  assert.equal((await A.collection("reconciliationInbox").doc(`PT${stamp}D`).get()).get("status"), "open");
});

test("an SMS to a former tenant gives her tenancy number as the account", async () => {
  const r = await call("sendSmsToTenants", { leaseIds: [`${UNIT}-L1`], text: "Hi {name}, {balance} owed. Paybill {paybill} account {account}" });
  assert.equal(r.queued, 1);
  const m = await A.collection("messages").doc(`sms-${r.batchId}-${UNIT}-L1`).get();
  assert.equal(m.get("text"), `Hi Wanjiru, KES 3,000 owed. Paybill ${PAYBILL} account ${UNIT}-L1`);
  assert.equal(m.get("kind"), "former_tenant");
});

test("her deposit can still be settled after the unit is re-let", async () => {
  const r = await call("settleTenantDeposit", { leaseId: `${UNIT}-L1`, items: [], deductUnpaid: true });
  assert.equal(r.settlement.refundCents, 700_000);
  assert.equal((await lease(`${UNIT}-L1`)).get("balance.totalCents"), 0);
});

test("the dashboard counts what past tenants owe separately", async () => {
  const d = await call("getDashboard", {});
  assert.ok(typeof d.formerArrears.totalCents === "number");
});

test("an inbox payment can be matched to a former tenancy of the unit", async () => {
  await call("matchInboxPayment", { inboxId: `PT${stamp}D`, unitId: UNIT, leaseId: `${UNIT}-L1` });
  assert.equal((await lease(`${UNIT}-L1`)).get("balance.totalCents"), -50_000);
  await assert.rejects(call("matchInboxPayment", { inboxId: `PT${stamp}D`, unitId: UNIT, leaseId: "nope" }), /not open|already dealt|not on this unit/);
});
