/**
 * End-to-end check against the local emulators with the pilot data loaded:
 *   firebase emulators:start --only firestore,auth,functions,storage --project demo-rental-manager
 *   (load the pilot import and dev user, see README), then:
 *   cd functions && npm run e2e
 * Uses a test paybill (600000) on the KCB Group landlord. Emulator only.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { queueReminders } from "../src/reminders";

if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
initializeApp({ projectId: "demo-rental-manager" });
const db = getFirestore();
const A = db.collection("agencies").doc("pilot");
const FN = "http://127.0.0.1:5001/demo-rental-manager/africa-south1";
const TOKEN = "local-dev-token"; // functions/.secret.local
const SHORTCODE = "600000";

const post = (fn: string, body: object, token = TOKEN) =>
  fetch(`${FN}/${fn}?token=${token}`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });

const c2b = (over: object) => ({
  TransactionType: "Pay Bill", TransID: "TLA0000001", TransTime: "20261206101500", TransAmount: "5500.00",
  BusinessShortCode: SHORTCODE, BillRefNumber: "kp 109", MSISDN: "hashed", FirstName: "TEST", ...over,
});

async function idToken(): Promise<string> {
  const r = await fetch("http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo", {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ email: "admin@pilot.test", password: "pilot-dev-only", returnSecureToken: true }),
  });
  return (await r.json()).idToken;
}
const call = async (fn: string, data: object) => {
  const r = await fetch(`${FN}/${fn}`, {
    method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${await idToken()}` },
    body: JSON.stringify({ data }),
  });
  return r.json();
};
const rentOf = async (unit: string) => (await A.collection("units").doc(unit).get()).get("balance.byAccount.rent") as number;

test("setup: test paybill on KCB Group", async () => {
  await A.collection("landlords").doc("kcb-group").set({ paybill: { shortcode: SHORTCODE } }, { merge: true });
});

test("validation accepts a let unit however it is typed, rejects others and bad tokens", async () => {
  for (const typed of ["kp 109", "KP-109", "Kp109"]) {
    assert.equal((await (await post("darajaValidation", c2b({ BillRefNumber: typed }))).json()).ResultCode, "0", typed);
  }
  assert.equal((await (await post("darajaValidation", c2b({ BillRefNumber: "KP-999" }))).json()).ResultCode, "C2B00012");
  assert.equal((await (await post("darajaValidation", c2b({ BillRefNumber: "KP-A4" }))).json()).ResultCode, "C2B00012",
    "a unit on another landlord's paybill is refused");
  assert.equal((await post("darajaValidation", c2b({}), "wrong")).status, 403);
});

test("confirmation posts once; a repeated callback does not double count", async () => {
  const before = await rentOf("KP-109");
  await post("darajaConfirmation", c2b({}));
  assert.equal(await rentOf("KP-109"), before - 550_000);
  await post("darajaConfirmation", c2b({}));
  assert.equal(await rentOf("KP-109"), before - 550_000);
  const pay = await A.collection("payments").doc("TLA0000001").get();
  assert.equal(pay.get("period"), "2026-12");
  assert.equal(pay.get("paidAt"), "2026-12-06T07:15:00.000Z");
});

test("unknown account lands in the reconciliation inbox, and matching it posts the payment", async () => {
  await post("darajaConfirmation", c2b({ TransID: "TLA0000002", BillRefNumber: "room 7", TransAmount: "3000" }));
  const item = await A.collection("reconciliationInbox").doc("TLA0000002").get();
  assert.equal(item.get("status"), "open");
  const before = await rentOf("KP-7");
  const r = await call("matchInboxPayment", { agencyId: "pilot", inboxId: "TLA0000002", unitId: "KP-7" });
  assert.equal(r.result?.paymentId, "TLA0000002", JSON.stringify(r));
  assert.equal(await rentOf("KP-7"), before - 300_000);
  assert.equal((await item.ref.get()).get("status"), "matched");
});

test("a repeated callback does not reopen an inbox item staff already matched", async () => {
  await post("darajaConfirmation", c2b({ TransID: "TLA0000002", BillRefNumber: "room 7", TransAmount: "3000" }));
  assert.equal((await A.collection("reconciliationInbox").doc("TLA0000002").get()).get("status"), "matched");
});

test("validation refuses a zero amount", async () => {
  assert.equal((await (await post("darajaValidation", c2b({ TransAmount: "0" }))).json()).ResultCode, "C2B00013");
});

test("a payment to a paybill no landlord has is kept, once, not dropped", async () => {
  for (let i = 0; i < 2; i++) {
    assert.equal((await post("darajaConfirmation", c2b({ TransID: "TLA0000003", BusinessShortCode: "999999" }))).status, 200);
  }
  const u = await db.collection("unroutedPayments").doc("TLA0000003").get();
  assert.equal(u.get("shortcode"), "999999");
  assert.equal(u.get("amountCents"), 550_000);
});

test("landlord statement for November is generated with a PDF", async () => {
  await A.collection("landlords").doc("graneko").set({ commissionBps: 1000 }, { merge: true }); // test value
  const r = await call("generateLandlordStatement", { agencyId: "pilot", landlordId: "graneko", period: "2026-11" });
  assert.ok(r.result?.id, JSON.stringify(r));
  assert.match(r.result.pdfPath, /\.pdf$/);
  const s = await A.collection("landlordStatements").doc(r.result.id).get();
  const t = s.get("totals");
  assert.equal(t.netPayoutCents, t.rentCollectedCents + t.waterCollectedCents - t.commissionCents - t.taxWithheldCents - t.expensesCents);
  assert.equal(t.commissionCents, Math.round(t.rentCollectedCents / 10));
});

test("reminders: D+1 after a due day of the 5th queues one message per owing tenant with a phone, once", async () => {
  const now = new Date("2026-12-06T05:00:00Z"); // 08:00 Nairobi
  const first = await queueReminders(db, now);
  const again = await queueReminders(db, now);
  assert.ok(first.pilot > 0);
  assert.equal(again.pilot, 0);
  const m = await A.collection("messages").where("kind", "==", "overdue_1").limit(1).get();
  assert.match(m.docs[0].get("text"), /was due on 5 Dec/);
});
