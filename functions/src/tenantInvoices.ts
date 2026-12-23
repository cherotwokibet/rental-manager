// Monthly tenant invoices: on each landlord's invoice day, post the month's
// invoice for every active lease, render a PDF, and send it by SMS and email.
// Delivery status lives in agencies/{a}/invoiceSends/{invoiceId}; the SMS and
// email themselves are in the outbox (agencies/{a}/messages), like other messages.
// Also: office staff sending an SMS to tenants they pick.
import type { DocumentReference, Firestore } from "firebase-admin/firestore";
import { FieldValue } from "firebase-admin/firestore";
import type { Bucket } from "@google-cloud/storage";
import PDFDocument from "pdfkit";
import { generateInvoices } from "./invoicing";
import { formatKes } from "./domain/ledger";
import { isEmail, monthName } from "./domain/statementEmail";
import { normalisePhone } from "./domain/lease";
import type { Auth } from "firebase-admin/auth";
import { retireTenantEmail } from "./tenantLogin";
import { canTakeFromFormer } from "./domain/tenantIdentity";
import { ContactClashError, findClashes, takeFromFormer } from "./tenantIdentity";
import { payAccount } from "./domain/formerTenants";
import { lateFeeText, termsFromDocs } from "./domain/charges";
import {
  checkSmsText, InvoiceSettingError, invoiceDue, invoiceEmail, invoiceSmsText, InvoiceView, invoiceTotal,
  personalise, validateInvoiceDay,
} from "./domain/tenantInvoice";
import type { SmsProvider } from "./reminders";
import type { EmailProvider } from "./email";
import { sendNow } from "./alerts";

export { InvoiceSettingError };

export interface Senders { bucket: Bucket | null; sms: SmsProvider | null; email: EmailProvider }

/** A monthly rent invoice (not water, move-in or move-out): id {leaseId}-{YYYY-MM}. */
export const isMonthlyInvoice = (id: string, leaseId: string, period: string) => id === `${leaseId}-${period}`;


/** Daily: for each landlord whose invoice day is today, issue and send the month's invoices. */
export async function runInvoiceDay(db: Firestore, s: Senders, today: string, opts: { agencyId?: string } = {}) {
  const agencies = opts.agencyId
    ? [await db.collection("agencies").doc(opts.agencyId).get()]
    : (await db.collection("agencies").get()).docs;
  const out: { agencyId: string; landlordId: string; period: string; issued: number; sent: number }[] = [];
  for (const a of agencies) {
    for (const l of (await a.ref.collection("landlords").get()).docs) {
      const due = invoiceDue(today, l.get("invoiceDay"), termsFromDocs(a, l).dueDay);
      if (!due) continue;
      const r = await issueInvoices(db, s, a.id, l.id, due.period, "scheduler", { dueDate: due.dueDate });
      out.push({ agencyId: a.id, landlordId: l.id, period: due.period, ...r });
    }
  }
  return out;
}

/**
 * Posts one landlord's invoices for a month (safe to repeat: existing invoices
 * are kept) and sends every monthly invoice of that month not yet sent.
 */
export async function issueInvoices(
  db: Firestore, s: Senders, agencyId: string, landlordId: string, period: string, by: string,
  opts: { dueDate?: string; now?: Date } = {},
) {
  const made: string[] = [];
  await generateInvoices(db, period, { agencyId, landlordId, dueDate: opts.dueDate, now: opts.now, made });
  // Also pick up invoices posted earlier (e.g. by the old 1st-of-month run) that were never sent.
  const a = db.collection("agencies").doc(agencyId);
  const all = await a.collection("invoices").where("landlordId", "==", landlordId).where("period", "==", period).get();
  let sent = 0;
  for (const inv of all.docs) {
    if (!isMonthlyInvoice(inv.id, inv.get("leaseId"), period)) continue;
    if ((await a.collection("invoiceSends").doc(inv.id).get()).exists) continue;
    await deliverInvoice(db, s, agencyId, inv.id, by);
    sent++;
  }
  return { issued: made.length, sent };
}

