// New leases (move-in). Pure logic, no Firestore.
import type { Cents, InvoiceLine } from "./types";

/** Kenyan mobile numbers to 2547XXXXXXXX / 2541XXXXXXXX. null when it doesn't look like one. */
export function normalisePhone(raw: string): string | null {
  const d = String(raw).replace(/[^\d+]/g, "").replace(/^\+/, "");
  const m = d.match(/^(?:254|0)?([71]\d{8})$/);
  return m ? `254${m[1]}` : null;
}

const DATE = /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/;
const daysIn = (y: number, m: number) => new Date(Date.UTC(y, m, 0)).getUTCDate();

/** Rent for the part of the first month from the start date (inclusive), to the shilling. */
export function proratedRentCents(rentCents: Cents, startDate: string): Cents {
  const [y, m, d] = startDate.split("-").map(Number);
  const total = daysIn(y, m);
  if (d === 1) return rentCents;
  return Math.round((rentCents * (total - d + 1)) / total / 100) * 100;
}

/** The month after the start month: regular monthly invoices begin there. */
export function nextPeriod(date: string): string {
  const [y, m] = date.split("-").map(Number);
  return new Date(Date.UTC(y, m, 1)).toISOString().slice(0, 7);
}

export interface NewLeaseInput {
  tenantName: string;
  phone: string;
  idNumber?: string;
  email?: string | null;
  rentCents: Cents;
  depositCents: Cents;
  startDate: string;
  endDate?: string | null;
}

export function validateLease(i: Partial<NewLeaseInput>): string[] {
  const e: string[] = [];
  if (!String(i.tenantName ?? "").trim()) e.push("tenant name is required");
  if (!normalisePhone(String(i.phone ?? ""))) e.push("phone must be a Kenyan mobile number, e.g. 0712 345678");
  if (i.email && !/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(String(i.email).trim())) e.push("email address does not look right");
  if (!Number.isInteger(i.rentCents) || i.rentCents! <= 0) e.push("rent must be more than zero");
  if (!Number.isInteger(i.depositCents) || i.depositCents! < 0) e.push("deposit must be zero or more");
  if (!DATE.test(String(i.startDate))) e.push("start date must be YYYY-MM-DD");
  if (i.endDate != null && i.endDate !== "" && (!DATE.test(String(i.endDate)) || String(i.endDate) <= String(i.startDate))) {
    e.push("end date must be after the start date");
  }
  return e;
}

/** Move-in bill: deposit plus the first (part) month's rent. */
export function moveInLines(i: NewLeaseInput): InvoiceLine[] {
  const lines: InvoiceLine[] = [];
  if (i.depositCents > 0) lines.push({ account: "deposit", amountCents: i.depositCents, description: "Deposit" });
  const first = proratedRentCents(i.rentCents, i.startDate);
  const period = i.startDate.slice(0, 7);
  lines.push({
    account: "rent", amountCents: first,
    description: first === i.rentCents ? `Rent ${period}` : `Rent ${period} from ${i.startDate} (part month)`,
  });
  return lines;
}

/** Days until a lease's end date (negative once past). null for open-ended leases. */
export function daysToEnd(endDate: string | null | undefined, today: string): number | null {
  if (!endDate) return null;
  return Math.round((Date.parse(endDate) - Date.parse(today)) / 86_400_000);
}
