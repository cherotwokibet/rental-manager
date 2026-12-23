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
import { getAuth } from "firebase-admin/auth";
// Each run its own phone numbers and emails: one person's details can belong to only one tenant.
const RUN = String(Date.now()).slice(-4);
const tel = (n: string) => `07${RUN}${n}`;


if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
initializeApp({ projectId: "demo-rental-manager" });
const db = getFirestore();
const getAuthUser = (email: string) => getAuth().getUserByEmail(email);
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

// --- caretaker and tenant -------------------------------------------------------
async function tokenFor(email: string): Promise<string> {
  const r = await fetch("http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key=demo", {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ email, password: "pilot-dev-only", returnSecureToken: true }),
  });
  return (await r.json()).idToken;
}
const callAs = async (email: string, fn: string, data: object) => {
  const r = await fetch(`${FN}/${fn}`, {
    method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${await tokenFor(email)}` },
    body: JSON.stringify({ data: { agencyId: "demo", ...data } }),
  });
  const j = await r.json();
  if (j.error) throw new Error(JSON.stringify(j.error));
  return j.result;
};
const DOCS = "http://127.0.0.1:8080/v1/projects/demo-rental-manager/databases/(default)/documents/agencies/demo";
const rest = async (email: string, method: string, path: string, body?: object) =>
  fetch(`${DOCS}/${path}`, {
    method, headers: { "content-type": "application/json", authorization: `Bearer ${await tokenFor(email)}` },
    body: body ? JSON.stringify(body) : undefined,
  });
const CARETAKER = "caretaker@demo.test";
const TENANT = "tenant@demo.test";
const waitFor = async <T>(f: () => Promise<T | undefined>, ms = 8000): Promise<T> => {
  for (let i = 0; i < ms / 250; i++) { const v = await f(); if (v !== undefined) return v; await new Promise((r) => setTimeout(r, 250)); }
  throw new Error("timed out");
};

test("caretaker meter readings: written straight to Firestore, checked, then billed", async () => {
  const caretaker = (await getAuthUser(CARETAKER)).customClaims as { propertyIds: string[] };
  const prop = (await A.collection("properties").where("waterRateCents", ">", 0).get()).docs
    .find((p) => caretaker.propertyIds.includes(p.id))!;
  const u = (await A.collection("units").where("propertyId", "==", prop.id).where("status", "==", "occupied").limit(1).get()).docs[0];
  const caretakerUid = (await getAuthUser(CARETAKER)).uid;
  const write = (period: string, m3: number) => rest(CARETAKER, "PATCH",
    `meterReadings/${u.id}_${period}?currentDocument.exists=false`, { fields: {
      unitId: { stringValue: u.id }, propertyId: { stringValue: prop.id }, period: { stringValue: period },
      readingM3: { doubleValue: m3 }, readAt: { stringValue: new Date().toISOString() },
      by: { stringValue: caretakerUid },
    } });
  assert.equal((await write("2026-10", 100)).status, 200);
  await waitFor(async () => (await A.collection("meterReadings").doc(`${u.id}_2026-10`).get()).get("status"));
  assert.equal((await write("2026-11", 108.5)).status, 200);
  const nov = await waitFor(async () => {
    const d = await A.collection("meterReadings").doc(`${u.id}_2026-11`).get();
    return d.get("status") ? d.data() : undefined;
  });
  assert.equal(nov.status, "ok");
  assert.equal(nov.consumptionM3, 8, "whole units");
  assert.equal((await write("2026-11", 200)).status, 409, "a reading cannot be overwritten");

  // Another building's unit is refused by the rules.
  const other = (await A.collection("units").where("landlordId", "!=", LANDLORD).limit(1).get()).docs[0];
  const bad = await rest(CARETAKER, "PATCH", `meterReadings/${other.id}_2026-11`, { fields: {
    unitId: { stringValue: other.id }, propertyId: { stringValue: other.get("propertyId") }, period: { stringValue: "2026-11" },
    readingM3: { doubleValue: 1 }, readAt: { stringValue: "x" }, by: { stringValue: (await getAuthUser(CARETAKER)).uid },
  } });
  assert.equal(bad.status, 403);

  const before = (await unit(u.id)).balance.totalCents;
  const r = await call("demoBillWater", { period: "2026-11" });
  assert.ok(r.billed >= 1);
  const again = await call("demoBillWater", { period: "2026-11" });
  assert.equal(again.billed, 0, "never billed twice");
  const inv = (await A.collection("invoices").doc(`${u.get("currentLeaseId")}-2026-11-water`).get()).data()!;
  assert.equal(inv.totalCents, Math.round(8 * prop.get("waterRateCents") / 100) * 100);
  assert.equal((await unit(u.id)).balance.totalCents, before + inv.totalCents);
});

test("caretaker sees only their buildings and can record a notice there", async () => {
  const mine = (await A.collection("units").where("landlordId", "==", LANDLORD).where("status", "==", "occupied").limit(3).get()).docs[2];
  assert.equal((await rest(CARETAKER, "GET", `units/${mine.id}`)).status, 200);
  const other = (await A.collection("units").where("landlordId", "!=", LANDLORD).limit(1).get()).docs[0];
  assert.equal((await rest(CARETAKER, "GET", `units/${other.id}`)).status, 403);
  assert.equal((await rest(CARETAKER, "GET", `payments?pageSize=1`)).status, 403);
  await callAs(CARETAKER, "updateUnitStatus", { unitId: mine.id, to: "notice", moveOutDate: "2027-01-31" });
  await assert.rejects(callAs(CARETAKER, "updateUnitStatus", { unitId: other.id, to: "repair" }), /not in your buildings/);
  await callAs(CARETAKER, "updateUnitStatus", { unitId: mine.id, to: "occupied" });
});

test("tenant sees only their own unit, lease and payments; reports a repair", async () => {
  const t = (await getAuthUser(TENANT)).customClaims as { unitId: string; leaseId: string };
  assert.equal((await rest(TENANT, "GET", `units/${t.unitId}`)).status, 200);
  assert.equal((await rest(TENANT, "GET", `leases/${t.leaseId}`)).status, 200);
  assert.equal((await rest(TENANT, "GET", `leases/${t.leaseId}/ledgerEntries?pageSize=5`)).status, 200);
  const other = (await A.collection("units").where("status", "==", "occupied").limit(5).get()).docs.find((d) => d.id !== t.unitId)!;
  assert.equal((await rest(TENANT, "GET", `units/${other.id}`)).status, 403);
  assert.equal((await rest(TENANT, "GET", `leases/${other.get("currentLeaseId")}`)).status, 403);
  assert.equal((await rest(TENANT, "GET", `landlords/${LANDLORD}`)).status, 403);

  const pay = await callAs(TENANT, "tenantPaymentInfo", {});
  assert.equal(pay.account, t.unitId);
  assert.match(pay.paybill, /^\d+$/);

  const { id } = await callAs(TENANT, "reportRepairTicket", { unitId: other.id, title: "Kitchen tap leaking", description: "Since Monday" });
  const ticket = (await A.collection("repairs").doc(id).get()).data()!;
  assert.equal(ticket.unitId, t.unitId, "a tenant can only report for their own unit");
  assert.equal(ticket.leaseId, t.leaseId);
  assert.equal((await rest(TENANT, "GET", `repairs/${id}`)).status, 200);
  await assert.rejects(callAs(TENANT, "updateRepairTicket", { repairId: id, status: "done" }), /permission|Not allowed/i);
  await callAs(CARETAKER, "updateRepairTicket", { repairId: id, status: "in_progress", note: "Plumber booked" });
  await call("updateRepairTicket", { repairId: id, status: "done" });
  const done = (await A.collection("repairs").doc(id).get()).data()!;
  assert.equal(done.status, "done");
  assert.equal(done.history.length, 3);
});

test("let a vacant unit: lease, move-in bill, listing down, no double rent", async () => {
  const v = (await A.collection("units").where("status", "==", "vacant").limit(1).get()).docs[0];
  await call("publishUnitListing", { unitId: v.id });
  await assert.rejects(call("letUnit", { unitId: v.id, tenantName: "New Tenant (demo)", phone: "020 123", rentKes: 7000, startDate: "2026-12-17" }), /Kenyan mobile/);
  const r = await call("letUnit", {
    unitId: v.id, tenantName: "New Tenant (demo)", phone: tel("0111"), rentKes: 7000, depositKes: 7000, startDate: "2026-12-17",
  });
  const u = await unit(v.id);
  assert.equal(u.status, "occupied");
  assert.equal(u.currentLeaseId, r.leaseId);
  assert.equal(u.listing.live, false);
  assert.equal(u.balance.totalCents, 700_000 + 338_700); // deposit + 15/31 of 7,000
  assert.equal((await A.collection("tenants").doc(r.tenantId).get()).get("phones")[0], `254${tel("0111").slice(1)}`);
  await assert.rejects(call("letUnit", { unitId: v.id, tenantName: "X", phone: tel("0112"), rentKes: 1, startDate: "2026-12-20" }), /Only a vacant unit/);

  // December is on the move-in bill, so the monthly run skips it; January bills full rent.
  await call("demoRunInvoicing", { period: "2026-12" });
  assert.equal((await A.collection("invoices").doc(`${r.leaseId}-2026-12`).get()).exists, false);
  await call("demoRunInvoicing", { period: "2027-01" });
  assert.equal((await A.collection("invoices").doc(`${r.leaseId}-2027-01`).get()).get("totalCents"), 700_000);
});

test("a move-in payment pays the deposit first; statement keeps it out of rent", async () => {
  const lease = (await A.collection("leases").where("billFrom", "==", "2027-01").limit(1).get()).docs[0];
  const u = await unit(lease.get("unitId"));
  const r = await call("demoSimulateMpesa", {
    landlordId: u.landlordId, accountTyped: lease.get("unitId").toLowerCase(), amountKes: 9000, transId: "SIMMOVEIN1",
  });
  assert.equal(r.outcome.kind, "posted");
  const pay = (await A.collection("payments").doc("SIMMOVEIN1").get()).data()!;
  assert.deepEqual(pay.allocation, [{ account: "deposit", amountCents: 700_000 }, { account: "rent", amountCents: 200_000 }]);
  const period = pay.period;
  const s = await call("generateLandlordStatement", { landlordId: u.landlordId, period });
  const doc = (await A.collection("landlordStatements").doc(s.id).get()).data()!;
  assert.ok(doc.totals.depositsReceivedCents >= 700_000);
  const line = doc.lines.find((l: { unitId: string }) => l.unitId === lease.get("unitId"));
  assert.equal(line.rentCollectedCents, 200_000);
});

test("receipts and bills go out by SMS at once; a notice reaches a whole building", async () => {
  const receipt = await waitFor(async () => {
    const m = await A.collection("messages").doc("receipt-SIMMOVEIN1").get();
    return m.get("status") === "sent" ? m.data() : undefined;
  });
  assert.match(receipt.text, /received KES 9,000/);
  const lease = (await A.collection("leases").where("billFrom", "==", "2027-01").limit(1).get()).docs[0];
  const bill = await waitFor(async () => {
    // Monthly invoices go out with their PDF as an "invoice" SMS (and email when the tenant has one).
    const m = await A.collection("messages").doc(`invoice-${lease.id}-2027-01`).get();
    return m.exists ? m.data() : undefined;
  });
  assert.match(bill.text, /January 2027 invoice for .*KES 7,000/);
  assert.equal((await A.collection("messages").doc(`bill-${lease.id}-2027-01`).get()).exists, false);
  // Imported history never sends anything.
  assert.equal((await A.collection("messages").where("kind", "==", "receipt").get()).docs.every((d) => !String(d.id).includes("TKD")), true);

  const prop = (await A.collection("properties").where("landlordId", "==", LANDLORD).limit(1).get()).docs[0];
  await assert.rejects(call("sendNotice", { propertyId: prop.id, text: "hi" }), /Write the notice/);
  const n = await call("sendNotice", { propertyId: prop.id, text: "Water off on Tuesday 9am to 1pm for tank cleaning." });
  const occupied = (await A.collection("units").where("propertyId", "==", prop.id).get()).docs.filter((d) => d.get("currentLeaseId")).length;
  assert.equal(n.queued + n.noPhone, occupied);
  assert.equal(n.sent, n.queued);
});

test("dashboard adds up", async () => {
  const d = await call("getDashboard", { period: "2026-12" });
  assert.ok(d.rent.billedCents > 0);
  assert.ok(d.occupancy.rentable > 0 && d.occupancy.occupied <= d.occupancy.rentable);
  assert.ok(d.arrears.top10.length <= 10);
  // The two mock-data landlords; other e2e suites may add their own to the same emulator.
  assert.ok(d.payouts.byLandlord.length >= 2);
  for (let i = 1; i < d.arrears.top10.length; i++) assert.ok(d.arrears.top10[i - 1].balanceCents >= d.arrears.top10[i].balanceCents);
});

test("service charge and garbage on the monthly bill; late penalty once, only when switched on", async () => {
  const lease = (await A.collection("leases").where("billFrom", "==", "2027-01").limit(1).get()).docs[0];
  await call("updateLeaseCharges", { leaseId: lease.id, serviceKes: 500, garbageKes: 200 });
  await call("demoRunInvoicing", { period: "2027-02" });
  const feb = (await A.collection("invoices").doc(`${lease.id}-2027-02`).get()).data()!;
  assert.equal(feb.totalCents, 700_000 + 50_000 + 20_000);

  // Off by default: nothing happens.
  assert.equal((await call("demoRunPenalties", { date: "2027-02-10" })).demo, 0);
  await assert.rejects(call("setPenaltyRule", { enabled: true, type: "percent", value: 5000, graceDays: 2 }), /20%/);
  await call("setPenaltyRule", { enabled: true, type: "percent", value: 1000, graceDays: 2 });
  assert.equal((await call("demoRunPenalties", { date: "2027-02-07" })).demo, 0, "still in the grace period");
  const r = await call("demoRunPenalties", { date: "2027-02-08" });
  assert.ok(r.demo > 0);
  assert.equal((await call("demoRunPenalties", { date: "2027-02-09" })).demo, 0, "once a month");
  const pen = (await A.collection("invoices").doc(`${lease.id}-2027-02-penalty`).get()).data()!;
  assert.equal(pen.totalCents, 70_000); // 10% of February's unpaid rent of 7,000
  await call("setPenaltyRule", { enabled: false, type: "percent", value: 0, graceDays: 0 });
});

test("statements are emailed to the landlord through the mock sender, once per version", async () => {
  const OTHER = "mwangaza-properties-demo";
  await assert.rejects(call("updateLandlordContact", { landlordId: OTHER, email: "not-an-email" }), /not an email address/);
  await assert.rejects(call("updateLandlordContact", { landlordId: OTHER, email: "", emailStatements: true }), /add an email address/);
  const other = await call("generateLandlordStatement", { landlordId: OTHER, period: "2026-12" });
  await assert.rejects(call("emailLandlordStatement", { statementId: other.id }), /has no email address/);

  const st = await call("generateLandlordStatement", { landlordId: LANDLORD, period: "2026-12" });
  const first = await call("emailLandlordStatement", { statementId: st.id });
  assert.equal(first.status, "sent");
  assert.equal(first.to, "landlord@example.com");
  const mail = (await A.collection("statementEmails").doc(st.id).get()).data()!;
  assert.equal(mail.provider, "mock");
  assert.match(mail.subject, /rent statement for December 2026/);
  assert.match(mail.attachment, /^statement-2026-12-v\d+\.pdf$/);
  const tenantNames = (await A.collection("units").where("landlordId", "==", LANDLORD).limit(20).get()).docs
    .map((d) => d.get("tenantName")).filter(Boolean);
  for (const n of tenantNames) assert.ok(!mail.text.includes(n), `tenant name ${n} in email`);

  assert.equal((await call("emailLandlordStatement", { statementId: st.id })).status, "already_sent");
  assert.equal((await call("emailLandlordStatement", { statementId: st.id, resend: true })).status, "sent");
  assert.equal((await A.collection("statementEmails").doc(st.id).get()).get("sendCount"), 2);

  const r = await fetch(`http://127.0.0.1:8080/v1/projects/demo-rental-manager/databases/(default)/documents/agencies/demo/landlords/${LANDLORD}?updateMask.fieldPaths=email`, {
    method: "PATCH", headers: { "content-type": "application/json", authorization: `Bearer ${await idToken()}` },
    body: JSON.stringify({ fields: { email: { stringValue: "someone@else.com" } } }),
  });
  assert.equal(r.status, 403, "email address changes go through updateLandlordContact");
});

