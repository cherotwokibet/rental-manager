// Suggest which unit an unmatched payment belongs to. Pure logic, no Firestore.
//
// An M-Pesa payment lands in the Unmatched inbox when the account the tenant typed
// is not a let unit on that paybill (a typo, "rent", a room number without the
// building, nothing at all) or when it came from a spreadsheet row with no room.
// The office then has to find the tenant. We do the searching for them and show
// the best few units with the reasons, the way bank-feed tools suggest a match:
//
//   - the account typed, compared loosely with each unit code ("SC 1O2" ~ SC-102)
//   - the payer's name against the tenant's name (rare words count more: a shared
//     surname like "Demo" says little, "Jepkosgei" says a lot)
//   - the last three digits of the payer's phone, which is all M-Pesa shows a
//     paybill since number masking (2026), against the tenant's phones
//   - the amount: the monthly rent, or exactly what the tenancy owes
//   - memory: this payer's money went to this unit before
//
// Only money on a landlord's own paybill can go to that landlord's units.
import { accountKey } from "./mpesa";
import type { Cents } from "./types";

export interface InboxPayment {
  nameAsWritten?: string | null;
  accountAsTyped?: string | null;
  amountCents?: Cents | null;
  /** Last three digits of the payer's phone, when M-Pesa gave us any digits. */
  phoneLast3?: string | null;
  /** The landlord whose paybill took the money (null for spreadsheet rows). */
  landlordId?: string | null;
}

export interface MatchCandidate {
  unitId: string;
  leaseId: string;
  landlordId: string;
  propertyName: string;
  tenantName: string;
  phones: string[];
  rentCents: Cents;
  owedCents: Cents;
  /** A tenancy that has ended (the tenant moved out but may still owe). */
  former: boolean;
}

export type MatchLevel = "strong" | "likely" | "possible";

export interface Suggestion {
  unitId: string;
  leaseId: string;
  former: boolean;
  tenantName: string;
  propertyName: string;
  rentCents: Cents;
  owedCents: Cents;
  score: number;
  level: MatchLevel;
  reasons: string[];
  /** Another suggested unit whose rent, with this one's, adds up to the payment: probably one payment for both. */
  splitWith?: string;
}

/** Earlier matches by payer: payerKey -> units (and tenancies) their money went to. */
export type PayerMemory = Record<string, { unitId: string; leaseId: string; at: string }[]>;

const NOISE = new Set(["ROOM", "RM", "HSE", "HOUSE", "UNIT", "APT", "NO", "NUMBER", "DOOR", "SHOP", "RENT", "FOR", "PAY", "PAYMENT", "AND"]);
/** Words that are part of a business name, not a person: never a reason on their own. */
const COMMON_NAME_WORDS = new Set(["TRADERS", "ENTERPRISES", "STORES", "SHOP", "LTD", "LIMITED", "CO", "DEMO", "AND"]);

export const nameWords = (s: string | null | undefined): string[] =>
  String(s ?? "").toUpperCase().replace(/\(.*?\)/g, " ").split(/[^A-Z]+/).filter((w) => w.length >= 2);

/** One key per payer, the same however M-Pesa spaced or cased the name. */
export const payerKey = (name: string | null | undefined, phoneLast3?: string | null): string => {
  const words = nameWords(name).sort().join("-");
  return words ? `${words}${phoneLast3 ? `-${phoneLast3}` : ""}` : "";
};

export function editDistance(a: string, b: string): number {
  if (a === b) return 0;
  const prev = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i++) {
    let diag = prev[0];
    prev[0] = i;
    for (let j = 1; j <= b.length; j++) {
      const t = prev[j];
      prev[j] = Math.min(prev[j] + 1, prev[j - 1] + 1, diag + (a[i - 1] === b[j - 1] ? 0 : 1));
      diag = t;
    }
  }
  return prev[b.length];
}

/** What the tenant typed, without filler words, with O/I/L read as 0/1/1 next to digits. */
export function typedKeys(typed: string | null | undefined): string[] {
  const raw = String(typed ?? "").toUpperCase();
  const words = raw.split(/[^A-Z0-9]+/).filter((w) => w && !NOISE.has(w));
  const key = accountKey(words.join(""));
  if (!key) return [];
  // "SC1O2" -> "SC102": letters O, I, L between or after digits are usually 0, 1, 1.
  const fixed = [...key].map((c, i) => {
    if (!"OIL".includes(c)) return c;
    const nextToDigit = /\d/.test(key[i - 1] ?? "") || /\d/.test(key[i + 1] ?? "");
    return nextToDigit ? (c === "O" ? "0" : "1") : c;
  }).join("");
  return fixed === key ? [key] : [key, fixed];
}

