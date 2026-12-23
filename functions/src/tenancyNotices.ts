// Breach notices and notices to vacate. The office issues them on the landlord's
// instruction; the tenant gets an SMS, an email with the PDF and the notice in their
// app; the building's caretakers get an SMS telling them what is happening and what
// not to do; the landlord gets a copy by email. The office records delivery by hand
// or registered post, and how the notice ended (remedied, withdrawn, court, moved out).
//   agencies/{a}/tenancyNotices/{leaseId}-{n}   the notice (tenant of the lease and the
//       building's caretakers may read; only functions write)
//   leases/{id}.legalNotice and units/{id}.legalNotice   the open notice, for banners
//   notices/{agencyId}/{leaseId}/{noticeId}.pdf   the PDF (staff and that tenant read)
import type { DocumentReference, Firestore } from "firebase-admin/firestore";
import { FieldValue } from "firebase-admin/firestore";
import PDFDocument from "pdfkit";
import type { Senders } from "./tenantInvoices";
import { sendNow } from "./alerts";
import { firstName, nairobiDate } from "./domain/reminders";
import { isEmail } from "./domain/statementEmail";
import {
  addDays, BREACH_LABELS, caretakerSms, checkBreaches, closedSms, lawLine, NoticeError, noticeParagraphs, noticeTitle,
  NoticeView, regimeFor, remedyProblems, Stage, tenantSms, vacateProblems,
} from "./domain/tenancyNotice";

export { NoticeError };

const HOW = ["in_writing", "email", "whatsapp", "phone", "in_person"] as const;
const OUTCOMES = ["remedied", "withdrawn", "court", "moved_out"] as const;
type Outcome = (typeof OUTCOMES)[number];

export interface IssueInput {
  leaseId?: unknown; stage?: unknown; breaches?: unknown; remedyBy?: unknown; vacateBy?: unknown;
  compensationKes?: unknown; instruction?: unknown; clauseNote?: unknown;
  /** Today in Nairobi; tests pass a date. */
  today?: string;
}

/** Caretakers whose buildings include [propertyId] (or who have every building, ["*"]), with their phone numbers. */
export async function caretakersFor(db: Firestore, agencyId: string, propertyId: string) {
  const q = await db.collection(`agencies/${agencyId}/members`).where("role", "==", "caretaker")
    .where("propertyIds", "array-contains-any", [propertyId, "*"]).get();
  return q.docs.filter((d) => !d.get("disabled")).map((d) => ({ uid: d.id, name: (d.get("name") as string) || "Caretaker", phone: (d.get("phone") as string) || null }));
}

async function context(a: DocumentReference, leaseId: string) {
  const lease = await a.collection("leases").doc(leaseId).get();
  if (!lease.exists) throw new NoticeError("No such tenancy");
  const unitId = lease.get("unitId") as string;
  const [unit, tenant, landlord, agency, agreements] = await Promise.all([
    a.collection("units").doc(unitId).get(),
    a.collection("tenants").doc(lease.get("tenantId") ?? "-").get(),
    a.collection("landlords").doc(lease.get("landlordId") ?? "-").get(),
    a.get(),
    a.collection("agreements").where("leaseId", "==", leaseId).get(),
  ]);
  const agreement = agreements.docs.filter((d) => d.get("status") !== "replaced").sort((x, y) => String(y.get("createdAt")).localeCompare(String(x.get("createdAt"))))[0];
  return { lease, unit, tenant, landlord, agency, agreement };
}