test("a repair cost is deducted on the landlord's statement for its month, with the item listed", async () => {
  const u = (await A.collection("units").where("landlordId", "==", LANDLORD).where("status", "==", "occupied").limit(1).get()).docs[0];
  const { id } = await call("reportRepairTicket", { unitId: u.id, title: "Leaking kitchen tap" });
  await assert.rejects(call("addRepairCost", { repairId: id, amountKes: -5 }), /cost in shillings/);
  const before = await call("generateLandlordStatement", { landlordId: LANDLORD, period: "2027-03" });
  const c1 = await call("addRepairCost", { repairId: id, amountKes: 1200, description: "new tap", period: "2027-03" });
  const c2 = await call("addRepairCost", { repairId: id, amountKes: 800, description: "plumber", period: "2027-03" });
  assert.equal(c1.expenseId, `repair-${id}-1`);
  assert.equal(c2.totalCostCents, 200_000);
  const after = await call("generateLandlordStatement", { landlordId: LANDLORD, period: "2027-03" });
  assert.equal(after.netPayoutCents, before.netPayoutCents - 200_000);
  const st = (await A.collection("landlordStatements").doc(after.id).get()).data()!;
  assert.deepEqual(st.expenseItems.map((e: { amountCents: number }) => e.amountCents).sort(), [120_000, 80_000].sort());
  assert.match(st.expenseItems[0].description, /^Repair: Leaking kitchen tap/);
});

