/**
 * Landlords, properties (buildings) and units added and edited from the office app.
 *
 * - Unit codes are the M-Pesa account and the unit's id, so a code never changes
 *   once made. A unit is let afterwards with "Let this unit" (which opens the lease).
 * - A paybill belongs to one landlord in the whole system: payments are routed by it.
 * - Names are copied onto units (propertyName, landlordName) for the board; an edit
 *   updates those copies.
 * - Removing a unit that was never let deletes it (a typo); one with history is
 *   archived instead (status "archived"), so its ledger and statements stay intact.
 */
import { FieldValue, Firestore, DocumentReference, Transaction } from "firebase-admin/firestore";
import { accountKey } from "./domain/mpesa";
import {
  clashes, landlordInput, MAX_UNITS_PER_ADD, propertyInput, PropertyError, slug, unitCharges, unitInput, USES, kesToCents,
} from "./domain/property";
import type { UnitUse } from "./domain/types";
import { BUILT_IN_CHARGE_TYPES, ChargeError, ChargeType, chargeTypeId, chargeTypeName, MAX_CHARGE_TYPES } from "./domain/charges";

const agency = (db: Firestore, agencyId: string) => db.collection("agencies").doc(agencyId);
const DEFAULT_COMMISSION_BPS = 1000;

/** A free id from a name: "Mary Wanjiru" -> mary-wanjiru, then mary-wanjiru-2 … */
async function freeId(tx: Transaction, coll: FirebaseFirestore.CollectionReference, base: string) {
  const stem = slug(base).slice(0, 40) || "item";
  for (let n = 1; n < 50; n++) {
    const id = n === 1 ? stem : `${stem}-${n}`;
    if (!(await tx.get(coll.doc(id))).exists) return id;
  }
  throw new PropertyError("Could not find a free id; try another name", "failed-precondition");
}

/** The paybill must not belong to another landlord, here or in another agency. */
async function paybillFree(db: Firestore, shortcode: string | null, self?: DocumentReference) {
  if (!shortcode) return;
  const other = (await db.collectionGroup("landlords").where("paybill.shortcode", "==", shortcode).get())
    .docs.find((d) => d.ref.path !== self?.path);
  if (other) {
    throw new PropertyError(`Paybill ${shortcode} is already set up for ${other.ref.parent.parent!.path === self?.parent.parent?.path
      ? other.get("name") : "another account"}. Each landlord collects on their own paybill.`, "already-exists");
  }
}

async function unitsWhere(tx: Transaction, a: DocumentReference, field: string, value: string) {
  return (await tx.get(a.collection("units").where(field, "==", value))).docs;
}

/** Add a landlord, or edit one (landlordId given). Commission is set on the Landlords page. */
export async function saveLandlord(db: Firestore, agencyId: string, raw: Record<string, unknown>, by: string) {
  const i = landlordInput(raw);
  const a = agency(db, agencyId);
  const existing = raw.landlordId ? a.collection("landlords").doc(String(raw.landlordId)) : undefined;
  await paybillFree(db, i.paybill, existing);
  const rate = raw.commissionPercent == null || String(raw.commissionPercent).trim() === "" ? null : Number(raw.commissionPercent);
  if (rate != null && !(rate >= 0 && rate <= 50)) throw new PropertyError("Commission should be a percentage between 0 and 50");
  const now = new Date().toISOString();
  return db.runTransaction(async (tx) => {
    if (existing) {
      const l = await tx.get(existing);
      if (!l.exists) throw new PropertyError("That landlord no longer exists", "not-found");
      const units = l.get("name") !== i.name ? await unitsWhere(tx, a, "landlordId", existing.id) : [];
      tx.update(existing, {
        name: i.name, "paybill.shortcode": i.paybill, residency: i.residency, phone: i.phone, updatedAt: now, updatedBy: by,
      });
      for (const u of units) tx.update(u.ref, { landlordName: i.name });
      return { landlordId: existing.id, created: false };
    }
    const id = await freeId(tx, a.collection("landlords"), i.name);
    tx.create(a.collection("landlords").doc(id), {
      name: i.name, residency: i.residency, phone: i.phone, paybill: { shortcode: i.paybill, secretRef: null },
      // The rate typed when adding; without one, the usual placeholder, flagged on statements until agreed.
      commissionBps: rate == null ? DEFAULT_COMMISSION_BPS : Math.round(rate * 100), commissionPlaceholder: rate == null,
      mriWithholding: false, createdAt: now, createdBy: by,
    });
    return { landlordId: id, created: true };
  });
}

