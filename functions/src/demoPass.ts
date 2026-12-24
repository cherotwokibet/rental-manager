/**
 * Personal demo passes (Firestore side). See domain/demoPass.ts for the rules.
 *
 * - The owner (an office login with the `passOwner` claim) makes a pass for
 *   one prospect: name, how long, and what to call the product in the invite.
 *   It gets a 12-character link code and its own copy of the sample data
 *   (agencies/pass-<code>, copied from agencies/template, else agencies/demo).
 * - The link (/demo/<code>) opens on the first device that uses it; any other
 *   device is refused, so a forwarded link is no use. The owner can move it to
 *   a new device, give more time, or end it now.
 * - Opening it signs the device in with a custom token for the pass's copy:
 *   as the agency office, or as a tenant or caretaker there. The token
 *   carries `demoUntil`; firestore.rules, storage.rules and every callable
 *   refuse a pass after that time.
 * - PASS_KEEP_DAYS after a pass ends, its copy of the sample data is deleted.
 */
import { randomBytes } from "node:crypto";
import type { Firestore, DocumentReference, DocumentSnapshot } from "firebase-admin/firestore";
import { FieldValue, Timestamp } from "firebase-admin/firestore";
import {
  canOpen, extendUntil, isDeviceId, isPassCode, MAX_ACTIVE_PASSES, newPassCode, PASS_HOURS, PASS_HOURS_DEFAULT, PASS_KEEP_DAYS,
  PASS_VIEWS, PassView, passInvite, rewriteAgency, sandboxAgencyId, sandboxShortcode, swapPaybills,
} from "./domain/demoPass";

export class PassError extends Error {
  constructor(public code: "invalid-argument" | "not-found" | "permission-denied" | "failed-precondition" | "resource-exhausted", message: string) {
    super(message);
  }
}

interface TokenAuth {
  createCustomToken(uid: string, claims?: object): Promise<string>;
  revokeRefreshTokens(uid: string): Promise<void>;
}

/** Collections whose documents have subcollections of their own. */
const NESTED = new Set(["leases", "units", "landlords"]);
/** Not copied: PDFs in Storage that only the source agency can open, sent mail, and keys to other systems. */
const SKIP = new Set(["landlordStatements", "statementEmails", "private"]);

async function copyTree(db: Firestore, from: DocumentReference, to: DocumentReference, src: string, dst: string, w: FirebaseFirestore.BulkWriter): Promise<number> {
  let n = 0;
  for (const coll of await from.listCollections()) {
    if (SKIP.has(coll.id)) continue;
    const docs = await coll.get();
    await Promise.all(docs.docs.map(async (d) => {
      w.set(to.collection(coll.id).doc(d.id), rewriteAgency(d.data(), src, dst) as FirebaseFirestore.DocumentData);
      n++;
      if (NESTED.has(coll.id)) n += await copyTree(db, d.ref, to.collection(coll.id).doc(d.id), src, dst, w);
    }));
  }
  return n;
}

/** The pass's own copy of the sample data, and who it signs in as in each view. */
export async function makeSandbox(db: Firestore, code: string, label: string) {
  const template = (await db.doc("agencies/template").get()).exists ? "template" : "demo";
  const src = db.doc(`agencies/${template}`);
  const srcSnap = await src.get();
  if (!srcSnap.exists) throw new PassError("failed-precondition", "No sample data to copy (agencies/template or agencies/demo)");
  const agencyId = sandboxAgencyId(code);
  const dst = db.doc(`agencies/${agencyId}`);
  const w = db.bulkWriter();
  const { listingApp: _connected, ...own } = rewriteAgency(srcSnap.data(), template, agencyId) as Record<string, unknown>;
  w.set(dst, { ...own, name: label, demoPass: code, copiedFrom: template, createdAt: new Date().toISOString() });
  const docs = await copyTree(db, src, dst, template, agencyId, w);
  await w.close();
  // Paybill numbers of their own, so a test payment never lands in another copy.
  const landlords = (await dst.collection("landlords").get()).docs;
  const renamed = new Map<string, string>();
  await Promise.all(landlords.map((l) => {
    const old = l.get("paybill.shortcode");
    if (!old) return null;
    const next = sandboxShortcode(Math.random());
    renamed.set(String(old), next);
    return l.ref.update({ "paybill.shortcode": next });
  }));
  // Copied SMS texts name the sample data's paybills: point them at this copy's own.
  if (renamed.size) {
    const mw = db.bulkWriter();
    for (const m of (await dst.collection("messages").get()).docs) {
      const text = m.get("text");
      const next = typeof text === "string" ? swapPaybills(text, renamed) : text;
      if (next !== text) mw.update(m.ref, { text: next });
    }
    await mw.close();
  }
  // The caretaker looks after the first landlord's buildings; the tenant lives in one of them.
  const first = [...landlords].sort((a, b) => String(a.get("name")).localeCompare(String(b.get("name"))))[0];
  const props = first ? (await dst.collection("properties").where("landlordId", "==", first.id).get()).docs.map((d) => d.id) : [];
  const occupied = first ? (await dst.collection("units").where("landlordId", "==", first.id).where("status", "==", "occupied").get()).docs : [];
  const unit = occupied.filter((u) => u.get("currentLeaseId")).sort((x, y) => String(x.id).localeCompare(String(y.id)))[0];
  return { agencyId, template, docs, caretakerPropertyIds: props, tenantUnitId: unit?.id ?? null, tenantLeaseId: unit?.get("currentLeaseId") ?? null };
}

