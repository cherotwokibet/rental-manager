// A vacant unit as the agency's Realtor Platform wants it, and the code that connects
// the two. Pure logic, no Firestore and no network. The sending is in ../listingApp.ts.
import { createHash } from "node:crypto";
import type { LeaseCharge } from "./charges";
import type { Cents, UnitStatus, UnitUse } from "./types";

export class AdvertError extends Error {}

// ---- the connection code --------------------------------------------------------

export interface Connection { url: string; key: string }

/** Where a code may point: Google's function addresses, over https. More hosts by LISTING_APP_HOSTS. */
export function allowedUrl(url: string, opts: { hosts?: string[]; local?: boolean } = {}): boolean {
  let u: URL;
  try { u = new URL(url); } catch { return false; }
  if (opts.local && u.protocol === "http:" && u.hostname === "127.0.0.1") return true;
  if (u.protocol !== "https:" || u.port || u.username || u.password) return false;
  return /\.(cloudfunctions\.net|run\.app)$/.test(u.hostname) || (opts.hosts ?? []).includes(u.hostname);
}

/** The code the owner copies from Realtor Platform (Users, Rental system). */
export function parseConnectionCode(raw: unknown, opts: { hosts?: string[]; local?: boolean } = {}): Connection {
  const bad = () => new AdvertError("That is not a connection code. Copy the whole code from Realtor Platform: Users, then Rental system.");
  const m = /^rpc1\.([A-Za-z0-9_-]{20,2000})$/.exec(String(raw ?? "").replace(/\s+/g, ""));
  if (!m) throw bad();
  let c: { u?: unknown; k?: unknown };
  try { c = JSON.parse(Buffer.from(m[1], "base64url").toString("utf8")); } catch { throw bad(); }
  if (typeof c?.u !== "string" || typeof c.k !== "string" || !/^[\w.-]{20,200}$/.test(c.k) || !allowedUrl(c.u, opts)) throw bad();
  return { url: c.u, key: c.k };
}

// ---- what kind of home it is ----------------------------------------------------

export const HOME_TYPES = {
  bedsitter: "Bedsitter", "single-room": "Single room", studio: "Studio", apartment: "Apartment", maisonette: "Maisonette",
  townhouse: "Townhouse", bungalow: "Bungalow", villa: "Villa", mansion: "Mansion", penthouse: "Penthouse", hostel: "Hostel", commercial: "Shop or office",
} as const;
export type HomeType = keyof typeof HOME_TYPES;
export const COMMERCIAL_USES = { shop: "Shop", office: "Office", warehouse: "Warehouse", showroom: "Showroom", industrial: "Industrial space", building: "Whole building", other: "Commercial space" } as const;
export type CommercialUse = keyof typeof COMMERCIAL_USES;

export interface HomeKind { type: HomeType; commercialUse: CommercialUse | null; beds: number; baths: number }

const WORDS: Record<string, number> = { one: 1, two: 2, three: 3, four: 4, five: 5, six: 6 };
/** Homes whose one room is the bedroom: portals count them as 0 bedrooms. */
const ONE_ROOM: HomeType[] = ["bedsitter", "single-room", "studio"];

/** A first guess from the unit type staff typed ("2 bedroom", "Bedsitter", "Shop"); the form lets them correct it. */
export function guessKind(unitType: string | null | undefined, use: UnitUse): HomeKind {
  const s = String(unitType ?? "").toLowerCase();
  const kind = (type: HomeType, beds = 0, baths = 1): HomeKind => ({ type, commercialUse: null, beds, baths });
  const com = (commercialUse: CommercialUse): HomeKind => ({ type: "commercial", commercialUse, beds: 0, baths: 0 });
  if (/ware ?house|godown/.test(s)) return com("warehouse");
  if (/show ?room/.test(s)) return com("showroom");
  if (/office/.test(s)) return com("office");
  if (/shop|stall|kiosk|retail/.test(s)) return com("shop");
  if (use === "commercial") return com("shop");
  if (/bed ?-?sit/.test(s)) return kind("bedsitter");
  if (/single/.test(s)) return kind("single-room");
  if (/studio/.test(s)) return kind("studio");
  const n = /(\d+)\s*-?\s*(?:bed|bdr|br\b)/.exec(s)?.[1] ?? WORDS[/\b(one|two|three|four|five|six)\b/.exec(s)?.[1] ?? ""];
  const beds = Math.min(Number(n ?? 1), 20);
  const house = (["maisonette", "bungalow", "villa", "mansion", "penthouse", "hostel"] as const).find((t) => s.includes(t)) ?? (/town ?house/.test(s) ? "townhouse" : "apartment");
  return kind(house, beds);
}

/** The kind of home as staff set it on the form. */
export function homeKind(raw: unknown): HomeKind {
  const r = (raw ?? {}) as Record<string, unknown>;
  const type = String(r.type ?? "") as HomeType;
  if (!Object.hasOwn(HOME_TYPES, type)) throw new AdvertError("Choose what kind of home it is");
  if (type === "commercial") {
    const c = String(r.commercialUse ?? "other") as CommercialUse;
    if (!Object.hasOwn(COMMERCIAL_USES, c)) throw new AdvertError("Choose shop, office or another use");
    return { type, commercialUse: c, beds: 0, baths: 0 };
  }
  const n = (v: unknown, what: string) => {
    const x = Number(v);
    if (!Number.isInteger(x) || x < 0 || x > 20) throw new AdvertError(`${what} should be a number from 0 to 20`);
    return x;
  };
  return { type, commercialUse: null, beds: ONE_ROOM.includes(type) ? 0 : n(r.beds, "Bedrooms"), baths: n(r.baths, "Bathrooms") };
}

