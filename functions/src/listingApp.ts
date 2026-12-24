/**
 * The agency's Realtor Platform: connecting it, advertising vacant units on it, and
 * keeping the two in step.
 *
 * - agencies/{a}/private/listingApp holds the address and key; no client can read it.
 *   The agency doc's `listingApp` says only that there is a connection, and its areas.
 * - Realtor Platform keeps the listing; the unit keeps what was sent (`listing`), and
 *   what staff chose for the advert (`advert`: kind of home, text, photos). The
 *   building keeps its area and map pin (`advertPlace`), so they are asked once.
 * - A change to the unit or building goes across at once; the hourly job sends what
 *   could not be sent then, and reads back what happened there (approved, sent back,
 *   closed).
 */
import type { Bucket } from "@google-cloud/storage";
import { DocumentReference, DocumentSnapshot, FieldValue, Firestore } from "firebase-admin/firestore";
import {
  AdvertDetails, AdvertError, advertHash, advertPhotoPaths, AppListing, Connection, guessKind, HomeKind, homeKind, parseConnectionCode, parsePin, photoIdOf, Pin, toAppListing,
} from "./domain/advert";
import { listable } from "./domain/vacancy";
import { ListingAppError, ListingSink, mockListingApp, takeDown } from "./listings";

export const PROVIDER = "realtor-platform";
const APP = "Realtor Platform";
/** A listing there runs out after 30 days unless confirmed; sending the unit again confirms it is still vacant. */
const RESEND_DAYS = 24;

interface AppState { status: string; url: string | null; editPending: boolean; reason: string | null }
interface Info { agencyName: string; autoPublish: boolean; areas: { slug: string; name: string; county: string }[] }
interface Photo { path: string; id: string }
interface Advert { kind: HomeKind; description: string; photos: Photo[] }

const agencyRef = (db: Firestore, agencyId: string) => db.collection("agencies").doc(agencyId);
const secretRef = (db: Firestore, agencyId: string) => agencyRef(db, agencyId).collection("private").doc("listingApp");
/** What Realtor Platform knows a unit by: private between the two systems. */
const refOf = (agencyId: string, unitId: string) => `${agencyId}/${unitId}`;

// ---------------------------------------------------------------- talking to it

async function send<T>(c: Connection, init: { query?: string; body: string | Buffer; type: string; timeoutMs?: number }): Promise<T> {
  let r: Response;
  try {
    r = await fetch(c.url + (init.query ?? ""), {
      method: "POST", redirect: "error", signal: AbortSignal.timeout(init.timeoutMs ?? 30_000),
      headers: { authorization: `Bearer ${c.key}`, "content-type": init.type }, body: init.body as BodyInit,
    });
  } catch {
    throw new ListingAppError(`${APP} did not answer. Try again in a few minutes.`, "unreachable");
  }
  const j = (await r.json().catch(() => null)) as (T & { error?: { message?: string } }) | null;
  if (r.ok && j) return j;
  if (r.status === 401) throw new ListingAppError(`${APP} no longer accepts this connection. Make a new code there and connect again.`, "disconnected");
  if (r.status >= 500 || r.status === 429 || !j?.error) throw new ListingAppError(`${APP} did not answer. Try again in a few minutes.`, "unreachable");
  throw new ListingAppError(`${APP}: ${String(j.error.message).slice(0, 300)}`, "refused");
}
const call = <T>(c: Connection, body: object) => send<T>(c, { body: JSON.stringify(body), type: "application/json" });

export async function connectionOf(db: Firestore, agencyId: string): Promise<Connection | null> {
  const s = await secretRef(db, agencyId).get();
  return s.exists ? { url: s.get("url"), key: s.get("key") } : null;
}

/** Withdrawals go the same way for every caller; publishing needs the unit's advert, so it is [publishAdvert]. */
export const realtorPlatform = (db: Firestore, bucket: () => Bucket, c: Connection): ListingSink => ({
  name: PROVIDER,
  async publish(agencyId, l) { return publishAdvert(db, bucket, c, agencyId, l.unitId); },
  async withdraw(agencyId, unitId, reason) { await call(c, { action: "withdraw", ref: refOf(agencyId, unitId), reason }); },
});

// ---------------------------------------------------------------- connecting

