/**
 * Monthly tenant invoices on a landlord's own day (PDF, SMS, email) and SMS to
 * chosen tenants, end to end on the emulators:
 *   ./scripts/demo.sh, then: cd functions && npm run e2e:invoices
 * Uses its own test landlord and building, removed at the end.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { getStorage } from "firebase-admin/storage";
// Each run its own phone numbers and emails: one person's details can belong to only one tenant.
const RUN = String(Date.now()).slice(-4);
const tel = (n: string) => `07${RUN}${n}`;
const AKINYI = `akinyi.${RUN}@example.com`;


if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
process.env.FIREBASE_STORAGE_EMULATOR_HOST ??= "127.0.0.1:9199";
initializeApp({ projectId: "demo-rental-manager", storageBucket: "demo-rental-manager.appspot.com" });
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
const PREFIX = `V${stamp.slice(-4)}`;
let admin = "", landlordId = "", propertyId = "";
const lease = (n: number) => `${PREFIX}-A${n}-L1`;

test("setup: a test landlord with two let units, one tenant with an email", async () => {
  admin = await signIn("admin@demo.test");
  landlordId = (await call("saveAgencyLandlord", { name: `Invoice Owner ${stamp}`, paybill: `8${stamp}`, commissionPercent: "10" }, admin)).landlordId;
  propertyId = (await call("saveAgencyProperty", { name: `Invoice Court ${stamp}`, landlordId, prefix: PREFIX }, admin)).propertyId;
  await call("addPropertyUnits", { propertyId, units: [1, 2, 3].map((n) => ({ code: `${PREFIX}-A${n}`, rentKes: "10000" })) }, admin);
  await call("letUnit", { unitId: `${PREFIX}-A1`, tenantName: "Akinyi Odhiambo", phone: tel("0001"), email: AKINYI, rentKes: 10000, depositKes: 0, startDate: "2026-11-01", garbageKes: 300 }, admin);
  await call("letUnit", { unitId: `${PREFIX}-A2`, tenantName: "Brian Kiprop", phone: tel("0002"), rentKes: 10000, depositKes: 0, startDate: "2026-11-01" }, admin);
  await assert.rejects(call("letUnit", { unitId: `${PREFIX}-A3`, tenantName: "X", phone: tel("0003"), email: "not-an-email", rentKes: 1, depositKes: 0, startDate: "2026-11-01" }, admin), /email/);
});

test("invoice day is 1 to 28 and only an admin sets it", async () => {
  await assert.rejects(call("setLandlordInvoiceDay", { landlordId, invoiceDay: 30 }, admin), /1 to 28/);
  await assert.rejects(call("setLandlordInvoiceDay", { landlordId, invoiceDay: 25 }, await signIn("caretaker@demo.test")), /Not allowed/);
  assert.deepEqual(await call("setLandlordInvoiceDay", { landlordId, invoiceDay: 25 }, admin), { invoiceDay: 25 });
});

test("not this landlord's day: nothing is issued", async () => {
  const r = await call("demoRunInvoiceDay", { date: "2026-11-24" }, admin);
  assert.ok(!r.runs.some((x: { landlordId: string }) => x.landlordId === landlordId));
  assert.equal((await db.collection("agencies/demo/invoices").where("landlordId", "==", landlordId).where("period", "==", "2026-12").get()).size, 0);
});

test("on the 25th: next month's invoices are posted, rendered and sent by SMS and email", async () => {
  const r = await call("demoRunInvoiceDay", { date: "2026-11-25" }, admin);
  const mine = r.runs.find((x: { landlordId: string }) => x.landlordId === landlordId);
  assert.deepEqual(mine, { agencyId: "demo", landlordId, period: "2026-12", issued: 2, sent: 2 });

  const inv = await db.doc(`agencies/demo/invoices/${lease(1)}-2026-12`).get();
  assert.equal(inv.get("dueDate"), "2026-12-05");
  const s1 = await db.doc(`agencies/demo/invoiceSends/${lease(1)}-2026-12`).get();
  assert.equal(s1.get("sms.status"), "sent");
  assert.equal(s1.get("email.status"), "sent");
  assert.equal(s1.get("email.to"), AKINYI);
  assert.equal(s1.get("invoiceCents"), 1_030_000);
  const [exists] = await getStorage().bucket().file(s1.get("pdfPath")).exists();
  assert.ok(exists, "PDF saved");

  const sms = await db.doc(`agencies/demo/messages/invoice-${lease(1)}-2026-12`).get();
  assert.equal(sms.get("kind"), "invoice");
  assert.match(sms.get("text"), /December 2026 invoice for .*Invoice PDF sent to your email\.$/);
  const mail = await db.doc(`agencies/demo/messages/invoice-email-${lease(1)}-2026-12`).get();
  assert.equal(mail.get("channel"), "email");
  assert.equal(mail.get("attachment"), `invoice-${PREFIX}-A1-2026-12.pdf`);
  // No separate "new bill" SMS for a monthly invoice.
  assert.equal((await db.doc(`agencies/demo/messages/bill-${lease(1)}-2026-12`).get()).exists, false);

  const s2 = await db.doc(`agencies/demo/invoiceSends/${lease(2)}-2026-12`).get();
  assert.equal(s2.get("sms.status"), "sent");
  assert.equal(s2.get("email.status"), "no_email");
});

test("running the day again sends nothing twice", async () => {
  const r = await call("demoRunInvoiceDay", { date: "2026-11-25" }, admin);
  assert.deepEqual(r.runs.find((x: { landlordId: string }) => x.landlordId === landlordId), { agencyId: "demo", landlordId, period: "2026-12", issued: 0, sent: 0 });
  assert.deepEqual(await call("issueInvoicesNow", { landlordId, period: "2026-12" }, admin), { issued: 0, sent: 0 });
});

test("adding an email, then sending the invoice again by email", async () => {
  await assert.rejects(call("updateTenantContact", { leaseId: lease(2), phone: "07", email: "" }, admin), /Kenyan mobile/);
  assert.deepEqual(await call("updateTenantContact", { leaseId: lease(2), phone: tel("0002"), email: `Brian.${RUN}@Example.com` }, admin),
    { phone: `254${tel("0002").slice(1)}`, email: `brian.${RUN}@example.com`, units: 1 });
  const r = await call("resendInvoice", { invoiceId: `${lease(2)}-2026-12`, channels: ["email"] }, admin);
  assert.equal(r.email.status, "sent");
  const s2 = await db.doc(`agencies/demo/invoiceSends/${lease(2)}-2026-12`).get();
  assert.equal(s2.get("sendCount"), 2);
});

test("SMS to chosen tenants, with placeholders filled in", async () => {
  await assert.rejects(call("sendSmsToTenants", { leaseIds: [lease(1)], text: "Hi {first}" }, admin), /Unknown placeholder/);
  const r = await call("sendSmsToTenants", { leaseIds: [lease(1), lease(2)], text: "Hi {name}, {unit} balance {balance}. Paybill {paybill}." }, admin);
  assert.equal(r.queued, 2);
  assert.equal(r.sent, 2);
  const m = await db.doc(`agencies/demo/messages/sms-${r.batchId}-${lease(1)}`).get();
  assert.equal(m.get("kind"), "direct");
  assert.equal(m.get("text"), `Hi Akinyi, ${PREFIX}-A1 balance KES 20,300. Paybill 8${stamp}.`);
  await assert.rejects(call("sendSmsToTenants", { leaseIds: [lease(1)], text: "Hi" }, await signIn("caretaker@demo.test")), /Not allowed/);
});

test("a message to one tenant: SMS, email or both, logged on their tenancy", async () => {
  const r = await call("sendTenantDirectMessage", { leaseId: lease(1), text: "Hello Akinyi, please pay {balance} to {paybill}.", channels: ["sms", "email"], subject: "Rent" }, admin);
  assert.equal(r.sms, "sent");
  assert.equal(r.email, "sent");
  assert.equal(r.text, `Hello Akinyi, please pay KES 20,300 to 8${stamp}.`);
  const sms = await db.doc(`agencies/demo/messages/direct-${r.id}-sms`).get();
  assert.equal(sms.get("kind"), "direct");
  assert.equal(sms.get("leaseId"), lease(1));
  assert.match(sms.get("to"), /^2547/);
  const mail = await db.doc(`agencies/demo/messages/direct-${r.id}-email`).get();
  assert.equal(mail.get("to"), AKINYI);
  assert.equal(mail.get("subject"), "Rent");
  // Without an email address the SMS still goes and the email is reported missing.
  await call("updateTenantContact", { leaseId: lease(2), phone: tel("0002"), email: "" }, admin);
  const b = await call("sendTenantDirectMessage", { leaseId: lease(2), text: "Hi Brian, the caretaker visits Friday.", channels: ["sms", "email"] }, admin);
  assert.deepEqual([b.sms, b.email], ["sent", "no_email"]);
  await assert.rejects(call("sendTenantDirectMessage", { leaseId: lease(1), text: "Hi", channels: ["sms"] }, admin), /Write the message/);
  await assert.rejects(call("sendTenantDirectMessage", { leaseId: lease(1), text: "Hello there", channels: ["fax"] }, admin), /SMS, email or both/);
  await assert.rejects(call("sendTenantDirectMessage", { leaseId: lease(1), text: "Hello there" }, await signIn("caretaker@demo.test")), /Not allowed/);
});

test("landlord's own last day to pay and late fee; an exempt tenancy; waiving a fee", async () => {
  await assert.rejects(call("setLandlordPaymentTerms", { landlordId, dueDay: 31, penalty: null }, admin), /1 to 28/);
  await assert.rejects(call("setLandlordPaymentTerms", { landlordId, dueDay: 10, penalty: { enabled: true, type: "percent", value: 5000, graceDays: 1 } }, admin), /20%/);
  await call("setLandlordPaymentTerms", { landlordId, dueDay: 10, penalty: { enabled: true, type: "flat", value: 50_000, graceDays: 1 } }, admin);
  await call("setLeasePenaltyExempt", { leaseId: lease(2), exempt: true }, admin);
  const fee = (n: number) => db.doc(`agencies/demo/invoices/${lease(n)}-2026-12-penalty`).get();
  await call("demoRunPenalties", { date: "2026-12-11" }, admin);
  assert.equal((await fee(1)).exists, false, "grace day");
  await call("demoRunPenalties", { date: "2026-12-12" }, admin);
  assert.equal((await fee(1)).get("totalCents"), 50_000);
  assert.equal((await fee(2)).exists, false, "exempt tenancy");
  const before = (await db.doc(`agencies/demo/leases/${lease(1)}`).get()).get("balance.totalCents");
  await assert.rejects(call("waiveLateFee", { invoiceId: `${lease(1)}-2026-12-penalty`, reason: "" }, admin), /why/);
  await assert.rejects(call("waiveLateFee", { invoiceId: `${lease(1)}-2026-12`, reason: "goodwill" }, admin), /not a late fee/);
  assert.deepEqual(await call("waiveLateFee", { invoiceId: `${lease(1)}-2026-12-penalty`, reason: "Paid at the bank on the 9th" }, admin), { waivedCents: 50_000 });
  assert.equal((await db.doc(`agencies/demo/leases/${lease(1)}`).get()).get("balance.totalCents"), before - 50_000);
  await assert.rejects(call("waiveLateFee", { invoiceId: `${lease(1)}-2026-12-penalty`, reason: "again" }, admin), /already waived/);
  assert.equal((await db.doc(`agencies/demo/penaltyWaivers/${lease(1)}-2026-12-penalty`).get()).get("reason"), "Paid at the bank on the 9th");
});

test("clean up: the test landlord, building, units and messages leave the demo agency", async () => {
  const a = db.collection("agencies").doc("demo");
  for (const u of (await a.collection("units").where("propertyId", "==", propertyId).get()).docs) await db.recursiveDelete(u.ref);
  const leases = (await a.collection("leases").where("landlordId", "==", landlordId).get()).docs;
  for (const l of leases) {
    for (const m of (await a.collection("messages").where("leaseId", "==", l.id).get()).docs) await m.ref.delete();
    await db.doc(`agencies/demo/tenants/${l.get("tenantId")}`).delete();
    await db.recursiveDelete(l.ref);
  }
  for (const coll of ["invoices", "payments", "invoiceSends", "penaltyWaivers"]) {
    for (const d of (await a.collection(coll).where("landlordId", "==", landlordId).get()).docs) await d.ref.delete();
  }
  await a.collection("properties").doc(propertyId).delete();
  await db.recursiveDelete(a.collection("landlords").doc(landlordId));
});
