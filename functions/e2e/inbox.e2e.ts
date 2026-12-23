/**
 * The Unmatched payments inbox end to end on the emulators: suggestions, split,
 * set aside and reopen, payer memory, remembered accounts.
 *   ./scripts/demo.sh, then: cd functions && npm run e2e:inbox
 * Adds its own landlord, building and units (unique per run) to the demo agency.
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
const PAYBILL = `7${stamp}`.slice(0, 7);
const PREFIX = `M${stamp.slice(-4)}`;
const [U1, U2, U3] = [`${PREFIX}-1`, `${PREFIX}-2`, `${PREFIX}-3`];
const pay = (id: string, account: string, kes: number, first: string, last = "", msisdn = "hashed") =>
  fetch(`${FN}/darajaConfirmation?token=${TOKEN}`, {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({
      TransactionType: "Pay Bill", TransID: id, TransTime: "20261216101500", TransAmount: `${kes}.00`,
      BusinessShortCode: PAYBILL, BillRefNumber: account, MSISDN: msisdn, FirstName: first, LastName: last,
    }),
  });
const inbox = (id: string) => A.collection("reconciliationInbox").doc(id).get();
const owed = async (u: string) => (await A.collection("units").doc(u).get()).get("balance.totalCents") as number;
const R = (n: number) => `MXA${stamp}${n}`.slice(0, 10);

test("setup: one landlord, three shops, two let to the same trader", async () => {
  admin = await signIn("admin@demo.test");
  const { landlordId } = await call("saveAgencyLandlord", { name: `Inbox Test ${stamp}`, paybill: PAYBILL });
  const { propertyId } = await call("saveAgencyProperty", { name: `Match Arcade ${stamp}`, landlordId, prefix: PREFIX });
  await call("addPropertyUnits", { propertyId, units: [U1, U2, U3].map((code) => ({ code, rentKes: "12000" })) });
  const z = await call("letUnit", { unitId: U1, tenantName: "Zawadi Mkenya", phone: tel("0481"), rentKes: 12000, depositKes: 0, startDate: "2026-12-01" });
  // The same person rents a second unit: one tenant record for both ("Same person").
  await call("letUnit", { unitId: U2, tenantName: "Zawadi Mkenya", phone: tel("0481"), rentKes: 15000, depositKes: 0, startDate: "2026-12-01", tenantId: z.tenantId });
  await call("letUnit", { unitId: U3, tenantName: "Hamisi Oduya", phone: tel("0999"), rentKes: 12000, depositKes: 0, startDate: "2026-12-01" });
});

test("a mistyped account lands in the inbox with the payer's last phone digits, and the right shop is suggested", async () => {
  // "M1234 3" style typo: the building prefix with a space and the letter O for zero won't route.
  assert.equal((await pay(R(1), `${PREFIX.slice(0, 2)}O${PREFIX.slice(3)} 3`, 12000, "HAMISI", "", "2547*****999")).status, 200);
  const item = await inbox(R(1));
  assert.equal(item.get("status"), "open");
  assert.equal(item.get("phoneLast3"), "999");
  const { suggestions } = await call("getInboxSuggestions", {});
  const s = suggestions[R(1)];
  assert.equal(s[0].unitId, U3, JSON.stringify(s));
  assert.equal(s[0].level, "strong");
});

test("one payment for two shops is split, and each shop's balance drops by its part", async () => {
  await pay(R(2), "rent", 27000, "ZAWADI", "MKENYA");
  const [b1, b2] = [await owed(U1), await owed(U2)];
  await assert.rejects(call("matchInboxPayment", { inboxId: R(2), parts: [{ unitId: U1, amountKes: 12000 }, { unitId: U2, amountKes: 14000 }] }), /add up/);
  const r = await call("matchInboxPayment", { inboxId: R(2), parts: [{ unitId: U1, amountKes: 12000 }, { unitId: U2, amountKes: 15000 }] });
  assert.deepEqual(r.paymentIds, [R(2), `${R(2)}-2`]);
  assert.equal(await owed(U1), b1 - 1_200_000);
  assert.equal(await owed(U2), b2 - 1_500_000);
  const item = await inbox(R(2));
  assert.equal(item.get("status"), "matched");
  assert.equal(item.get("matchedTo").length, 2);
  await assert.rejects(call("matchInboxPayment", { inboxId: R(2), unitId: U1 }), /already dealt/);
});

test("the payer is remembered: their next unmatched payment suggests the same shops", async () => {
  await pay(R(3), "", 12000, "ZAWADI", "MKENYA");
  const { suggestions } = await call("getInboxSuggestions", {});
  const s = suggestions[R(3)];
  assert.ok(s.some((x: { unitId: string; reasons: string[] }) => x.unitId === U1 && x.reasons.some((r) => /went to/.test(r))), JSON.stringify(s));
});

test("set aside with a reason, then reopened", async () => {
  await assert.rejects(call("ignoreInboxPayment", { inboxId: R(3), reason: "other" }), /Say why/);
  await call("ignoreInboxPayment", { inboxId: R(3), reason: "refunded", note: "Sent back 16 Dec" });
  assert.equal((await inbox(R(3))).get("status"), "ignored");
  await call("reopenInboxPayment", { inboxId: R(3) });
  const item = await inbox(R(3));
  assert.equal(item.get("status"), "open");
  assert.deepEqual(item.get("history").map((h: { action: string }) => h.action), ["ignored", "reopened"]);
});

test("a remembered account routes the next payment straight to the unit", async () => {
  await pay(R(4), "zawadi shop", 12000, "ZAWADI");
  await call("matchInboxPayment", { inboxId: R(4), unitId: U1, rememberAccount: true });
  const before = await owed(U1);
  await pay(R(5), "Zawadi Shop", 12000, "ZAWADI");
  assert.equal((await inbox(R(5))).exists, false);
  assert.equal(await owed(U1), before - 1_200_000);
});