/** Add a building, or edit one (propertyId given). */
export async function saveProperty(db: Firestore, agencyId: string, raw: Record<string, unknown>, by: string) {
  const i = propertyInput(raw);
  const a = agency(db, agencyId);
  const now = new Date().toISOString();
  return db.runTransaction(async (tx) => {
    const landlord = await tx.get(a.collection("landlords").doc(i.landlordId));
    if (!landlord.exists) throw new PropertyError("Choose the landlord who owns the building", "not-found");
    const fields = {
      name: i.name, landlordId: i.landlordId, prefix: i.prefix, location: i.location,
      waterRateCents: i.waterRateCents ?? FieldValue.delete(),
    };
    // An app opened before this choice existed does not send it: the building keeps what it had.
    const paidBy = raw.waterPaidBy === undefined ? {} : { waterPaidBy: i.waterPaidBy };
    if (raw.propertyId) {
      const pref = a.collection("properties").doc(String(raw.propertyId));
      const p = await tx.get(pref);
      if (!p.exists) throw new PropertyError("That building no longer exists", "not-found");
      const units = await unitsWhere(tx, a, "propertyId", pref.id);
      const live = units.filter((u) => u.get("status") !== "archived");
      if (p.get("landlordId") !== i.landlordId) {
        // Money already billed or paid stays with the landlord it was for: only a building never let may move.
        const let_ = units.filter((u) => u.get("currentLeaseId") || u.get("lastLeaseId"));
        if (let_.length) {
          throw new PropertyError(`The landlord cannot change: ${let_.length} unit${let_.length === 1 ? " has" : "s have"} tenants or past tenancies. Add a new building for the new owner instead.`, "failed-precondition");
        }
        const theirs = await unitsWhere(tx, a, "landlordId", i.landlordId);
        const errs = clashes(live.map((u) => ({ code: u.id })), {
          codes: new Set(), keysForLandlord: new Map(theirs.map((t) => [String(t.get("accountKey")), t.id])),
        });
        if (errs.length) throw new PropertyError(errs.slice(0, 5).join("; "), "already-exists");
      }
      tx.set(pref, { ...fields, ...paidBy, updatedAt: now, updatedBy: by }, { merge: true });
      for (const u of units) {
        tx.update(u.ref, { propertyName: i.name, landlordId: i.landlordId, landlordName: landlord.get("name") });
      }
      return { propertyId: pref.id, created: false };
    }
    const id = await freeId(tx, a.collection("properties"), `${i.landlordId}-${i.prefix ?? i.name}`);
    tx.create(a.collection("properties").doc(id), { ...fields, waterRateCents: i.waterRateCents ?? null, waterPaidBy: i.waterPaidBy, createdAt: now, createdBy: by });
    return { propertyId: id, created: true };
  });
}

