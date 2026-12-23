// Late penalties: once a month, from the last day to pay plus grace days, a lease
// with rent for that month still unpaid gets one penalty bill ({lease}-{month}-penalty).
// A move-in bill counts from its own due date, so nobody is late before they have moved in.
// Terms come from the landlord when they have their own, else the agency default
// (off until switched on); a lease marked penaltyExempt never gets one.
// Penalties are their own account ("penalty"), separate from rent, so commission
// rules can treat them differently later. Waiving reverses the bill in the ledger (penaltyWaivers/{invoiceId} says why).
import type { Firestore } from "firebase-admin/firestore";
import { billPenaltyDate, penaltyCents, penaltyDate, termsFromDocs } from "./domain/charges";
import { allocate } from "./domain/ledger";
import { AlreadyPosted, postInvoice, reverseEntry } from "./ledger/post";
import type { Invoice, LedgerEntry } from "./domain/types";

export class PenaltyError extends Error {}

export async function applyPenalties(db: Firestore, today: string, agencyId?: string) {
  const agencies = agencyId ? [await db.collection("agencies").doc(agencyId).get()] : (await db.collection("agencies").get()).docs;
  const out: Record<string, number> = {};
  for (const a of agencies) {
    const landlords = new Map((await a.ref.collection("landlords").get()).docs.map((d) => [d.id, d]));
    const period = today.slice(0, 7);
    const leases = await a.ref.collection("leases").where("status", "==", "active").get();
    let made = 0;
    for (const l of leases.docs) {
      const terms = termsFromDocs(a, landlords.get(l.get("landlordId")) ?? null, l);
      const rule = terms.penalty;
      if (!rule.enabled || today < penaltyDate(period, terms.dueDay, rule.graceDays)) continue;
      if ((l.get("balance.totalCents") ?? 0) <= 0) continue;
      const entries = (await l.ref.collection("ledgerEntries").get()).docs.map((d) => ({ id: d.id, ...d.data() }) as LedgerEntry);
      const unpaid = (allocate(entries).get("rent") ?? [])
        .filter((u) => u.period === period && today >= billPenaltyDate(period, terms, u.dueDate)).reduce((s, u) => s + u.unpaidCents, 0);
      const amount = penaltyCents(rule, unpaid);
      if (!amount) continue;
      const inv: Invoice = {
        id: `${l.id}-${period}-penalty`, leaseId: l.id, unitId: l.get("unitId"), landlordId: l.get("landlordId"), period,
        lines: [{ account: "penalty", amountCents: amount, description: `Late payment penalty ${period}` }],
        totalCents: amount, issuedAt: `${today}T06:00:00.000Z`, dueDate: today, source: "scheduler",
      };
      try { await postInvoice(db, a.id, inv); made++; } catch (e) { if (!(e instanceof AlreadyPosted)) throw e; }
    }
    out[a.id] = made;
  }
  return out;
}

/** Office waives a late fee: its ledger entry is reversed; the bill itself is never edited. */
export async function waivePenalty(db: Firestore, agencyId: string, invoiceId: string, reason: string, by: string) {
  const why = String(reason ?? "").trim();
  if (why.length < 3) throw new PenaltyError("Say why the late fee is waived");
  const a = db.collection("agencies").doc(agencyId);
  const inv = await a.collection("invoices").doc(invoiceId).get();
  if (!inv.exists || !(inv.get("lines") as { account: string }[]).every((x) => x.account === "penalty")) {
    throw new PenaltyError("That is not a late fee");
  }
  const leaseId = inv.get("leaseId") as string;
  const entries = await a.collection("leases").doc(leaseId).collection("ledgerEntries").where("ref", "==", `invoices/${invoiceId}`).get();
  let waived = 0;
  for (const e of entries.docs) {
    if (e.get("type") !== "invoice") continue;
    if ((await a.collection("reversals").doc(`${leaseId}-${e.id}`).get()).exists) continue;
    await reverseEntry(db, agencyId, leaseId, e.id, `Late fee waived: ${why}`, by);
    waived += e.get("amountCents") as number;
  }
  if (!waived) throw new PenaltyError("This late fee is already waived");
  // Invoices stay as posted; the waiver is recorded beside them.
  await a.collection("penaltyWaivers").doc(invoiceId).set({
    invoiceId, leaseId, unitId: inv.get("unitId"), landlordId: inv.get("landlordId"), period: inv.get("period"),
    amountCents: waived, reason: why, by, at: new Date().toISOString(),
  });
  return { waivedCents: waived };
}

/** A tenancy whose agreement has no late-fee clause: no late fees, whatever the landlord's terms. */
export async function setPenaltyExempt(db: Firestore, agencyId: string, leaseId: string, exempt: boolean, by: string) {
  const ref = db.collection("agencies").doc(agencyId).collection("leases").doc(leaseId);
  if (!(await ref.get()).exists) throw new PenaltyError(`No lease ${leaseId}`);
  await ref.update({ penaltyExempt: exempt, penaltyExemptSetBy: by, penaltyExemptSetAt: new Date().toISOString() });
  return { penaltyExempt: exempt };
}
