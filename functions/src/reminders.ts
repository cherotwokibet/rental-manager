// Daily reminder run: queue one private message per tenant who owes money on
// D-3, D+1 and D+5. Messages go to an outbox; a provider adapter sends them.
import type { Firestore } from "firebase-admin/firestore";
import { firstName, nairobiDate, reminderDue, reminderText } from "./domain/reminders";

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
    const dueDay = agency.get("settings.dueDay") ?? 5;
    const due = reminderDue(today, dueDay);
    if (!due) continue;
    const dueDate = new Date(`${due.period}-${String(dueDay).padStart(2, "0")}T00:00:00Z`)
      .toLocaleDateString("en-GB", { day: "numeric", month: "short", timeZone: "UTC" });
    const landlords = new Map((await agency.ref.collection("landlords").get()).docs.map((d) => [d.id, d]));
    const leases = await agency.ref.collection("leases").where("status", "==", "active").get();
    let queued = 0;
    for (const lease of leases.docs) {
      const balance = lease.get("balance.totalCents") ?? 0;
      if (balance <= 0) continue;
      const tenant = await agency.ref.collection("tenants").doc(lease.get("tenantId")).get();
      const phone = (tenant.get("phones") as string[] | undefined)?.[0];
      if (!phone) continue; // counted on the dashboard as "cannot be reminded"
      const unitCode = lease.get("unitId");
      const text = reminderText(due.kind, {
        tenantFirstName: firstName(tenant.get("name")), unitCode, balanceCents: balance,
        paybill: landlords.get(lease.get("landlordId"))?.get("paybill.shortcode") ?? null, dueDate,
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

export async function sendQueued(db: Firestore, provider: SmsProvider | null, limit = 200, asOf = new Date()): Promise<number> {
  if (!provider) return 0;
  const q = await db.collectionGroup("messages").where("status", "==", "queued").limit(limit).get();
  let sent = 0;
  const now = asOf.getTime();
  for (const m of q.docs) {
    // A reminder that waited more than 2 days (no provider, outage) is stale: never send it late.
    if (now - new Date(m.get("createdAt")).getTime() > 2 * 86_400_000) {
      await m.ref.update({ status: "expired" });
      continue;
    }
    try {
      const r = await provider.send(m.get("to"), m.get("text"));
      await m.ref.update({ status: "sent", provider: provider.name, providerId: r.id, sentAt: new Date().toISOString(), costCents: r.costCents ?? null });
      sent++;
    } catch (e) {
      await m.ref.update({ status: "failed", error: String(e).slice(0, 500) });
    }
  }
  return sent;
}