/** Add units to a building in one go (a list, a range like B1–B10, or an uploaded sheet). */
export async function addUnits(db: Firestore, agencyId: string, propertyId: string, rawRows: unknown, by: string) {
  if (!Array.isArray(rawRows) || rawRows.length === 0) throw new PropertyError("Add at least one unit");
  if (rawRows.length > MAX_UNITS_PER_ADD) throw new PropertyError(`At most ${MAX_UNITS_PER_ADD} units at a time`);
  const problems: string[] = [];
  const rows = rawRows.flatMap((r, n) => {
    try { return [unitInput((r ?? {}) as Record<string, unknown>)]; } catch (e) {
      problems.push(e instanceof PropertyError ? e.message : `Row ${n + 1}: ${String(e)}`);
      return [];
    }
  });
  if (problems.length) throw new PropertyError(problems.slice(0, 8).join("\n") + (problems.length > 8 ? `\n…and ${problems.length - 8} more` : ""));
  const a = agency(db, agencyId);
  const now = new Date();
  const today = now.toISOString().slice(0, 10);
  return db.runTransaction(async (tx) => {
    const p = await tx.get(a.collection("properties").doc(propertyId));
    if (!p.exists || p.get("archived") === true) throw new PropertyError("Choose a building that is in use", "not-found");
    const landlordId = String(p.get("landlordId"));
    const landlord = await tx.get(a.collection("landlords").doc(landlordId));
    const existing = await tx.getAll(...rows.map((r) => a.collection("units").doc(r.code)));
    const theirs = await unitsWhere(tx, a, "landlordId", landlordId);
    const errs = clashes(rows, {
      codes: new Set(existing.filter((d) => d.exists).map((d) => d.id)),
      keysForLandlord: new Map(theirs.map((t) => [String(t.get("accountKey")), t.id])),
    });
    if (errs.length) throw new PropertyError(errs.slice(0, 8).join("\n") + (errs.length > 8 ? `\n…and ${errs.length - 8} more` : ""), "already-exists");
    for (const r of rows) {
      const uref = a.collection("units").doc(r.code);
      tx.create(uref, {
        code: r.code, accountKey: accountKey(r.code), label: r.label, floor: r.floor, use: r.use, unitType: r.unitType,
        baseRentCents: r.baseRentCents, depositCents: r.depositCents, charges: r.charges,
        landlordId, landlordName: landlord.get("name") ?? landlordId, propertyId: p.id, propertyName: p.get("name"),
        status: r.status, currentLeaseId: null, tenantName: null, moveOutDate: null,
        vacantSince: r.status === "vacant" ? today : null, createdAt: now.toISOString(), createdBy: by,
      });
      tx.create(uref.collection("statusHistory").doc(), {
        from: null, to: r.status, at: now.toISOString(), by, note: "Unit added", moveOutDate: null, leaseEnded: null,
      });
    }
    return { added: rows.map((r) => r.code) };
  });
}

/** Edit a unit's description and asking rent. The code cannot change; nor can a current tenant's rent here. */
export async function updateUnit(db: Firestore, agencyId: string, unitId: string, raw: Record<string, unknown>, by: string) {
  const uref = agency(db, agencyId).collection("units").doc(unitId);
  const update: Record<string, unknown> = { updatedAt: new Date().toISOString(), updatedBy: by };
  if (raw.label !== undefined) update.label = String(raw.label ?? "").trim().slice(0, 60) || unitId;
  if (raw.floor !== undefined) update.floor = String(raw.floor ?? "").trim().slice(0, 30) || null;
  if (raw.unitType !== undefined) update.unitType = String(raw.unitType ?? "").trim().replace(/\s+/g, " ").slice(0, 40) || null;
  if (raw.use !== undefined) {
    if (!USES.includes(raw.use as UnitUse)) throw new PropertyError("Choose residential, commercial, staff or unknown");
    update.use = raw.use;
  }
  if (raw.rentKes !== undefined) {
    const c = kesToCents(raw.rentKes, "Rent");
    if (c == null) throw new PropertyError("Type the monthly rent");
    update.baseRentCents = c;
  }
  if (raw.depositKes !== undefined) update.depositCents = kesToCents(raw.depositKes, "Deposit");
  // The unit's usual charges, for the next tenant. A current tenant's are on their lease.
  if (raw.charges !== undefined) update.charges = unitCharges(raw.charges);
  await db.runTransaction(async (tx) => {
    const u = await tx.get(uref);
    if (!u.exists) throw new PropertyError(`No unit ${unitId}`, "not-found");
    // The tenant's rent is on their lease; the unit's asking rent follows it while let.
    if (u.get("currentLeaseId") && update.baseRentCents !== undefined && update.baseRentCents !== u.get("baseRentCents")) {
      throw new PropertyError("This unit is let: the tenant's rent is on their lease. Change the asking rent after they move out.", "failed-precondition");
    }
    tx.update(uref, update);
  });
  return { unitId };
}