test("caretaker adds repair charges: landlord's this month, or billed to the tenant; only in their buildings", async () => {
  const caretaker = (await getAuthUser(CARETAKER)).customClaims as { propertyIds: string[] };
  const occupied = (await A.collection("units").where("status", "==", "occupied").get()).docs;
  const mine = occupied.find((u) => caretaker.propertyIds.includes(u.get("propertyId")))!;
  const other = occupied.find((u) => !caretaker.propertyIds.includes(u.get("propertyId")));
  const { id } = await callAs(CARETAKER, "reportRepairTicket", { unitId: mine.id, title: "Broken window" });

  const thisMonth = new Date(Date.now() + 3 * 3_600_000).toISOString().slice(0, 7);
  const l = await callAs(CARETAKER, "addRepairCost", { repairId: id, amountKes: 1500, description: "glass", period: "2027-09" });
  assert.equal(l.payer, "landlord");
  assert.equal(l.period, thisMonth, "a caretaker's charge goes on this month, whatever month is sent");
  const exp = (await A.collection("expenses").doc(l.expenseId).get()).data()!;
  assert.equal(exp.amountCents, 150_000);
  assert.equal(exp.recordedByRole, "caretaker");

  await assert.rejects(callAs(CARETAKER, "addRepairCost", { repairId: id, amountKes: 500, payer: "tenant" }), /what the tenant is paying for/);
  const before = (await unit(mine.id)).balance.totalCents;
  const t = await callAs(CARETAKER, "addRepairCost", { repairId: id, amountKes: 700, description: "broke it playing ball", payer: "tenant" });
  assert.equal(t.payer, "tenant");
  assert.equal(t.expenseId, null);
  assert.match(t.invoiceId, /-damage-\d+$/);
  const after = await waitFor(async () => { const b = (await unit(mine.id)).balance.totalCents; return b !== before ? b : undefined; });
  assert.equal(after - before, 70_000);
  const r = (await A.collection("repairs").doc(id).get()).data()!;
  assert.equal(r.totalCostCents, 150_000);
  assert.equal(r.tenantChargedCents, 70_000);
  assert.deepEqual(r.costs.map((c: { payer: string }) => c.payer), ["landlord", "tenant"]);

  if (other) {
    const o = await call("reportRepairTicket", { unitId: other.id, title: "Elsewhere" });
    await assert.rejects(callAs(CARETAKER, "addRepairCost", { repairId: o.id, amountKes: 100 }), /Not your building/);
  }
  await assert.rejects(callAs(TENANT, "addRepairCost", { repairId: id, amountKes: 100 }), /permission|Not allowed/i);
});

