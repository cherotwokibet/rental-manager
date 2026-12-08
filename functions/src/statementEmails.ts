// Email a landlord statement (one email record per statement version, in
// agencies/{a}/statementEmails/{statementId}). Statements stay immutable; the
// send status lives beside them.
import type { Firestore } from "firebase-admin/firestore";
import { FieldValue } from "firebase-admin/firestore";
import type { Bucket } from "@google-cloud/storage";
import type { Statement } from "./domain/statement";
import { isEmail, statementEmail } from "./domain/statementEmail";
import type { EmailProvider } from "./email";

export class StatementEmailError extends Error {}

export async function emailStatement(
  db: Firestore, bucket: Bucket | null, provider: EmailProvider,
  agencyId: string, statementId: string, by: string, opts: { resend?: boolean } = {},
): Promise<{ status: "sent" | "already_sent" | "failed"; to: string; error?: string }> {
  const a = db.collection("agencies").doc(agencyId);
  const st = await a.collection("landlordStatements").doc(statementId).get();
  if (!st.exists) throw new StatementEmailError(`no statement ${statementId}`);
  const s = st.data() as Statement & { version: number; pdfPath: string | null };
  const [landlord, agency] = await Promise.all([a.collection("landlords").doc(s.landlordId).get(), a.get()]);
  const to = landlord.get("email");
  if (!isEmail(to)) throw new StatementEmailError(`${s.landlordName} has no email address. Add one on the Landlords screen.`);

  const ref = a.collection("statementEmails").doc(statementId);
  const prior = await ref.get();
  if (prior.get("status") === "sent" && !opts.resend) return { status: "already_sent", to: prior.get("to") };

  const { subject, text } = statementEmail(s, s.version, agency.get("name") ?? "Your letting agent");
  const attachments = [];
  if (bucket && s.pdfPath) {
    const [content] = await bucket.file(s.pdfPath).download();
    attachments.push({ filename: `statement-${s.period}-v${s.version}.pdf`, contentType: "application/pdf", content });
  }
  const base = {
    landlordId: s.landlordId, statementId, period: s.period, version: s.version, to, subject, text,
    attachment: attachments[0]?.filename ?? null, provider: provider.name, requestedBy: by,
    requestedAt: new Date().toISOString(), sendCount: FieldValue.increment(1),
  };
  try {
    const r = await provider.send({ to, subject, text, attachments });
    await ref.set({ ...base, status: "sent", messageId: r.id, sentAt: new Date().toISOString(), error: null }, { merge: true });
    return { status: "sent", to };
  } catch (e) {
    const error = e instanceof Error ? e.message : String(e);
    await ref.set({ ...base, status: "failed", error }, { merge: true });
    return { status: "failed", to, error };
  }
}

/** Admin sets where a landlord's statements go, and whether they go automatically each month. */
export async function setLandlordContact(
  db: Firestore, agencyId: string, landlordId: string, email: string | null, emailStatements: boolean, by: string,
) {
  const e = email ? email.trim().toLowerCase() : null;
  if (e !== null && !isEmail(e)) throw new StatementEmailError(`not an email address: ${email}`);
  if (emailStatements && !e) throw new StatementEmailError("add an email address before switching on monthly emails");
  const ref = db.collection("agencies").doc(agencyId).collection("landlords").doc(landlordId);
  if (!(await ref.get()).exists) throw new StatementEmailError(`no landlord ${landlordId}`);
  await ref.update({ email: e, emailStatements, contactUpdatedBy: by, contactUpdatedAt: new Date().toISOString() });
  return { email: e, emailStatements };
}
