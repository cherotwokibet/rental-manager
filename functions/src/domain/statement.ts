// Monthly landlord statement: pure calculation, no Firestore.
import type { Account, Cents, LedgerEntry, UnitUse } from "./types";
import type { Alloc, CarriedItem } from "./statementCarry";
import { standing } from "./ledger";
import { CommissionTerms, computeCommission, describeTerms } from "./commission";
import { recoverAdvances } from "./payouts";

/** What one tenancy's ledger says about the statement month. */
export interface TenancyMonth {
  unitId: string;
  /** Charges of the month: bills, corrections and cancelled bills. No payments, no balance brought forward. */
  chargedCents: Cents;
  /** Owed on everything up to the end of the month (minus: paid ahead). */
  closingCents: Cents;
  /** The tenant has moved out since. */
  ended: boolean;
}

/**
 * A tenancy's month from its balance today and its ledger from that month on, so years of
 * older entries need not be read: later months are taken off again.
 */
export function tenancyMonth(
  t: { unitId: string; balanceCents: Cents; ended: boolean }, entries: LedgerEntry[], period: string,
): TenancyMonth {
  const later = entries.filter((e) => e.period > period).reduce((s, e) => s + e.amountCents, 0);
  // A refund of rent paid ahead is a payment going the other way, though the ledger calls it an adjustment.
  const charges = standing(entries.filter((e) => e.period === period))
    .filter((e) => e.type !== "payment" && e.type !== "opening_balance" && !e.ref?.startsWith("payments/"));
  return {
    unitId: t.unitId, ended: t.ended, closingCents: t.balanceCents - later,
    chargedCents: charges.reduce((s, e) => s + e.amountCents, 0),
  };
}

export interface StatementInputs {
  landlord: {
    id: string;
    name: string;
    /** Commission terms in force for the statement month. null = none recorded yet. */
    commission: CommissionTerms | null;
    residency: "resident" | "non_resident";
    /** Agency appointed as rental income tax agent for this landlord. Off for the pilot. */
    mriWithholding: boolean;
  };
  period: string; // YYYY-MM
  units: { code: string; use: UnitUse; tenantName: string | null; balanceCents: Cents }[];
  /** Every tenancy's month. Left out where only the payout matters (the Overview): balances are then today's. */
  tenancies?: TenancyMonth[];
  /** Invoice lines issued in the period. */
  billed: { unitId: string; account: Account; amountCents: Cents; /** Water bills: units used. */ waterUnits?: number }[];
  /** Payments whose period is the statement period. */
  collected: { unitId: string; account: Account; amountCents: Cents }[];
  /** Payments for months already paid out: recorded late, or reversed since (see domain/statementCarry). */
  carried?: { item: CarriedItem; collected: Alloc[] }[];
  expenses: { description: string; unitId?: string; amountCents: Cents }[];
  /** Agency advances to the landlord still being recovered (see domain/payouts). */
  advances?: { id: string; description: string; remainingCents: Cents; installmentCents: Cents }[];
  emptyWater?: Omit<EmptyUnitWater, "deducted">[];
  /** Units in buildings whose water bill the agency pays: it keeps their water money to pay it with. */
  agencyWaterUnitIds?: string[];
  /** Buildings of that kind whose water bill was also typed as an expense. */
  waterBillTwice?: string[];
}

/**
 * Water used while a unit stood empty: the landlord's. Only shown where the landlord pays the
 * building's water bill, which already includes it; taken off the payout where the agency pays the bill.
 */
export interface EmptyUnitWater { unitId: string; units: number; parts: { from: number; to: number }[]; /** At the tenants' price. */ amountCents: Cents; /** Taken off this payout. */ deducted: boolean }

/**
 * One unit's month. It adds up across:
 * brought forward + rent + water + other = due; due - paid = balance.
 */
