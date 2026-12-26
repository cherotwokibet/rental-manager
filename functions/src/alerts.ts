// Receipts, new-bill alerts and building notices, through the same SMS outbox
// as reminders (agencies/{a}/messages). Receipts and bills go out at once.
import type { DocumentReference, Firestore } from "firebase-admin/firestore";
import { billText, noticeText, receiptText, shortDate } from "./domain/alerts";
import { payAccount } from "./domain/formerTenants";
import { firstName, nairobiDate } from "./domain/reminders";
import type { SmsProvider } from "./reminders";

export async function tenantOf(a: DocumentReference, leaseId: string) {
  const lease = await a.collection("leases").doc(leaseId).get();
  if (!lease.exists) return null;
  const tenant = await a.collection("tenants").doc(lease.get("tenantId")).get();
  const phone = (tenant.get("phones") as string[] | undefined)?.[0];
  return { lease, tenant, phone: phone ?? null };
}

/** Sends one queued message now (no-op without a provider: it stays queued). */
export async function sendNow(ref: DocumentReference, provider: SmsProvider | null) {
  if (!provider) return false;
  const m = await ref.get();
  if (m.get("status") !== "queued") return false;
  try {
    const r = await provider.send(m.get("to"), m.get("text"));
    await ref.update({ status: "sent", provider: provider.name, providerId: r.id, sentAt: new Date().toISOString(), costCents: r.costCents ?? null });
    return true;
  } catch (e) {
    await ref.update({ status: "failed", error: String(e).slice(0, 500) });
    return false;
  }
}

async function queue(ref: DocumentReference, data: object): Promise<boolean> {
  try {
    await ref.create({ ...data, channel: "sms", status: "queued", createdAt: new Date().toISOString() });
    return true;
  } catch {
    return false; // already queued (triggers can repeat)
  }
}

export async function queueReceipt(db: Firestore, agencyId: string, paymentId: string): Promise<DocumentReference | null> {
  const a = db.collection("agencies").doc(agencyId);
  const p = await a.collection("payments").doc(paymentId).get();
  if (!p.exists || p.get("source") === "import" || p.get("source") === "deposit" || p.get("source") === "refund") return null;
  const t = await tenantOf(a, p.get("leaseId"));
  if (!t?.phone) return null;
  const ref = a.collection("messages").doc(`receipt-${paymentId}`);
  const text = receiptText({
    firstName: firstName(t.tenant.get("name")), unitCode: p.get("unitId"), amountCents: p.get("amountCents"),
    receipt: (p.get("mpesaReceipts") as string[] | undefined)?.[0] ?? null, paidOn: shortDate(nairobiDate(new Date(p.get("paidAt")))),
    balanceAfterCents: t.lease.get("balance.totalCents") ?? 0,
  });
  const made = await queue(ref, { leaseId: t.lease.id, unitId: p.get("unitId"), tenantId: t.tenant.id, to: t.phone, kind: "receipt", period: p.get("period"), text });
  return made ? ref : null;
}

export async function queueBill(db: Firestore, agencyId: string, invoiceId: string): Promise<DocumentReference | null> {
  const a = db.collection("agencies").doc(agencyId);
  const inv = await a.collection("invoices").doc(invoiceId).get();
  if (!inv.exists || inv.get("source") === "import" || inv.get("source") === "moveout") return null;
  const t = await tenantOf(a, inv.get("leaseId"));
  if (!t?.phone) return null;
  const landlord = await a.collection("landlords").doc(inv.get("landlordId")).get();
  const ref = a.collection("messages").doc(`bill-${invoiceId}`);
  const text = billText({
    firstName: firstName(t.tenant.get("name")), unitCode: inv.get("unitId"), lines: inv.get("lines"),
    dueDate: shortDate(inv.get("dueDate")), balanceAfterCents: t.lease.get("balance.totalCents") ?? 0,
    paybill: landlord.get("paybill.shortcode") ?? null, corrects: !!inv.get("corrects"),
    account: payAccount(t.lease.id, inv.get("unitId"), t.lease.get("status")),
  });
  const made = await queue(ref, { leaseId: t.lease.id, unitId: inv.get("unitId"), tenantId: t.tenant.id, to: t.phone, kind: "bill", period: inv.get("period"), text });
  return made ? ref : null;
}

export class NoticeError extends Error {}

/** A notice to every current tenant of one building (water off, fumigation, meeting...). */
export async function sendBuildingNotice(
  db: Firestore, provider: SmsProvider | null, agencyId: string, propertyId: string, text: string, by: string,
) {
  const body = String(text ?? "").trim();
  if (body.length < 5) throw new NoticeError("Write the notice");
  if (body.length > 300) throw new NoticeError("Keep the notice under 300 characters (about two SMS)");
  const a = db.collection("agencies").doc(agencyId);
  const prop = await a.collection("properties").doc(propertyId).get();
  if (!prop.exists) throw new NoticeError("No such building");
  const units = await a.collection("units").where("propertyId", "==", propertyId).get();
  const noticeRef = a.collection("notices").doc();
  const full = noticeText(prop.get("name") ?? propertyId, body);
  let queued = 0, noPhone = 0, sent = 0;
  for (const u of units.docs) {
    const leaseId = u.get("currentLeaseId");
    if (!leaseId) continue;
    const t = await tenantOf(a, leaseId);
    if (!t?.phone) { noPhone++; continue; }
    const ref = a.collection("messages").doc(`notice-${noticeRef.id}-${leaseId}`);
    if (await queue(ref, { leaseId, unitId: u.id, tenantId: t.tenant.id, to: t.phone, kind: "notice", noticeId: noticeRef.id, text: full })) {
      queued++;
      if (await sendNow(ref, provider)) sent++;
    }
  }
  await noticeRef.create({ propertyId, text: body, by, createdAt: new Date().toISOString(), queued, sent, noPhone });
  return { noticeId: noticeRef.id, queued, sent, noPhone };
}
