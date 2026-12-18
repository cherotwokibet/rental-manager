// A small limit on how often one caller may ask "is this email on file?", so the
// answer helps a tenant who mistyped but does not let a stranger test a long list
// of emails. Counts live in Firestore under throttle/{hash of key}: server only
// (the rules give clients no access), keyed by a hash so no IP address is stored.
import { createHash } from "node:crypto";
import type { Firestore } from "firebase-admin/firestore";

export interface Window { start: number; count: number }

/** Pure: the window after one more try at `now`, and whether that try is allowed. */
export function nextWindow(prev: Window | undefined, now: number, limit: number, windowMs: number): { w: Window; allowed: boolean } {
  const w = !prev || now - prev.start >= windowMs ? { start: now, count: 0 } : { ...prev };
  w.count += 1;
  return { w, allowed: w.count <= limit };
}

/** Minutes until the window opens again (at least 1). */
export function minutesLeft(w: Window, now: number, windowMs: number): number {
  return Math.max(1, Math.ceil((w.start + windowMs - now) / 60000));
}

export const keyHash = (kind: string, key: string) => createHash("sha256").update(`${kind}:${key}`).digest("hex").slice(0, 40);

/** One more try for this key; false (with the wait in minutes) once over the limit. */
export async function takeTry(
  db: Firestore, kind: string, key: string, limit: number, windowMs: number, now = Date.now(),
): Promise<{ allowed: boolean; waitMinutes: number }> {
  const ref = db.collection("throttle").doc(keyHash(kind, key));
  return db.runTransaction(async (tx) => {
    const s = await tx.get(ref);
    const { w, allowed } = nextWindow(s.exists ? (s.data() as Window) : undefined, now, limit, windowMs);
    // expireAt lets a Firestore TTL policy clear old rows (optional).
    tx.set(ref, { ...w, kind, expireAt: new Date(w.start + windowMs * 2) });
    return { allowed, waitMinutes: minutesLeft(w, now, windowMs) };
  });
}

/** The caller's address as Google's front end passes it on. */
export function callerIp(raw: { ip?: string; headers?: Record<string, unknown> } | undefined): string {
  const fwd = raw?.headers?.["x-forwarded-for"];
  const first = (Array.isArray(fwd) ? fwd[0] : typeof fwd === "string" ? fwd : "").split(",")[0].trim();
  return first || raw?.ip || "unknown";
}