export interface StatementLine {
  unitId: string;
  tenantName: string | null;
  use: UnitUse;
  rentBilledCents: Cents;
  rentCollectedCents: Cents;
  /** Units of water billed this month (by meter), and what they came to. Missing on older statements. */
  waterUnits?: number;
  waterBilledCents?: Cents;
  waterCollectedCents: Cents;
  /** Owed (minus: paid ahead) before the month's charges. This and the next three are missing on older statements. */
  broughtForwardCents?: Cents;
  /** Charges besides rent and water: late fees, service charge, damage, deposits, corrections. */
  otherBilledCents?: Cents;
  dueCents?: Cents;
  /** Everything received that this statement counts, whatever it was for. */
  paidCents?: Cents;
  /** Owed at the end of the month. On older statements: when the statement was made. */
  balanceCents: Cents;
  /** Part of the balance owed by tenants who have moved out. */
  pastTenantsCents?: Cents;
}

export interface Statement {
  landlordId: string;
  landlordName: string;
  period: string;
  lines: StatementLine[];
  totals: {
    rentBilledCents: Cents;
    rentCollectedCents: Cents;
    residentialRentCollectedCents: Cents;
    commercialRentCollectedCents: Cents;
    waterUnits?: number;
    waterBilledCents?: Cents;
    waterCollectedCents: Cents;
    /** Of that, kept by the agency because it pays the building's water bill. Missing on older statements. */
    waterKeptCents?: Cents;
    /** Empty units' water, taken off for the same reason. */
    emptyWaterCents?: Cents;
    /** Deposits paid this month: held for the tenant, not landlord income, not in the payout. */
    depositsReceivedCents: Cents;
    /** Service charge and garbage collected: passed to the landlord, no commission (GUESS). */
    serviceCollectedCents: Cents;
    /** Late penalties collected: landlord income, no commission (GUESS). */
    penaltiesCollectedCents: Cents;
    /** Damage paid by tenants (with rent, or from the deposit at move-out): passed to the landlord. */
    damageCollectedCents: Cents;
    commissionCents: Cents;
    /** VAT on the commission (only when the agency charges VAT). */
    commissionVatCents: Cents;
    taxWithheldCents: Cents;
    expensesCents: Cents;
    /** Taken back this month towards money the agency advanced the landlord. */
    advanceRecoveredCents: Cents;
    netPayoutCents: Cents;
    broughtForwardCents?: Cents;
    otherBilledCents?: Cents;
    dueCents?: Cents;
    paidCents?: Cents;
    balanceCents?: Cents;
    pastTenantsCents?: Cents;
    arrearsCents: Cents;
    creditCents: Cents;
  };
  tax: { rule: "none" | "mri_7_5" | "non_resident_30"; rateBps: number; baseCents: Cents; note: string };
  commissionBps: number | null;
  /** The terms used, and a one-line description for the statement. */
  commission: (CommissionTerms & { label: string }) | null;
  /** Each expense deducted (repairs and others), so the landlord sees what was spent. */
  expenseItems: { description: string; unitId: string | null; amountCents: Cents }[];
  /** Each advance recovered, and what is left on it after this month. */
  /** Money of earlier months counted (or taken back, minus) on this statement. */
  carriedItems: CarriedItem[];
  advanceItems: { id: string; description: string; amountCents: Cents; remainingAfterCents: Cents }[];
  /** Missing on older statements. */
  emptyWater?: EmptyUnitWater[];
  warnings: string[];
}

/** 7.5% MRI on gross residential rent (KRA, since 1 Jan 2024). */
export const MRI_BPS = 750;
/** Non-resident landlords: 30% of gross rent (since 1 Jul 2026, per plan research). */
export const NON_RESIDENT_BPS = 3000;

/** Round half up to whole cents, on a non-negative base. */
const pct = (base: Cents, bps: number) => Math.round((base * bps) / 10_000);

