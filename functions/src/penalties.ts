// Late penalties: once a month, after the due day plus grace days, a lease with
// rent for that month still unpaid gets one penalty bill ({lease}-{month}-penalty).
// Off unless the agency has switched the rule on (settings.penalty).
import type { Firestore } from "firebase-admin/firestore";
import { PENALTY_OFF, PenaltyRule, penaltyCents, penaltyDate } from "./domain/charges";
import { allocate } from "./domain/ledger";
import { AlreadyPosted, postInvoice } from "./ledger/post";
import type { Invoice, LedgerEntry } from "./domain/types";

export async function applyPenalties(db: Firestore, today: string, agencyId?: string) {
  const agencies = agencyId ? [await db.collection("agencies").doc(agencyId).get()] : (await db.collection("agencies").get()).docs;
  const out: Record<string, number> = {};
  for (const a of agencies) {
    const rule: PenaltyRule = { ...PENALTY_OFF, ...(a.get("settings.penalty") ?? {}) };
    const dueDay = a.get("settings.dueDay") ?? 5;
    const period = today.slice(0, 7);
    if (!rule.enabled || today < penaltyDate(period, dueDay, rule.graceDays)) { out[a.id] = 0; continue; }
    const leases = await a.ref.collection("leases").where("status", "==", "active").get();
    let made = 0;
    for (const l of leases.docs) {
      if ((l.get("balance.totalCents") ?? 0) <= 0) continue;
      const entries = (await l.ref.collection("ledgerEntries").get()).docs.map((d) => ({ id: d.id, ...d.data() }) as LedgerEntry);
      const unpaid = (allocate(entries).get("rent") ?? []).filter((u) => u.period === period).reduce((s, u) => s + u.unpaidCents, 0);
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
