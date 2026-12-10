/**
 * Expenses, monthly costs, landlord advances, payout steps and month-end checks
 * on the mock dataset. Run after scripts/demo.sh:  cd functions && npm run e2e:payouts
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
const LANDLORD = "mwangaza-properties-demo";
const P = "2026-10"; // a month no other e2e touches

async function token(email: string) {
  const r = await fetch("http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo", {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ email, password: "pilot-dev-only", returnSecureToken: true }),
  });
  return (await r.json()).idToken as string;
}
async function call(fn: string, data: object, email = "admin@demo.test") {
  const r = await fetch(`${FN}/${fn}`, {
    method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${await token(email)}` },
    body: JSON.stringify({ data: { agencyId: "demo", ...data } }),
  });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.result;
}
const statement = async () => (await call("generateLandlordStatement", { landlordId: LANDLORD, period: P }));
const latest = async () => {
  const s = await A.collection("landlordStatements").where("landlordId", "==", LANDLORD).where("period", "==", P).get();
  return s.docs.sort((a, b) => b.get("version") - a.get("version"))[0].data();
};
let prop = "";

test("an expense and a monthly cost both come off the statement", async () => {
  prop = (await A.collection("properties").where("landlordId", "==", LANDLORD).limit(1).get()).docs[0].id;
  // October has no collections in the mock data: a bank payment gives the month a payout to work with.
  if ((await A.collection("payouts").doc(`${LANDLORD}-${P}`).get()).exists) throw new Error("already ran on this emulator: restart scripts/demo.sh for fresh data");
  const unit = (await A.collection("units").where("landlordId", "==", LANDLORD).where("status", "==", "occupied").limit(1).get()).docs[0];
  await call("recordManualPayment", { unitId: unit.id, amountKes: 30000, method: "bank", reference: "E2E-OCT", paidAt: "2026-10-15T09:00:00Z" });
  const before = (await statement(), await latest()).totals.expensesCents;
  await call("addExpense", { propertyId: prop, category: "Plumbing", description: "Burst pipe, block B", amountKes: 4500, period: P, paidTo: "J. Fundi", reference: "QWE123" });
  await call("addExpense", { propertyId: prop, category: "Security", description: "Night guard", amountKes: 12000, period: P, repeat: true });
  await statement();
  const s = await latest();
  assert.equal(s.totals.expensesCents - before, 1_650_000);
  assert.ok(s.expenseItems.some((e: { description: string }) => e.description === "Night guard (monthly)"));
  await assert.rejects(call("addExpense", { propertyId: prop, category: "Bribes", description: "x", amountKes: 1, period: P }), /category/);
});

test("an advance is recovered on the statement and only counted once it is approved", async () => {
  const s0 = await latest();
  const inst = Math.max(Math.floor(s0.totals.netPayoutCents / 100 / 2), 1);
  const { advanceId } = await call("addLandlordAdvance", { landlordId: LANDLORD, description: "Roof repair advance", amountKes: inst * 3, installmentKes: inst, startPeriod: P });
  await statement();
  const s = await latest();
  assert.equal(s.totals.advanceRecoveredCents, inst * 100);
  assert.equal(s.totals.netPayoutCents, s0.totals.netPayoutCents - inst * 100);
  assert.equal((await A.collection("advances").doc(advanceId).get()).get("recoveredCents"), 0);

  // Checked by accounts staff is not enough; approval needs an admin.
  await call("landlordPayoutStep", { landlordId: LANDLORD, period: P, action: "check" });
  await call("landlordPayoutStep", { landlordId: LANDLORD, period: P, action: "approve" });
  assert.equal((await A.collection("advances").doc(advanceId).get()).get("recoveredCents"), inst * 100);

  // Approved months are frozen: no new statement, no new expense.
  await assert.rejects(statement(), /reopen/);
  await assert.rejects(call("addExpense", { propertyId: prop, category: "Cleaning", description: "Late cleaning", amountKes: 100, period: P }), /approved/);

  // Reopen takes the recovery back; approve again records it once.
  await call("landlordPayoutStep", { landlordId: LANDLORD, period: P, action: "reopen" });
  assert.equal((await A.collection("advances").doc(advanceId).get()).get("recoveredCents"), 0);
  await call("landlordPayoutStep", { landlordId: LANDLORD, period: P, action: "check" });
  await call("landlordPayoutStep", { landlordId: LANDLORD, period: P, action: "approve" });
  await assert.rejects(call("landlordPayoutStep", { landlordId: LANDLORD, period: P, action: "pay", method: "bank" }), /reference/);
  await call("landlordPayoutStep", { landlordId: LANDLORD, period: P, action: "pay", method: "mpesa", reference: "sk12abc9", paidOn: "2026-11-10" });
  const p = (await A.collection("payouts").doc(`${LANDLORD}-${P}`).get()).data()!;
  assert.equal(p.status, "paid");
  assert.equal(p.reference, "SK12ABC9");
  assert.equal((await A.collection("advances").doc(advanceId).get()).get("recoveredCents"), inst * 100);
  await assert.rejects(call("landlordPayoutStep", { landlordId: LANDLORD, period: P, action: "reopen" }), /already paid/);
  await assert.rejects(call("cancelLandlordAdvance", { advanceId }), /already recovered/);
});

test("month-end checks run and list the open items", async () => {
  const r = await call("getMonthChecks", { period: "2026-12" });
  assert.equal(r.period, "2026-12");
  const ids = r.checks.map((c: { id: string }) => c.id);
  for (const id of ["unmatched", "commission", "payouts", "no-phone", "not-advertised", "sms-failed"]) assert.ok(ids.includes(id), id);
});