export function buildStatement(i: StatementInputs): Statement {
  const warnings: string[] = [];
  const unitMap = new Map(i.units.map((u) => [u.code, u]));
  const lineMap = new Map<string, StatementLine>();
  const line = (unitId: string) => {
    let l = lineMap.get(unitId);
    if (!l) {
      const u = unitMap.get(unitId);
      l = {
        unitId, tenantName: u?.tenantName ?? null, use: u?.use ?? "unknown",
        rentBilledCents: 0, rentCollectedCents: 0, waterUnits: 0, waterBilledCents: 0, waterCollectedCents: 0, balanceCents: i.tenancies ? 0 : u?.balanceCents ?? 0,
      };
      lineMap.set(unitId, l);
    }
    return l;
  };
  for (const u of i.units) line(u.code);
  for (const b of i.billed) {
    if (b.account === "rent") line(b.unitId).rentBilledCents += b.amountCents;
    else if (b.account === "water") {
      const l = line(b.unitId);
      l.waterBilledCents = (l.waterBilledCents ?? 0) + b.amountCents;
      l.waterUnits = (l.waterUnits ?? 0) + (b.waterUnits ?? 0);
    }
  }
  // Bills brought in from a spreadsheet have no units: a total beside their money would mislead.
  const allMetered = i.billed.every((b) => b.account !== "water" || b.waterUnits !== undefined);
  let deposits = 0, service = 0, penalties = 0, damage = 0;
  const carried = i.carried ?? [];
  const collected = [...i.collected, ...carried.flatMap((c) => c.collected.map((x) => ({ unitId: c.item.unitId, ...x })))];
  for (const c of collected) {
    if (c.account === "deposit") deposits += c.amountCents;
    if (c.account === "service") service += c.amountCents;
    if (c.account === "penalty") penalties += c.amountCents;
    if (c.account === "damage") damage += c.amountCents;
    if (c.account === "rent") line(c.unitId).rentCollectedCents += c.amountCents;
    else if (c.account === "water") line(c.unitId).waterCollectedCents += c.amountCents;
  }

  // The balance comes from the ledger, and what was owed before the month follows from it. Money
  // carried in from a closed month is in "paid", so the balance brought forward is the one the
  // earlier statement ended with.
  const charged = new Map<string, Cents>();
  const paid = new Map<string, Cents>();
  const add = (m: Map<string, Cents>, unitId: string, c: Cents) => m.set(unitId, (m.get(unitId) ?? 0) + c);
  for (const c of collected) { line(c.unitId); add(paid, c.unitId, c.amountCents); }
  if (i.tenancies) {
    for (const t of i.tenancies) {
      if (!t.closingCents && !t.chargedCents && !lineMap.has(t.unitId)) continue;
      const l = line(t.unitId);
      l.balanceCents += t.closingCents;
      if (t.ended) l.pastTenantsCents = (l.pastTenantsCents ?? 0) + t.closingCents;
      add(charged, t.unitId, t.chargedCents);
    }
  } else for (const b of i.billed) { line(b.unitId); add(charged, b.unitId, b.amountCents); }
  for (const l of lineMap.values()) {
    const all = charged.get(l.unitId) ?? 0;
    l.paidCents = paid.get(l.unitId) ?? 0;
    l.otherBilledCents = all - l.rentBilledCents - (l.waterBilledCents ?? 0);
    l.dueCents = l.balanceCents + l.paidCents;
    l.broughtForwardCents = l.dueCents - all;
  }
  const lines = [...lineMap.values()].sort((a, b) => a.unitId.localeCompare(b.unitId, "en", { numeric: true }));

  const sum = (f: (l: StatementLine) => number) => lines.reduce((s, l) => s + f(l), 0);
  const rentCollected = sum((l) => l.rentCollectedCents);
  const residential = sum((l) => (l.use === "residential" ? l.rentCollectedCents : 0));
  const commercial = sum((l) => (l.use === "commercial" ? l.rentCollectedCents : 0));
  const unknownUse = lines.filter((l) => l.use === "unknown" && l.rentCollectedCents > 0).length;
  if (unknownUse) warnings.push(`${unknownUse} units with rent collected have no use (residential/commercial) recorded`);

  let commission = 0;
  let commissionVat = 0;
  const terms = i.landlord.commission;
  if (!terms) warnings.push("Commission rate not set for this landlord: commission shown as 0");
  else {
    const c = computeCommission(terms, rentCollected, sum((l) => l.rentBilledCents));
    commission = c.commissionCents;
    commissionVat = c.vatCents;
    if (terms.placeholder) {
      warnings.push(`Commission uses a placeholder rate of ${terms.rateBps / 100}%, not yet agreed with the landlord`);
    }
  }

  let tax: Statement["tax"] = { rule: "none", rateBps: 0, baseCents: 0, note: "Agency is not a rental income tax agent for this landlord; landlord files MRI on eRITS" };
  if (i.landlord.mriWithholding) {
    if (i.landlord.residency === "non_resident") {
      tax = { rule: "non_resident_30", rateBps: NON_RESIDENT_BPS, baseCents: rentCollected, note: "Non-resident landlord: 30% of gross rent" };
    } else {
      // Units of unknown use are treated as residential so tax is not under-withheld.
      const base = rentCollected - commercial;
      tax = { rule: "mri_7_5", rateBps: MRI_BPS, baseCents: base, note: "7.5% MRI on residential rent collected; commercial rent excluded" };
    }
  }
  const taxWithheld = pct(tax.baseCents, tax.rateBps);
  const expenses = i.expenses.reduce((s, e) => s + e.amountCents, 0);
  const water = sum((l) => l.waterCollectedCents);
  // GUESS: water collected passes to the landlord (who pays the water bill); commission is on rent only.
  // Where the agency pays the building's water bill, it keeps what tenants paid for water, and the
  // landlord makes up what no tenant is billed for. The bill itself is then not an expense.
  const agencyWater = new Set(i.agencyWaterUnitIds ?? []);
  const waterKept = sum((l) => (agencyWater.has(l.unitId) ? l.waterCollectedCents : 0));
  const empty = (i.emptyWater ?? []).map((e) => ({ ...e, deducted: agencyWater.has(e.unitId) }));
  const emptyCost = empty.reduce((s, e) => s + (e.deducted ? e.amountCents : 0), 0);
  for (const b of i.waterBillTwice ?? []) {
    warnings.push(`${b}: the water bill is also in the expenses, though the agency pays it from the tenants' water money. Cancel that expense, or change who pays the water bill`);
  }
  const before = rentCollected + water - waterKept - emptyCost + service + penalties + damage - commission - commissionVat - taxWithheld - expenses;
  const adv = recoverAdvances(before, i.advances ?? []);
  const net = before - adv.totalCents;
  const short = (i.advances ?? []).some((a, n) => adv.items[n].amountCents < Math.min(a.installmentCents, a.remainingCents));
  if (short) warnings.push("Payout too small to recover the full advance instalment this month; the rest carries on");
  if (net < 0) warnings.push("Net payout is negative: deductions exceed collections");

  return {
    landlordId: i.landlord.id, landlordName: i.landlord.name, period: i.period, lines,
    totals: {
      rentBilledCents: sum((l) => l.rentBilledCents), rentCollectedCents: rentCollected,
      residentialRentCollectedCents: residential, commercialRentCollectedCents: commercial,
      waterUnits: allMetered ? sum((l) => l.waterUnits ?? 0) : 0, waterBilledCents: sum((l) => l.waterBilledCents ?? 0),
      waterCollectedCents: water, waterKeptCents: waterKept, emptyWaterCents: emptyCost, depositsReceivedCents: deposits, serviceCollectedCents: service, penaltiesCollectedCents: penalties, damageCollectedCents: damage, commissionCents: commission, commissionVatCents: commissionVat, taxWithheldCents: taxWithheld,
      expensesCents: expenses, advanceRecoveredCents: adv.totalCents, netPayoutCents: net,
      broughtForwardCents: sum((l) => l.broughtForwardCents ?? 0), otherBilledCents: sum((l) => l.otherBilledCents ?? 0),
      dueCents: sum((l) => l.dueCents ?? 0), paidCents: sum((l) => l.paidCents ?? 0), balanceCents: sum((l) => l.balanceCents),
      pastTenantsCents: sum((l) => l.pastTenantsCents ?? 0),
      arrearsCents: sum((l) => Math.max(l.balanceCents, 0)), creditCents: sum((l) => Math.min(l.balanceCents, 0)),
    },
    tax, commissionBps: terms?.rateBps ?? null,
    commission: terms ? { ...terms, label: describeTerms(terms) } : null,
    expenseItems: i.expenses.map((e) => ({ description: e.description, unitId: e.unitId ?? null, amountCents: e.amountCents })),
    carriedItems: carried.map((c) => c.item),
    advanceItems: adv.items,
    emptyWater: empty,
    warnings,
  };
}

/** Annual MRI scope from 12 months of residential rent (KES 288,000 – 15M). */
export function mriScope(annualResidentialCents: Cents): "exempt" | "in_scope" | "over_limit" {
  if (annualResidentialCents < 288_000_00) return "exempt";
  if (annualResidentialCents > 15_000_000_00) return "over_limit";
  return "in_scope";
}
