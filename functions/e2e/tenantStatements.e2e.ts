/**
 * Tenant and unit statements for office staff and caretakers, on the emulators:
 *   ./scripts/demo.sh, then: cd functions && npm run e2e:statements
 * Adds its own landlord, building and unit (unique per run) to the demo agency.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { initializeApp } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";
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
const TOKEN = "local-dev-token";

async function signIn(email: string) {
  const r = await fetch(`${AUTH}/accounts:signInWithPassword?key=demo`, {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ email, password: "pilot-dev-only", returnSecureToken: true }),
  });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.idToken as string;
}
const tokens: Record<string, string> = {};
async function call(who: string, fn: string, data: object) {
  const r = await fetch(`${FN}/${fn}`, {
    method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${tokens[who]}` },
    body: JSON.stringify({ data: { agencyId: "demo", ...data } }),
  });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.result;
}
const stamp = Date.now().toString().slice(-6);
const PAYBILL = `7${stamp}`.slice(0, 7);
const PREFIX = `S${stamp.slice(-4)}`;
const UNIT = `${PREFIX}-A1`;
const pay = (id: string, account: string, kes: number) =>
  fetch(`${FN}/darajaConfirmation?token=${TOKEN}`, {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({
      TransactionType: "Pay Bill", TransID: id, TransTime: "20261215101500", TransAmount: `${kes}.00`,
      BusinessShortCode: PAYBILL, BillRefNumber: account, MSISDN: "hashed", FirstName: "TEST",
    }),
  });
const today = new Date(Date.now() + 3 * 3_600_000).toISOString().slice(0, 10);

test("setup: a unit let to Wanjiru, who pays part and moves out, then let to Otieno", async () => {
  for (const r of ["admin", "accounts", "caretaker", "tenant"]) {
    try { tokens[r] = await signIn(`${r}@demo.test`); } catch { /* no such dev user */ }
  }
  const { landlordId } = await call("admin", "saveAgencyLandlord", { name: `Stmt Test ${stamp}`, paybill: PAYBILL });
  const { propertyId } = await call("admin", "saveAgencyProperty", { name: `Stmt Court ${stamp}`, landlordId, prefix: PREFIX });
  await call("admin", "addPropertyUnits", { propertyId, units: [{ code: UNIT, rentKes: "10000", depositKes: "10000" }] });
  await call("admin", "letUnit", { unitId: UNIT, tenantName: "Wanjiru Kamau", phone: tel("0111"), rentKes: 10000, depositKes: 10000, startDate: "2026-11-01" });
  assert.equal((await pay(`ST${stamp}A`, UNIT, 13000)).status, 200);
  await call("admin", "updateUnitStatus", { unitId: UNIT, to: "notice", moveOutDate: today });
  await call("admin", "updateUnitStatus", { unitId: UNIT, to: "vacant" });
  await call("admin", "letUnit", { unitId: UNIT, tenantName: "Otieno Ouma", phone: tel("0222"), rentKes: 11000, depositKes: 11000, startDate: today });
});

test("the office lists both tenancies, current first", async () => {
  const r = await call("admin", "listUnitTenancies", { unitId: UNIT });
  assert.deepEqual(r.tenancies.map((t: { tenantName: string; current: boolean }) => [t.tenantName, t.current]),
    [["Otieno Ouma", true], ["Wanjiru Kamau", false]]);
  assert.equal(r.tenancies[1].balanceCents, 700_000);
});

test("a past tenant's statement: a real PDF, totals match her ledger", async () => {
  const r = await call("admin", "generateTenantStatement", { unitId: UNIT, leaseId: `${UNIT}-L1`, scope: "tenancy" });
  const pdf = Buffer.from(r.pdfBase64, "base64");
  assert.equal(pdf.subarray(0, 5).toString(), "%PDF-");
  assert.match(r.fileName, /^statement-.*-wanjiru-kamau\.pdf$/);
  assert.equal(r.sections.length, 1);
  assert.equal(r.sections[0].closingCents, 700_000);
  assert.equal(r.sections[0].paidCents, 1_300_000);
  const log = await A.collection("statementLog").where("unitId", "==", UNIT).get();
  assert.equal(log.size, 1);
  assert.equal(log.docs[0].get("role"), "admin");
});