async function viewOf(a: DocumentReference, invoiceId: string) {
  const inv = await a.collection("invoices").doc(invoiceId).get();
  if (!inv.exists) throw new InvoiceSettingError(`No invoice ${invoiceId}`);
  const lease = await a.collection("leases").doc(inv.get("leaseId")).get();
  const [tenant, landlord, unit, agency] = await Promise.all([
    a.collection("tenants").doc(lease.get("tenantId")).get(),
    a.collection("landlords").doc(inv.get("landlordId")).get(),
    a.collection("units").doc(inv.get("unitId")).get(),
    a.get(),
  ]);
  return { inv, lease, tenant, landlord, unit, agency };
}

/**
 * Renders the invoice PDF (once) and sends it by SMS and, if the tenant has an
 * email address, by email. `resend` sends the same invoice again.
 */
export async function deliverInvoice(
  db: Firestore, s: Senders, agencyId: string, invoiceId: string, by: string,
  opts: { resend?: boolean; channels?: ("sms" | "email")[] } = {},
) {
  const a = db.collection("agencies").doc(agencyId);
  const ref = a.collection("invoiceSends").doc(invoiceId);
  const prior = await ref.get();
  if (prior.exists && !opts.resend) return prior.data() as Record<string, unknown>;
  const { inv, lease, tenant, landlord, unit, agency } = await viewOf(a, invoiceId);

  // The invoice is a fixed document: figures are taken once, when it is first sent.
  let view = prior.get("view") as InvoiceView | undefined;
  let pdfPath = (prior.get("pdfPath") as string | null | undefined) ?? null;
  if (!view) {
    const total = invoiceTotal({ lines: inv.get("lines") });
    const balanceNow = (lease.get("balance.totalCents") as number | undefined) ?? (unit.get("balance.totalCents") as number | undefined) ?? total;
    view = {
      invoiceId, agencyName: agency.get("name") ?? "Your letting agent", landlordName: landlord.get("name") ?? inv.get("landlordId"),
      tenantName: tenant.get("name") ?? "Tenant", unitCode: inv.get("unitId"), buildingName: unit.get("propertyName") ?? "",
      period: inv.get("period"), issuedOn: String(inv.get("issuedAt")).slice(0, 10), dueDate: inv.get("dueDate"),
      lines: inv.get("lines"), broughtForwardCents: balanceNow - total, totalDueCents: balanceNow,
      paybill: landlord.get("paybill.shortcode") ?? null,
      lateFee: (() => {
        const terms = termsFromDocs(agency, landlord, lease);
        return lateFeeText(terms.penalty, inv.get("period"), Number(String(inv.get("dueDate")).slice(8, 10)) || terms.dueDay);
      })(),
    };
  }
  if (!pdfPath && s.bucket) {
    pdfPath = `invoices/${agencyId}/${lease.id}/${invoiceId}.pdf`;
    await s.bucket.file(pdfPath).save(await renderInvoicePdf(view), { contentType: "application/pdf" });
  }

  const channels = opts.channels ?? ["sms", "email"];
  const phone = (tenant.get("phones") as string[] | undefined)?.[0] ?? null;
  const email = isEmail(tenant.get("email")) ? (tenant.get("email") as string) : null;
  const now = new Date().toISOString();
  const suffix = prior.exists ? `-${Date.now().toString(36)}` : "";
  const base = { leaseId: lease.id, unitId: view.unitCode, tenantId: tenant.id, kind: "invoice", invoiceId, period: view.period, createdAt: now, requestedBy: by };

  let emailStatus = prior.get("email.status") ?? null;
  let emailError: string | null = null;
  if (channels.includes("email")) {
    const mref = a.collection("messages").doc(`invoice-email-${invoiceId}${suffix}`);
    if (!email) {
      emailStatus = "no_email";
    } else {
      const { subject, text } = invoiceEmail(view);
      const attachments = [];
      if (s.bucket && pdfPath) {
        const [content] = await s.bucket.file(pdfPath).download();
        attachments.push({ filename: `invoice-${view.unitCode}-${view.period}.pdf`, contentType: "application/pdf", content });
      }
      const rec = { ...base, channel: "email", to: email, subject, text, attachment: attachments[0]?.filename ?? null, pdfPath };
      try {
        const r = await s.email.send({ to: email, subject, text, attachments });
        await mref.set({ ...rec, status: "sent", provider: s.email.name, providerId: r.id, sentAt: new Date().toISOString() });
        emailStatus = "sent";
      } catch (e) {
        emailError = e instanceof Error ? e.message : String(e);
        await mref.set({ ...rec, status: "failed", provider: s.email.name, error: emailError.slice(0, 500) });
        emailStatus = "failed";
      }
    }
  }

  let smsStatus = prior.get("sms.status") ?? null;
  if (channels.includes("sms")) {
    if (!phone) {
      smsStatus = "no_phone";
    } else {
      const mref = a.collection("messages").doc(`invoice-${invoiceId}${suffix}`);
      await mref.create({ ...base, channel: "sms", to: phone, text: invoiceSmsText(view, emailStatus === "sent"), status: "queued", pdfPath });
      await sendNow(mref, s.sms);
      smsStatus = (await mref.get()).get("status");
    }
  }

  const record = {
    invoiceId, leaseId: lease.id, unitId: view.unitCode, tenantId: tenant.id, tenantName: view.tenantName,
    landlordId: inv.get("landlordId"), propertyId: unit.get("propertyId") ?? null, period: view.period,
    totalDueCents: view.totalDueCents, invoiceCents: invoiceTotal(view), pdfPath, view,
    sms: { status: smsStatus, to: phone }, email: { status: emailStatus, to: email, error: emailError },
    firstSentAt: prior.get("firstSentAt") ?? now, lastSentAt: now, lastSentBy: by, sendCount: FieldValue.increment(1),
  };
  await ref.set(record, { merge: true });
  return { ...record, sendCount: (prior.get("sendCount") ?? 0) + 1 };
}

