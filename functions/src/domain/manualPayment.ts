// A payment typed in by the office: cash, bank transfer, or an M-Pesa message. Pure checks.
import { MPESA_RECEIPT } from "./ledger";
import type { Cents } from "./types";

export class ManualPaymentError extends Error {}

export interface ManualPaymentInput {
  unitId: string;
  /** A past tenancy of the unit; the current one when left out. */
  leaseId?: string | null;
  amountKes: number;
  method: "cash" | "bank" | "mpesa";
  reference?: string | null;
  /** YYYY-MM-DD, the day the money was received. */
  paidOn: string;
  /** Made by the app for each form, so a repeated tap is one payment. */
  requestId?: string | null;
  sureNotDuplicate?: boolean;
  /** The M-Pesa message, pasted whole. */
  mpesaMessage?: string | null;
  /** Receipt, bank slip or screenshot, uploaded by this user (see storage.rules). */
  proofFiles?: ProofFile[] | null;
}

export interface ProofFile { path: string; name: string }

export const MAX_PROOF_FILES = 3;

/** The M-Pesa code a message starts with, or null. A code mixes letters and digits, so a phone number is not one. */
export const codeInMessage = (text: string): string | null =>
  text.toUpperCase().match(/\b(?=[A-Z0-9]*[A-Z])(?=[A-Z0-9]*\d)[A-Z0-9]{10}\b/)?.[0] ?? null;

/** What is kept to show the money came in; null when nothing was attached. */
export function checkProof(i: Partial<ManualPaymentInput>, reference: string | null, uploads: string) {
  const message = i.method === "mpesa" ? String(i.mpesaMessage ?? "").trim() : "";
  if (message.length > 1000) throw new ManualPaymentError("Paste only the one M-Pesa message");
  if (message && codeInMessage(message) !== reference) {
    throw new ManualPaymentError("The code typed is not the one in the M-Pesa message. Check both");
  }
  const files = (Array.isArray(i.proofFiles) ? i.proofFiles : []).map((f) => ({
    path: String(f?.path ?? ""), name: String(f?.name ?? "").trim().slice(0, 120) || "Attachment",
  }));
  if (files.length > MAX_PROOF_FILES) throw new ManualPaymentError(`Attach up to ${MAX_PROOF_FILES} files`);
  if (files.some((f) => !f.path.startsWith(uploads) || f.path.slice(uploads.length).includes("/"))) throw new ManualPaymentError("That file cannot be attached");
  return message || files.length ? { message: message || null, files } : null;
}

const MAX_KES = 10_000_000;

export function checkManualPayment(i: Partial<ManualPaymentInput>, today: string) {
  const method = i.method;
  if (method !== "cash" && method !== "bank" && method !== "mpesa") throw new ManualPaymentError("How was it paid: cash, bank or M-Pesa?");
  const amountCents: Cents = Math.round(Number(i.amountKes) * 100);
  if (!Number.isFinite(amountCents) || amountCents <= 0) throw new ManualPaymentError("Enter the amount received");
  if (amountCents > MAX_KES * 100) throw new ManualPaymentError("That amount looks too large; check it");
  const paidOn = String(i.paidOn ?? "");
  const day = new Date(`${paidOn}T00:00:00Z`);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(paidOn) || Number.isNaN(day.getTime())) throw new ManualPaymentError("Pick the day it was paid");
  if (paidOn > today) throw new ManualPaymentError("The day it was paid cannot be in the future");
  if (Date.parse(today) - day.getTime() > 366 * 86_400_000) throw new ManualPaymentError("That day is over a year ago; check it");
  let reference = String(i.reference ?? "").trim().slice(0, 40) || null;
  if (method === "mpesa") {
    reference = reference?.toUpperCase() ?? null;
    if (!reference || !MPESA_RECEIPT.test(reference)) throw new ManualPaymentError("Type the M-Pesa code: 10 letters and numbers, as in the message");
  }
  if (method === "bank" && !reference) throw new ManualPaymentError("Add the bank reference or slip number");
  const requestId = i.requestId && /^[A-Za-z0-9-]{16,40}$/.test(i.requestId) ? i.requestId : null;
  return {
    unitId: String(i.unitId ?? ""), leaseId: i.leaseId ? String(i.leaseId) : null, amountCents, method, reference, paidOn, requestId,
    sureNotDuplicate: i.sureNotDuplicate === true,
  };
}
