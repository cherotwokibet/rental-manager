// Repair tickets reported by tenants and caretakers, handled by the office.
import { Firestore } from "firebase-admin/firestore";
import { coversBuilding } from "./domain/team";

export class RepairError extends Error {}

export const REPAIR_STATUSES = ["open", "in_progress", "done", "cancelled"] as const;
export type RepairStatus = typeof REPAIR_STATUSES[number];

export interface Reporter { uid: string; role: string; unitId?: string; leaseId?: string; propertyIds?: string[] }

export async function reportRepair(
  db: Firestore, agencyId: string, who: Reporter,
  input: { unitId?: string; title?: string; description?: string; photoPaths?: string[] },
) {
  const a = db.collection("agencies").doc(agencyId);
  const unitId = who.role === "tenant" ? who.unitId : String(input.unitId ?? "");
  if (!unitId) throw new RepairError("Which unit?");
  const unit = await a.collection("units").doc(unitId).get();
  if (!unit.exists) throw new RepairError(`no unit ${unitId}`);
  if (who.role === "caretaker" && !coversBuilding(who.propertyIds, unit.get("propertyId"))) {
    throw new RepairError("This unit is not in your buildings");
  }
  const title = String(input.title ?? "").trim().slice(0, 120);
  if (!title) throw new RepairError("Say what needs fixing");
  const photos = (input.photoPaths ?? []).map(String).slice(0, 5);
  // Photos must be ones this user uploaded for this agency (see storage.rules).
  if (photos.some((p) => !p.startsWith(`repairs/${agencyId}/${who.uid}/`))) throw new RepairError("Photo path not allowed");
  const ref = a.collection("repairs").doc();
  const now = new Date().toISOString();
  await ref.create({
    unitId, propertyId: unit.get("propertyId"), propertyName: unit.get("propertyName") ?? null, landlordId: unit.get("landlordId"),
    // A tenant's ticket is tied to their lease so only they (and staff) can see it.
    leaseId: who.role === "tenant" ? who.leaseId : null,
    title, description: String(input.description ?? "").slice(0, 2000), photoPaths: photos,
    reportedBy: who.uid, reportedByRole: who.role, status: "open", createdAt: now, updatedAt: now,
    history: [{ at: now, by: who.uid, status: "open" }],
  });
  return { id: ref.id };
}

export async function updateRepair(
  db: Firestore, agencyId: string, who: Reporter, id: string, input: { status?: string; note?: string },
) {
  const ref = db.collection("agencies").doc(agencyId).collection("repairs").doc(id);
  const status = String(input.status) as RepairStatus;
  if (!REPAIR_STATUSES.includes(status)) throw new RepairError("Unknown status");
  await db.runTransaction(async (tx) => {
    const r = await tx.get(ref);
    if (!r.exists) throw new RepairError("No such repair");
    if (who.role === "caretaker" && !coversBuilding(who.propertyIds, r.get("propertyId"))) throw new RepairError("Not your building");
    const now = new Date().toISOString();
    tx.update(ref, {
      status, updatedAt: now,
      history: [...(r.get("history") ?? []), { at: now, by: who.uid, status, note: String(input.note ?? "").slice(0, 500) || null }],
    });
  });
  return { ok: true };
}

/**
 * The office records what a repair cost. The landlord pays it: it becomes an
 * expense for the month, deducted on that month's statement. Each cost line is
 * its own expense (repair-{id}-{n}), so a repair can have parts and labour.
 */
export async function recordRepairCost(
  db: Firestore, agencyId: string, by: string, id: string,
  input: { amountKes?: unknown; description?: unknown; period?: unknown },
  today: string,
) {
  const amount = Number(input.amountKes);
  if (!Number.isFinite(amount) || amount <= 0 || amount > 1_000_000) throw new RepairError("Enter the cost in shillings (up to 1,000,000)");
  const amountCents = Math.round(amount * 100);
  const period = input.period ? String(input.period) : today.slice(0, 7);
  if (!/^\d{4}-(0[1-9]|1[0-2])$/.test(period)) throw new RepairError("Month must be YYYY-MM");
  const a = db.collection("agencies").doc(agencyId);
  const ref = a.collection("repairs").doc(id);
  return db.runTransaction(async (tx) => {
    const r = await tx.get(ref);
    if (!r.exists) throw new RepairError("No such repair");
    if (r.get("status") === "cancelled") throw new RepairError("This repair was cancelled");
    const costs = (r.get("costs") ?? []) as { expenseId: string; amountCents: number }[];
    const expenseId = `repair-${id}-${costs.length + 1}`;
    const what = String(input.description ?? "").trim().slice(0, 120);
    const description = `Repair: ${r.get("title")}${what ? ` (${what})` : ""}`;
    const now = new Date().toISOString();
    tx.create(a.collection("expenses").doc(expenseId), {
      landlordId: r.get("landlordId"), unitId: r.get("unitId"), propertyId: r.get("propertyId"), period, description,
      amountCents, source: "repair", repairId: id, recordedBy: by, recordedAt: now,
    });
    const total = costs.reduce((t, c) => t + c.amountCents, 0) + amountCents;
    tx.update(ref, {
      costs: [...costs, { expenseId, amountCents, period, description, what: what || null, at: now, by }],
      totalCostCents: total, updatedAt: now,
    });
    return { expenseId, period, totalCostCents: total };
  });
}
