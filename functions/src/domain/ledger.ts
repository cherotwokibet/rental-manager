// Pure ledger logic: no Firestore here, so it is easy to test and reuse
// from Cloud Functions, the import tool and (later) statement generation.
import {
  Account, AgeingBucket, BalanceProjection, Cents, Invoice, LedgerEntry, Payment,
} from "./types";

export const toCents = (kes: number | null | undefined): Cents =>
  kes == null || Number.isNaN(kes) ? 0 : Math.round(kes * 100);

export const formatKes = (cents: Cents): string => {
  const sign = cents < 0 ? "-" : "";
  const abs = Math.abs(cents);
  const whole = Math.floor(abs / 100).toLocaleString("en-KE");
  const frac = abs % 100;
  return `${sign}KES ${whole}${frac ? "." + String(frac).padStart(2, "0") : ""}`;
};

/** Ledger entries an invoice creates: one per line (positive). */
export function invoiceEntries(inv: Invoice): Omit<LedgerEntry, "id">[] {
  if (inv.lines.length === 0) throw new Error(`invoice ${inv.id} has no lines`);
  const total = inv.lines.reduce((s, l) => s + l.amountCents, 0);
  if (total !== inv.totalCents) throw new Error(`invoice ${inv.id} total ${inv.totalCents} != lines ${total}`);
  return inv.lines.map((l) => ({
    leaseId: inv.leaseId, unitId: inv.unitId, landlordId: inv.landlordId,
    type: "invoice", account: l.account, amountCents: l.amountCents,
    period: inv.period, effectiveAt: inv.issuedAt, dueDate: inv.dueDate, ref: `invoices/${inv.id}`,
    description: l.description,
  }));
}

/** The ledger entry a payment creates (negative). */
export function paymentEntry(p: Payment): Omit<LedgerEntry, "id"> {
  if (!Number.isInteger(p.amountCents) || p.amountCents <= 0) {
    throw new Error(`payment ${p.id} must be a positive whole number of cents`);
  }
  return {
    leaseId: p.leaseId, unitId: p.unitId, landlordId: p.landlordId,
    type: "payment", account: p.account, amountCents: -p.amountCents,
    period: p.period, effectiveAt: p.paidAt, ref: `payments/${p.id}`,
    ...(p.reference ? { description: `${p.method === "cash" ? "Cash receipt" : "Bank ref"} ${p.reference}` } : {}),
  };
}

/**
 * Splits an incoming payment across what the tenant owes: any unpaid deposit
 * first, then the oldest unpaid bills (rent, water, ...) in date order, and
 * anything left over as rent paid in advance. Keeps deposits out of "rent
 * collected" on landlord statements, and pays water bills when they are oldest.
 */
export function splitPayment(existing: LedgerEntry[], amountCents: Cents): { account: Account; amountCents: Cents }[] {
  const unpaid = allocate(existing);
  const owed: { account: Account; period: string; cents: Cents }[] = [];
  for (const [account, list] of unpaid) for (const u of list) owed.push({ account, period: u.period, cents: u.unpaidCents });
  const rank = (o: { account: Account }) => (o.account === "deposit" ? 0 : 1);
  owed.sort((a, b) => rank(a) - rank(b) || a.period.localeCompare(b.period));
  const out = new Map<Account, Cents>();
  let left = amountCents;
  for (const o of owed) {
    if (left <= 0) break;
    const take = Math.min(left, o.cents);
    out.set(o.account, (out.get(o.account) ?? 0) + take);
    left -= take;
  }
  if (left > 0) out.set("rent", (out.get("rent") ?? 0) + left);
  return [...out].map(([account, cents]) => ({ account, amountCents: cents }));
}

/** A reversal cancels an entry exactly; the original is never edited. */
export function reversalOf(e: LedgerEntry, reason: string, at: string): Omit<LedgerEntry, "id"> {
  if (e.type === "reversal") throw new Error("cannot reverse a reversal; post a new entry instead");
  return {
    leaseId: e.leaseId, unitId: e.unitId, landlordId: e.landlordId,
    type: "reversal", account: e.account, amountCents: -e.amountCents,
    period: e.period, effectiveAt: at, reversesEntryId: e.id, description: reason,
  };
}

