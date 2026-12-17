// The Unmatched payments inbox: suggest units, match (one unit or a split),
// ignore with a reason, reopen. Every action records who did it and when.
import type { Firestore } from "firebase-admin/firestore";
import { AlreadyPosted, postPayment } from "./ledger/post";
import { MPESA_RECEIPT } from "./domain/ledger";
import { accountKey, nairobiPeriod } from "./domain/mpesa";
import {
  Allocation, checkAllocations, IGNORE_REASONS, IgnoreReason, InboxPayment, MatchCandidate, partIds, PayerMemory, typedKeys, payerKey, suggestMatches, Suggestion,
} from "./domain/inboxMatch";
import type { Payment } from "./domain/types";

export class InboxError extends Error {}

const agency = (db: Firestore, agencyId: string) => db.collection("agencies").doc(agencyId);

/** Current tenancies of let units, plus ended tenancies that still owe. */
export async function matchCandidates(db: Firestore, agencyId: string): Promise<MatchCandidate[]> {
  const a = agency(db, agencyId);
  const [units, tenants, ended] = await Promise.all([
    a.collection("units").get(),
    a.collection("tenants").get(),
    a.collection("leases").where("status", "==", "ended").get(),
  ]);
  const tenantById = new Map(tenants.docs.map((t) => [t.id, t.data()]));
  const unitById = new Map(units.docs.map((u) => [u.id, u.data()]));
  const out: MatchCandidate[] = [];
  const currentLeases = units.docs.map((u) => u.get("currentLeaseId") as string | undefined).filter((x): x is string => !!x);
  // Tenant ids of current tenancies (names are on the unit; phones are on the tenant).
  const leaseDocs = currentLeases.length ? await db.getAll(...currentLeases.map((id) => a.collection("leases").doc(id))) : [];
  const leaseById = new Map(leaseDocs.map((l) => [l.id, l.data() ?? {}]));
  for (const u of units.docs) {
    const leaseId = u.get("currentLeaseId") as string | undefined;
    if (!leaseId || u.get("status") === "archived") continue;
    const lease = leaseById.get(leaseId) ?? {};
    const t = tenantById.get(lease.tenantId as string) ?? {};
    out.push({
      unitId: u.id, leaseId, landlordId: u.get("landlordId") ?? "", propertyName: u.get("propertyName") ?? "",
      tenantName: u.get("tenantName") ?? t.name ?? "", phones: (t.phones as string[]) ?? [],
      rentCents: u.get("baseRentCents") ?? 0, owedCents: u.get("balance.totalCents") ?? 0, former: false,
    });
  }
  for (const l of ended.docs) {
    const owed = (l.get("balance.totalCents") as number) ?? 0;
    if (owed <= 0) continue;
    const u = unitById.get(l.get("unitId")) ?? {};
    const t = tenantById.get(l.get("tenantId")) ?? {};
    out.push({
      unitId: l.get("unitId"), leaseId: l.id, landlordId: l.get("landlordId") ?? u.landlordId ?? "", propertyName: u.propertyName ?? "",
      tenantName: l.get("tenantName") ?? t.name ?? "", phones: (t.phones as string[]) ?? [],
      rentCents: l.get("rentCents") ?? u.baseRentCents ?? 0, owedCents: owed, former: true,
    });
  }
  return out;
}

/** Suggestions for every open payment in the inbox, keyed by inbox id. */
export async function inboxSuggestions(db: Firestore, agencyId: string): Promise<Record<string, Suggestion[]>> {
  const a = agency(db, agencyId);
  const [open, candidates, memoryDocs] = await Promise.all([
    a.collection("reconciliationInbox").where("status", "==", "open").get(),
    matchCandidates(db, agencyId),
    a.collection("payerMemory").get(),
  ]);
  const memory: PayerMemory = {};
  for (const m of memoryDocs.docs) memory[m.id] = (m.get("matches") as PayerMemory[string]) ?? [];
  const out: Record<string, Suggestion[]> = {};
  for (const d of open.docs) out[d.id] = suggestMatches(d.data() as InboxPayment, candidates, memory);
  return out;
}