export function renderInvoicePdf(v: InvoiceView): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    const doc = new PDFDocument({ size: "A4", margin: 48 });
    const chunks: Buffer[] = [];
    doc.on("data", (c: Buffer) => chunks.push(c));
    doc.on("end", () => resolve(Buffer.concat(chunks)));
    doc.on("error", reject);
    const k = formatKes;
    const day = (iso: string) => new Date(`${iso}T00:00:00Z`).toLocaleDateString("en-GB", { day: "numeric", month: "long", year: "numeric", timeZone: "UTC" });
    const maroon = "#5E0202"; // brand maroon (app/lib/ui/theme.dart)

    doc.rect(0, 0, 595, 6).fill(maroon);
    doc.fillColor("#111").font("Helvetica-Bold").fontSize(20).text(v.agencyName, 48, 40);
    doc.font("Helvetica").fontSize(10).fillColor("#555").text(`On behalf of ${v.landlordName}`);
    doc.font("Helvetica-Bold").fontSize(22).fillColor(maroon).text("INVOICE", 350, 40, { width: 197, align: "right" });
    doc.font("Helvetica").fontSize(10).fillColor("#333")
      .text(`No. ${v.invoiceId}`, 350, 70, { width: 197, align: "right" })
      .text(`Issued ${day(v.issuedOn)}`, { width: 197, align: "right" })
      .text(`Due ${day(v.dueDate)}`, { width: 197, align: "right" });

    doc.moveTo(48, 120).lineTo(547, 120).strokeColor("#ddd").stroke();
    doc.fillColor("#777").fontSize(9).text("BILLED TO", 48, 134);
    doc.fillColor("#111").fontSize(12).font("Helvetica-Bold").text(v.tenantName, 48, 148);
    doc.font("Helvetica").fontSize(10).fillColor("#333").text(`${v.unitCode}${v.buildingName ? `, ${v.buildingName}` : ""}`);
    doc.fillColor("#777").fontSize(9).text("FOR", 350, 134, { width: 197, align: "right" });
    doc.fillColor("#111").fontSize(12).font("Helvetica-Bold").text(monthName(v.period), 350, 148, { width: 197, align: "right" });

    let y = 200;
    const row = (label: string, amount: string, o: { bold?: boolean; color?: string; fill?: string } = {}) => {
      if (o.fill) doc.rect(48, y - 6, 499, 24).fill(o.fill);
      doc.font(o.bold ? "Helvetica-Bold" : "Helvetica").fontSize(11).fillColor(o.color ?? "#111");
      doc.text(label, 58, y, { width: 330 });
      doc.text(amount, 390, y, { width: 147, align: "right" });
      y += 24;
    };
    row("Description", "Amount (KES)", { bold: true, color: "#555", fill: "#f4f1ee" });
    for (const l of v.lines) row(l.description, k(l.amountCents));
    doc.moveTo(48, y - 4).lineTo(547, y - 4).strokeColor("#ddd").stroke();
    row(`This month's charges`, k(invoiceTotal(v)), { bold: true });
    if (v.broughtForwardCents !== 0) {
      row(v.broughtForwardCents > 0 ? "Unpaid from earlier months" : "Credit from earlier payments", k(v.broughtForwardCents),
        { color: v.broughtForwardCents > 0 ? "#B91C1C" : "#1D5FBF" });
    }
    y += 4;
    row(v.totalDueCents > 0 ? "Total due" : "Nothing to pay", k(Math.max(0, v.totalDueCents)), { bold: true, color: "#fff", fill: maroon });

    y += 20;
    doc.font("Helvetica-Bold").fontSize(11).fillColor("#111").text("How to pay", 48, y);
    doc.font("Helvetica").fontSize(10).fillColor("#333");
    if (v.totalDueCents <= 0) {
      doc.text(`Your credit of ${k(-v.totalDueCents)} covers this invoice. There is nothing to pay this month.`, 48, y + 16, { width: 499 });
    } else if (v.paybill) {
      doc.text(`M-Pesa: Lipa na M-Pesa > Paybill. Business number ${v.paybill}, account number ${v.unitCode}.`, 48, y + 16, { width: 499 })
        .text(`Please pay by ${day(v.dueDate)}. Use the account number exactly so the payment reaches your unit.`, { width: 499 });
      if (v.lateFee) doc.moveDown(0.4).fillColor("#B91C1C").text(v.lateFee, { width: 499 }).fillColor("#333");
    } else {
      doc.text(`Quote account ${v.unitCode} when paying. Please pay by ${day(v.dueDate)}.`, 48, y + 16, { width: 499 });
      if (v.lateFee) doc.moveDown(0.4).fillColor("#B91C1C").text(v.lateFee, { width: 499 }).fillColor("#333");
    }
    doc.fontSize(8).fillColor("#888").text(
      "Payments received after this invoice was issued will show on your next invoice. Questions: contact the agency office.",
      48, 780, { width: 499, align: "center" },
    );
    doc.end();
  });
}