export interface CreatePassInput { name?: unknown; agency?: unknown; hours?: unknown; product?: unknown }

/** Owner: a new pass for one prospect. */
export async function createPass(db: Firestore, ownerUid: string, input: CreatePassInput, siteUrl: string, now = new Date()) {
  const name = String(input.name ?? "").trim();
  if (name.length < 2 || name.length > 80) throw new PassError("invalid-argument", "Their name, please (2 to 80 letters).");
  const hours = input.hours == null ? PASS_HOURS_DEFAULT : Number(input.hours);
  if (!(PASS_HOURS as readonly number[]).includes(hours)) throw new PassError("invalid-argument", `How long: one of ${PASS_HOURS.join(", ")} hours.`);
  const agency = String(input.agency ?? "").trim().slice(0, 80);
  const product = String(input.product ?? "").trim().slice(0, 80) || "our rental manager";
  const active = await db.collection("demoPasses").where("until", ">", now).get();
  if (active.docs.filter((d) => !d.get("endedAt")).length >= MAX_ACTIVE_PASSES) {
    throw new PassError("resource-exhausted", `There are already ${MAX_ACTIVE_PASSES} passes running. End one first.`);
  }
  const code = newPassCode(randomBytes(12));
  const until = new Date(now.getTime() + hours * 3_600_000);
  const sandbox = await makeSandbox(db, code, agency ? `${agency} (sample data)` : "Sample agency");
  const link = `${siteUrl.replace(/\/+$/, "")}/demo/${code}`;
  await db.doc(`demoPasses/${code}`).set({
    name, agency: agency || null, product, hours, until: Timestamp.fromDate(until), createdAt: Timestamp.fromDate(now), createdBy: ownerUid,
    device: null, visits: 0, firstOpen: null, lastVisit: null, endedAt: null, link, sandbox, views: {},
  });
  // The product name is remembered for the next pass.
  await db.doc("config/demo").set({ product }, { merge: true });
  return { code, link, until: until.toISOString(), invite: passInvite({ name, product, link, until }) };
}

function passFrom(snap: DocumentSnapshot) {
  if (!snap.exists) throw new PassError("not-found", "This demo link is not valid. Check it was copied in full.");
  return {
    name: String(snap.get("name") ?? ""),
    until: (snap.get("until") as Timestamp).toDate(),
    endedAt: (snap.get("endedAt") as Timestamp | null)?.toDate() ?? null,
    device: (snap.get("device") as string | null) ?? null,
    sandbox: snap.get("sandbox") as { agencyId: string; caretakerPropertyIds: string[]; tenantUnitId: string | null; tenantLeaseId: string | null; deletedAt?: string },
  };
}

/**
 * Anyone with the link: the first device to open it keeps it, and gets a
 * custom token for the pass's copy in the view asked for.
 */
