// Move-in: a vacant unit is let to a new tenant. Creates the tenant and the lease,
// marks the unit occupied (which takes down any listing), and posts the move-in
// bill (deposit + first part-month's rent) through the ledger.
import { FieldValue, Firestore } from "firebase-admin/firestore";
import { moveInLines, NewLeaseInput, nextPeriod, normalisePhone, validateLease } from "./domain/lease";
import { postInvoice } from "./ledger/post";
import { nairobiDate } from "./domain/reminders";
import { straightAfter } from "./domain/water";
import type { Invoice } from "./domain/types";
import { ListingSink, takeDown } from "./listings";
import { ChargeError, chargesFromList, LeaseCharge } from "./domain/charges";
import { canTakeFromFormer, emailKey, idKey, samePersonProblem } from "./domain/tenantIdentity";
import { ContactClashError, findClashes, takeFromFormer } from "./tenantIdentity";

/**
 * Who the tenancy is for. A new person by default; [tenantId] when staff chose
 * "Same person" (they rent another unit, or rented here before). [takeFromFormer]:
 * staff said a former tenant's old phone/email now belongs to this new tenant.
 */
export interface LeaseTenantChoice { tenantId?: string | null; takeFromFormer?: boolean }

/** Service charge and garbage, from KES amounts typed by staff (older app versions). */
export function chargesFrom(serviceKes: unknown, garbageKes: unknown): LeaseCharge[] {
  return leaseCharges({ charges: [{ kind: "service", amountKes: serviceKes }, { kind: "garbage", amountKes: garbageKes }] });
}

/**
 * A lease's monthly charges from a request: a `charges` list of
 * {kind, name, amountKes} (any charge type), or the older serviceKes/garbageKes.
 */
export function leaseCharges(data: Record<string, unknown>): LeaseCharge[] {
  try {
    if (data.charges !== undefined) return chargesFromList(data.charges);
    return chargesFromList([{ kind: "service", amountKes: data.serviceKes }, { kind: "garbage", amountKes: data.garbageKes }]);
  } catch (e) {
    if (e instanceof ChargeError) throw new LeaseError(e.message);
    throw e;
  }
}

export async function setLeaseCharges(db: Firestore, agencyId: string, leaseId: string, charges: LeaseCharge[], by: string) {
  const ref = db.collection("agencies").doc(agencyId).collection("leases").doc(leaseId);
  const l = await ref.get();
  if (!l.exists || l.get("status") !== "active") throw new LeaseError("No active lease");
  await ref.update({ charges, chargesSetBy: by, chargesSetAt: new Date().toISOString() });
  return { charges };
}

export class LeaseError extends Error {}

/** units/{u}.meterDue: the water meter still to be read for a move-in, until someone types the number. */
function meterDueAtMoveIn(input: { startDate: string; waterM3?: number }, leaseId: string, rate: unknown, lastLeft: unknown) {
  if (!rate) return {};
  if (input.waterM3 === undefined) return { "meterDue.in": { leaseId, day: input.startDate } };
  // In straight after the last tenant: this one number serves both.
  return typeof lastLeft === "string" && straightAfter(lastLeft, input.startDate) ? { meterDue: FieldValue.delete() } : { "meterDue.in": FieldValue.delete() };
}