/** Admin sets the day of the month a landlord's tenants get their invoices. */
export async function setInvoiceDay(db: Firestore, agencyId: string, landlordId: string, day: unknown, by: string) {
  const d = validateInvoiceDay(day);
  const ref = db.collection("agencies").doc(agencyId).collection("landlords").doc(landlordId);
  if (!(await ref.get()).exists) throw new InvoiceSettingError(`No landlord ${landlordId}`);
  await ref.update({ invoiceDay: d, invoiceDaySetBy: by, invoiceDaySetAt: new Date().toISOString() });
  return { invoiceDay: d };
}

/**
 * A tenant's phone and email, for SMS and emailed invoices. They are the person's
 * own: if another tenant already has them, nothing is saved (ContactClashError),
 * unless [takeFromFormer] and the other is a former tenant. A person renting
 * several units has one record, so this changes all their units.
 */
export async function setTenantContact(
  db: Firestore, agencyId: string, leaseId: string, input: { phone?: unknown; email?: unknown; takeFromFormer?: unknown }, by: string,
  auth?: Auth,
) {
  const a = db.collection("agencies").doc(agencyId);
  const phone = normalisePhone(String(input.phone ?? ""));
  if (!phone) throw new InvoiceSettingError("Enter a Kenyan mobile number, e.g. 0712 345 678");
  const raw = String(input.email ?? "").trim().toLowerCase();
  if (raw && !isEmail(raw)) throw new InvoiceSettingError(`Not an email address: ${raw}`);
  const r = await db.runTransaction(async (tx) => {
    const lease = await tx.get(a.collection("leases").doc(leaseId));
    if (!lease.exists) throw new InvoiceSettingError(`No lease ${leaseId}`);
    const tref = a.collection("tenants").doc(lease.get("tenantId"));
    const t = await tx.get(tref);
    const units = await tx.get(a.collection("leases").where("tenantId", "==", tref.id));
    const clashes = await findClashes(tx, a, { phone, email: raw || null, name: (t.get("name") as string | undefined) ?? "" }, tref.id);
    const formerSnaps = new Map<string, FirebaseFirestore.DocumentSnapshot>();
    if (clashes.length) {
      if (!(input.takeFromFormer === true && canTakeFromFormer(clashes))) throw new ContactClashError(clashes);
      for (const c of clashes) formerSnaps.set(c.tenantId, await tx.get(a.collection("tenants").doc(c.tenantId)));
      takeFromFormer(tx, a, clashes, { phone, email: raw || null }, formerSnaps, by);
    }
    const others = ((t.get("phones") as string[] | undefined) ?? []).filter((p) => p !== phone);
    tx.update(tref, { phones: [phone, ...others], email: raw || null, contactUpdatedBy: by, contactUpdatedAt: new Date().toISOString() });
    return { old: (t.get("email") as string | null | undefined) ?? null, leaseIds: units.docs.filter((l) => l.get("status") === "active").map((l) => l.id) };
  });
  // The tenant signs in with this email: an account for the old one stops opening their tenancies.
  if (auth && r.old && r.old !== (raw || null)) {
    for (const id of new Set([leaseId, ...r.leaseIds])) await retireTenantEmail(auth, r.old, agencyId, id);
  }
  return { phone, email: raw || null, units: r.leaseIds.length };
}