test("tenant pays with an M-Pesa prompt: posted once by receipt, even if the paybill also reports it", async () => {
  const T = "tenant@demo.test";
  const unitId = (await getAuthUser(T)).customClaims!.unitId as string;
  const info = await callAs(T, "tenantPaymentInfo", {});
  assert.equal(info.payInApp, true);
  await assert.rejects(callAs(T, "payWithMpesa", { amountKes: 0 }), /at least KES 1/);
  await assert.rejects(callAs(T, "payWithMpesa", { amountKes: 100, phone: "0201234567" }), /Safaricom number/);

  const before = (await unit(unitId)).balance.totalCents;
  const r = await callAs(T, "payWithMpesa", { amountKes: 1500, phone: "0712345678", demoOutcome: "none" });
  assert.match(r.phone, /^254712\*\*\*678$/);
  await assert.rejects(callAs(T, "payWithMpesa", { amountKes: 1500, demoOutcome: "none" }), /just sent/);
  const req = A.collection("stkRequests").doc(r.checkoutRequestId);
  assert.equal((await req.get()).get("status"), "pending");

  const result = (outcome: string, receipt: string) => fetch(`${FN}/darajaStkResult?token=local-dev-token`, {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ Body: { stkCallback: { CheckoutRequestID: r.checkoutRequestId, ResultCode: outcome === "paid" ? 0 : 1032, ResultDesc: "x",
      ...(outcome === "paid" ? { CallbackMetadata: { Item: [{ Name: "Amount", Value: 1500 }, { Name: "MpesaReceiptNumber", Value: receipt },
        { Name: "TransactionDate", Value: 20261208120000 }, { Name: "PhoneNumber", Value: 254712345678 }] } } : {}) } } }),
  });
  assert.equal((await result("paid", "STKDEMO001")).status, 200);
  assert.equal((await result("paid", "STKDEMO001")).status, 200); // Daraja repeats
  const done = (await req.get()).data()!;
  assert.equal(done.status, "paid");
  assert.equal((await A.collection("payments").doc("STKDEMO001").get()).get("source"), "stk");
  assert.equal((await unit(unitId)).balance.totalCents, before - 150_000);

  // The same receipt reported by the paybill's C2B confirmation is not counted again.
  await call("demoSimulateMpesa", { landlordId: LANDLORD, accountTyped: unitId, amountKes: 1500, transId: "STKDEMO001" });
  assert.equal((await unit(unitId)).balance.totalCents, before - 150_000);

  // A cancelled prompt posts nothing and says why.
  const c = await callAs(T, "payWithMpesa", { amountKes: 700, demoOutcome: "none" });
  await fetch(`${FN}/darajaStkResult?token=local-dev-token`, {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ Body: { stkCallback: { CheckoutRequestID: c.checkoutRequestId, ResultCode: 1032, ResultDesc: "Request cancelled by user" } } }),
  });
  const cancelled = (await A.collection("stkRequests").doc(c.checkoutRequestId).get()).data()!;
  assert.equal(cancelled.status, "cancelled");
  assert.equal(cancelled.resultText, "Cancelled on the phone");
  assert.equal((await unit(unitId)).balance.totalCents, before - 150_000);
  assert.equal((await fetch(`${FN}/darajaStkResult?token=wrong`, { method: "POST" })).status, 403);
});