export async function openPass(db: Firestore, auth: TokenAuth, input: { code?: unknown; device?: unknown; view?: unknown }, now = new Date()) {
  if (!isPassCode(input.code)) throw new PassError("not-found", "This demo link is not valid. Check it was copied in full.");
  if (!isDeviceId(input.device)) throw new PassError("invalid-argument", "This browser could not be identified. Allow site data (cookies) and try again.");
  const view: PassView = PASS_VIEWS.includes(input.view as PassView) ? input.view as PassView : "office";
  const ref = db.doc(`demoPasses/${input.code}`);
  const pass = await db.runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    const p = passFrom(snap);
    const ok = canOpen(p, input.device as string, now);
    if (!ok.ok) throw new PassError(ok.code === "ended" ? "permission-denied" : "failed-precondition", ok.message);
    // Opened too often: probably someone trying links. 300 openings is far more than any demo needs.
    if (((snap.get("visits") as number) ?? 0) >= 300) throw new PassError("resource-exhausted", "This demo link has been opened too many times. Ask for a new one.");
    tx.update(ref, {
      device: input.device, visits: FieldValue.increment(1), lastVisit: Timestamp.fromDate(now), [`views.${view}`]: FieldValue.increment(1),
      ...(snap.get("firstOpen") == null ? { firstOpen: Timestamp.fromDate(now) } : {}),
    });
    return p;
  });
  const s = pass.sandbox;
  if (s.deletedAt) throw new PassError("permission-denied", "This demo has ended.");
  const base = { agencyId: s.agencyId, demoUntil: pass.until.getTime(), demoPass: input.code, demoName: pass.name, demoDevice: input.device };
  const claims =
    view === "tenant" && s.tenantLeaseId ? { ...base, role: "tenant", leaseId: s.tenantLeaseId, unitId: s.tenantUnitId }
    : view === "caretaker" && s.caretakerPropertyIds.length ? { ...base, role: "caretaker", propertyIds: s.caretakerPropertyIds }
    : { ...base, role: "admin" };
  const uid = `pass-${input.code}-${claims.role === "admin" ? "office" : claims.role}`;
  return { token: await auth.createCustomToken(uid, claims), name: pass.name, until: pass.until.toISOString(), view: claims.role === "admin" ? "office" : claims.role };
}

/** Owner: more time, end it now, or let it open on a new device (the old one is signed out). */
export async function changePass(db: Firestore, auth: TokenAuth, input: { code?: unknown; action?: unknown; hours?: unknown }, now = new Date()) {
  if (!isPassCode(input.code)) throw new PassError("not-found", "No such pass");
  const ref = db.doc(`demoPasses/${input.code}`);
  const p = passFrom(await ref.get());
  const signOut = () => Promise.all(PASS_VIEWS.map((v) => auth.revokeRefreshTokens(`pass-${input.code}-${v}`).catch(() => undefined)));
  switch (input.action) {
    case "extend": {
      if (p.sandbox.deletedAt) throw new PassError("failed-precondition", "This pass's sample data has been deleted; make a new pass.");
      let until: Date;
      try { until = extendUntil(p.endedAt && p.endedAt < p.until ? p.endedAt : p.until, Number(input.hours), now); } catch (e) { throw new PassError("invalid-argument", String((e as Error).message)); }
      await ref.update({ until: Timestamp.fromDate(until), endedAt: null });
      // The new end travels in the token, so the device opens the link again (automatically, on its next visit).
      await signOut();
      return { until: until.toISOString() };
    }
    case "end":
      await ref.update({ endedAt: Timestamp.fromDate(now), until: Timestamp.fromDate(now < p.until ? now : p.until) });
      await signOut();
      return { until: now.toISOString() };
    case "newDevice":
      await ref.update({ device: null });
      await signOut();
      return { until: p.until.toISOString() };
    default:
      throw new PassError("invalid-argument", "action must be extend, end or newDevice");
  }
}

/** Daily: delete the sample data of passes that ended PASS_KEEP_DAYS ago (the pass's record stays). */
export async function sweepPasses(db: Firestore, now = new Date()) {
  const cutoff = new Date(now.getTime() - PASS_KEEP_DAYS * 86_400_000);
  const old = await db.collection("demoPasses").where("until", "<", Timestamp.fromDate(cutoff)).get();
  let deleted = 0;
  for (const d of old.docs) {
    const s = d.get("sandbox") as { agencyId?: string; deletedAt?: string } | undefined;
    if (!s?.agencyId || s.deletedAt || !s.agencyId.startsWith("pass-")) continue;
    await db.recursiveDelete(db.doc(`agencies/${s.agencyId}`));
    await d.ref.update({ "sandbox.deletedAt": now.toISOString() });
    deleted++;
  }
  return { deleted };
}