/** Office staff send one message to the tenants they picked (current or former); the placeholders are filled in. */
export async function sendTenantSms(
  db: Firestore, provider: SmsProvider | null, agencyId: string, leaseIds: unknown, text: unknown, by: string,
) {
  const body = checkSmsText(text);
  const ids = [...new Set(Array.isArray(leaseIds) ? leaseIds.map(String) : [])];
  if (!ids.length) throw new InvoiceSettingError("Pick at least one tenant");
  if (ids.length > 1000) throw new InvoiceSettingError("Pick at most 1,000 tenants at a time");
  const a = db.collection("agencies").doc(agencyId);
  const batch = a.collection("smsBatches").doc();
  const paybills = new Map<string, string | null>();
  let queued = 0, sent = 0, noPhone = 0, notFound = 0;
  for (const leaseId of ids) {
    const lease = await a.collection("leases").doc(leaseId).get();
    if (!lease.exists) { notFound++; continue; }
    const tenant = await a.collection("tenants").doc(lease.get("tenantId")).get();
    const phone = (tenant.get("phones") as string[] | undefined)?.[0];
    if (!phone) { noPhone++; continue; }
    const lid = lease.get("landlordId") as string;
    if (!paybills.has(lid)) paybills.set(lid, (await a.collection("landlords").doc(lid).get()).get("paybill.shortcode") ?? null);
    const msg = personalise(body, {
      tenantName: tenant.get("name") ?? "", unitCode: lease.get("unitId"),
      balanceCents: lease.get("balance.totalCents") ?? 0, paybill: paybills.get(lid) ?? null,
      account: payAccount(lease.id, lease.get("unitId"), lease.get("status")),
    });
    const ref = a.collection("messages").doc(`sms-${batch.id}-${leaseId}`);
    await ref.create({
      leaseId, unitId: lease.get("unitId"), tenantId: tenant.id, to: phone, channel: "sms",
      kind: lease.get("status") === "ended" ? "former_tenant" : "direct",
      batchId: batch.id, text: msg, status: "queued", createdAt: new Date().toISOString(), requestedBy: by,
    });
    queued++;
    if (await sendNow(ref, provider)) sent++;
  }
  await batch.create({ text: body, leaseIds: ids, by, createdAt: new Date().toISOString(), queued, sent, noPhone, notFound });
  return { batchId: batch.id, queued, sent, noPhone, notFound };
}

