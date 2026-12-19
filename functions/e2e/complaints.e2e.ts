/**
 * Tenant complaints and the tenant's own statement download, on the emulators:
 *   ./scripts/demo.sh, then: cd functions && npm run e2e:complaints
 * Uses the dev users tenant@demo.test, caretaker@demo.test and admin@demo.test.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { initializeApp } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";
import { getFirestore } from "firebase-admin/firestore";
import { keyHash } from "../src/throttle";

if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
initializeApp({ projectId: "demo-rental-manager" });
const db = getFirestore();
const A = db.doc("agencies/demo");
const FN = "http://127.0.0.1:5001/demo-rental-manager/africa-south1";
const AUTH = "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1";
const FS = "http://127.0.0.1:8080/v1/projects/demo-rental-manager/databases/(default)/documents";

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
/** Reads a document as that user, through the security rules. */
const readAs = (who: string, path: string) =>
  fetch(`${FS}/${path}`, { headers: { authorization: `Bearer ${tokens[who]}` } }).then((r) => r.status);

let tenantClaims: { leaseId: string; unitId: string };
let caretakerBuildings: string[] = [];
let noiseId = "", billId = "";

test("setup: sign in as tenant, caretaker and office, and let the caretaker look after the tenant's building", async () => {
  for (const r of ["admin", "caretaker", "tenant"]) tokens[r] = await signIn(`${r}@demo.test`);
  const auth = getAuth();
  const tu = await auth.getUserByEmail("tenant@demo.test");
  tenantClaims = tu.customClaims as typeof tenantClaims;
  // Earlier runs count towards the tenant's daily and hourly limits.
  for (const k of ["complaint", "tenant-statement"]) await db.collection("throttle").doc(keyHash(k, tu.uid)).delete();
  const unit = await A.collection("units").doc(tenantClaims.unitId).get();
  const ct = await auth.getUserByEmail("caretaker@demo.test");
  caretakerBuildings = (ct.customClaims?.propertyIds as string[]) ?? [];
  // The test needs the caretaker on the tenant's building.
  if (!caretakerBuildings.includes(unit.get("propertyId"))) {
    caretakerBuildings = [...caretakerBuildings, unit.get("propertyId")];
    await auth.setCustomUserClaims(ct.uid, { ...ct.customClaims, propertyIds: caretakerBuildings });
    tokens.caretaker = await signIn("caretaker@demo.test");
  }
});

test("a tenant sends a noise complaint; office and caretaker see it, with a short reference", async () => {
  const r = await call("tenant", "fileTenantComplaint", {
    category: "noise", title: "Loud music after midnight", details: "Every Friday from the unit above", photoPaths: [],
  });
  noiseId = r.id;
  assert.match(r.ref, /^C-\d{4}-[A-Z0-9]{4}$/);
  assert.equal(r.officeOnly, false);
  const c = (await A.collection("complaints").doc(noiseId).get()).data()!;
  assert.equal(c.leaseId, tenantClaims.leaseId);
  assert.equal(c.unitId, tenantClaims.unitId);
  assert.equal(c.status, "open");
  assert.equal(c.waitingOn, "office");
  assert.equal(c.caretakerCanSee, true);
  assert.equal(await readAs("tenant", `agencies/demo/complaints/${noiseId}`), 200);
  assert.equal(await readAs("caretaker", `agencies/demo/complaints/${noiseId}`), 200);
  assert.equal(await readAs("admin", `agencies/demo/complaints/${noiseId}`), 200);
});

test("a complaint about bills is office-only: the caretaker can neither read nor answer it", async () => {
  const r = await call("tenant", "fileTenantComplaint", { category: "billing", title: "Charged twice for water" });
  billId = r.id;
  assert.equal(r.officeOnly, true);
  assert.equal(await readAs("caretaker", `agencies/demo/complaints/${billId}`), 403);
  await assert.rejects(call("caretaker", "answerTenantComplaint", { complaintId: billId, text: "hello" }), /Not your building/);
});

