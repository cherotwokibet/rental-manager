/**
 * Agreements and breach notices end to end on the emulators:
 *   ./scripts/demo.sh, then: cd functions && npm run e2e:notices
 * Adds its own landlord, building, caretaker and two units (unique per run) to the demo agency.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { getStorage } from "firebase-admin/storage";
import { issueNotice } from "../src/tenancyNotices";
import { myAgreements, openAgreement, saveAgreement } from "../src/agreements";
import { mockSms } from "../src/sms/mock";
import { mockEmail } from "../src/email";
// Each run its own phone numbers and emails: one person's details can belong to only one tenant.
const RUN = String(Date.now()).slice(-4);
const tel = (n: string) => `07${RUN}${n}`;


if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
initializeApp({ projectId: "demo-rental-manager", storageBucket: "demo-rental-manager.appspot.com" });
const db = getFirestore();
const A = db.doc("agencies/demo");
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
let admin = "";
async function call(fn: string, data: object, token = admin) {
  const r = await fetch(`${FN}/${fn}`, {
    method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${token}` },
    body: JSON.stringify({ data: { agencyId: "demo", ...data } }),
  });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.result;
}
const stamp = Date.now().toString().slice(-6);
const PREFIX = `N${stamp.slice(-4)}`;
const UNIT = `${PREFIX}-A1`;
const CHEAP = `${PREFIX}-B1`;
const LEASE = `${UNIT}-L1`;
const today = new Date(Date.now() + 3 * 3_600_000).toISOString().slice(0, 10);
const addDays = (iso: string, n: number) => new Date(Date.parse(`${iso}T00:00:00Z`) + n * 86_400_000).toISOString().slice(0, 10);
let propertyId = "";
let caretakerUid = "";
const senders = { bucket: null, sms: mockSms, email: mockEmail };

test("setup: landlord, building, caretaker, a KES 12,000 unit and a KES 2,000 unit, both let", async () => {
  admin = await signIn("admin@demo.test");
  const { landlordId } = await call("saveAgencyLandlord", { name: `Notice Test ${stamp}`, paybill: `7${stamp}`.slice(0, 7) });
  propertyId = (await call("saveAgencyProperty", { name: `Notice Court ${stamp}`, landlordId, prefix: PREFIX })).propertyId;
  await call("addPropertyUnits", { propertyId, units: [{ code: UNIT, rentKes: "12000", depositKes: "12000" }, { code: CHEAP, rentKes: "2000", depositKes: "2000" }] });
  await call("letUnit", { unitId: UNIT, tenantName: "Achieng Otieno", phone: tel("0222"), email: `achieng.${RUN}@example.com`, rentKes: 12000, depositKes: 12000, startDate: "2026-10-01" });
  await call("letUnit", { unitId: CHEAP, tenantName: "Juma Ali", phone: tel("0333"), rentKes: 2000, depositKes: 2000, startDate: "2026-10-01" });
  const inv = await call("inviteAgencyUser", { name: `Caretaker ${stamp}`, phone: `07${stamp}55`.slice(0, 10), role: "caretaker", propertyIds: [propertyId] });
  caretakerUid = inv.uid ?? inv.member?.uid ?? (await A.collection("members").where("name", "==", `Caretaker ${stamp}`).get()).docs[0].id;
  assert.ok(caretakerUid);
});

test("the law is enforced: under 30 days refused, notice to vacate needs a notice to remedy first", async () => {
  const instruction = { how: "email", on: today };
  await assert.rejects(call("issueTenancyNotice", { leaseId: LEASE, stage: "remedy", breaches: [{ type: "rent_arrears" }], remedyBy: addDays(today, 14), instruction }), /at least 30 days/);
  await assert.rejects(call("issueTenancyNotice", { leaseId: LEASE, stage: "vacate", vacateBy: addDays(today, 60), instruction }), /notice to remedy first/);
  await assert.rejects(call("issueTenancyNotice", { leaseId: LEASE, stage: "remedy", breaches: [{ type: "nuisance", details: "Loud music after midnight on 3, 9 and 14 Dec" }], remedyBy: addDays(today, 30) }), /how the landlord instructed/);
  await assert.rejects(call("issueTenancyNotice", { leaseId: LEASE, stage: "remedy", breaches: [{ type: "nuisance", details: "Loud music after midnight on 3, 9 and 14 Dec" }], remedyBy: addDays(today, 30), instruction }), /compensation/);
});

test("notice to remedy: tenant SMS + email + app banner, caretaker told by SMS, landlord copy skipped without email", async () => {
  const r = await call("issueTenancyNotice", {
    leaseId: LEASE, stage: "remedy", remedyBy: addDays(today, 30), compensationKes: 0,
    breaches: [{ type: "nuisance", clause: "8", details: "Loud music after midnight on 3, 9 and 14 December" }],
    instruction: { how: "email", on: today, note: "email of today" },
  });
  assert.equal(r.id, `${LEASE}-N1`);
  assert.equal(r.service.sms.status, "sent");
  assert.equal(r.service.email.status, "sent");
  assert.equal(r.service.landlordEmail.status, "no_email");
  assert.equal(r.caretakers.length, 1);
  assert.equal(r.caretakers[0].status, "sent");
  assert.ok(r.pdfPath);
  const [pdf] = await getStorage().bucket().file(r.pdfPath).download();
  assert.equal(pdf.subarray(0, 4).toString(), "%PDF");
  const unit = await A.collection("units").doc(UNIT).get();
  assert.deepEqual(unit.get("legalNotice.stage"), "remedy");
  const sms = await A.collection("messages").doc(`notice-${r.id}-ct-${caretakerUid}`).get();
  assert.match(sms.get("text"), /Do not lock the tenant out/);
  await assert.rejects(call("issueTenancyNotice", { leaseId: LEASE, stage: "remedy", breaches: [{ type: "rent_arrears" }], remedyBy: addDays(today, 40), instruction: { how: "email", on: today } }), /already has an open notice/);
  const s = await call("recordNoticeService", { noticeId: r.id, how: "hand", on: today, deliveredBy: "Office clerk", receivedBy: "Achieng Otieno" });
  assert.equal(s.warning, null);
});

test("Rent Restriction Act unit: demand to remedy allowed, notice to vacate refused", async () => {
  const lease = `${CHEAP}-L1`;
  const r = await call("issueTenancyNotice", { leaseId: lease, stage: "remedy", breaches: [{ type: "damage", details: "Broken window on 10 Dec, not reported" }], remedyBy: addDays(today, 30), instruction: { how: "phone", on: today } });
  assert.equal(r.regime, "rent_restriction");
  const later = addDays(today, 31);
  await assert.rejects(issueNotice(db, senders, "demo", { leaseId: lease, stage: "vacate", vacateBy: addDays(later, 60), instruction: { how: "phone", on: today }, today: later }, { uid: "t", name: "t" }), /Rent Restriction Tribunal/);
});

test("after the 30 days: notice to vacate, one full month, month end; then court", async () => {
  const later = addDays(today, 31);
  const instruction = { how: "in_writing", on: later };
  // Too soon: before the deadline.
  await assert.rejects(issueNotice(db, senders, "demo", { leaseId: LEASE, stage: "vacate", vacateBy: "2099-01-31", instruction: { how: "email", on: today }, today: addDays(today, 20) }, { uid: "t", name: "t" }), /Wait until/);
  const y = Number(later.slice(0, 4)), m = Number(later.slice(5, 7));
  const earliest = new Date(Date.UTC(y, m + 1, 0)).toISOString().slice(0, 10);
  await assert.rejects(issueNotice(db, senders, "demo", { leaseId: LEASE, stage: "vacate", vacateBy: addDays(earliest, -1), instruction, today: later }, { uid: "t", name: "t" }), /full rent month|last day/);
  const v = await issueNotice(db, senders, "demo", { leaseId: LEASE, stage: "vacate", vacateBy: earliest, instruction, today: later }, { uid: "t", name: "t" });
  assert.equal(v.id, `${LEASE}-N2`);
  assert.equal((await A.collection("tenancyNotices").doc(`${LEASE}-N1`).get()).get("status"), "vacate_issued");
  assert.equal((await A.collection("leases").doc(LEASE).get()).get("legalNotice.stage"), "vacate");
  await assert.rejects(call("closeTenancyNotice", { noticeId: v.id, outcome: "court" }), /court and case number/);
  await call("closeTenancyNotice", { noticeId: v.id, outcome: "court", note: "Milimani CMCC E123 of 2027" });
  assert.equal((await A.collection("units").doc(UNIT).get()).get("legalNotice.stage"), "court");
  await call("closeTenancyNotice", { noticeId: v.id, outcome: "moved_out" }).catch((e) => assert.match(String(e), /already closed/));
});

test("agreements: tenant sees their own and shared building documents, not the office-only landlord agreement", async () => {
  const bucket = getStorage().bucket();
  const put = async (id: string, name: string) => bucket.file(`agreements/demo/${id}/${name}`).save(Buffer.from("%PDF-1.4 test"), { contentType: "application/pdf" });
  const id1 = `agr${stamp}tenancy01`, id2 = `agr${stamp}landlord1`, id3 = `agr${stamp}rules0001`, id4 = `agr${stamp}caretake1`;
  await put(id1, "signed.pdf"); await put(id2, "mgmt.pdf"); await put(id3, "rules.pdf"); await put(id4, "ct.pdf");
  const by = { uid: "admin", role: "admin" };
  const file = (id: string, name: string) => ({ id, fileName: name, contentType: "application/pdf", size: 13 });
  await saveAgreement(db, bucket, "demo", { kind: "tenancy", leaseId: LEASE, signedOn: "2026-10-01", ...file(id1, "signed.pdf") }, by);
  const landlordId = (await A.collection("leases").doc(LEASE).get()).get("landlordId");
  await saveAgreement(db, bucket, "demo", { kind: "management", landlordId, ...file(id2, "mgmt.pdf") }, by);
  await saveAgreement(db, bucket, "demo", { kind: "house_rules", propertyIds: [propertyId], ...file(id3, "rules.pdf") }, by);
  await saveAgreement(db, bucket, "demo", { kind: "caretaker", memberUid: caretakerUid, sharedWithTenants: true, ...file(id4, "ct.pdf") }, by);
  await assert.rejects(saveAgreement(db, bucket, "demo", { kind: "caretaker", memberUid: caretakerUid, ...file(id4, "ct.pdf") }, { uid: "x", role: "accounts" }), /Only an admin/);

  const tenant = { uid: "tenant-x", role: "tenant", leaseId: LEASE, unitId: UNIT };
  const mine = await myAgreements(db, "demo", tenant);
  assert.deepEqual(mine.agreements.map((a) => a.kind), ["tenancy", "house_rules", "caretaker"]);
  assert.equal((mine.contacts as { caretakers: unknown[] }).caretakers.length, 1);
  assert.ok((await openAgreement(db, bucket, "demo", id1, tenant)).base64);
  await assert.rejects(openAgreement(db, bucket, "demo", id2, tenant), /Not allowed/);
  // Another tenant can't open this tenant's agreement.
  await assert.rejects(openAgreement(db, bucket, "demo", id1, { uid: "o", role: "tenant", leaseId: `${CHEAP}-L1`, unitId: CHEAP }), /Not allowed/);
  // The caretaker sees their own agreement and the house rules.
  const ct = await myAgreements(db, "demo", { uid: caretakerUid, role: "caretaker", propertyIds: [propertyId] });
  assert.deepEqual(ct.agreements.map((a) => a.kind).sort(), ["caretaker", "house_rules"]);
  // A draft from the tenancy's figures does not replace the signed copy.
  const draft = await call("makeTenancyAgreementDraft", { leaseId: LEASE });
  assert.equal(draft.status, "draft");
  assert.ok(draft.pdfBase64.length > 1000);
});
