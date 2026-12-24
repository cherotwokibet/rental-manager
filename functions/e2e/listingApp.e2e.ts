/**
 * Advertising on Realtor Platform, end to end on the emulators, with a stand-in for
 * Realtor Platform that keeps what it was sent:
 *   ./scripts/demo.sh, then: cd functions && npm run e2e:listings
 * Uses its own agency user, landlord and building in agency "demo", and disconnects at the end.
 */
import { after, test } from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { getStorage } from "firebase-admin/storage";
import { syncAgency } from "../src/listingApp";

if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
process.env.FIREBASE_STORAGE_EMULATOR_HOST ??= "127.0.0.1:9199";
process.env.FUNCTIONS_EMULATOR = "true";
initializeApp({ projectId: "demo-rental-manager", storageBucket: "demo-rental-manager.appspot.com" });
const db = getFirestore();
const bucket = getStorage().bucket();
const agency = db.doc("agencies/demo");
const FN = "http://127.0.0.1:5001/demo-rental-manager/africa-south1";
const AUTH = "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1";
const RUN = String(Date.now()).slice(-6);

// ---- the stand-in -------------------------------------------------------------

interface Kept { listing: Record<string, unknown>; photos: string[]; status: string; reason: string | null }
const there = { key: "link0001.secret-secret-secret-secret", approve: false, down: false, sent: 0, bodies: "", homes: new Map<string, Kept>(), files: new Set<string>() };
const state = (k: Kept | undefined) => (k ? { status: k.status, url: `https://homes.example/${k.listing.estate}`, editPending: false, reason: k.reason } : { status: "missing", url: null, editPending: false, reason: null });
const server = createServer((req, res) => {
  const chunks: Buffer[] = [];
  req.on("data", (c) => chunks.push(c)).on("end", () => {
    const answer = (code: number, body: object) => { res.writeHead(code, { "content-type": "application/json" }); res.end(JSON.stringify(body)); };
    if (there.down) return answer(503, {});
    if (req.headers.authorization !== `Bearer ${there.key}`) return answer(401, { error: { message: "no" } });
    const raw = Buffer.concat(chunks);
    const q = new URL(req.url!, "http://x").searchParams;
    if (q.get("action") === "photo") {
      there.files.add(createHash("sha256").update(raw).digest("hex").slice(0, 16));
      return answer(200, { ok: true });
    }
    const b = JSON.parse(raw.toString());
    there.bodies += raw.toString();
    if (b.action === "info") return answer(200, { agencyName: "Made Up Homes", autoPublish: !there.approve, areas: [{ slug: "kilimani", name: "Kilimani", county: "Nairobi" }] });
    if (b.action === "publish") {
      there.sent++;
      const was = there.homes.get(b.ref);
      const k: Kept = { listing: b.listing, photos: b.photos.filter((p: string) => there.files.has(p)), status: was?.status === "live" || !there.approve ? "live" : "pending", reason: null };
      there.homes.set(b.ref, k);
      return answer(200, { listingId: `L-${b.ref}`, needPhotos: b.photos.filter((p: string) => !there.files.has(p)), ...state(k) });
    }
    if (b.action === "withdraw") {
      const k = there.homes.get(b.ref);
      if (k) k.status = b.reason === "let" ? "let" : "draft";
      return answer(200, { ok: true });
    }
    return answer(200, Object.fromEntries((b.refs as string[]).map((r) => [r, state(there.homes.get(r))])));
  });
});
const codeFor = (url: string) => `rpc1.${Buffer.from(JSON.stringify({ u: url, k: there.key })).toString("base64url")}`;
let url = "";

// ---- helpers ------------------------------------------------------------------