// --- tenant phone sign-in --------------------------------------------------------
async function phoneSignIn(e164: string): Promise<{ idToken: string; uid: string }> {
  const AUTH = "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1";
  const s = await (await fetch(`${AUTH}/accounts:sendVerificationCode?key=demo`, {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ phoneNumber: e164, recaptchaToken: "emulator" }),
  })).json();
  const codes = await (await fetch("http://127.0.0.1:9099/emulator/v1/projects/demo-rental-manager/verificationCodes")).json();
  const code = codes.verificationCodes.filter((c: { sessionInfo: string }) => c.sessionInfo === s.sessionInfo)[0].code;
  const r = await (await fetch(`${AUTH}/accounts:signInWithPhoneNumber?key=demo`, {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ sessionInfo: s.sessionInfo, code }),
  })).json();
  return { idToken: r.idToken, uid: r.localId };
}
const callWith = async (idToken: string, fn: string, data: object) => {
  const r = await fetch(`${FN}/${fn}`, {
    method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${idToken}` },
    body: JSON.stringify({ data: { agencyId: "demo", ...data } }),
  });
  const j = await r.json();
  if (j.error) throw new Error(JSON.stringify(j.error));
  return j.result;
};

test("a tenant signs in with their phone number and lands on their own unit", async () => {
  const u = (await A.collection("units").where("status", "==", "occupied").orderBy("code").limit(1).get()).docs[0];
  const lease = await A.collection("leases").doc(u.get("currentLeaseId")).get();
  const phone = ((await A.collection("tenants").doc(lease.get("tenantId")).get()).get("phones") as string[])[0];
  const e164 = `+254${String(phone).replace(/\D/g, "").slice(-9)}`;

  const first = await phoneSignIn(e164);
  const linked = await callWith(first.idToken, "linkMyTenancy", {});
  assert.equal(linked.status, "linked");
  assert.equal(linked.choice.unitId, u.id);
  const claims = (await getAuth().getUser(first.uid)).customClaims!;
  assert.deepEqual({ ...claims }, { agencyId: "demo", role: "tenant", leaseId: lease.id, unitId: u.id });
  const again = await phoneSignIn(e164); // a fresh token carries the claims
  assert.equal((await callWith(again.idToken, "tenantPaymentInfo", {})).account, u.id);

  const stranger = await phoneSignIn("+254799999999");
  await assert.rejects(callWith(stranger.idToken, "linkMyTenancy", {}), /could not find a current tenancy/);
  await assert.rejects(call("linkMyTenancy", {}), /phone number first/); // email/password staff account
});

test("damage: billed with the rent while the tenant lives there; at move-out taken from the deposit, rest refunded", async () => {
  const occ = (await A.collection("units").where("landlordId", "==", LANDLORD).where("status", "==", "occupied")
    .orderBy("code", "desc").limit(2).get()).docs;
  const [stay, leave] = occ;

  // Still living there: an extra charge on their bill, with a bill SMS.
  const before = (await unit(stay.id)).balance.totalCents;
  await assert.rejects(call("chargeTenantDamage", { leaseId: stay.get("currentLeaseId"), items: [] }), /at least one/);
  const c = await call("chargeTenantDamage", { leaseId: stay.get("currentLeaseId"), items: [{ description: "Broken window pane", amountKes: 2500 }] });
  assert.equal(c.totalCents, 250_000);
  assert.equal((await unit(stay.id)).balance.totalCents, before + 250_000);
  const inv = (await A.collection("invoices").doc(c.invoiceId).get()).data()!;
  assert.equal(inv.lines[0].account, "damage");
  assert.match(inv.dueDate, /-05$/);
  await new Promise((r) => setTimeout(r, 1500));
  assert.match((await A.collection("messages").doc(`bill-${c.invoiceId}`).get()).get("text") ?? "", /Damage: Broken window pane/);

  // Moving out: assess, take from the deposit, refund the rest.
  const leaseId = leave.get("currentLeaseId");
  await assert.rejects(call("settleTenantDeposit", { leaseId, items: [] }), /given notice or moved out/);
  await call("updateUnitStatus", { unitId: leave.id, to: "notice", moveOutDate: "2026-12-31" });
  const items = [{ description: "Broken door lock", amountKes: 1500 }, { description: "Repainting", amountKes: 2000 }];
  const preview = await call("previewDepositSettlement", { leaseId, items });
  const held = preview.settlement.heldCents;
  assert.ok(held > 350_000, `deposit held ${held}`);
  assert.equal(preview.settlement.refundCents, held - 350_000);
  const r = await call("settleTenantDeposit", { leaseId, items });
  assert.deepEqual(r.settlement, preview.settlement);
  await assert.rejects(call("settleTenantDeposit", { leaseId, items }), /already settled/);
  const pay = (await A.collection("payments").doc(`${leaseId}-deposit`).get()).data()!;
  assert.deepEqual(pay.allocation, [{ account: "damage", amountCents: 350_000 }]);
  const lease = (await A.collection("leases").doc(leaseId).get()).data()!;
  assert.equal(lease.balance.byAccount.damage ?? 0, 0, "damage paid from the deposit");
  assert.ok(!(await A.collection("messages").doc(`receipt-${leaseId}-deposit`).get()).exists, "no payment receipt SMS for a deposit transfer");
  assert.match((await A.collection("messages").doc(`deposit-${leaseId}`).get()).get("text"), /Refund to you: KES/);

  await assert.rejects(call("recordDepositRefund", { leaseId, method: "mpesa" }), /M-Pesa code/);
  await call("recordDepositRefund", { leaseId, method: "mpesa", reference: "SIMREFUND1" });
  assert.equal((await A.collection("depositSettlements").doc(leaseId).get()).get("refundStatus"), "paid");
  await assert.rejects(call("recordDepositRefund", { leaseId, method: "cash" }), /Already recorded/);

  const st = await call("generateLandlordStatement", { landlordId: LANDLORD, period: "2026-12" });
  const totals = (await A.collection("landlordStatements").doc(st.id).get()).get("totals");
  assert.ok(totals.damageCollectedCents >= 350_000);
});