const digits = (s: string) => s.replace(/\D/g, "");
const letters = (s: string) => s.replace(/[^A-Z]/g, "");

/** How the typed account relates to a unit code: exact, close (a typo), or just the room number. */
export function accountFit(typed: string | null | undefined, unitId: string): "exact" | "close" | "room" | null {
  const unit = accountKey(unitId);
  let best: "exact" | "close" | "room" | null = null;
  for (const k of typedKeys(typed)) {
    if (k === unit) return "exact";
    if (k.length >= 3 && editDistance(k, unit) <= 1) best = "close";
    else if (!best && digits(k) && digits(k) === digits(unit) && (!letters(k) || unit.startsWith(letters(k)) || unit.endsWith(letters(k) + digits(k)))) best = "room";
  }
  return best;
}

/** Score every candidate for one payment; return the best few, strongest first. */
export function suggestMatches(p: InboxPayment, candidates: MatchCandidate[], memory: PayerMemory = {}, max = 3): Suggestion[] {
  const pool = candidates.filter((c) => !p.landlordId || c.landlordId === p.landlordId);
  // How many tenants carry each name word: a word on one tenant is a strong hint.
  const wordCount = new Map<string, number>();
  for (const c of pool) for (const w of new Set(nameWords(c.tenantName))) wordCount.set(w, (wordCount.get(w) ?? 0) + 1);
  const payerWords = nameWords(p.nameAsWritten);
  const remembered = memory[payerKey(p.nameAsWritten, p.phoneLast3)] ?? memory[payerKey(p.nameAsWritten)] ?? [];

  const scored: Suggestion[] = [];
  for (const c of pool) {
    // A former tenancy is only worth suggesting if it still owes.
    if (c.former && c.owedCents <= 0) continue;
    let score = 0;
    const reasons: string[] = [];

    const fit = accountFit(p.accountAsTyped, c.unitId);
    if (fit === "exact") { score += 60; reasons.push(`Account typed "${p.accountAsTyped}" is this unit's code`); }
    else if (fit === "close") { score += 45; reasons.push(`Account typed "${p.accountAsTyped}" looks like ${c.unitId}`); }
    else if (fit === "room") { score += 20; reasons.push(`Account typed "${p.accountAsTyped}" has this room number`); }

    const tenantWords = new Set(nameWords(c.tenantName));
    let nameScore = 0;
    const hit: string[] = [];
    for (const w of payerWords) {
      const exact = tenantWords.has(w);
      const near = !exact && w.length >= 5 && [...tenantWords].some((t) => t.length >= 5 && editDistance(t, w) === 1);
      if (!exact && !near) continue;
      if (COMMON_NAME_WORDS.has(w)) { nameScore += 3; continue; }
      const n = wordCount.get(w) ?? 1;
      nameScore += (n <= 1 ? 30 : n <= 3 ? 18 : 6) - (near ? 8 : 0);
      hit.push(w[0] + w.slice(1).toLowerCase());
    }
    nameScore = Math.min(nameScore, 50);
    if (nameScore >= 10) {
      score += nameScore;
      reasons.push(hit.length >= 2 ? `Name matches tenant ${c.tenantName}` : `Name "${hit[0] ?? ""}" matches tenant ${c.tenantName}`);
    } else score += nameScore;

    if (p.phoneLast3 && c.phones.some((ph) => digits(ph).endsWith(p.phoneLast3!))) {
      score += 25; reasons.push(`Phone ends ${p.phoneLast3}, like the tenant's`);
    }

    if (p.amountCents) {
      if (c.owedCents > 0 && p.amountCents === c.owedCents) { score += 20; reasons.push("Clears exactly what this tenancy owes"); }
      else if (c.rentCents > 0 && p.amountCents === c.rentCents) { score += 15; reasons.push("Same as the monthly rent"); }
      else if (c.rentCents > 0 && p.amountCents % c.rentCents === 0 && p.amountCents / c.rentCents <= 3) { score += 8; reasons.push(`${p.amountCents / c.rentCents} months' rent`); }
    }

    const before = remembered.find((m) => m.unitId === c.unitId);
    if (before) { score += 45; reasons.push(`This payer's money went to ${c.unitId} before`); }

    // Amount alone (rent is the same across a whole building) is not a suggestion.
    const hasIdentity = fit !== null || nameScore >= 10 || before !== undefined || reasons.some((r) => r.startsWith("Phone"));
    if (!hasIdentity || score < 20) continue;
    // Strong means "safe to match in one go": the amount must fit this unit too, unless the exact code was typed.
    const amountFits = !p.amountCents || reasons.some((r) => /owes|rent/.test(r) && !r.startsWith("Account") && !r.startsWith("Name"));
    if (!amountFits && fit !== "exact") score = Math.min(score, 64);
    if (c.former) reasons.push("Former tenant: the money goes to their old tenancy");
    scored.push({
      unitId: c.unitId, leaseId: c.leaseId, former: c.former, tenantName: c.tenantName, propertyName: c.propertyName,
      rentCents: c.rentCents, owedCents: c.owedCents, score, level: score >= 65 ? "strong" : score >= 40 ? "likely" : "possible", reasons,
    });
  }
  scored.sort((a, b) => b.score - a.score || a.unitId.localeCompare(b.unitId));
  // Only the best can be strong: a second "strong" would invite matching the wrong one.
  for (let i = 1; i < scored.length; i++) if (scored[i].level === "strong") scored[i] = { ...scored[i], level: "likely" };
  // One payment for two units (a trader with two shops): two suggestions whose rents, or debts, add up to it.
  if (p.amountCents) {
    const top = scored.slice(0, 4);
    outer: for (let i = 0; i < top.length; i++) {
      for (let j = i + 1; j < top.length; j++) {
        const [a, b] = [top[i], top[j]];
        const fits = a.rentCents + b.rentCents === p.amountCents || (a.owedCents > 0 && b.owedCents > 0 && a.owedCents + b.owedCents === p.amountCents);
        if (!fits || a.unitId === b.unitId) continue;
        const note = `With ${b.unitId} it adds up to this payment: one payment for both?`;
        scored[i] = { ...a, splitWith: b.unitId, level: a.level === "strong" ? "likely" : a.level, reasons: [...a.reasons, note] };
        scored[j] = { ...b, splitWith: a.unitId, reasons: [...b.reasons, `With ${a.unitId} it adds up to this payment: one payment for both?`] };
        break outer;
      }
    }
  }
  // Two units that fit almost equally well: neither is safe to match without a look.
  if (scored.length > 1 && scored[0].level === "strong" && scored[0].score - scored[1].score < 15) {
    scored[0] = { ...scored[0], level: "likely", reasons: [...scored[0].reasons, `${scored[1].unitId} fits almost as well`] };
  }
  return scored.slice(0, max);
}