export function advertTitle(k: HomeKind, propertyName: string): string {
  const what = k.type === "commercial" ? COMMERCIAL_USES[k.commercialUse ?? "other"]
    : ONE_ROOM.includes(k.type) || !k.beds ? HOME_TYPES[k.type] : `${k.beds} bedroom ${HOME_TYPES[k.type].toLowerCase()}`;
  return `${what} at ${propertyName}`.slice(0, 120);
}

// ---- where it is ----------------------------------------------------------------

export interface Pin { lat: number; lng: number }

/** "-1.2921, 36.7856" as Google Maps copies it, or a full Maps link with the place in it. Blank: no pin. */
export function parsePin(raw: unknown): Pin | null {
  if (raw && typeof raw === "object") raw = `${(raw as Pin).lat}, ${(raw as Pin).lng}`;
  const s = String(raw ?? "").trim();
  if (!s) return null;
  const m = /!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)/.exec(s) ?? /(-?\d{1,3}\.\d+)\s*(?:,|%2C)\s*\+?(-?\d{1,3}\.\d+)/i.exec(s);
  if (!m) throw new AdvertError("The map pin should look like -1.2921, 36.7856. In Google Maps, press and hold the building, then copy the numbers.");
  const [lat, lng] = [Number(m[1]), Number(m[2])];
  if (lat < -5 || lat > 5.6 || lng < 33.5 || lng > 42) throw new AdvertError("That map pin is outside Kenya. Check the numbers are the right way round.");
  return { lat, lng };
}

// ---- the listing ----------------------------------------------------------------

/** Only these fields are ever read off a unit for an advert: nothing about a tenant, a balance or the landlord. */
export interface AdvertUnit {
  propertyName: string; floor: string | null; baseRentCents: Cents; depositCents: Cents | null;
  charges: LeaseCharge[]; status: UnitStatus; moveOutDate: string | null;
}
export interface AdvertDetails { kind: HomeKind; description: string; area: string; pin: Pin | null }

export interface AppListing {
  title: string; type: HomeType; commercialUse?: CommercialUse; beds: number; baths: number;
  priceKES: number; depositMonths: number; serviceChargeKES?: number;
  extraCharges: { name: string; amountKES: number; per: "month" }[];
  area: string; estate: string; pin?: Pin; description?: string;
}

const kes = (c: Cents) => Math.round(c / 100);
const day = (iso: string) => new Date(`${iso}T00:00:00Z`).toLocaleDateString("en-GB", { day: "numeric", month: "long", year: "numeric", timeZone: "UTC" });

export function toAppListing(u: AdvertUnit, d: AdvertDetails): AppListing {
  if (!(u.baseRentCents > 0)) throw new AdvertError("Set the unit's monthly rent first");
  if (!d.area) throw new AdvertError("Choose the area the building is in");
  const service = u.charges.find((c) => c.kind === "service");
  const others = u.charges.filter((c) => c.kind !== "service" && c.amountCents > 0).slice(0, 10);
  // Realtor Platform has no "available from" field, so a unit still lived in says so in its text.
  const from = u.status === "notice" && u.moveOutDate ? `Available from ${day(u.moveOutDate)}.` : "";
  const description = [d.description.trim(), from].filter(Boolean).join("\n\n");
  return {
    title: advertTitle(d.kind, u.propertyName), type: d.kind.type,
    ...(d.kind.commercialUse ? { commercialUse: d.kind.commercialUse } : {}),
    beds: d.kind.beds, baths: d.kind.baths, priceKES: kes(u.baseRentCents),
    depositMonths: u.depositCents == null ? 1 : Math.min(12, Math.round(u.depositCents / u.baseRentCents)),
    ...(service && service.amountCents > 0 ? { serviceChargeKES: kes(service.amountCents) } : {}),
    extraCharges: others.map((c) => ({ name: (c.name ?? c.kind).slice(0, 40), amountKES: kes(c.amountCents), per: "month" as const })),
    area: d.area, estate: u.propertyName.slice(0, 80),
    ...(d.pin ? { pin: { lat: d.pin.lat, lng: d.pin.lng } } : {}),
    ...(description ? { description } : {}),
  };
}

/** Changes when anything sent changes, so an update goes only when there is one. */
export const advertHash = (l: AppListing, photos: string[]) =>
  createHash("sha256").update(JSON.stringify([l, photos])).digest("hex").slice(0, 32);

/** Realtor Platform's id for a photo: from its bytes. */
export const photoIdOf = (bytes: Buffer) => createHash("sha256").update(bytes).digest("hex").slice(0, 16);

export const MAX_ADVERT_PHOTOS = 12;

/** Photos uploaded for this unit and no other: paths come from the app, so they are checked. */
export function advertPhotoPaths(raw: unknown, agencyId: string, unitId: string): string[] {
  const list = Array.isArray(raw) ? raw.map(String) : [];
  if (list.length > MAX_ADVERT_PHOTOS) throw new AdvertError(`At most ${MAX_ADVERT_PHOTOS} photos`);
  const prefix = `unitPhotos/${agencyId}/${unitId}/`;
  if (list.some((p) => !p.startsWith(prefix) || !/^[\w.-]+$/.test(p.slice(prefix.length)))) throw new AdvertError("One of the photos is not this unit's");
  return [...new Set(list)];
}