/** A unit that was let, billed or paid into is kept (archived); one that never was is deleted. */
async function hasHistory(tx: Transaction, a: DocumentReference, u: FirebaseFirestore.DocumentSnapshot) {
  if (u.get("currentLeaseId") || u.get("lastLeaseId") || u.get("listing")) return true;
  const leases = await tx.get(a.collection("leases").where("unitId", "==", u.id).limit(1));
  if (!leases.empty) return true;
  const [readings, repairs, expenses] = await Promise.all([
    tx.get(a.collection("meterReadings").where("unitId", "==", u.id).limit(1)),
    tx.get(a.collection("repairs").where("unitId", "==", u.id).limit(1)),
    tx.get(a.collection("expenses").where("unitId", "==", u.id).limit(1)),
  ]);
  return !readings.empty || !repairs.empty || !expenses.empty;
}

function refuseIfLet(u: FirebaseFirestore.DocumentSnapshot) {
  const s = u.get("status");
  if (s === "occupied" || s === "notice" || u.get("currentLeaseId")) {
    throw new PropertyError(`${u.id} has a tenant. Record the move-out first.`, "failed-precondition");
  }
}

type Snap = FirebaseFirestore.DocumentSnapshot;
type Plan = { kind: "keep" | "archive" | "delete"; u: Snap };

async function removeOne(tx: Transaction, a: DocumentReference, u: Snap): Promise<Plan> {
  refuseIfLet(u);
  if (u.get("status") === "archived") return { kind: "keep", u };
  return { kind: (await hasHistory(tx, a, u)) ? "archive" : "delete", u };
}

/** Writes after all reads (a transaction must read first). */
async function applyRemovals(tx: Transaction, plans: Plan[], by: string, now: string) {
  const out = { deleted: [] as string[], archived: [] as string[] };
  const hist = await Promise.all(plans.map((p) => (p.kind === "delete" ? tx.get(p.u.ref.collection("statusHistory")) : null)));
  plans.forEach((p, k) => {
    if (p.kind === "keep") return;
    if (p.kind === "delete") {
      for (const h of hist[k]!.docs) tx.delete(h.ref);
      tx.delete(p.u.ref);
      out.deleted.push(p.u.id);
    } else {
      const u = p.u;
      tx.update(u.ref, { status: "archived", archivedFrom: u.get("status"), archivedAt: now, archivedBy: by, vacantSince: null, statusChangedAt: now });
      tx.create(u.ref.collection("statusHistory").doc(), {
        from: u.get("status"), to: "archived", at: now, by, note: "Unit removed from use", moveOutDate: null, leaseEnded: null,
      });
      out.archived.push(u.id);
    }
  });
  return out;
}

export async function removeUnit(db: Firestore, agencyId: string, unitId: string, by: string) {
  const a = agency(db, agencyId);
  const now = new Date().toISOString();
  return db.runTransaction(async (tx) => {
    const u = await tx.get(a.collection("units").doc(unitId));
    if (!u.exists) throw new PropertyError(`No unit ${unitId}`, "not-found");
    const plan = await removeOne(tx, a, u);
    return applyRemovals(tx, [plan], by, now);
  });
}

