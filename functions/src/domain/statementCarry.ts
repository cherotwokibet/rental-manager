// Which payments a landlord's statement counts. Pure logic, no Firestore.
//
// A month whose payout is approved or paid is closed: its statement cannot change. Money that
// is recorded for it afterwards (an unmatched payment placed late, a cash payment entered
// late, a payment moved from another unit) goes on the first month still open, and a payment
// reversed after its month was closed is taken back there. Every payment is counted once.
import type { Account, Cents } from "./types";

export type Alloc = { account: Account; amountCents: Cents };

export interface PaymentRow {
  id: string;
  unitId: string;
  period: string;
  createdAt: string;
  reversed: boolean;
  collected: Alloc[];
}

export interface CarriedItem {
  paymentId: string;
  /** late: recorded after its month was closed. reversed: counted on a closed month, then reversed. */
  kind: "late" | "reversed";
  unitId: string;
  /** The month the payment belongs to. */
  period: string;
  amountCents: Cents;
}

/** The statement behind an approved or paid payout. */
export interface ClosedStatement {
  period: string;
  generatedAt: string;
  /** Payments of its own month it counted. Statements made before this was kept have none. */
  countedPaymentIds?: string[];
  carriedItems?: { paymentId: string; kind: "late" | "reversed" }[];
}

export const nextMonth = (p: string): string => {
  const [y, m] = p.split("-").map(Number);
  return new Date(Date.UTC(y, m, 1)).toISOString().slice(0, 7);
};

/** The first month from `period` on whose statement can still change. */
export function openMonth(period: string, closed: Set<string>): string {
  let m = period;
  while (closed.has(m)) m = nextMonth(m);
  return m;
}

/** How many times these statements count a payment, less the times they took it back (0 or 1 when all is well). */
export function timesCounted(p: { id: string; period?: string; createdAt?: string }, statements: ClosedStatement[]): number {
  let n = 0;
  for (const s of statements) {
    if (s.countedPaymentIds) n += s.countedPaymentIds.includes(p.id) ? 1 : 0;
    // An older statement counted everything recorded for its month by the time it was made.
    else if (p.period === s.period && (p.createdAt ?? "") <= s.generatedAt) n += 1;
    for (const c of s.carriedItems ?? []) if (c.paymentId === p.id) n += c.kind === "late" ? 1 : -1;
  }
  return n;
}

export interface Picked {
  /** Payments of the statement's own month. */
  own: PaymentRow[];
  /** From earlier, closed months. */
  carried: { item: CarriedItem; collected: Alloc[] }[];
  /** Payments of this month already counted on another closed statement. */
  leftOut: string[];
}

/** `closed`: the other months already closed for this landlord. `period` itself is treated as open. */
export function pickPayments(period: string, rows: PaymentRow[], closed: ClosedStatement[]): Picked {
  const others = closed.filter((s) => s.period !== period);
  const shut = new Set(others.map((s) => s.period));
  const out: Picked = { own: [], carried: [], leftOut: [] };
  for (const p of rows) {
    if (p.period > period || openMonth(p.period, shut) !== period) continue;
    const counted = timesCounted(p, others) > 0;
    const total = p.collected.reduce((s, c) => s + c.amountCents, 0);
    const item = { paymentId: p.id, unitId: p.unitId, period: p.period };
    if (p.reversed) {
      if (counted) {
        out.carried.push({
          item: { ...item, kind: "reversed", amountCents: -total },
          collected: p.collected.map((c) => ({ account: c.account, amountCents: -c.amountCents })),
        });
      }
    } else if (!counted) {
      if (p.period === period) out.own.push(p);
      else out.carried.push({ item: { ...item, kind: "late", amountCents: total }, collected: p.collected });
    } else if (p.period === period) out.leftOut.push(p.id);
  }
  return out;
}

/** Payments a draft would count (or take back) a second time, because another month was closed since it was made. */
export function countedTwice(draft: ClosedStatement, closed: ClosedStatement[]): string[] {
  const others = closed.filter((s) => s.period !== draft.period && s.countedPaymentIds);
  return [
    ...(draft.countedPaymentIds ?? []).filter((id) => timesCounted({ id }, others) > 0),
    ...(draft.carriedItems ?? []).filter((c) => {
      const n = timesCounted({ id: c.paymentId }, others);
      return c.kind === "late" ? n > 0 : n < 0;
    }).map((c) => c.paymentId),
  ];
}