/** Office (admin): issue a notice to remedy, or a notice to vacate after an unremedied one. */
export async function issueNotice(db: Firestore, s: Senders, agencyId: string, input: IssueInput, by: { uid: string; name: string }) {
  const a = db.collection("agencies").doc(agencyId);
  const stage = String(input.stage ?? "remedy") as Stage;
  if (stage !== "remedy" && stage !== "vacate") throw new NoticeError("Stage: remedy or vacate");
  const c = await context(a, String(input.leaseId ?? ""));
  const { lease, unit, tenant, landlord, agency } = c;
  if (lease.get("status") === "ended") throw new NoticeError("This tenancy has ended");
  const today = input.today ?? nairobiDate(new Date());
  const regime = regimeFor({ use: unit.get("use") }, { rentCents: lease.get("rentCents") ?? 0, startDate: lease.get("termStart") ?? lease.get("startDate"), endDate: lease.get("endDate") });

  const ins = (input.instruction ?? {}) as Record<string, unknown>;
  const how = String(ins.how ?? "");
  if (!(HOW as readonly string[]).includes(how)) throw new NoticeError("Say how the landlord instructed you (in writing, email, WhatsApp, phone or in person)");
  const insOn = String(ins.on ?? "");
  if (!/^\d{4}-\d{2}-\d{2}$/.test(insOn) || insOn > today) throw new NoticeError("The date the landlord instructed you (today or earlier)");
  const instruction = { how, on: insOn, note: String(ins.note ?? "").trim().slice(0, 300) || null };

  const existing = await a.collection("tenancyNotices").where("leaseId", "==", lease.id).get();
  const open = existing.docs.filter((d) => d.get("status") === "open");
  const arrearsCents = Math.max(0, (lease.get("balance.totalCents") as number | undefined) ?? 0);

  let breaches; let remedyBy: string | undefined; let vacateBy: string | undefined; let compensationCents: number | null = null;
  let remedyNotice: NoticeView["remedyNotice"] = null;
  if (stage === "remedy") {
    if (open.length) throw new NoticeError("This tenancy already has an open notice. Close it first (remedied or withdrawn).");
    breaches = checkBreaches(input.breaches);
    remedyBy = String(input.remedyBy ?? "");
    if (input.compensationKes !== undefined && input.compensationKes !== null && input.compensationKes !== "") {
      const k = Number(input.compensationKes);
      if (!Number.isFinite(k) || k < 0 || k > 10_000_000) throw new NoticeError("Compensation: an amount in KES");
      compensationCents = Math.round(k * 100);
    }
    const problems = remedyProblems(regime, { issuedOn: today, remedyBy, breaches, arrearsCents, compensationCents });
    if (problems.length) throw new NoticeError(problems.join(". "));
  } else {
    const r = open.find((d) => d.get("stage") === "remedy");
    vacateBy = String(input.vacateBy ?? "");
    const problems = vacateProblems(regime, { issuedOn: today, vacateBy, remedy: r ? { remedyBy: r.get("remedyBy"), status: r.get("status") } : null });
    if (problems.length) throw new NoticeError(problems.join(". "));
    breaches = r!.get("breaches");
    compensationCents = r!.get("compensationCents") ?? null;
    remedyNotice = { noticeId: r!.id, issuedOn: r!.get("issuedOn"), remedyBy: r!.get("remedyBy") };
  }

  const id = `${lease.id}-N${existing.size + 1}`;
  const propertyId = (unit.get("propertyId") as string) ?? null;
  const view: NoticeView = {
    stage, regime, noticeId: id, issuedOn: today,
    agencyName: agency.get("name") ?? "Your letting agent", agencyPhone: agency.get("phone") ?? null,
    landlordName: landlord.get("name") ?? "your landlord",
    tenantName: tenant.get("name") ?? lease.get("tenantName") ?? "Tenant",
    unitCode: lease.get("unitId"), buildingName: unit.get("propertyName") ?? "",
    breaches, arrearsCents, compensationCents, remedyBy, vacateBy,
    agreementDate: c.agreement?.get("signedOn") ?? null, remedyNotice,
  };
  const pdf = await renderNoticePdf(view);
  const pdfPath = `notices/${agencyId}/${lease.id}/${id}.pdf`;
  if (s.bucket) await s.bucket.file(pdfPath).save(pdf, { contentType: "application/pdf" });

  const now = new Date().toISOString();
  const record = {
    leaseId: lease.id, unitId: view.unitCode, propertyId, landlordId: lease.get("landlordId") ?? null,
    tenantId: tenant.id, tenantName: view.tenantName, buildingName: view.buildingName,
    stage, regime, breaches, arrearsCents, compensationCents, issuedOn: today,
    remedyBy: remedyBy ?? null, vacateBy: vacateBy ?? null, follows: remedyNotice?.noticeId ?? null,
    instruction, status: "open", pdfPath: s.bucket ? pdfPath : null, view: JSON.parse(JSON.stringify(view)) as NoticeView,
    issuedBy: by.uid, issuedByName: by.name, createdAt: now,
    service: { app: now, sms: null, email: null, landlordEmail: null, hand: null, post: null, acknowledgedAt: null },
    caretakers: [] as unknown[],
  };
  const ref = a.collection("tenancyNotices").doc(id);
  await ref.create(record);
  const banner = { id, stage, by: remedyBy ?? vacateBy, issuedOn: today };
  await Promise.all([
    a.collection("leases").doc(lease.id).update({ legalNotice: banner }),
    a.collection("units").doc(view.unitCode).update({ legalNotice: banner }),
  ]);
  if (stage === "vacate") {
    await a.collection("tenancyNotices").doc(remedyNotice!.noticeId).update({ status: "vacate_issued", closedAt: now, vacateNoticeId: id });
  }

  // Deliver: tenant SMS + email, caretakers SMS, landlord email copy.
  const phone = (tenant.get("phones") as string[] | undefined)?.[0] ?? null;
  const email = isEmail(tenant.get("email")) ? (tenant.get("email") as string) : null;
  const base = { leaseId: lease.id, unitId: view.unitCode, tenantId: tenant.id, kind: "tenancy_notice", noticeId: id, createdAt: now, requestedBy: by.uid };
  const service: Record<string, unknown> = {};
  if (phone) {
    const m = a.collection("messages").doc(`notice-${id}-sms`);
    await m.create({ ...base, channel: "sms", to: phone, text: tenantSms(view, firstName(view.tenantName)), status: "queued" });
    await sendNow(m, s.sms);
    service["service.sms"] = { to: phone, status: (await m.get()).get("status") };
  } else service["service.sms"] = { to: null, status: "no_phone" };
  const title = noticeTitle(stage, regime);
  const attach = [{ filename: `${title.toLowerCase().replace(/[^a-z]+/g, "-")}-${view.unitCode}.pdf`, contentType: "application/pdf", content: pdf }];
  const mail = async (to: string, docId: string, subject: string, text: string) => {
    const m = a.collection("messages").doc(docId);
    const rec = { ...base, channel: "email", to, subject, text, attachment: attach[0].filename, pdfPath };
    try {
      const r = await s.email.send({ to, subject, text, attachments: attach });
      await m.set({ ...rec, status: "sent", provider: s.email.name, providerId: r.id, sentAt: new Date().toISOString() });
      return "sent";
    } catch (e) {
      await m.set({ ...rec, status: "failed", provider: s.email.name, error: String((e as Error).message ?? e).slice(0, 500) });
      return "failed";
    }
  };
  service["service.email"] = email
    ? { to: email, status: await mail(email, `notice-${id}-email`, `${title}: ${view.unitCode}`, `Dear ${view.tenantName},\n\nPlease find attached a ${title.toLowerCase()} for ${view.unitCode}. Please read it carefully.\n\n${view.agencyName}`) }
    : { to: null, status: "no_email" };
  const llEmail = isEmail(landlord.get("email")) ? (landlord.get("email") as string) : null;
  service["service.landlordEmail"] = llEmail
    ? { to: llEmail, status: await mail(llEmail, `notice-${id}-landlord`, `Copy: ${title} to ${view.tenantName}, ${view.unitCode}`, `Dear ${view.landlordName},\n\nAs instructed, we have given ${view.tenantName} of ${view.unitCode} the attached ${title.toLowerCase()}. We will keep you informed.\n\n${view.agencyName}`) }
    : { to: null, status: "no_email" };

  const caretakers = propertyId ? await caretakersFor(db, agencyId, propertyId) : [];
  const told = [];
  for (const ct of caretakers) {
    if (!ct.phone) { told.push({ ...ct, status: "no_phone" }); continue; }
    const m = a.collection("messages").doc(`notice-${id}-ct-${ct.uid}`);
    await m.create({ ...base, kind: "tenancy_notice_caretaker", channel: "sms", to: ct.phone, text: caretakerSms(view), status: "queued" });
    await sendNow(m, s.sms);
    told.push({ ...ct, status: (await m.get()).get("status") });
  }
  await ref.update({ ...service, caretakers: told });
  return { id, ...(await ref.get()).data() };
}