export async function connect(db: Firestore, agencyId: string, code: unknown, by: string, opts: { hosts?: string[]; local?: boolean }, now = new Date()) {
  const c = parseConnectionCode(code, opts);
  const info = await call<Info>(c, { action: "info" });
  const a = agencyRef(db, agencyId);
  await secretRef(db, agencyId).set({ ...c, savedAt: now.toISOString(), savedBy: by });
  await a.update({
    listingApp: { provider: PROVIDER, name: APP, agencyName: info.agencyName, autoPublish: info.autoPublish, areas: info.areas, connectedAt: now.toISOString(), connectedBy: by, problem: null },
  });
  // Adverts on the demo's pretend listing app would read as if they were on the real one.
  for (const u of (await a.collection("units").where("listing.provider", "==", "mock").get()).docs) {
    if (u.get("listing.live") === true) await takeDown(mockListingApp(db), agencyId, u.ref, "off-market", `${APP} connected`, now);
  }
  return { agencyName: info.agencyName, autoPublish: info.autoPublish };
}

/** Takes every advert down, then forgets the key. If the other side has ended the connection already, they stay up there. */
export async function disconnect(db: Firestore, bucket: () => Bucket, agencyId: string, now = new Date()): Promise<{ takenDown: number; left: number }> {
  const c = await connectionOf(db, agencyId);
  const a = agencyRef(db, agencyId);
  let takenDown = 0, left = 0;
  if (c) {
    const sink = realtorPlatform(db, bucket, c);
    const live = (await a.collection("units").where("listing.live", "==", true).get()).docs.filter((u) => u.get("listing.provider") === PROVIDER);
    for (const u of live) {
      try {
        await sink.withdraw(agencyId, u.id, "off-market");
        takenDown++;
      } catch (e) {
        if (!(e instanceof ListingAppError) || e.kind === "unreachable") throw e;
        left++;
      }
      await u.ref.update({ "listing.live": false, "listing.withdrawnAt": now.toISOString(), "listing.withdrawnReason": `${APP} disconnected`, "listing.takeDownDue": null });
    }
  }
  await secretRef(db, agencyId).delete();
  await a.update({ listingApp: FieldValue.delete() });
  return { takenDown, left };
}

// ---------------------------------------------------------------- one unit's advert

const placeOf = (p: DocumentSnapshot) => (p.get("advertPlace") ?? {}) as { area?: string; pin?: Pin | null };
const advertOf = (u: DocumentSnapshot): Advert => {
  const a = (u.get("advert") ?? {}) as Partial<Advert>;
  // Only this unit's own files ever leave: checked again here, whatever the document says.
  const own = `unitPhotos/${u.ref.parent.parent!.id}/${u.id}/`;
  return {
    kind: a.kind ?? guessKind(u.get("unitType"), u.get("use") ?? "unknown"), description: a.description ?? "",
    photos: (a.photos ?? []).filter((p) => p.path.startsWith(own) && !p.path.includes("..")),
  };
};

/** What the Advertise form opens with: what was chosen last time, else a guess from the unit. */
export async function advertForm(db: Firestore, agencyId: string, unitId: string) {
  const u = await agencyRef(db, agencyId).collection("units").doc(unitId).get();
  if (!u.exists) throw new AdvertError(`No unit ${unitId}`);
  const p = await agencyRef(db, agencyId).collection("properties").doc(String(u.get("propertyId"))).get();
  const { kind, description, photos } = advertOf(u);
  const place = placeOf(p);
  return {
    ...kind, description, photos: photos.map((x) => x.path), area: place.area ?? null,
    pin: place.pin ? `${place.pin.lat}, ${place.pin.lng}` : "", propertyName: u.get("propertyName") ?? "", location: p.get("location") ?? null,
  };
}

/** Keeps what staff typed on the Advertise form: the home on the unit, the place on the building. */
export async function saveAdvert(db: Firestore, bucket: Bucket, agencyId: string, unitId: string, raw: Record<string, unknown>, by: string, now = new Date()): Promise<void> {
  const a = agencyRef(db, agencyId);
  const uref = a.collection("units").doc(unitId);
  const u = await uref.get();
  if (!u.exists) throw new AdvertError(`No unit ${unitId}`);
  const kind = homeKind(raw);
  const area = String(raw.area ?? "");
  const areas = ((await a.get()).get("listingApp.areas") ?? []) as { slug: string }[];
  if (!areas.some((x) => x.slug === area)) throw new AdvertError("Choose the area the building is in");
  const pin = parsePin(raw.pin);
  const known = new Map(advertOf(u).photos.map((p) => [p.path, p.id]));
  const photos: Photo[] = [];
  for (const path of advertPhotoPaths(raw.photos, agencyId, unitId)) {
    const id = known.get(path) ?? photoIdOf((await bucket.file(path).download().catch(() => { throw new AdvertError("One of the photos did not upload. Add it again."); }))[0]);
    if (!photos.some((p) => p.id === id)) photos.push({ path, id });
  }
  const batch = db.batch();
  batch.update(uref, { advert: { kind, description: String(raw.description ?? "").trim().slice(0, 2800), photos, savedAt: now.toISOString(), savedBy: by } });
  batch.update(a.collection("properties").doc(String(u.get("propertyId"))), { advertPlace: { area, pin } });
  await batch.commit();
}

