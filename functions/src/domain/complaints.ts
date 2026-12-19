// Complaints from tenants that are not repairs: noise, neighbours, security,
// rubbish, water or power cuts, bills, staff. The pure rules live here so they
// can be tested; complaints.ts reads and writes Firestore.

export class ComplaintError extends Error {}

/** What a complaint is about, with the words a tenant sees. */
export const COMPLAINT_CATEGORIES = {
  noise: "Noise",
  neighbour: "A neighbour",
  security: "Security or safety",
  cleanliness: "Cleanliness or rubbish",
  services: "Water, power or other services",
  common_areas: "Parking, gate or shared spaces",
  billing: "My bills or payments",
  staff: "The caretaker or office staff",
  other: "Something else",
} as const;
export type ComplaintCategory = keyof typeof COMPLAINT_CATEGORIES;

/**
 * Complaints that only the office ever sees. A complaint about the caretaker
 * must not go to the caretaker, and bills are the office's job.
 */
export const OFFICE_ONLY: readonly ComplaintCategory[] = ["billing", "staff"];

/**
 * Sent → being looked into → the office says it is sorted → closed.
 * "resolved" waits for the tenant: they confirm (closed) or say it is not (open again).
 */
export const COMPLAINT_STATUSES = ["open", "in_review", "resolved", "closed"] as const;
export type ComplaintStatus = typeof COMPLAINT_STATUSES[number];

export const MAX_TITLE = 120;
export const MAX_TEXT = 2000;
export const MAX_PHOTOS = 3;

export interface NewComplaint { category: ComplaintCategory; title: string; details: string; officeOnly: boolean; photoPaths: string[] }

/** Checks and tidies what the tenant sent. */
export function checkNewComplaint(
  input: { category?: unknown; title?: unknown; details?: unknown; officeOnly?: unknown; photoPaths?: unknown },
  agencyId: string, uid: string,
): NewComplaint {
  const category = String(input.category ?? "") as ComplaintCategory;
  if (!(category in COMPLAINT_CATEGORIES)) throw new ComplaintError("Choose what the complaint is about");
  const title = String(input.title ?? "").trim().replace(/\s+/g, " ").slice(0, MAX_TITLE);
  if (title.length < 3) throw new ComplaintError("Say in a few words what the problem is");
  const details = String(input.details ?? "").trim().slice(0, MAX_TEXT);
  const photos = Array.isArray(input.photoPaths) ? input.photoPaths.map(String) : [];
  if (photos.length > MAX_PHOTOS) throw new ComplaintError(`Up to ${MAX_PHOTOS} photos`);
  // Photos must be ones this tenant uploaded for this agency (see storage.rules).
  if (photos.some((p) => !p.startsWith(`complaints/${agencyId}/${uid}/`) || p.includes(".."))) throw new ComplaintError("Photo path not allowed");
  return { category, title, details, officeOnly: OFFICE_ONLY.includes(category) || input.officeOnly === true, photoPaths: photos };
}

/** A short number to quote on the phone: C-2612-4F7Q (year, month, then part of the id). */
export function complaintRef(id: string, nowIso: string): string {
  const ym = nowIso.slice(2, 4) + nowIso.slice(5, 7);
  return `C-${ym}-${id.replace(/[^A-Za-z0-9]/g, "").slice(0, 4).toUpperCase()}`;
}

export type Actor = "tenant" | "office" | "caretaker";
export const actorOf = (role: string): Actor =>
  role === "tenant" ? "tenant" : role === "caretaker" ? "caretaker" : "office";

/** What the office or caretaker may do to a complaint in a given status. */
export function staffMove(from: ComplaintStatus, to: string, actor: Actor): ComplaintStatus | null {
  if (!COMPLAINT_STATUSES.includes(to as ComplaintStatus)) throw new ComplaintError("Unknown status");
  const t = to as ComplaintStatus;
  if (actor === "tenant") throw new ComplaintError("Not allowed");
  // Caretakers can take one up and say it is sorted; only the office closes without the tenant.
  if (actor === "caretaker" && t === "closed") throw new ComplaintError("Only the office can close a complaint");
  if (from === "closed" && actor !== "office") throw new ComplaintError("This complaint is closed");
  return from === t ? null : t;
}

/** The tenant's answer: add a message, confirm it is sorted, or say it is not. */
export function tenantMove(from: ComplaintStatus, action: string): ComplaintStatus | null {
  switch (action) {
    case "reply":
      if (from === "closed") throw new ComplaintError("This complaint is closed. Send a new one if the problem is back.");
      return null;
    case "confirm":
      if (from !== "resolved") throw new ComplaintError("The office has not marked this as sorted yet");
      return "closed";
    case "reopen":
      if (from !== "resolved" && from !== "closed") throw new ComplaintError("This complaint is still open");
      return "open";
    case "withdraw":
      if (from === "closed") throw new ComplaintError("This complaint is already closed");
      return "closed";
    default:
      throw new ComplaintError("Unknown action");
  }
}

export interface ThreadItem {
  at: string; by: string; actor: Actor; name: string | null;
  text: string | null; status: ComplaintStatus | null;
  /** The tenant's own steps: reply, confirm (it is sorted), reopen, withdraw. */
  action?: string;
}

/** Days from sent to the office's first answer, for the office list. */
export function waitingDays(createdAt: string, now: Date): number {
  return Math.max(0, Math.floor((now.getTime() - Date.parse(createdAt)) / 86_400_000));
}