/** Office: the notice was also delivered by hand or registered post (the date the law counts from). */
export async function recordService(db: Firestore, agencyId: string, noticeId: string, input: Record<string, unknown>, by: string) {
  const ref = db.doc(`agencies/${agencyId}/tenancyNotices/${noticeId}`);
  const n = await ref.get();
  if (!n.exists) throw new NoticeError("No such notice");
  const how = String(input.how ?? "");
  if (how !== "hand" && how !== "post") throw new NoticeError("By hand or by registered post?");
  const on = String(input.on ?? "");
  if (!/^\d{4}-\d{2}-\d{2}$/.test(on) || on < n.get("issuedOn") || on > nairobiDate(new Date())) throw new NoticeError("The date it was delivered (from the notice date to today)");
  const detail = {
    on, by, recordedAt: new Date().toISOString(),
    ...(how === "hand"
      ? { deliveredBy: String(input.deliveredBy ?? "").trim().slice(0, 80) || null, receivedBy: String(input.receivedBy ?? "").trim().slice(0, 80) || null, witness: String(input.witness ?? "").trim().slice(0, 80) || null }
      : { reference: String(input.reference ?? "").trim().slice(0, 60) || null }),
  };
  if (how === "post" && !(detail as { reference?: string | null }).reference) throw new NoticeError("The registered post receipt number");
  await ref.update({ [`service.${how}`]: detail });
  // Served late: say so, since the time to remedy counts from service.
  const deadline = n.get("remedyBy") ?? n.get("vacateBy");
  const warning = n.get("stage") === "remedy" && deadline && addDays(on, 30) > deadline
    ? `Delivered on ${on}: the tenant now has less than 30 days. Consider withdrawing and issuing a new notice.` : null;
  return { ok: true, warning };
}