async function build(db: Firestore, agencyId: string, u: DocumentSnapshot): Promise<{ listing: AppListing; advert: Advert; hash: string }> {
  const p = await agencyRef(db, agencyId).collection("properties").doc(String(u.get("propertyId"))).get();
  const advert = advertOf(u);
  const place = placeOf(p);
  const details: AdvertDetails = { kind: advert.kind, description: advert.description, area: place.area ?? "", pin: place.pin ?? null };
  const listing = toAppListing({
    propertyName: u.get("propertyName") ?? "", floor: u.get("floor") ?? null, baseRentCents: u.get("baseRentCents") ?? 0, depositCents: u.get("depositCents") ?? null,
    charges: u.get("charges") ?? [], status: u.get("status"), moveOutDate: u.get("moveOutDate") ?? null,
  }, details);
  return { listing, advert, hash: advertHash(listing, advert.photos.map((x) => x.id)) };
}

/** Sends the unit as it is now, with any photo Realtor Platform does not have yet. Returns what to keep on `listing`. */
async function publishAdvert(db: Firestore, bucket: () => Bucket, c: Connection, agencyId: string, unitId: string, now = new Date()) {
  const u = await agencyRef(db, agencyId).collection("units").doc(unitId).get();
  if (!listable(u.get("status"))) throw new AdvertError(`${unitId} is not vacant any more`);
  const { listing, advert, hash } = await build(db, agencyId, u);
  const ref = refOf(agencyId, unitId);
  const publish = () => call<AppState & { listingId: string; needPhotos: string[] }>(c, { action: "publish", ref, listing, photos: advert.photos.map((x) => x.id) });
  let r = await publish();
  let photoProblem: string | null = null;
  let sent = 0;
  for (const id of r.needPhotos) {
    const p = advert.photos.find((x) => x.id === id)!;
    try {
      const [bytes] = await bucket().file(p.path).download();
      await send(c, { query: `?action=photo&ref=${encodeURIComponent(ref)}`, body: bytes, type: "application/octet-stream", timeoutMs: 90_000 });
      sent++;
    } catch (e) {
      // The advert is up; only this photo is missing. Said on the unit, and tried again with the next send.
      photoProblem = e instanceof ListingAppError ? e.message : "A photo could not be read";
    }
  }
  // They arrive after the ones already there: sending the unit again puts them in order.
  if (sent) r = await publish();
  return {
    externalId: r.listingId, sentHash: hash, sentAt: now.toISOString(), photoProblem, problem: null, takeDownDue: null,
    app: { status: r.status, url: r.url, editPending: r.editPending, reason: r.reason },
  };
}

// ---------------------------------------------------------------- keeping in step

/** Sends one advertised unit again if anything about it changed. A failure is kept on the unit, never thrown. */
async function resend(db: Firestore, bucket: () => Bucket, c: Connection, agencyId: string, u: DocumentSnapshot, force = false): Promise<"same" | "sent" | "failed"> {
  try {
    if (!force && (await build(db, agencyId, u)).hash === u.get("listing.sentHash")) return "same";
    const kept = await publishAdvert(db, bucket, c, agencyId, u.id);
    // Let or taken down while this was on its way: down again there too.
    const still = await u.ref.get();
    if (still.get("listing.live") !== true || !listable(still.get("status"))) {
      await takeDown(realtorPlatform(db, bucket, c), agencyId, u.ref, still.get("status") === "occupied" ? "let" : "off-market", still.get("listing.withdrawnReason") ?? "no longer vacant");
      return "same";
    }
    await u.ref.update(Object.fromEntries(Object.entries(kept).map(([k, v]) => [`listing.${k}`, v])));
    return "sent";
  } catch (e) {
    if (!(e instanceof ListingAppError || e instanceof AdvertError)) throw e;
    if (u.get("listing.problem") !== e.message) await u.ref.update({ "listing.problem": e.message });
    if (e instanceof ListingAppError && e.kind === "disconnected") throw e;
    return "failed";
  }
}

