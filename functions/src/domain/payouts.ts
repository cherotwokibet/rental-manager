// Money the agency spends or advances for a landlord, and the month-end payout
// steps. Pure logic, no Firestore: expenses, monthly repeats, advance recovery
// and the payout status machine.
import type { Cents } from "./types";

export const EXPENSE_CATEGORIES = [
  "Repairs and maintenance", "Plumbing", "Electrical", "Painting", "Cleaning", "Security",
  "Caretaker wages", "Garbage collection", "Water bill", "Electricity (common areas)",
  "Land rates", "Insurance", "Legal fees", "Advertising", "Bank charges", "Other",
] as const;

export class ExpenseError extends Error {}

const PERIOD = /^\d{4}-\d{2}$/;

export interface ExpenseInput {
  propertyId: string;
  unitId?: string | null;
  category: string;
  description: string;
  amountKes: number;
  period: string;
  paidTo?: string;
  reference?: string;
}

/** Checks and tidies an expense typed by office staff. */
export function validateExpense(i: Partial<ExpenseInput>) {
  const description = String(i.description ?? "").trim();
  const category = String(i.category ?? "").trim();
  const amount = Number(i.amountKes);
  if (!i.propertyId) throw new ExpenseError("Pick the building");
  if (!(EXPENSE_CATEGORIES as readonly string[]).includes(category)) throw new ExpenseError("Pick a category");
  if (description.length < 3) throw new ExpenseError("Say what the expense was for");
  if (description.length > 120) throw new ExpenseError("Keep the description under 120 characters");
  if (!Number.isFinite(amount) || amount <= 0) throw new ExpenseError("Enter an amount above zero");
  if (amount > 10_000_000) throw new ExpenseError("That amount looks too large; check it");
  if (!PERIOD.test(String(i.period))) throw new ExpenseError("Month must be YYYY-MM");
  return {
    propertyId: String(i.propertyId), unitId: i.unitId ? String(i.unitId) : null, category, description,
    amountCents: Math.round(amount * 100), period: String(i.period),
    paidTo: String(i.paidTo ?? "").trim().slice(0, 80) || null, reference: String(i.reference ?? "").trim().slice(0, 40) || null,
  };
}

export interface RecurringExpense {
  id: string;
  description: string;
  unitId?: string | null;
  amountCents: Cents;
  startPeriod: string;
  /** Last month it applies to; null while it runs. */
  endPeriod: string | null;
}

/** The monthly repeats that fall in a statement month. */
export function recurringFor(period: string, rows: RecurringExpense[]) {
  return rows
    .filter((r) => r.startPeriod <= period && (r.endPeriod == null || r.endPeriod >= period))
    .map((r) => ({ description: `${r.description} (monthly)`, unitId: r.unitId ?? undefined, amountCents: r.amountCents }));
}

export function previousPeriod(p: string): string {
  const [y, m] = p.split("-").map(Number);
  const d = new Date(Date.UTC(y, m - 2, 1));
  return d.toISOString().slice(0, 7);
}

export interface AdvanceInput {
  landlordId: string;
  description: string;
  amountKes: number;
  installmentKes: number;
  startPeriod: string;
  reference?: string;
}

export function validateAdvance(i: Partial<AdvanceInput>) {
  const description = String(i.description ?? "").trim();
  const amount = Number(i.amountKes), inst = Number(i.installmentKes);
  if (!i.landlordId) throw new ExpenseError("Pick the landlord");
  if (description.length < 3) throw new ExpenseError("Say what the advance was for");
  if (!Number.isFinite(amount) || amount <= 0) throw new ExpenseError("Enter the amount advanced");
  if (!Number.isFinite(inst) || inst <= 0) throw new ExpenseError("Enter how much to recover each month");
  if (inst > amount) throw new ExpenseError("The monthly recovery cannot be more than the advance");
  if (!PERIOD.test(String(i.startPeriod))) throw new ExpenseError("First month must be YYYY-MM");
  return {
    landlordId: String(i.landlordId), description: description.slice(0, 120), amountCents: Math.round(amount * 100),
    installmentCents: Math.round(inst * 100), startPeriod: String(i.startPeriod),
    reference: String(i.reference ?? "").trim().slice(0, 40) || null,
  };
}

export interface AdvanceRow {
  id: string;
  description: string;
  amountCents: Cents;
  installmentCents: Cents;
  startPeriod: string;
  /** Recovered so far, by statement month (written when a payout is approved). */
  recoveries: Record<string, Cents>;
  status: "active" | "cleared" | "cancelled";
}

/** What is still owed on an advance before this month's recovery. */
export function remainingBefore(a: AdvanceRow, period: string): Cents {
  const taken = Object.entries(a.recoveries ?? {}).filter(([p]) => p !== period).reduce((s, [, c]) => s + c, 0);
  return Math.max(a.amountCents - taken, 0);
}

/** Advances due for recovery in a month, before capping at the payout. */
export function advancesDue(period: string, rows: AdvanceRow[]) {
  return rows
    .filter((a) => a.status !== "cancelled" && a.startPeriod <= period)
    .map((a) => ({ id: a.id, description: a.description, remainingCents: remainingBefore(a, period), installmentCents: a.installmentCents }))
    .filter((a) => a.remainingCents > 0)
    .sort((x, y) => x.id.localeCompare(y.id));
}

/**
 * Takes each advance's monthly instalment from the payout, oldest first, never
 * taking the payout below zero: a short month recovers less and the rest waits.
 */
export function recoverAdvances(netBeforeCents: Cents, due: { id: string; description: string; remainingCents: Cents; installmentCents: Cents }[]) {
  let room = Math.max(netBeforeCents, 0);
  const items: { id: string; description: string; amountCents: Cents; remainingAfterCents: Cents }[] = [];
  for (const a of due) {
    const take = Math.min(a.installmentCents, a.remainingCents, room);
    room -= take;
    items.push({ id: a.id, description: a.description, amountCents: take, remainingAfterCents: a.remainingCents - take });
  }
  return { items, totalCents: items.reduce((s, i) => s + i.amountCents, 0) };
}

// ---------------------------------------------------------------------------
// Payout steps: draft -> checked -> approved -> paid. Reopen goes back to draft.
// ---------------------------------------------------------------------------
export type PayoutStatus = "draft" | "checked" | "approved" | "paid";
export type PayoutAction = "check" | "approve" | "pay" | "reopen";

export class PayoutError extends Error {}

export function nextStatus(from: PayoutStatus, action: PayoutAction, role: string): PayoutStatus {
  switch (action) {
    case "check":
      if (from !== "draft") throw new PayoutError(`Only a draft can be checked (this one is ${from})`);
      return "checked";
    case "approve":
      if (role !== "admin") throw new PayoutError("Only an office admin can approve a payout");
      if (from !== "checked") throw new PayoutError("Check the statement before approving it");
      return "approved";
    case "pay":
      if (from !== "approved") throw new PayoutError("Approve the payout before recording it as paid");
      return "paid";
    case "reopen":
      if (role !== "admin") throw new PayoutError("Only an office admin can reopen a payout");
      if (from === "paid") throw new PayoutError("This payout is already paid; record a correction on next month's statement");
      if (from === "draft") throw new PayoutError("Already a draft");
      return "draft";
  }
}

/** Statements for an approved or paid month are frozen: reopen first. */
export const locksStatement = (s: PayoutStatus | undefined) => s === "approved" || s === "paid";