export interface MatchInput {
  inboxId: string;
  parts: { unitId: string; leaseId?: string; amountKes?: number }[];
  /** Total in KES, only when the original amount is unknown (spreadsheet rows). */
  amountKes?: number;
  /** Send future payments with the same typed account straight to this unit. */
  rememberAccount?: boolean;
}

/**
 * Post an inbox payment to one unit, or split it across several. The item is
 * claimed first, so two people matching at once can't post it twice; each part's
 * id is fixed (receipt, receipt-2...), so a retry after a failure never doubles it.
 */
export async function matchPayment(db: Firestore, agencyId: string, uid: string, input: MatchInput, byName: string | null = null) {
  const a = agency(db, agencyId);
  const ref = a.collection("reconciliationInbox").doc(String(input.inboxId));
  const item = await ref.get();
  if (!item.exists) throw new InboxError("That payment is not in the inbox");
  const status = item.get("status");
  if (status !== "open" && !(status === "matching" && item.get("matchingBy") === uid)) throw new InboxError("Someone has already dealt with this payment");

  const known = item.get("amountCents") as number | null;
  const total = known ?? Math.round(Number(input.amountKes) * 100);
  if (!total || total <= 0) throw new InboxError("Type the amount: the original amount is unknown");
  const parts: Allocation[] = (input.parts ?? []).map((p) => ({
    unitId: String(p.unitId ?? ""), leaseId: p.leaseId ? String(p.leaseId) : undefined,
    amountCents: input.parts.length === 1 && p.amountKes == null ? total : Math.round(Number(p.amountKes) * 100),
  }));
  const bad = checkAllocations(total, parts);
  if (bad) throw new InboxError(bad);

  // Where each part goes: the unit's current tenancy, or the named tenancy of that unit.
  const placed: { unitId: string; leaseId: string; landlordId: string; amountCents: number }[] = [];
  for (const p of parts) {
    const unit = await a.collection("units").doc(p.unitId).get();
    if (!unit.exists) throw new InboxError(`No unit ${p.unitId}`);
    let leaseId = unit.get("currentLeaseId") as string | undefined;
    if (p.leaseId) {
      const l = await a.collection("leases").doc(p.leaseId).get();
      if (!l.exists || l.get("unitId") !== p.unitId) throw new InboxError(`That tenancy is not on ${p.unitId}`);
      leaseId = l.id;
    }
    if (!leaseId) throw new InboxError(`${p.unitId} has no tenant. Pick a former tenancy or another unit`);
    const landlordId = unit.get("landlordId") as string;
    const paybillOf = item.get("landlordId") as string | null;
    if (paybillOf && landlordId !== paybillOf) throw new InboxError(`${p.unitId} belongs to another landlord; this money is on their paybill`);
    placed.push({ unitId: p.unitId, leaseId, landlordId, amountCents: p.amountCents });
  }

  // Claim it (open -> matching) so a second click or a second person can't post it again.
  await db.runTransaction(async (tx) => {
    const s = await tx.get(ref);
    const st = s.get("status");
    if (st === "open") tx.update(ref, { status: "matching", matchingBy: uid });
    else if (!(st === "matching" && s.get("matchingBy") === uid)) throw new InboxError("Someone has already dealt with this payment");
  });

  const receipts = (item.get("receipts") as string[]) ?? [];
  const when = item.get("paidAt") ?? item.get("createdAt") ?? new Date().toISOString();
  const base = receipts[0] && MPESA_RECEIPT.test(receipts[0]) ? receipts[0] : `inbox-${input.inboxId}`;
  const ids = partIds(base, placed.length);
  for (const [i, p] of placed.entries()) {
    const pay: Payment = {
      id: ids[i], leaseId: p.leaseId, unitId: p.unitId, landlordId: p.landlordId, amountCents: p.amountCents, account: "rent",
      method: "mpesa", mpesaReceipts: receipts, period: nairobiPeriod(when), paidAt: when, source: "manual",
      flags: [`matched_from_inbox:${input.inboxId}`, `matched_by:${uid}`, ...(placed.length > 1 ? [`split_${i + 1}_of_${placed.length}`] : [])],
    };
    try { await postPayment(db, agencyId, pay); } catch (e) { if (!(e instanceof AlreadyPosted)) throw e; }
  }

  const now = new Date().toISOString();
  await ref.update({
    status: "matched", matchingBy: null, resolvedBy: uid, resolvedByName: byName, resolvedAt: now,
    matchedPaymentId: ids[0], matchedTo: placed.map((p, i) => ({ ...p, paymentId: ids[i] })),
    history: [...((item.get("history") as object[]) ?? []), { at: now, by: uid, action: "matched", to: placed.map((p) => p.unitId) }],
  });

  // Remember the payer, so their next payment suggests the same unit(s).
  const key = payerKey(item.get("nameAsWritten"));
  if (key) {
    const mref = a.collection("payerMemory").doc(key);
    await db.runTransaction(async (tx) => {
      const m = await tx.get(mref);
      const prior = ((m.get("matches") as PayerMemory[string]) ?? []).filter((x) => !placed.some((p) => p.unitId === x.unitId));
      tx.set(mref, { name: item.get("nameAsWritten"), matches: [...placed.map((p) => ({ unitId: p.unitId, leaseId: p.leaseId, at: now })), ...prior].slice(0, 5) });
    });
  }
  // A typed account staff confirmed: route it straight to this unit next time.
  const typed = accountKey(item.get("accountAsTyped"));
  // Never for filler like "rent" or "house": that would send every such payment to one unit.
  if (input.rememberAccount && typed && typedKeys(item.get("accountAsTyped")).length && placed.length === 1 && item.get("landlordId")) {
    await a.collection("accountAliases").doc(`${item.get("landlordId")}_${typed}`).set({
      landlordId: item.get("landlordId"), accountKey: typed, typed: item.get("accountAsTyped"), unitId: placed[0].unitId,
      leaseId: placed[0].leaseId, createdBy: uid, createdAt: now,
    });
  }
  return { paymentId: ids[0], paymentIds: ids };
}