async function signIn(email: string) {
  const r = await fetch(`${AUTH}/accounts:signInWithPassword?key=demo`, {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ email, password: "pilot-dev-only", returnSecureToken: true }),
  });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.idToken as string;
}
let admin = "";
async function call(fn: string, data: object, token = admin) {
  const r = await fetch(`${FN}/${fn}`, {
    method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${token}` }, body: JSON.stringify({ data: { agencyId: "demo", ...data } }),
  });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.result;
}
const PREFIX = `W${RUN.slice(-4)}`;
const U1 = `${PREFIX}-A1`, U2 = `${PREFIX}-A2`;
const home = (u: string) => there.homes.get(`demo/${u}`)!;
const listingOf = async (u: string) => (await agency.collection("units").doc(u).get()).get("listing");
const advert = { type: "apartment", beds: 2, baths: 1, area: "kilimani", pin: "-1.2911, 36.7869", description: "Near the gate." };
let landlordId = "", propertyId = "";

after(async () => {
  there.down = false;
  await call("disconnectListingApp", {}).catch(() => {});
  server.close();
});

test("setup: a building with two empty units", async () => {
  await new Promise<void>((r) => server.listen(0, "127.0.0.1", r));
  url = `http://127.0.0.1:${(server.address() as AddressInfo).port}/partnerApi`;
  admin = await signIn("admin@demo.test");
  landlordId = (await call("saveAgencyLandlord", { name: `Advert Owner ${RUN}`, paybill: `7${RUN}`, commissionPercent: "10" })).landlordId;
  propertyId = (await call("saveAgencyProperty", { name: `Advert Court ${RUN}`, landlordId, prefix: PREFIX })).propertyId;
  await call("addPropertyUnits", { propertyId, units: [U1, U2].map((code) => ({ code, unitType: "2 bedroom", use: "residential", rentKes: 25000, status: "vacant" })) });
  assert.equal((await agency.collection("units").doc(U1).get()).get("status"), "vacant");
});

test("only an office admin connects, only with a real code, and no app can read the key", async () => {
  await assert.rejects(call("connectListingApp", { code: codeFor(url) }, await signIn("caretaker@demo.test")));
  await assert.rejects(call("connectListingApp", { code: "rpc1.nonsensenonsensenonsense" }), /not a connection code/);
  await assert.rejects(call("connectListingApp", { code: codeFor("https://evil.example/x") }), /not a connection code/);
  assert.deepEqual(await call("connectListingApp", { code: codeFor(url) }), { agencyName: "Made Up Homes", autoPublish: true });
  const seen = (await agency.get()).get("listingApp");
  assert.equal(seen.areas.length, 1);
  assert.ok(!JSON.stringify(seen).includes(there.key));
  const read = (path: string) => fetch(`http://127.0.0.1:8080/v1/projects/demo-rental-manager/databases/(default)/documents/agencies/demo${path}`, { headers: { authorization: `Bearer ${admin}` } });
  assert.equal((await read("")).status, 200);
  assert.equal((await read("/private/listingApp")).status, 403);
});

test("an admin cannot point an advert at another file: only the server writes it", async () => {
  const r = await fetch(`http://127.0.0.1:8080/v1/projects/demo-rental-manager/databases/(default)/documents/agencies/demo/units/${U1}?updateMask.fieldPaths=advert`, {
    method: "PATCH", headers: { "content-type": "application/json", authorization: `Bearer ${admin}` },
    body: JSON.stringify({ fields: { advert: { mapValue: { fields: { description: { stringValue: "x" } } } } } }),
  });
  assert.equal(r.status, 403);
  await assert.rejects(call("publishUnitListing", { unitId: U1, advert: { ...advert, photos: ["agreements/other/secret.pdf"] } }), /not this unit's/);
  // Even if a document said so, the file never leaves.
  await bucket.file(`agreements/other/${RUN}.jpg`).save(Buffer.from("not yours"));
  await agency.collection("units").doc(U1).update({ advert: { kind: { type: "studio", commercialUse: null, beds: 0, baths: 1 }, description: "", photos: [{ path: `agreements/other/${RUN}.jpg`, id: "0123456789abcdef" }] } });
  await agency.collection("properties").doc(propertyId).update({ advertPlace: { area: "kilimani", pin: null } });
  await call("publishUnitListing", { unitId: U1 });
  assert.equal(there.files.size, 0);
});

test("advertised with its photo; a new rent follows; nothing about tenants is sent", async () => {
  const path = `unitPhotos/demo/${U1}/1.jpg`;
  await bucket.file(path).save(Buffer.from(`photo ${RUN}`), { contentType: "image/jpeg" });
  const r = await call("publishUnitListing", { unitId: U1, advert: { ...advert, photos: [path] } });
  assert.equal(r.app.status, "live");
  assert.equal(home(U1).photos.length, 1);
  assert.equal(home(U1).listing.priceKES, 25000);
  await call("editUnit", { unitId: U1, rentKes: 26500 });
  assert.equal(home(U1).listing.priceKES, 26500);
  assert.ok(!/tenant|balance|landlord|phone/i.test(there.bodies), there.bodies);
});

test("letting the unit closes the listing", async () => {
  await call("letUnit", { unitId: U1, tenantName: "Made Up", phone: `0711${RUN}`, rentKes: 26500, depositKes: 26500, startDate: new Date().toISOString().slice(0, 10) });
  assert.equal(home(U1).status, "let");
  assert.equal((await listingOf(U1)).live, false);
  assert.ok(!there.bodies.includes("Made Up"));
});

test("Realtor Platform down: letting still works, and the hourly round takes the listing down", async () => {
  await call("publishUnitListing", { unitId: U2, advert: { ...advert, photos: [] } });
  there.down = true;
  await call("letUnit", { unitId: U2, tenantName: "Made Uptwo", phone: `0712${RUN}`, rentKes: 25000, depositKes: 25000, startDate: new Date().toISOString().slice(0, 10) });
  assert.equal((await listingOf(U2)).takeDownDue.reason, "let");
  await syncAgency(db, () => bucket, "demo");
  assert.match((await agency.get()).get("listingApp.problem"), /did not answer/);
  there.down = false;
  assert.equal((await syncAgency(db, () => bucket, "demo")).takenDown, 1);
  assert.equal(home(U2).status, "let");
  assert.equal((await listingOf(U2)).live, false);
  assert.equal((await agency.get()).get("listingApp.problem"), null);
});

test("sent back there shows here with the reason; disconnecting takes the rest down", async () => {
  const [u3, u4] = [`${PREFIX}-A3`, `${PREFIX}-A4`];
  await call("addPropertyUnits", { propertyId, units: [{ code: u3, unitType: "Bedsitter", use: "residential", rentKes: 9000, status: "vacant" }, { code: u4, unitType: "Shop", use: "commercial", rentKes: 30000, status: "vacant" }] });
  there.approve = true;
  assert.equal((await call("publishUnitListing", { unitId: u3, advert: { ...advert, type: "bedsitter", photos: [] } })).app.status, "pending");
  await call("publishUnitListing", { unitId: u4, advert: { ...advert, type: "commercial", commercialUse: "shop", photos: [] } });
  Object.assign(home(u3), { status: "draft", reason: "Add photos" });
  const sent = there.sent;
  assert.equal((await syncAgency(db, () => bucket, "demo")).closedThere, 1);
  assert.equal(there.sent, sent, "nothing changed, so nothing is sent again");
  const l = await listingOf(u3);
  assert.deepEqual([l.live, l.app.reason], [false, "Add photos"]);
  assert.deepEqual(await call("disconnectListingApp", {}), { takenDown: 1, left: 0 });
  assert.equal(home(u4).status, "draft");
  assert.equal((await agency.get()).get("listingApp"), undefined);
  assert.equal((await agency.collection("private").doc("listingApp").get()).exists, false);
});