/**
 * Office staff write to one tenant: by SMS, by email (if the tenant has an
 * address) or both. Each copy goes in the outbox (messages) with kind "direct"
 * and the tenancy, so the unit page can show what was said to this tenant.
 */
export async function sendTenantMessage(
  db: Firestore, s: Pick<Senders, "sms" | "email">, agencyId: string,
  input: { leaseId?: unknown; text?: unknown; channels?: unknown; subject?: unknown }, by: string,
) {
  const channels = [...new Set(Array.isArray(input.channels) ? input.channels : ["sms"])]
    .filter((c): c is "sms" | "email" => c === "sms" || c === "email");
  if (!channels.length) throw new InvoiceSettingError("Choose SMS, email or both");
  const raw = String(input.text ?? "").trim();
  const body = channels.includes("sms") ? checkSmsText(raw) : raw;
  if (body.length < 3) throw new InvoiceSettingError("Write the message");
  if (body.length > 5000) throw new InvoiceSettingError("Keep the message under 5,000 characters");

  const a = db.collection("agencies").doc(agencyId);
  const lease = await a.collection("leases").doc(String(input.leaseId ?? "")).get();
  if (!lease.exists) throw new InvoiceSettingError("No such tenancy");
  const tenant = await a.collection("tenants").doc(lease.get("tenantId")).get();
  const phone = (tenant.get("phones") as string[] | undefined)?.[0] ?? null;
  const email = (tenant.get("email") as string | undefined) || null;
  const lid = lease.get("landlordId") as string;
  const paybill = lid ? ((await a.collection("landlords").doc(lid).get()).get("paybill.shortcode") ?? null) : null;
  const text = personalise(body, {
    tenantName: tenant.get("name") ?? "", unitCode: lease.get("unitId"),
    balanceCents: lease.get("balance.totalCents") ?? 0, paybill,
    account: payAccount(lease.id, lease.get("unitId"), lease.get("status")),
  });
  const agencyName = ((await a.get()).get("name") as string | undefined) ?? "Your agent";
  const subject = String(input.subject ?? "").trim().slice(0, 150) || `Message about ${lease.get("unitId")} from ${agencyName}`;

  const id = a.collection("messages").doc().id;
  const now = new Date().toISOString();
  const base = {
    leaseId: lease.id, unitId: lease.get("unitId"), tenantId: tenant.id, tenantName: tenant.get("name") ?? null,
    kind: lease.get("status") === "ended" ? "former_tenant" : "direct", conversationId: id, requestedBy: by, createdAt: now,
  };
  const out: { sms: string | null; email: string | null; smsError?: string; emailError?: string } = { sms: null, email: null };

  if (channels.includes("sms")) {
    if (!phone) out.sms = "no_phone";
    else {
      const ref = a.collection("messages").doc(`direct-${id}-sms`);
      await ref.create({ ...base, channel: "sms", to: phone, text, status: "queued" });
      await sendNow(ref, s.sms);
      const m = await ref.get();
      out.sms = m.get("status");
      if (m.get("error")) out.smsError = String(m.get("error"));
    }
  }
  if (channels.includes("email")) {
    if (!email) out.email = "no_email";
    else {
      const ref = a.collection("messages").doc(`direct-${id}-email`);
      const rec = { ...base, channel: "email", to: email, subject, text };
      try {
        const r = await s.email.send({ to: email, subject, text: `${text}\n\n${agencyName}` });
        await ref.set({ ...rec, status: "sent", provider: s.email.name, providerId: r.id, sentAt: new Date().toISOString() });
        out.email = "sent";
      } catch (e) {
        const err = e instanceof Error ? e.message : String(e);
        await ref.set({ ...rec, status: "failed", provider: s.email.name, error: err.slice(0, 500) });
        out.email = "failed";
        out.emailError = err;
      }
    }
  }
  return { id, text, ...out };
}
