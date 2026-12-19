// Tenant complaints (not repairs). Tenants send them from their app; the office
// (and the caretaker, unless it is office-only) answers in the same thread.
// Everything is written here so each step is recorded with who did it.
import type { Firestore } from "firebase-admin/firestore";
import {
  Actor, actorOf, checkNewComplaint, ComplaintError, complaintRef, ComplaintStatus, MAX_TEXT, staffMove, tenantMove, ThreadItem,
} from "./domain/complaints";

export interface Caller { uid: string; role: string; name?: string | null; unitId?: string; leaseId?: string; propertyIds?: string[] }

export async function fileComplaint(
  db: Firestore, agencyId: string, who: Caller,
  input: { category?: unknown; title?: unknown; details?: unknown; officeOnly?: unknown; photoPaths?: unknown },
  now = new Date(),
) {
  if (who.role !== "tenant" || !who.leaseId || !who.unitId) throw new ComplaintError("Only tenants send complaints here");
  const c = checkNewComplaint(input, agencyId, who.uid);
  const a = db.collection("agencies").doc(agencyId);
  const [unit, lease] = await Promise.all([a.collection("units").doc(who.unitId).get(), a.collection("leases").doc(who.leaseId).get()]);
  if (!unit.exists || !lease.exists) throw new ComplaintError("Your tenancy was not found");
  if (lease.get("status") === "ended") throw new ComplaintError("This tenancy has ended. Call the office.");
  const ref = a.collection("complaints").doc();
  const at = now.toISOString();
  const tenantName = (lease.get("tenantName") as string | undefined) ?? null;
  const first: ThreadItem = { at, by: who.uid, actor: "tenant", name: tenantName, text: null, status: "open" };
  const doc = {
    ref: complaintRef(ref.id, at),
    unitId: who.unitId, leaseId: who.leaseId, tenantName,
    propertyId: unit.get("propertyId") ?? null, propertyName: unit.get("propertyName") ?? null, landlordId: unit.get("landlordId") ?? null,
    category: c.category, title: c.title, details: c.details, photoPaths: c.photoPaths,
    officeOnly: c.officeOnly, caretakerCanSee: !c.officeOnly,
    status: "open" as ComplaintStatus, waitingOn: "office", firstAnswerAt: null,
    reportedBy: who.uid, createdAt: at, updatedAt: at, thread: [first],
  };
  await ref.create(doc);
  return { id: ref.id, ref: doc.ref, officeOnly: doc.officeOnly };
}

/** Office staff, or the building's caretaker for complaints they may see. */
export async function answerComplaint(
  db: Firestore, agencyId: string, who: Caller, id: string, input: { status?: unknown; text?: unknown },
  now = new Date(),
) {
  const actor: Actor = actorOf(who.role);
  if (actor === "tenant") throw new ComplaintError("Not allowed");
  const text = String(input.text ?? "").trim().slice(0, MAX_TEXT) || null;
  const ref = db.collection("agencies").doc(agencyId).collection("complaints").doc(id);
  return db.runTransaction(async (tx) => {
    const s = await tx.get(ref);
    if (!s.exists) throw new ComplaintError("No such complaint");
    if (actor === "caretaker" && (!s.get("caretakerCanSee") || !((who.propertyIds ?? []).includes("*") || (who.propertyIds ?? []).includes(s.get("propertyId"))))) {
      throw new ComplaintError("Not your building");
    }
    const from = s.get("status") as ComplaintStatus;
    const to = input.status == null || input.status === "" ? null : staffMove(from, String(input.status), actor);
    if (!to && !text) throw new ComplaintError("Write a reply or change the status");
    if (from === "closed" && !to) throw new ComplaintError("This complaint is closed");
    const at = now.toISOString();
    const item: ThreadItem = { at, by: who.uid, actor, name: who.name ?? null, text, status: to };
    const status = to ?? from;
    tx.update(ref, {
      status, updatedAt: at, thread: [...(s.get("thread") ?? []), item],
      // Sorted needs the tenant's word; a reply alone hands it back to the tenant.
      waitingOn: status === "closed" ? null : status === "resolved" || text ? "tenant" : "office",
      ...(s.get("firstAnswerAt") ? {} : { firstAnswerAt: at }),
    });
    return { status };
  });
}

/** The tenant adds a message, confirms it is sorted, says it is not, or withdraws it. */
export async function tenantComplaintAction(
  db: Firestore, agencyId: string, who: Caller, id: string, input: { action?: unknown; text?: unknown },
  now = new Date(),
) {
  if (who.role !== "tenant") throw new ComplaintError("Not allowed");
  const action = String(input.action ?? "");
  const text = String(input.text ?? "").trim().slice(0, MAX_TEXT) || null;
  if ((action === "reply" || action === "reopen") && !text) throw new ComplaintError("Write what you want to add");
  const ref = db.collection("agencies").doc(agencyId).collection("complaints").doc(id);
  return db.runTransaction(async (tx) => {
    const s = await tx.get(ref);
    if (!s.exists || s.get("leaseId") !== who.leaseId) throw new ComplaintError("No such complaint");
    const from = s.get("status") as ComplaintStatus;
    const to = tenantMove(from, action);
    const at = now.toISOString();
    const item: ThreadItem = { at, by: who.uid, actor: "tenant", name: s.get("tenantName") ?? null, text, status: to, action };
    const status = to ?? from;
    tx.update(ref, {
      status, updatedAt: at, thread: [...(s.get("thread") ?? []), item],
      waitingOn: status === "closed" ? null : "office",
      ...(action === "confirm" ? { tenantConfirmedAt: at } : {}),
      ...(action === "withdraw" ? { withdrawnAt: at } : {}),
    });
    return { status };
  });
}
