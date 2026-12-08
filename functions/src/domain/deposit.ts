// Damage charges and the deposit at move-out (decided with the agency, 8 Dec 2026):
// while the tenant still lives there, damage is billed as an extra charge with the
// rent; when they leave, the agency assesses the damage, takes it from the deposit
// and refunds the rest to the tenant.
import { allocate } from "./ledger";
import type { Account, Cents, LedgerEntry } from "./types";

export interface DamageItem { description: string; amountCents: Cents }

export function damageItems(raw: unknown): DamageItem[] {
  if (!Array.isArray(raw)) return [];
  return raw.map((r) => ({
    description: String((r as { description?: unknown })?.description ?? "").trim().slice(0, 120),
    amountCents: Math.round(Number((r as { amountKes?: unknown })?.amountKes) * 100),
  }));
}

export function validateItems(items: DamageItem[], allowEmpty: boolean): string[] {
  const e: string[] = [];
  if (!items.length && !allowEmpty) e.push("Add at least one item");
  if (items.length > 20) e.push("At most 20 items");
  items.forEach((it, i) => {
    if (!it.description) e.push(`Item ${i + 1}: say what was damaged`);
    if (!Number.isInteger(it.amountCents) || it.amountCents <= 0 || it.amountCents > 100_000_000) e.push(`Item ${i + 1}: enter the cost in shillings (up to 1,000,000)`);
  });
  return e;
}

/**
 * Deposit the agency holds for this lease: deposit billed through the ledger
 * (move-in bill) minus what is still unpaid on it. Leases loaded from the pilot
 * sheet have no deposit bill; their deposit is the sheet's "deposit held".
 */
export function depositHeld(entries: LedgerEntry[], importedHeldCents: Cents): Cents {
  const dep = entries.filter((e) => e.account === "deposit");
  const billed = dep.filter((e) => e.type === "invoice").reduce((s, e) => s + e.amountCents, 0);
  if (billed === 0) return Math.max(importedHeldCents, 0);
  const owed = dep.reduce((s, e) => s + e.amountCents, 0);
  return Math.max(billed - Math.max(owed, 0), 0);
}

export interface Settlement {
  heldCents: Cents;
  damageCents: Cents;
  /** Deposit used, by account: damage first, then (if chosen) unpaid rent and bills, oldest first. */
  applied: { account: Account; amountCents: Cents }[];
  appliedCents: Cents;
  refundCents: Cents;
  /** What the former tenant still owes after the deposit is used up. */
  stillOwedCents: Cents;
}

/**
 * entries: the lease ledger BEFORE the move-out damage is posted. Unpaid damage
 * already billed while the tenant lived there counts as damage too.
 */
export function settle(entries: LedgerEntry[], heldCents: Cents, newDamage: DamageItem[], deductUnpaid: boolean): Settlement {
  const newDamageCents = newDamage.reduce((s, i) => s + i.amountCents, 0);
  const unpaid = allocate(entries);
  const owedOn = (acct: Account) => (unpaid.get(acct) ?? []).reduce((s, u) => s + u.unpaidCents, 0);
  const damageCents = newDamageCents + owedOn("damage");
  const others: { account: Account; period: string; cents: Cents }[] = [];
  for (const [account, list] of unpaid) {
    if (account === "damage" || account === "deposit") continue;
    for (const u of list) others.push({ account, period: u.period, cents: u.unpaidCents });
  }
  others.sort((a, b) => a.period.localeCompare(b.period));

  let left = heldCents;
  const applied = new Map<Account, Cents>();
  const take = (account: Account, cents: Cents) => {
    const t = Math.min(left, cents);
    if (t > 0) { applied.set(account, (applied.get(account) ?? 0) + t); left -= t; }
  };
  take("damage", damageCents);
  if (deductUnpaid) for (const o of others) take(o.account, o.cents);
  const appliedCents = heldCents - left;
  const otherOwed = others.reduce((s, o) => s + o.cents, 0);
  const totalOwed = damageCents + otherOwed;
  return {
    heldCents, damageCents, applied: [...applied].map(([account, amountCents]) => ({ account, amountCents })), appliedCents,
    refundCents: left,
    stillOwedCents: Math.max(totalOwed - appliedCents, 0),
  };
}

export function settlementText(p: { firstName: string; unitCode: string; s: Settlement }): string {
  const k = (c: Cents) => `KES ${(c / 100).toLocaleString("en-KE", { maximumFractionDigits: 2 })}`;
  const parts = [`Hello ${p.firstName}, your deposit for ${p.unitCode} is settled. Deposit ${k(p.s.heldCents)}`];
  if (p.s.damageCents) parts.push(`damage ${k(p.s.damageCents)}`);
  const other = p.s.appliedCents - Math.min(p.s.damageCents, p.s.appliedCents);
  if (other > 0) parts.push(`unpaid rent and bills ${k(other)}`);
  let text = parts.join(", ") + `. Refund to you: ${k(p.s.refundCents)}.`;
  if (p.s.stillOwedCents > 0) text += ` Still owed: ${k(p.s.stillOwedCents)}.`;
  return text + " Ask the office for the details.";
}