export interface Allocation { unitId: string; leaseId?: string; amountCents: Cents }

/**
 * Check how staff want to place a payment: one unit, or split across several
 * (one payer paying for two shops, or rent plus a former tenancy's arrears).
 * Every part is positive, no unit twice, and the parts add up to the payment.
 */
export function checkAllocations(totalCents: Cents, parts: Allocation[]): string | null {
  if (!parts.length) return "Choose a unit";
  if (parts.length > 10) return "Split across at most 10 units";
  const seen = new Set<string>();
  for (const p of parts) {
    if (!p.unitId) return "Choose a unit for every part";
    const k = `${p.unitId}/${p.leaseId ?? ""}`;
    if (seen.has(k)) return `${p.unitId} is in the split twice`;
    seen.add(k);
    if (!Number.isInteger(p.amountCents) || p.amountCents <= 0) return "Every part needs an amount above zero";
  }
  const sum = parts.reduce((s, p) => s + p.amountCents, 0);
  if (sum !== totalCents) return `The parts add up to ${sum / 100}, not ${totalCents / 100}`;
  return null;
}

/** Payment id for each part: the receipt for a single match, receipt-2, -3... for a split. */
export const partIds = (base: string, n: number): string[] => Array.from({ length: n }, (_, i) => (i === 0 ? base : `${base}-${i + 1}`));

export const IGNORE_REASONS = {
  refunded: "Sent back to the payer",
  wrong_paybill: "Not for this agency or landlord",
  duplicate: "Already recorded (duplicate)",
  not_rent: "Not rent (e.g. a supplier refund)",
  other: "Other",
} as const;
export type IgnoreReason = keyof typeof IGNORE_REASONS;

/** The last three digits of an M-Pesa MSISDN, if it holds digits at all (newer Daraja hashes it). */
export function phoneLast3(msisdn: string | null | undefined): string | null {
  const s = String(msisdn ?? "");
  if (!/^[\d\s*xX+]+$/.test(s)) return null;
  const m = /(\d{3})$/.exec(s.replace(/\s/g, ""));
  return m ? m[1] : null;
}