/**
 * The entries that still count: a reversed entry and its reversal cancel exactly, so both are
 * left out. Otherwise the reversal of a payment would read as a new, undated charge.
 */
export function standing(entries: LedgerEntry[]): LedgerEntry[] {
  const reversed = new Set(entries.filter((e) => e.type === "reversal" && e.reversesEntryId).map((e) => e.reversesEntryId));
  if (!reversed.size) return entries;
  const known = new Set(entries.map((e) => e.id));
  return entries.filter((e) => (e.type === "reversal" ? !known.has(e.reversesEntryId ?? "") : !reversed.has(e.id)));
}

const byDate = (a: { effectiveAt: string; period: string }, b: { effectiveAt: string; period: string }) =>
  a.period.localeCompare(b.period) || a.effectiveAt.localeCompare(b.effectiveAt);

export interface UnpaidCharge { period: string; unpaidCents: Cents; /** Last day to pay, when the charge came from a bill. */ dueDate?: string }

/**
 * FIFO allocation per account: credits (payments, reversals of charges) pay off
 * the oldest charges first. Returns what is still unpaid per period.
 */
export function allocate(entries: LedgerEntry[]): Map<Account, UnpaidCharge[]> {
  const out = new Map<Account, UnpaidCharge[]>();
  const live = standing(entries);
  const accounts = new Set(live.map((e) => e.account));
  for (const acct of accounts) {
    const list = live.filter((e) => e.account === acct).sort(byDate);
    const charges = list.filter((e) => e.amountCents > 0).map((e): UnpaidCharge => ({
      period: e.period, unpaidCents: e.amountCents, ...(e.dueDate ? { dueDate: e.dueDate } : {}),
    }));
    let credit = -list.filter((e) => e.amountCents < 0).reduce((s, e) => s + e.amountCents, 0);
    for (const c of charges) {
      const used = Math.min(credit, c.unpaidCents);
      c.unpaidCents -= used;
      credit -= used;
    }
    out.set(acct, charges.filter((c) => c.unpaidCents > 0));
  }
  return out;
}

export function project(entries: LedgerEntry[]): BalanceProjection {
  const byAccount: Partial<Record<Account, Cents>> = {};
  let total = 0;
  let lastPaymentAt: string | null = null;
  for (const e of entries) {
    byAccount[e.account] = (byAccount[e.account] ?? 0) + e.amountCents;
    total += e.amountCents;
  }
  for (const e of standing(entries)) {
    if (e.type === "payment" && (!lastPaymentAt || e.effectiveAt > lastPaymentAt)) lastPaymentAt = e.effectiveAt;
  }
  let oldest: string | null = null;
  let first: { from: string; dueDate: string | null } | null = null;
  if (total > 0) {
    for (const unpaid of allocate(entries).values()) {
      for (const u of unpaid) {
        if (!oldest || u.period < oldest) oldest = u.period;
        const from = u.dueDate ?? `${u.period}-01`;
        if (!first || from < first.from) first = { from, dueDate: u.dueDate ?? null };
      }
    }
  }
  return { totalCents: total, byAccount, oldestUnpaidPeriod: oldest, oldestUnpaidDue: first?.dueDate ?? null, lastPaymentAt, entryCount: entries.length };
}

/** Days past the last day to pay of the oldest unpaid bill (the 1st of its month when no bill gives a date). */
export function ageing(p: BalanceProjection, asOf: string): AgeingBucket {
  if (p.totalCents < 0) return "credit";
  if (p.totalCents === 0 || !p.oldestUnpaidPeriod) return "clear";
  const due = new Date(`${p.oldestUnpaidDue ?? `${p.oldestUnpaidPeriod}-01`}T00:00:00Z`).getTime();
  const days = Math.floor((new Date(asOf).getTime() - due) / 86_400_000);
  if (days <= 0) return "current";
  if (days <= 30) return "1-30";
  if (days <= 60) return "31-60";
  return "60+";
}

export const MPESA_RECEIPT = /^[A-Z0-9]{10}$/;
