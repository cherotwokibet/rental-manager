// Repair tickets reported by tenants and caretakers, handled by the office.
import { Firestore } from "firebase-admin/firestore";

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
  if (who.role === "caretaker" && !(who.propertyIds ?? []).includes(unit.get("propertyId"))) {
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
    if (who.role === "caretaker" && !(who.propertyIds ?? []).includes(r.get("propertyId"))) throw new RepairError("Not your building");
    const now = new Date().toISOString();
    tx.update(ref, {
      status, updatedAt: now,
      history: [...(r.get("history") ?? []), { at: now, by: who.uid, status, note: String(input.note ?? "").slice(0, 500) || null }],
    });
  });
  return { ok: true };
}
