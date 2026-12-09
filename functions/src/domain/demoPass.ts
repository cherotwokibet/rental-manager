/**
 * Personal demo passes: pure rules (no Firestore), so they can be unit tested.
 * A pass is a link for one prospect: it opens on the first device that uses
 * it, lasts a set time, and runs on its own copy of the sample data.
 */

/** How long a pass may run, in hours: 1, 5 or 10 hours, or 1, 2, 3 or 7 days. */
export const PASS_HOURS = [1, 5, 10, 24, 48, 72, 168] as const;
export const PASS_HOURS_DEFAULT = 48;
/** Days a pass's sample data is kept after it ends, then deleted. */
export const PASS_KEEP_DAYS = 7;
/** Passes running at once, so a leaked owner login cannot fill the database. */
export const MAX_ACTIVE_PASSES = 25;

export type PassView = "office" | "tenant" | "caretaker";
export const PASS_VIEWS: readonly PassView[] = ["office", "tenant", "caretaker"];

const ABC = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789";

/** A pass's link code: 12 letters and digits (about 70 bits), hard to guess. */
export function newPassCode(bytes: Uint8Array): string {
  if (bytes.length < 12) throw new Error("need 12 random bytes");
  return [...bytes.slice(0, 12)].map((b) => ABC[b % ABC.length]).join("");
}

export const isPassCode = (s: unknown): s is string => typeof s === "string" && /^[A-Za-z0-9]{8,32}$/.test(s);
export const isDeviceId = (s: unknown): s is string => typeof s === "string" && /^[A-Za-z0-9_-]{16,64}$/.test(s);
/** The pass's own copy of the sample data. */
export const sandboxAgencyId = (code: string) => `pass-${code}`;

export interface PassState {
  until: Date;
  endedAt?: Date | null;
  device?: string | null;
}

export type OpenResult = { ok: true; bindDevice: boolean } | { ok: false; code: "ended" | "other-device"; message: string };

/** Whether a device may open a pass now; the first device to open it keeps it. */
export function canOpen(p: PassState, device: string, now: Date): OpenResult {
  if (p.endedAt || p.until.getTime() <= now.getTime()) return { ok: false, code: "ended", message: "This demo has ended. Ask for a new link if you would like more time." };
  if (p.device && p.device !== device) {
    return { ok: false, code: "other-device", message: "This demo link is already open on another phone or computer. It works on one device only; ask for it to be moved to this one." };
  }
  return { ok: true, bindDevice: !p.device };
}

/** A new end time: more hours from the current end (or from now, if that is later). */
export function extendUntil(was: Date, hours: number, now: Date): Date {
  if (!(PASS_HOURS as readonly number[]).includes(hours)) throw new Error(`hours must be one of ${PASS_HOURS.join(", ")}`);
  return new Date(Math.max(was.getTime(), now.getTime()) + hours * 3_600_000);
}

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
/** "8 Dec 2026, 17:28" in Nairobi time (UTC+3, no daylight saving). */
export function nairobiDateTime(d: Date): string {
  const n = new Date(d.getTime() + 3 * 3_600_000);
  const hh = String(n.getUTCHours()).padStart(2, "0"), mm = String(n.getUTCMinutes()).padStart(2, "0");
  return `${n.getUTCDate()} ${MONTHS[n.getUTCMonth()]} ${n.getUTCFullYear()}, ${hh}:${mm}`;
}

/** The words the owner sends a prospect with their link. */
export function passInvite(o: { name: string; product: string; link: string; until: Date }): string {
  const first = o.name.trim().split(/\s+/)[0] || o.name.trim();
  return `Hello ${first}, here is your personal demo of ${o.product}.\n\n${o.link}\n\n`
    + `Open it on the phone or computer you will use: it works on that one device, ends on ${nairobiDateTime(o.until)} `
    + `and uses sample data. Inside, "Tenant app" and "Caretaker app" show what tenants and caretakers see too. `
    + `Please keep the link to yourself.`;
}

/** The sample data's landlords get paybill numbers of their own, so M-Pesa tests never reach another copy. */
export function sandboxShortcode(rand: number): string {
  return String(700000 + Math.floor(rand * 299999));
}

/** "Paybill 600100" becomes "Paybill 7xxxxx" for every renamed paybill; other numbers stay. */
export function swapPaybills(text: string, renamed: Map<string, string>): string {
  return text.replace(/(Paybill )(\d{5,7})\b/g, (m, pre: string, n: string) => renamed.has(n) ? `${pre}${renamed.get(n)}` : m);
}

/**
 * A field value copied into the pass's agency: every `agencyId` equal to the
 * source becomes the pass's agency, anywhere in the document.
 */
export function rewriteAgency(v: unknown, from: string, to: string, key?: string): unknown {
  if (key === "agencyId" && v === from) return to;
  if (Array.isArray(v)) return v.map((x) => rewriteAgency(x, from, to));
  if (v && typeof v === "object" && Object.getPrototypeOf(v) === Object.prototype) {
    return Object.fromEntries(Object.entries(v as Record<string, unknown>).map(([k, x]) => [k, rewriteAgency(x, from, to, k)]));
  }
  return v;
}