export async function ignorePayment(db: Firestore, agencyId: string, uid: string, inboxId: string, reason: string, note?: string, byName: string | null = null) {
  if (!(reason in IGNORE_REASONS)) throw new InboxError("Pick a reason");
  if (reason === "other" && !String(note ?? "").trim()) throw new InboxError("Say why in the note");
  const ref = agency(db, agencyId).collection("reconciliationInbox").doc(String(inboxId));
  await db.runTransaction(async (tx) => {
    const s = await tx.get(ref);
    if (!s.exists || s.get("status") !== "open") throw new InboxError("Only a payment waiting to be matched can be set aside");
    const now = new Date().toISOString();
    tx.update(ref, {
      status: "ignored", ignoreReason: reason as IgnoreReason, ignoreNote: String(note ?? "").trim() || null, resolvedBy: uid, resolvedByName: byName, resolvedAt: now,
      history: [...((s.get("history") as object[]) ?? []), { at: now, by: uid, action: "ignored", reason, note: note ?? null }],
    });
  });
}

export async function reopenPayment(db: Firestore, agencyId: string, uid: string, inboxId: string) {
  const ref = agency(db, agencyId).collection("reconciliationInbox").doc(String(inboxId));
  await db.runTransaction(async (tx) => {
    const s = await tx.get(ref);
    if (!s.exists || s.get("status") !== "ignored") throw new InboxError("Only a set-aside payment can be reopened");
    const now = new Date().toISOString();
    tx.update(ref, {
      status: "open", ignoreReason: null, ignoreNote: null, resolvedBy: null, resolvedByName: null, resolvedAt: null,
      history: [...((s.get("history") as object[]) ?? []), { at: now, by: uid, action: "reopened" }],
    });
  });
}
