// Where vacancies are advertised: the agency's Realtor Platform once it is connected
// (listingApp.ts); else, with LISTINGS_ENV=mock, agencies/{a}/mockListingApp, so the
// demo shows what would be published; else nowhere.
import type { DocumentReference, Firestore } from "firebase-admin/firestore";
import type { Listing } from "./domain/vacancy";

/** let: someone moved in. off-market: repairs, not for rent, a notice withdrawn, or taken down by hand. */
export type TakeDownReason = "let" | "off-market";

export interface ListingSink {
  name: string;
  /** What to keep on the unit's `listing` besides the listing itself. */
  publish(agencyId: string, l: Listing): Promise<{ externalId: string } & Record<string, unknown>>;
  withdraw(agencyId: string, unitId: string, reason: TakeDownReason): Promise<void>;
}

/** The app that would take the advert could not be reached, or would not have it. */
export class ListingAppError extends Error {
  constructor(message: string, readonly kind: "unreachable" | "disconnected" | "refused") { super(message); }
}

export const mockListingApp = (db: Firestore): ListingSink => ({
  name: "mock",
  async publish(agencyId, l) {
    const id = `MOCK-${l.unitId}`;
    await db.doc(`agencies/${agencyId}/mockListingApp/${id}`).set({ ...l, live: true, updatedAt: new Date().toISOString() });
    return { externalId: id };
  },
  async withdraw(agencyId, unitId) {
    await db.doc(`agencies/${agencyId}/mockListingApp/MOCK-${unitId}`).set({ live: false, updatedAt: new Date().toISOString() }, { merge: true });
  },
});

export const NO_LISTING_APP: ListingSink = {
  name: "none",
  async publish() { throw new ListingAppError("No listing app connected. Press Connect Realtor Platform first.", "refused"); },
  async withdraw() { /* nothing published */ },
};

/**
 * Takes a unit's advert down. If the listing app does not answer, the unit is marked
 * (listing.takeDownDue) and the hourly job tries again, so letting a unit never fails
 * because of it. Returns whether the advert is down now.
 */
export async function takeDown(sink: ListingSink, agencyId: string, uref: DocumentReference, reason: TakeDownReason, why: string, now = new Date()): Promise<boolean> {
  try {
    await sink.withdraw(agencyId, uref.id, reason);
  } catch (e) {
    if (!(e instanceof ListingAppError)) throw e;
    await uref.update({ "listing.takeDownDue": { reason, why, since: now.toISOString(), problem: e.message } });
    return false;
  }
  await uref.update({ "listing.live": false, "listing.withdrawnAt": now.toISOString(), "listing.withdrawnReason": why, "listing.takeDownDue": null });
  return true;
}
