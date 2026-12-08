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
