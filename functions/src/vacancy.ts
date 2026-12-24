// Unit status changes and vacancy listings. Every change is kept in
// units/{u}/statusHistory, and a move-out ends the lease (its ledger stays, so
// a former tenant's arrears are still owed and can still be paid).
import { FieldValue, Firestore } from "firebase-admin/firestore";
import { canChange, endsListing, isMoveOut, listable, toListing } from "./domain/vacancy";
import { nairobiDate } from "./domain/reminders";
import type { UnitStatus } from "./domain/types";
import { ListingSink, takeDown } from "./listings";

export class StatusError extends Error {}

const DATE = /^\d{4}-\d{2}-\d{2}$/;

export async function changeUnitStatus(
  db: Firestore, sink: ListingSink, agencyId: string, unitId: string,
  input: { to: UnitStatus; moveOutDate?: string; note?: string; /** Water meter at move-out (checked already). */ waterM3?: number }, by: string, now = new Date(),
): Promise<{ from: UnitStatus; to: UnitStatus; leaseEnded: string | null }> {
  const a = db.collection("agencies").doc(agencyId);
  const uref = a.collection("units").doc(unitId);
  const result = await db.runTransaction(async (tx) => {
    const u = await tx.get(uref);
    if (!u.exists) throw new StatusError(`no unit ${unitId}`);
    const from = u.get("status") as UnitStatus;
    const to = input.to;
    if (!canChange(from, to)) throw new StatusError(`A unit cannot go from ${from} to ${to}`);
    const today = nairobiDate(now);
    const update: Record<string, unknown> = { status: to, statusChangedAt: now.toISOString() };
    let leaseEnded: string | null = null;

    if (to === "notice") {
      if (!DATE.test(String(input.moveOutDate))) throw new StatusError("A notice needs the move-out date (YYYY-MM-DD)");
      update.moveOutDate = input.moveOutDate;
    }
    if (from === "notice" && to === "occupied") update.moveOutDate = null;
    if (isMoveOut(from, to)) {
      leaseEnded = u.get("currentLeaseId") ?? null;
      const property = u.get("propertyId") ? await tx.get(a.collection("properties").doc(u.get("propertyId"))) : null;
      if (leaseEnded && property?.get("waterRateCents")) {
        // The meter still to be read for this move-out, until someone types the number.
        update["meterDue.out"] = input.waterM3 === undefined ? { leaseId: leaseEnded, day: today } : FieldValue.delete();
      }
      if (leaseEnded) {
        const lref = a.collection("leases").doc(leaseEnded);
        // The tenancy is closed, not removed: its ledger, balance and deposit stay on the lease,
        // and the names are copied on so the past tenants list reads without extra lookups.
        tx.set(lref, {
          status: "ended", endedAt: today, endedBy: by, unitLabel: u.get("label") ?? unitId,
          propertyName: u.get("propertyName") ?? null, tenantName: u.get("tenantName") ?? null,
          balanceAtMoveOutCents: (u.get("balanceLeaseId") === leaseEnded ? u.get("balance.totalCents") : null) ?? null,
          ...(input.waterM3 !== undefined ? { waterOut: { readingM3: input.waterM3, readAt: now.toISOString(), by } } : {}),
        }, { merge: true });
      }
      Object.assign(update, {
        currentLeaseId: null, tenantName: null, moveOutDate: null, vacantSince: today,
        lastLeaseId: leaseEnded, balance: FieldValue.delete(), balanceLeaseId: null, nextRent: FieldValue.delete(),
      });
    }
    if (to === "vacant" && from !== "repair" && !isMoveOut(from, to)) update.vacantSince = today;
    if (to === "repair" && !u.get("vacantSince")) update.vacantSince = today;
    if (to === "not_rented") update.vacantSince = null;

    tx.update(uref, update);
    tx.create(uref.collection("statusHistory").doc(), {
      from, to, at: now.toISOString(), by, note: String(input.note ?? "").slice(0, 500) || null,
      moveOutDate: input.moveOutDate ?? null, leaseEnded,
    });
    return { from, to, leaseEnded, listing: u.get("listing") as { externalId?: string; live?: boolean } | undefined };
  });

  // Outside the transaction: talk to the listing app.
  if (result.listing?.live && endsListing(result.to) && result.listing.externalId) {
    await takeDown(sink, agencyId, uref, "off-market", `status ${result.to}`, now);
  }
  return { from: result.from, to: result.to, leaseEnded: result.leaseEnded };
}

export async function publishVacancy(
  db: Firestore, sink: ListingSink, agencyId: string, unitId: string, by: string,
  opts: { description?: string } = {}, now = new Date(),
) {
  const uref = db.collection("agencies").doc(agencyId).collection("units").doc(unitId);
  const u = await uref.get();
  if (!u.exists) throw new StatusError(`no unit ${unitId}`);
  const status = u.get("status") as UnitStatus;
  if (!listable(status)) throw new StatusError(`Only vacant units or units under notice can be advertised (this one is ${status})`);
  const listing = toListing({
    code: u.id, label: u.get("label") ?? u.id, propertyName: u.get("propertyName") ?? "", floor: u.get("floor") ?? null,
    use: u.get("use") ?? "unknown", baseRentCents: u.get("baseRentCents") ?? 0, status, moveOutDate: u.get("moveOutDate"),
  }, now.toISOString().slice(0, 10), opts);
  const { externalId, ...kept } = await sink.publish(db.collection("agencies").doc(agencyId).id, listing);
  await uref.update({
    listing: { ...listing, ...kept, live: true, externalId, provider: sink.name, publishedAt: now.toISOString(), publishedBy: by },
  });
  return { externalId, listing, app: kept.app ?? null, photoProblem: kept.photoProblem ?? null };
}

export async function withdrawVacancy(db: Firestore, sink: ListingSink, agencyId: string, unitId: string, by: string, now = new Date()) {
  const uref = db.collection("agencies").doc(agencyId).collection("units").doc(unitId);
  const u = await uref.get();
  const l = u.get("listing") as { externalId?: string; live?: boolean } | undefined;
  if (!l?.live || !l.externalId) return { withdrawn: false };
  return { withdrawn: await takeDown(sink, agencyId, uref, "off-market", `by ${by}`, now) };
}
