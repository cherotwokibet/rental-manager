// Monthly rent invoices: one per active lease per period. Safe to re-run:
// the invoice id is {leaseId}-{period} and posting is create-only.
import type { Firestore } from "firebase-admin/firestore";
import { AlreadyPosted, postInvoice } from "./ledger/post";
import type { Invoice } from "./domain/types";
import { rentFor } from "./domain/rent";
import { LeaseCharge, monthlyLines, termsFromDocs } from "./domain/charges";

export async function generateInvoices(
  db: Firestore, period: string,
  opts: { agencyId?: string; landlordId?: string; dueDate?: string; now?: Date; made?: string[] } = {},
): Promise<Record<string, number>> {
  const now = opts.now ?? new Date();
  const agencies = opts.agencyId
    ? [await db.collection("agencies").doc(opts.agencyId).get()]
    : (await db.collection("agencies").get()).docs;
  const out: Record<string, number> = {};
  for (const a of agencies) {
    const landlords = new Map((await a.ref.collection("landlords").get()).docs.map((d) => [d.id, d]));
    // The landlord's own last day to pay, else the agency's.
    const dueDayOf = (landlordId: string) => String(termsFromDocs(a, landlords.get(landlordId) ?? null).dueDay).padStart(2, "0");
    let q = a.ref.collection("leases").where("status", "==", "active");
    if (opts.landlordId) q = q.where("landlordId", "==", opts.landlordId);
    const leases = await q.get();
    let made = 0;
    for (const l of leases.docs) {
      const rent = rentFor({ rentCents: l.get("rentCents"), rentSteps: l.get("rentSteps") }, period);
      if (!rent) continue;
      // A new lease's first month is on its move-in bill.
      if (l.get("billFrom") && period < l.get("billFrom")) continue;
      const lines = monthlyLines(rent, l.get("charges") as LeaseCharge[] | undefined, period);
      const inv: Invoice = {
        id: `${l.id}-${period}`, leaseId: l.id, unitId: l.get("unitId"), landlordId: l.get("landlordId"),
        period, lines, totalCents: lines.reduce((s, x) => s + x.amountCents, 0), issuedAt: now.toISOString(), dueDate: opts.dueDate ?? `${period}-${dueDayOf(l.get("landlordId"))}`, source: "scheduler",
      };
      try { await postInvoice(db, a.id, inv); made++; opts.made?.push(inv.id); } catch (e) { if (!(e instanceof AlreadyPosted)) throw e; }
    }
    out[a.id] = made;
  }
  return out;
}