/** After an edit to a unit, or to a building (all its advertised units): the advert follows. Never fails the edit. */
export async function syncAfterEdit(db: Firestore, bucket: () => Bucket, agencyId: string, what: { unitId: string } | { propertyId: string }): Promise<void> {
  const units = agencyRef(db, agencyId).collection("units");
  const docs: DocumentSnapshot[] = "unitId" in what ? [await units.doc(what.unitId).get()] : (await units.where("propertyId", "==", what.propertyId).get()).docs;
  const live = docs.filter((u) => u.get("listing.live") === true && u.get("listing.provider") === PROVIDER && !u.get("listing.takeDownDue") && listable(u.get("status")));
  if (!live.length) return;
  const c = await connectionOf(db, agencyId);
  if (!c) return;
  try {
    for (const u of live) await resend(db, bucket, c, agencyId, u);
  } catch (e) {
    if (!(e instanceof ListingAppError)) throw e;
    await noteProblem(agencyRef(db, agencyId), e.message);
  }
}

const noteProblem = (a: DocumentReference, problem: string | null) => a.update({ "listingApp.problem": problem });

/**
 * One agency's hourly round: take-downs that did not get through, what happened to each
 * advert over there, and anything not sent yet.
 */
export async function syncAgency(db: Firestore, bucket: () => Bucket, agencyId: string, now = new Date()) {
  const out = { takenDown: 0, sent: 0, closedThere: 0, failed: 0 };
  const c = await connectionOf(db, agencyId);
  if (!c) return out;
  const a = agencyRef(db, agencyId);
  try {
    const info = await call<Info>(c, { action: "info" });
    await a.update({ "listingApp.areas": info.areas, "listingApp.autoPublish": info.autoPublish, "listingApp.agencyName": info.agencyName, "listingApp.problem": null });
    const sink = realtorPlatform(db, bucket, c);
    const live = (await a.collection("units").where("listing.live", "==", true).get()).docs.filter((u) => u.get("listing.provider") === PROVIDER);
    const up: DocumentSnapshot[] = [];
    for (const u of live) {
      const due = u.get("listing.takeDownDue") as { reason: "let" | "off-market"; why: string } | null;
      // Also a unit let or taken off the market in a way that never reached the listing.
      if (!due && listable(u.get("status"))) { up.push(u); continue; }
      (await takeDown(sink, agencyId, u.ref, due?.reason ?? (u.get("status") === "occupied" ? "let" : "off-market"), due?.why ?? `status ${u.get("status")}`, now)) ? out.takenDown++ : out.failed++;
    }
    for (let i = 0; i < up.length; i += 200) {
      const part = up.slice(i, i + 200);
      const states = await call<Record<string, AppState>>(c, { action: "status", refs: part.map((u) => refOf(agencyId, u.id)) });
      for (const u of part) {
        const s = states[refOf(agencyId, u.id)];
        if (!s) continue;
        // Closed or sent back by someone there: that is their decision, so it is shown, not undone.
        if (["let", "sold", "missing", "draft"].includes(s.status)) {
          await u.ref.update({
            "listing.live": false, "listing.app": s, "listing.withdrawnAt": now.toISOString(),
            "listing.withdrawnReason": s.status === "draft" ? `sent back on ${APP}` : `closed on ${APP}`,
          });
          out.closedThere++;
          continue;
        }
        const was = u.get("listing.app") as AppState | undefined;
        if (JSON.stringify([was?.status, was?.url, was?.editPending]) !== JSON.stringify([s.status, s.url, s.editPending])) await u.ref.update({ "listing.app": s });
        const old = now.getTime() - Date.parse(u.get("listing.sentAt") ?? 0) > RESEND_DAYS * 86_400_000;
        const r = await resend(db, bucket, c, agencyId, u, s.status === "expired" || old);
        if (r === "sent") out.sent++;
        if (r === "failed") out.failed++;
      }
    }
  } catch (e) {
    if (!(e instanceof ListingAppError)) throw e;
    out.failed++;
    await noteProblem(a, e.message);
  }
  return out;
}

export async function syncAllAgencies(db: Firestore, bucket: () => Bucket, onError: (agencyId: string, e: unknown) => void) {
  const out: Record<string, unknown> = {};
  for (const a of (await db.collection("agencies").where("listingApp.provider", "==", PROVIDER).get()).docs) {
    try { out[a.id] = await syncAgency(db, bucket, a.id); } catch (e) { onError(a.id, e); }
  }
  return out;
}