/** Bring an archived unit back into use, as vacant. */
export async function restoreUnit(db: Firestore, agencyId: string, unitId: string, by: string) {
  const a = agency(db, agencyId);
  const now = new Date();
  return db.runTransaction(async (tx) => {
    const uref = a.collection("units").doc(unitId);
    const u = await tx.get(uref);
    if (!u.exists || u.get("status") !== "archived") throw new PropertyError(`${unitId} is not archived`, "failed-precondition");
    const p = await tx.get(a.collection("properties").doc(String(u.get("propertyId"))));
    if (p.get("archived") === true) throw new PropertyError("Bring the building back into use first", "failed-precondition");
    tx.update(uref, { status: "vacant", vacantSince: now.toISOString().slice(0, 10), archivedAt: null, statusChangedAt: now.toISOString() });
    tx.create(uref.collection("statusHistory").doc(), {
      from: "archived", to: "vacant", at: now.toISOString(), by, note: "Unit back in use", moveOutDate: null, leaseEnded: null,
    });
    return { unitId };
  });
}

/** Stop managing a building: every unit must be empty. Units never let are deleted, the rest archived. */
export async function archiveProperty(db: Firestore, agencyId: string, propertyId: string, by: string) {
  const a = agency(db, agencyId);
  const now = new Date().toISOString();
  return db.runTransaction(async (tx) => {
    const pref = a.collection("properties").doc(propertyId);
    const p = await tx.get(pref);
    if (!p.exists) throw new PropertyError("That building no longer exists", "not-found");
    const units = await unitsWhere(tx, a, "propertyId", propertyId);
    const let_ = units.filter((u) => ["occupied", "notice"].includes(u.get("status")) || u.get("currentLeaseId"));
    if (let_.length) {
      throw new PropertyError(`${let_.length} unit${let_.length === 1 ? " still has a tenant" : "s still have tenants"} (${let_.slice(0, 5).map((u) => u.id).join(", ")}). Record their move-outs first.`, "failed-precondition");
    }
    if (units.length > 150) throw new PropertyError("Remove some units first (at most 150 at a time)", "failed-precondition");
    const plans: Plan[] = [];
    for (const u of units) plans.push(await removeOne(tx, a, u));
    const out = await applyRemovals(tx, plans, by, now);
    tx.update(pref, { archived: true, archivedAt: now, archivedBy: by });
    return out;
  });
}

export async function restoreProperty(db: Firestore, agencyId: string, propertyId: string, by: string) {
  const pref = agency(db, agencyId).collection("properties").doc(propertyId);
  await pref.update({ archived: false, archivedAt: null, restoredBy: by });
  return { propertyId };
}

/**
 * Add a charge type the agency bills besides the built-in service charge and
 * garbage (security, parking, internet…). Kept on the agency doc as
 * chargeTypes [{id, name}]; adding a name that exists returns that one.
 */
export async function addChargeType(db: Firestore, agencyId: string, rawName: unknown, by: string): Promise<ChargeType> {
  let name: string;
  try { name = chargeTypeName(rawName); } catch (e) {
    if (e instanceof ChargeError) throw new PropertyError(e.message);
    throw e;
  }
  const id = chargeTypeId(name);
  const a = agency(db, agencyId);
  return db.runTransaction(async (tx) => {
    const doc = await tx.get(a);
    const mine = ((doc.get("chargeTypes") as ChargeType[] | undefined) ?? []);
    const same = [...BUILT_IN_CHARGE_TYPES, ...mine].find((t) => t.id === id || t.name.toLowerCase() === name.toLowerCase());
    if (same) return same;
    if (mine.length >= MAX_CHARGE_TYPES) throw new PropertyError(`At most ${MAX_CHARGE_TYPES} charge types`);
    const type = { id, name };
    tx.update(a, { chargeTypes: [...mine, type], chargeTypesUpdatedBy: by, chargeTypesUpdatedAt: new Date().toISOString() });
    return type;
  });
}