test("a whole-unit statement has every tenant; a month range narrows it", async () => {
  const r = await call("admin", "generateTenantStatement", { unitId: UNIT, scope: "unit" });
  assert.deepEqual(r.sections.map((s: { tenantName: string }) => s.tenantName), ["Wanjiru Kamau", "Otieno Ouma"]);
  const oct = await call("admin", "generateTenantStatement", { unitId: UNIT, scope: "unit", from: "2026-01", to: "2026-10" });
  assert.equal(oct.sections.length, 0, "nobody rented it before November");
  await assert.rejects(call("admin", "generateTenantStatement", { unitId: UNIT, scope: "unit", from: "2026-12", to: "2026-01" }), /after/);
});

test("accounts staff can make statements too", async (t) => {
  if (!tokens.accounts) return t.skip("no accounts dev user");
  const r = await call("accounts", "generateTenantStatement", { unitId: UNIT, leaseId: `${UNIT}-L2`, scope: "tenancy" });
  assert.equal(r.sections[0].tenantName, "Otieno Ouma");
});

test("a caretaker: their own buildings only", async () => {
  await assert.rejects(call("caretaker", "listUnitTenancies", { unitId: UNIT }), /not in your buildings/);
  await assert.rejects(call("caretaker", "generateTenantStatement", { unitId: UNIT, scope: "unit" }), /not in your buildings/);
  const u = await getAuth().getUserByEmail("caretaker@demo.test");
  const props = (u.customClaims?.propertyIds ?? []) as string[];
  const unit = (await A.collection("units").where("propertyId", "==", props[0]).where("status", "==", "occupied").limit(1).get()).docs[0];
  const list = await call("caretaker", "listUnitTenancies", { unitId: unit.id });
  assert.ok(list.tenancies.length >= 1);
  const r = await call("caretaker", "generateTenantStatement", { unitId: unit.id, leaseId: list.tenancies[0].leaseId, scope: "tenancy" });
  assert.equal(Buffer.from(r.pdfBase64, "base64").subarray(0, 5).toString(), "%PDF-");
});

test("a tenant cannot use it", async (t) => {
  if (!tokens.tenant) return t.skip("no tenant dev user");
  await assert.rejects(call("tenant", "generateTenantStatement", { unitId: UNIT, scope: "unit" }), /Not allowed/);
});

test("the same statement as Excel and CSV, and a landlord's statement too", async () => {
  const ask = (format: string) => call("admin", "generateTenantStatement", { unitId: UNIT, scope: "unit", format });
  const csv = await ask("csv");
  assert.match(csv.fileName, /\.csv$/);
  assert.match(Buffer.from(csv.fileBase64, "base64").toString(), /Wanjiru Kamau[\s\S]*Otieno Ouma/);
  const xlsx = await ask("xlsx");
  assert.equal(Buffer.from(xlsx.fileBase64, "base64").subarray(0, 2).toString(), "PK");
  await assert.rejects(ask("exe"), /Choose PDF, Excel or CSV/);

  const landlordId = (await A.collection("units").doc(UNIT).get()).get("landlordId");
  const { id } = await call("admin", "generateLandlordStatement", { landlordId, period: today.slice(0, 7) });
  const mine = await call("admin", "exportLandlordStatement", { statementId: id, format: "csv" });
  const text = Buffer.from(mine.fileBase64, "base64").toString();
  assert.match(text, new RegExp(UNIT));
  assert.doesNotMatch(text, /Wanjiru|Otieno/, "tenant names stay out of the landlord's file");
  await assert.rejects(call("caretaker", "exportLandlordStatement", { statementId: id, format: "csv" }), /Not allowed/);
  await assert.rejects(call("admin", "exportLandlordStatement", { statementId: "none", format: "csv" }), /No such statement/);
});