test("checks: unknown kind, no title, someone else's photo, staff cannot file", async () => {
  await assert.rejects(call("tenant", "fileTenantComplaint", { category: "aliens", title: "x x x" }), /Choose/);
  await assert.rejects(call("tenant", "fileTenantComplaint", { category: "noise", title: "" }), /few words/);
  await assert.rejects(call("tenant", "fileTenantComplaint", { category: "noise", title: "Noise", photoPaths: ["complaints/demo/someone/p.jpg"] }), /Photo/);
  await assert.rejects(call("admin", "fileTenantComplaint", { category: "noise", title: "Noise" }), /Not allowed/);
});

test("the office answers, the caretaker marks it sorted, the tenant says no, then yes", async () => {
  await call("admin", "answerTenantComplaint", { complaintId: noiseId, status: "in_review", text: "We have spoken to the neighbour." });
  let c = (await A.collection("complaints").doc(noiseId).get()).data()!;
  assert.equal(c.status, "in_review");
  assert.equal(c.waitingOn, "tenant");
  assert.ok(c.firstAnswerAt);
  assert.doesNotMatch(c.thread.at(-1).name, /@/); // a staff email is never stored on the complaint

  await assert.rejects(call("caretaker", "answerTenantComplaint", { complaintId: noiseId, status: "closed" }), /Only the office/);
  await call("caretaker", "answerTenantComplaint", { complaintId: noiseId, status: "resolved", text: "Music stopped at 10pm last night." });
  c = (await A.collection("complaints").doc(noiseId).get()).data()!;
  assert.equal(c.status, "resolved");

  await assert.rejects(call("tenant", "tenantComplaintReply", { complaintId: noiseId, action: "reopen" }), /Write/);
  await call("tenant", "tenantComplaintReply", { complaintId: noiseId, action: "reopen", text: "It started again on Saturday." });
  c = (await A.collection("complaints").doc(noiseId).get()).data()!;
  assert.equal(c.status, "open");
  assert.equal(c.waitingOn, "office");

  await call("admin", "answerTenantComplaint", { complaintId: noiseId, status: "resolved", text: "Final warning letter given." });
  await call("tenant", "tenantComplaintReply", { complaintId: noiseId, action: "confirm" });
  c = (await A.collection("complaints").doc(noiseId).get()).data()!;
  assert.equal(c.status, "closed");
  assert.equal(c.waitingOn, null);
  assert.deepEqual(c.thread.map((t: { actor: string }) => t.actor), ["tenant", "office", "caretaker", "tenant", "office", "tenant"]);
  await assert.rejects(call("tenant", "tenantComplaintReply", { complaintId: noiseId, action: "reply", text: "x" }), /closed/);
});

test("the tenant withdraws the billing complaint", async () => {
  await call("tenant", "tenantComplaintReply", { complaintId: billId, action: "withdraw" });
  assert.equal((await A.collection("complaints").doc(billId).get()).get("status"), "closed");
});

test("the tenant downloads their own statement as a PDF; staff use their own page", async () => {
  const all = await call("tenant", "myTenantStatement", {});
  assert.ok(Buffer.from(all.pdfBase64, "base64").subarray(0, 5).toString() === "%PDF-");
  assert.equal(all.sections.length, 1);
  assert.equal(all.sections[0].leaseId, tenantClaims.leaseId);
  const lease = (await A.collection("leases").doc(tenantClaims.leaseId).get()).data()!;
  assert.equal(all.sections[0].closingCents, lease.balance?.totalCents ?? 0);

  const now = new Date();
  const m = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}`;
  const one = await call("tenant", "myTenantStatement", { from: m, to: m });
  assert.equal(one.sections[0].closingCents, all.sections[0].closingCents);
  await assert.rejects(call("tenant", "myTenantStatement", { from: "2026-12", to: "2026-01" }), /./);

  // Another tenancy cannot be asked for: the server ignores anything but the sign-in.
  const r = await call("tenant", "myTenantStatement", { leaseId: "someone-else", unitId: "X-1" });
  assert.equal(r.sections[0].leaseId, tenantClaims.leaseId);
  await assert.rejects(call("admin", "myTenantStatement", {}), /Not allowed/);
  await assert.rejects(call("tenant", "generateTenantStatement", { unitId: tenantClaims.unitId, leaseId: tenantClaims.leaseId }), /Not allowed/);

  const log = await A.collection("statementLog").where("leaseId", "==", tenantClaims.leaseId).where("role", "==", "tenant").get();
  assert.ok(log.size >= 2);
});
