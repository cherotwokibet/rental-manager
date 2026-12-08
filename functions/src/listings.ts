// Where vacancies are advertised. The real target is the agency's Realtor Platform
// listing app; until its API is connected, LISTINGS_ENV=mock stores listings in
// agencies/{a}/mockListingApp so the demo shows what would be published.
import type { Firestore } from "firebase-admin/firestore";
import type { Listing } from "./domain/vacancy";

export interface ListingSink {
  name: string;
  publish(agencyId: string, l: Listing): Promise<{ externalId: string }>;
  withdraw(agencyId: string, externalId: string): Promise<void>;
}

export const mockListingApp = (db: Firestore): ListingSink => ({
  name: "mock",
  async publish(agencyId, l) {
    const id = `MOCK-${l.unitId}`;
    await db.doc(`agencies/${agencyId}/mockListingApp/${id}`).set({ ...l, live: true, updatedAt: new Date().toISOString() });
    return { externalId: id };
  },
  async withdraw(agencyId, externalId) {
    await db.doc(`agencies/${agencyId}/mockListingApp/${externalId}`).set({ live: false, updatedAt: new Date().toISOString() }, { merge: true });
  },
});

export const NO_LISTING_APP: ListingSink = {
  name: "none",
  async publish() { throw new Error("No listing app connected (set LISTINGS_ENV=mock for demos)"); },
  async withdraw() { /* nothing published */ },
};