/** Tenant: "I have received this notice" in their app. */
export async function acknowledgeNotice(db: Firestore, agencyId: string, noticeId: string, leaseId: string) {
  const ref = db.doc(`agencies/${agencyId}/tenancyNotices/${noticeId}`);
  const n = await ref.get();
  if (!n.exists || n.get("leaseId") !== leaseId) throw new NoticeError("No such notice");
  if (!n.get("service.acknowledgedAt")) await ref.update({ "service.acknowledgedAt": new Date().toISOString() });
  return { ok: true };
}

/** Office: close a notice. Remedied or withdrawn: the tenant and caretakers are told. */
export async function closeNotice(db: Firestore, s: Pick<Senders, "sms">, agencyId: string, noticeId: string, input: Record<string, unknown>, by: string) {
  const a = db.collection("agencies").doc(agencyId);
  const ref = a.collection("tenancyNotices").doc(noticeId);
  const n = await ref.get();
  if (!n.exists) throw new NoticeError("No such notice");
  if (n.get("status") !== "open") throw new NoticeError("This notice is already closed");
  const outcome = String(input.outcome ?? "") as Outcome;
  if (!OUTCOMES.includes(outcome)) throw new NoticeError("Outcome: remedied, withdrawn, court or moved out");
  const note = String(input.note ?? "").trim().slice(0, 400) || null;
  if (outcome === "court" && !note) throw new NoticeError("Note the court and case number");
  const now = new Date().toISOString();
  // "court": the matter goes on; the notice stays shown as in court until moved out.
  await ref.update({ status: outcome === "court" ? "court" : outcome, outcome, outcomeNote: note, closedAt: now, closedBy: by });
  const leaseRef = a.collection("leases").doc(n.get("leaseId"));
  const unitRef = a.collection("units").doc(n.get("unitId"));
  const lease = await leaseRef.get();
  if ((lease.get("legalNotice.id") as string | undefined) === noticeId) {
    const banner = outcome === "court" ? { ...lease.get("legalNotice"), stage: "court" } : FieldValue.delete();
    await leaseRef.update({ legalNotice: banner });
    const unit = await unitRef.get();
    if (unit.get("legalNotice.id") === noticeId) await unitRef.update({ legalNotice: banner });
  }
  if (outcome === "remedied" || outcome === "withdrawn") {
    const tenant = await a.collection("tenants").doc(n.get("tenantId")).get();
    const phone = (tenant.get("phones") as string[] | undefined)?.[0];
    const view = n.get("view") as NoticeView;
    const base = { leaseId: n.get("leaseId"), unitId: n.get("unitId"), kind: "tenancy_notice", noticeId, createdAt: now, requestedBy: by };
    if (phone) {
      const m = a.collection("messages").doc(`notice-${noticeId}-${outcome}`);
      await m.set({ ...base, channel: "sms", to: phone, text: closedSms(view, firstName(view.tenantName), outcome, n.get("stage")), status: "queued" });
      await sendNow(m, s.sms);
    }
    for (const ct of (n.get("caretakers") ?? []) as { uid: string; phone: string | null }[]) {
      if (!ct.phone) continue;
      const m = a.collection("messages").doc(`notice-${noticeId}-${outcome}-ct-${ct.uid}`);
      await m.set({ ...base, kind: "tenancy_notice_caretaker", channel: "sms", to: ct.phone, status: "queued",
        text: `${view.agencyName}: the notice for ${view.unitCode} is closed (${outcome}). The tenancy continues as normal.` });
      await sendNow(m, s.sms);
    }
  }
  return { ok: true, status: outcome };
}