export async function startLease(
  db: Firestore, sink: ListingSink, agencyId: string, unitId: string, input: NewLeaseInput & { charges?: LeaseCharge[]; /** Water meter at move-in (checked already). */ waterM3?: number } & LeaseTenantChoice, by: string, now = new Date(),
): Promise<{ leaseId: string; tenantId: string; moveInInvoiceId: string; moveInCents: number }> {
  const errs = validateLease(input);
  if (errs.length) throw new LeaseError(errs.join("; "));
  const a = db.collection("agencies").doc(agencyId);
  const uref = a.collection("units").doc(unitId);
  const phone = normalisePhone(input.phone)!;

  const r = await db.runTransaction(async (tx) => {
    const u = await tx.get(uref);
    if (!u.exists) throw new LeaseError(`no unit ${unitId}`);
    if (u.get("status") !== "vacant") throw new LeaseError(`Only a vacant unit can be let (this one is ${u.get("status")})`);
    const prior = await tx.get(a.collection("leases").where("unitId", "==", unitId));
    const property = u.get("propertyId") ? await tx.get(a.collection("properties").doc(u.get("propertyId"))) : null;
    const leaseId = `${unitId}-L${prior.size + 1}`;
    const email = input.email ? emailKey(input.email) : null;
    const idNumber = input.idNumber?.trim() || null;
    // One person, one record: their phone, email and ID number are theirs alone.
    const same = input.tenantId ? await tx.get(a.collection("tenants").doc(String(input.tenantId))) : null;
    if (same && (!same.exists || same.get("mergedInto"))) throw new LeaseError("That tenant record no longer exists");
    // Same person only with the same name, and with details that are already theirs.
    if (same) {
      const problem = samePersonProblem({ name: input.tenantName, phone, email, idNumber }, {
        name: same.get("name"), phones: same.get("phones"), email: same.get("email"), idNumber: same.get("idNumber"),
      });
      if (problem) throw new LeaseError(problem);
    }
    const clashes = await findClashes(tx, a, { phone, email, idNumber, name: input.tenantName }, same?.id);
    let release = false;
    if (clashes.length) {
      if (!(input.takeFromFormer && canTakeFromFormer(clashes))) throw new ContactClashError(clashes);
      release = true;
    }
    const formerSnaps = new Map<string, FirebaseFirestore.DocumentSnapshot>();
    if (release) for (const c of clashes) formerSnaps.set(c.tenantId, await tx.get(a.collection("tenants").doc(c.tenantId)));
    if (release) takeFromFormer(tx, a, clashes, { phone, email }, formerSnaps, by);
    let tenantRef;
    let tenantName = input.tenantName.trim();
    if (same) {
      // Same person: their record gains any detail it was missing; nothing is overwritten.
      tenantRef = same.ref;
      tenantName = (same.get("name") as string) || tenantName;
      const phones = (same.get("phones") as string[] | undefined) ?? [];
      const has = phones.some((p) => p.replace(/\D/g, "").replace(/^0/, "254") === phone);
      const update: Record<string, unknown> = { lastLetAt: now.toISOString() };
      if (!has) update.phones = [...phones, phone];
      if (email && !same.get("email")) update.email = email;
      if (idNumber && !same.get("idNumber")) { update.idNumber = idNumber; update.idKey = idKey(idNumber); }
      tx.update(tenantRef, update);
    } else {
      tenantRef = a.collection("tenants").doc();
      tx.create(tenantRef, {
        name: tenantName, phones: [phone], idNumber, idKey: idKey(idNumber), email,
        createdAt: now.toISOString(), createdBy: by,
      });
    }
    tx.create(a.collection("leases").doc(leaseId), {
      unitId, tenantId: tenantRef.id, landlordId: u.get("landlordId"), status: "active",
      tenantName, unitLabel: u.get("label") ?? unitId, propertyName: u.get("propertyName") ?? null,
      rentCents: input.rentCents, depositHeldCents: input.depositCents, charges: input.charges ?? [],
      startDate: input.startDate, endDate: input.endDate || null,
      // The move-in bill covers the start month; monthly invoices begin the month after.
      billFrom: nextPeriod(input.startDate),
      ...(input.waterM3 !== undefined ? { waterIn: { readingM3: input.waterM3, readAt: now.toISOString(), by } } : {}),
      agreement: "unsigned", createdAt: now.toISOString(), createdBy: by,
    });
    tx.update(uref, {
      status: "occupied", currentLeaseId: leaseId, tenantName, vacantSince: null,
      moveOutDate: null, baseRentCents: input.rentCents, statusChangedAt: now.toISOString(),
      balance: { totalCents: 0, byAccount: {}, oldestUnpaidPeriod: null, oldestUnpaidDue: null, lastPaymentAt: null, entryCount: 0 },
      balanceLeaseId: leaseId,
      ...meterDueAtMoveIn(input, leaseId, property?.get("waterRateCents"), u.get("meterDue.out.day")),
    });
    tx.create(uref.collection("statusHistory").doc(), {
      from: "vacant", to: "occupied", at: now.toISOString(), by, note: same ? `Let to ${tenantName}, who rents with us already (${leaseId})` : `Let to new tenant (${leaseId})`,
      moveOutDate: null, leaseEnded: null,
    });
    return { leaseId, tenantId: tenantRef.id, landlordId: u.get("landlordId") as string,
      listing: u.get("listing") as { live?: boolean; externalId?: string } | undefined };
  });

  const lines = moveInLines(input);
  const total = lines.reduce((s, l) => s + l.amountCents, 0);
  // Due on the day they move in, but never before the bill was made (a tenancy entered late).
  const today = nairobiDate(now);
  const dueDate = input.startDate > today ? input.startDate : today;
  const inv: Invoice = {
    id: `${r.leaseId}-movein`, leaseId: r.leaseId, unitId, landlordId: r.landlordId, period: input.startDate.slice(0, 7),
    lines, totalCents: total, issuedAt: now.toISOString(), dueDate, source: "manual",
  };
  await postInvoice(db, agencyId, inv);

  if (r.listing?.live && r.listing.externalId) {
    await takeDown(sink, agencyId, uref, "let", "let", now);
  }
  return { leaseId: r.leaseId, tenantId: r.tenantId, moveInInvoiceId: inv.id, moveInCents: total };
}
