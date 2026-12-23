// Daily reminder run: queue one private message per tenant who owes money on
// D-3, D+1 and D+5. Messages go to an outbox; a provider adapter sends them.
import type { Firestore, QueryDocumentSnapshot } from "firebase-admin/firestore";
import { firstName, nairobiDate, reminderDue, reminderText } from "./domain/reminders";
import { lateFeeText, penaltyDate, termsFromDocs } from "./domain/charges";

export interface SmsProvider {
  name: string;
  send(to: string, text: string): Promise<{ id: string; costCents?: number }>;
}

/** No provider chosen yet: messages stay queued and nothing is sent. */
export const NO_PROVIDER: SmsProvider | null = null;

export async function queueReminders(db: Firestore, now = new Date()): Promise<Record<string, number>> {
  const today = nairobiDate(now);
  const out: Record<string, number> = {};
  for (const agency of (await db.collection("agencies").get()).docs) {
    const landlords = new Map((await agency.ref.collection("landlords").get()).docs.map((d) => [d.id, d]));
    const leases = await agency.ref.collection("leases").where("status", "==", "active").get();
    let queued = 0;
    for (const lease of leases.docs) {
      // Each landlord may have their own last day to pay and late fee.
      const terms = termsFromDocs(agency, landlords.get(lease.get("landlordId")) ?? null, lease);
      const due = reminderDue(today, terms.dueDay);
      if (!due) continue;
      const dueOn = `${due.period}-${String(terms.dueDay).padStart(2, "0")}`;
      // Nothing they owe was due by then (moved in later, or only a bill due next month): no reminder.
      const firstDue = lease.get("balance.oldestUnpaidDue") as string | null | undefined;
      if (firstDue && firstDue > dueOn) continue;
      const dueDate = new Date(`${dueOn}T00:00:00Z`)
        .toLocaleDateString("en-GB", { day: "numeric", month: "short", timeZone: "UTC" });
      const balance = lease.get("balance.totalCents") ?? 0;
      if (balance <= 0) continue;
      const tenant = await agency.ref.collection("tenants").doc(lease.get("tenantId")).get();
      const phone = (tenant.get("phones") as string[] | undefined)?.[0];
      if (!phone) continue; // counted on the dashboard as "cannot be reminded"
      const unitCode = lease.get("unitId");
      const text = reminderText(due.kind, {
        tenantFirstName: firstName(tenant.get("name")), unitCode, balanceCents: balance,
        paybill: landlords.get(lease.get("landlordId"))?.get("paybill.shortcode") ?? null, dueDate,
        // Warn about the late fee only before it is charged.
        lateFee: today < penaltyDate(due.period, terms.dueDay, terms.penalty.graceDays) ? lateFeeText(terms.penalty, due.period, terms.dueDay) : null,
      });
      // Doc id makes the run idempotent: one message per lease, period and kind.
      const ref = agency.ref.collection("messages").doc(`${lease.id}-${due.period}-${due.kind}`);
      try {
        await ref.create({
          leaseId: lease.id, unitId: unitCode, tenantId: tenant.id, to: phone, channel: "sms",
          kind: due.kind, period: due.period, text, status: "queued", createdAt: now.toISOString(),
        });
        queued++;
      } catch { /* already queued today */ }
    }
    out[agency.id] = queued;
  }
  return out;
}

/**
 * Sends everything waiting in the outbox, a batch at a time, until none is left or `forMs` has
 * passed (what is left goes with the next run).
 */
export async function sendQueued(
  db: Firestore, provider: SmsProvider | null, batch = 200, asOf = new Date(), forMs = 480_000,
): Promise<number> {
  if (!provider) return 0;
  const stopAt = Date.now() + forMs;
  const now = asOf.getTime();
  const tried = new Set<string>();
  let sent = 0;
  const sendOne = async (m: QueryDocumentSnapshot) => {
    // A reminder that waited more than 2 days (no provider, outage) is stale: never send it late.
    if (now - new Date(m.get("createdAt")).getTime() > 2 * 86_400_000) {
      await m.ref.update({ status: "expired" });
      return;
    }
    let r;
    try {
      r = await provider.send(m.get("to"), m.get("text"));
    } catch (e) {
      await m.ref.update({ status: "failed", error: String(e).slice(0, 500) });
      return;
    }
    await m.ref.update({ status: "sent", provider: provider.name, providerId: r.id, sentAt: new Date().toISOString(), costCents: r.costCents ?? null });
    sent++;
  };
  while (Date.now() < stopAt) {
    const q = await db.collectionGroup("messages").where("status", "==", "queued").limit(batch).get();
    // Never the same message twice in one run, even if saving "sent" on it failed.
    const fresh = q.docs.filter((m) => !tried.has(m.ref.path));
    if (!fresh.length) break;
    for (let i = 0; i < fresh.length && Date.now() < stopAt; i += 10) {
      const some = fresh.slice(i, i + 10);
      for (const m of some) tried.add(m.ref.path);
      const done = await Promise.allSettled(some.map(sendOne));
      for (const d of done) if (d.status === "rejected") console.error("sms outbox", d.reason);
    }
  }
  return sent;
}