export function renderNoticePdf(v: NoticeView): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    const doc = new PDFDocument({ size: "A4", margin: 56, info: { Title: noticeTitle(v.stage, v.regime) } });
    const chunks: Buffer[] = [];
    doc.on("data", (c: Buffer) => chunks.push(c));
    doc.on("end", () => resolve(Buffer.concat(chunks)));
    doc.on("error", reject);
    const maroon = "#5E0202";
    const long = (iso: string) => new Date(`${iso}T00:00:00Z`).toLocaleDateString("en-GB", { day: "numeric", month: "long", year: "numeric", timeZone: "UTC" });
    doc.rect(0, 0, 595, 6).fill(maroon);
    doc.fillColor("#111").font("Helvetica-Bold").fontSize(16).text(v.agencyName, 56, 36);
    doc.font("Helvetica").fontSize(9).fillColor("#555").text(`Letting agents for ${v.landlordName}${v.agencyPhone ? ` · ${v.agencyPhone}` : ""}`);
    doc.fontSize(9).fillColor("#333").text(`No. ${v.noticeId}`, 350, 38, { width: 189, align: "right" }).text(`Date: ${long(v.issuedOn)}`, { width: 189, align: "right" });
    doc.moveTo(56, 86).lineTo(539, 86).strokeColor("#ddd").stroke();
    doc.font("Helvetica").fontSize(10).fillColor("#333").text("To:", 56, 100);
    doc.font("Helvetica-Bold").fillColor("#111").text(v.tenantName, 90, 100);
    doc.font("Helvetica").fillColor("#333").text(`${v.unitCode}${v.buildingName ? `, ${v.buildingName}` : ""}`, 90);
    doc.moveDown(1.2);
    doc.font("Helvetica-Bold").fontSize(15).fillColor(maroon).text(noticeTitle(v.stage, v.regime).toUpperCase(), 56, undefined, { width: 483, align: "center" });
    doc.font("Helvetica-Oblique").fontSize(9).fillColor("#555").text(lawLine(v.stage, v.regime), { width: 483, align: "center" });
    doc.moveDown(1);
    let n = 0;
    for (const p of noticeParagraphs(v)) {
      const sub = /^\([a-z]\)/.test(p);
      if (!sub) n += 1;
      doc.font("Helvetica").fontSize(10.5).fillColor("#111")
        .text(sub ? p : `${n}. ${p}`, sub ? 80 : 56, undefined, { width: sub ? 459 : 483, align: "left", lineGap: 2 });
      doc.moveDown(0.5);
    }
    const key = v.stage === "remedy" ? `Put right by: ${long(v.remedyBy!)}` : `Leave by: ${long(v.vacateBy!)}`;
    doc.moveDown(0.4);
    const y = doc.y;
    doc.rect(56, y, 483, 28).fill("#F4F1EE");
    doc.font("Helvetica-Bold").fontSize(12).fillColor(maroon).text(key, 66, y + 8, { width: 463 });
    doc.y = y + 44;
    doc.font("Helvetica").fontSize(10).fillColor("#111").text(`Signed for ${v.agencyName}, agents for the landlord:`, 56);
    doc.moveDown(2.2);
    doc.text("________________________________          Date: ____________________");
    doc.moveDown(1.6);
    doc.font("Helvetica-Bold").fontSize(9).fillColor("#333").text("Received by the tenant (if delivered by hand)");
    doc.font("Helvetica").moveDown(1.4).text("Name: __________________________   Signature: ________________   Date: __________");
    doc.moveDown(0.8).text("Witness: ________________________   Signature: ________________");
    doc.end();
  });
}

/** Breach labels, for the office form. */
export const breachOptions = () => Object.entries(BREACH_LABELS).map(([value, label]) => ({ value, label }));
