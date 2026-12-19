// Notices for a breach of a tenancy agreement, and the notice to vacate that may
// follow, worded and timed to Kenyan law. Pure: no Firestore, so it can be tested.
//
// What the law asks (see docs/tenancy-notices.md for sources):
// - Ordinary residential tenancies (rent above KES 2,500 a month): Land Act 2012.
//   s.75: before ending a lease for a breach the landlord serves a notice that names
//   the breach, gives at least 30 days to put it right and, for a breach other than
//   unpaid rent, asks for reasonable compensation. s.76: the tenant may ask a court
//   for relief. s.73: a landlord may only re-enter without a court order where nobody
//   is in occupation, so a tenant who stays is removed only by a court order.
//   s.57(4): a periodic (monthly) tenancy ends on at least one full period's notice.
// - Dwellings let at KES 2,500 a month or less: Rent Restriction Act (Cap 296). Only
//   the Rent Restriction Tribunal can order the tenant out; we send a demand to
//   remedy but no notice to vacate.
// - Shops, hotels, catering (Cap 301) with no written lease, or one of five years or
//   less: a termination notice must be in the prescribed form (Form A), take effect
//   at least two months after it is received, and the tenant may refer it to the
//   Business Premises Rent Tribunal. We send the demand to remedy; Form A goes
//   through the agency's advocate.

export class NoticeError extends Error {}

export type Regime = "land_act" | "rent_restriction" | "business_premises";
export type Stage = "remedy" | "vacate";
export type BreachType = "rent_arrears" | "nuisance" | "damage" | "subletting" | "unlawful_use" | "other";

export const BREACH_LABELS: Record<BreachType, string> = {
  rent_arrears: "Rent not paid",
  nuisance: "Nuisance or disturbing neighbours",
  damage: "Damage to the premises",
  subletting: "Subletting or letting others live there without consent",
  unlawful_use: "Using the premises for an unlawful or different purpose",
  other: "Other breach of the agreement",
};

/** Rent Restriction Act: dwellings at or below this standard rent are controlled. */
export const CONTROLLED_RENT_CENTS = 2_500_00;
/** Land Act s.75: at least thirty days to remedy. */
export const MIN_REMEDY_DAYS = 30;

export interface Breach { type: BreachType; clause?: string | null; details: string }

/** Which law governs ending this tenancy. */
export function regimeFor(unit: { use?: string | null }, lease: { rentCents: number; startDate?: string | null; endDate?: string | null }): Regime {
  if (unit.use === "commercial") {
    // Cap 301 covers a written lease of more than five years only if it has no early termination clause;
    // we cannot read the lease, so anything five years or shorter, or open-ended, is treated as controlled.
    const years = lease.startDate && lease.endDate
      ? (Date.parse(lease.endDate) - Date.parse(lease.startDate)) / (365.25 * 86_400_000) : 0;
    return years > 5 ? "land_act" : "business_premises";
  }
  return lease.rentCents > 0 && lease.rentCents <= CONTROLLED_RENT_CENTS ? "rent_restriction" : "land_act";
}

export const REGIME_LABELS: Record<Regime, string> = {
  land_act: "Land Act 2012 (ordinary residential tenancy)",
  rent_restriction: "Rent Restriction Act, Cap 296 (rent of KES 2,500 a month or less)",
  business_premises: "Landlord and Tenant (Shops, Hotels and Catering Establishments) Act, Cap 301",
};

const DATE = /^\d{4}-\d{2}-\d{2}$/;
export const addDays = (iso: string, n: number) => new Date(Date.parse(`${iso}T00:00:00Z`) + n * 86_400_000).toISOString().slice(0, 10);
export const daysBetween = (a: string, b: string) => Math.round((Date.parse(`${b}T00:00:00Z`) - Date.parse(`${a}T00:00:00Z`)) / 86_400_000);

/** Last day of the month after the one [iso] falls in: a whole rent month after the notice (s.57(4)). */
export function earliestVacateDate(iso: string): string {
  const y = Number(iso.slice(0, 4));
  const m = Number(iso.slice(5, 7)); // 1-12; Date.UTC month m+1 day 0 = last day of month m+1 (0-based m)
  return new Date(Date.UTC(y, m + 1, 0)).toISOString().slice(0, 10);
}

/** True if [iso] is the last day of its month. */
export const isMonthEnd = (iso: string) => addDays(iso, 1).slice(8, 10) === "01";

export function checkBreaches(raw: unknown): Breach[] {
  if (!Array.isArray(raw) || !raw.length) throw new NoticeError("Name at least one breach");
  if (raw.length > 6) throw new NoticeError("At most six breaches in one notice");
  return raw.map((b) => {
    const o = (b ?? {}) as Record<string, unknown>;
    const type = String(o.type ?? "") as BreachType;
    if (!(type in BREACH_LABELS)) throw new NoticeError(`Unknown breach: ${o.type}`);
    const details = String(o.details ?? "").trim().replace(/\s+/g, " ");
    if (type !== "rent_arrears" && details.length < 10) {
      throw new NoticeError(`Say what happened for "${BREACH_LABELS[type]}" (when, what): a court will ask`);
    }
    if (details.length > 600) throw new NoticeError("Keep each breach under 600 characters");
    const clause = String(o.clause ?? "").trim().slice(0, 40) || null;
    return { type, clause, details };
  });
}

export interface RemedyInput { issuedOn: string; remedyBy: string; breaches: Breach[]; arrearsCents: number; compensationCents: number | null }

/** Checks a notice to remedy against the law for [regime]; returns its problems (empty = fine). */
export function remedyProblems(regime: Regime, i: RemedyInput): string[] {
  const out: string[] = [];
  if (!DATE.test(i.remedyBy)) return ["Choose the date to remedy by"];
  const days = daysBetween(i.issuedOn, i.remedyBy);
  if (days < MIN_REMEDY_DAYS) {
    out.push(`Give at least ${MIN_REMEDY_DAYS} days to remedy (Land Act s.75): ${addDays(i.issuedOn, MIN_REMEDY_DAYS)} or later`);
  }
  if (days > 180) out.push("The date to remedy is more than six months away");
  if (i.breaches.some((b) => b.type === "rent_arrears") && i.arrearsCents <= 0) {
    out.push("The tenant owes nothing, so unpaid rent cannot be a breach");
  }
  if (regime === "land_act" && i.breaches.some((b) => b.type !== "rent_arrears") && i.compensationCents === null) {
    out.push("For a breach other than unpaid rent, the Land Act (s.75) asks for compensation: enter an amount, or 0 if none");
  }
  return out;
}

export interface VacateInput { issuedOn: string; vacateBy: string; remedy: { remedyBy: string; status: string } | null }

/** A notice to vacate may follow only an unremedied notice to remedy, and only under the Land Act. */
export function vacateProblems(regime: Regime, i: VacateInput): string[] {
  if (regime === "rent_restriction") {
    return ["Rent of KES 2,500 or less: only the Rent Restriction Tribunal can order this tenant out. Apply to the Tribunal instead."];
  }
  if (regime === "business_premises") {
    return ["Business premises (Cap 301): the notice must be the prescribed Form A, at least two months, and can be referred to the Business Premises Rent Tribunal. Have your advocate prepare it."];
  }
  const out: string[] = [];
  if (!i.remedy) return ["Send a notice to remedy first; the tenant must have at least 30 days to put things right"];
  if (i.remedy.status !== "open") return ["The notice to remedy was closed (remedied or withdrawn): send a new one first"];
  if (i.issuedOn <= i.remedy.remedyBy) out.push(`Wait until the time to remedy has passed (after ${i.remedy.remedyBy})`);
  if (!DATE.test(i.vacateBy)) return [...out, "Choose the date to leave by"];
  const earliest = earliestVacateDate(i.issuedOn);
  if (i.vacateBy < earliest) out.push(`Give at least one full rent month: ${earliest} or later (Land Act s.57)`);
  else if (!isMonthEnd(i.vacateBy)) out.push("End the notice on the last day of a rent month");
  return out;
}

export interface NoticeView {
  stage: Stage; regime: Regime; noticeId: string; issuedOn: string;
  agencyName: string; agencyPhone?: string | null; landlordName: string;
  tenantName: string; unitCode: string; buildingName: string;
  breaches: Breach[]; arrearsCents: number; compensationCents: number | null;
  remedyBy?: string; vacateBy?: string;
  agreementDate?: string | null;
  /** For a notice to vacate: the notice to remedy it follows. */
  remedyNotice?: { noticeId: string; issuedOn: string; remedyBy: string } | null;
}

const MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
export const longDate = (iso: string) => `${Number(iso.slice(8, 10))} ${MONTHS[Number(iso.slice(5, 7)) - 1]} ${iso.slice(0, 4)}`;
const kes = (c: number) => `KES ${(c / 100).toLocaleString("en-KE", { minimumFractionDigits: 0, maximumFractionDigits: 2 })}`;

export function noticeTitle(stage: Stage, regime: Regime): string {
  if (stage === "vacate") return "Notice to vacate";
  return regime === "land_act" ? "Notice of breach and notice to remedy" : "Notice of breach and demand to remedy";
}

export function lawLine(stage: Stage, regime: Regime): string {
  if (stage === "vacate") return "Given under sections 57, 73 and 75 of the Land Act, 2012";
  return {
    land_act: "Given under section 75 of the Land Act, 2012",
    rent_restriction: "Tenancy controlled by the Rent Restriction Act (Cap 296)",
    business_premises: "Tenancy controlled by the Landlord and Tenant (Shops, Hotels and Catering Establishments) Act (Cap 301)",
  }[regime];
}

const breachLine = (b: Breach, arrearsCents: number) => {
  const head = b.type === "rent_arrears" ? `Rent not paid: you owe ${kes(arrearsCents)}` : BREACH_LABELS[b.type];
  return [head, b.clause ? ` (clause ${b.clause} of your agreement)` : "", b.details ? `. ${b.details.replace(/\.$/, "")}` : "", "."].join("");
};

/** The notice's numbered paragraphs, for the PDF and the tenant app. */
export function noticeParagraphs(v: NoticeView): string[] {
  const agreement = v.agreementDate ? `your tenancy agreement dated ${longDate(v.agreementDate)}` : "your tenancy agreement";
  const p: string[] = [];
  p.push(`We, ${v.agencyName}, are the letting agents of your landlord, ${v.landlordName}, and give you this notice on the landlord's instructions.`);
  if (v.stage === "remedy") {
    p.push(`You are in breach of ${agreement} for ${v.unitCode}${v.buildingName ? `, ${v.buildingName}` : ""}, as follows:`);
    v.breaches.forEach((b, i) => p.push(`(${String.fromCharCode(97 + i)}) ${breachLine(b, v.arrearsCents)}`));
    const doList: string[] = [];
    if (v.breaches.some((b) => b.type === "rent_arrears")) doList.push(`pay the ${kes(v.arrearsCents)} you owe`);
    if (v.breaches.some((b) => b.type !== "rent_arrears")) doList.push("stop and put right the breach described above");
    if (v.regime === "land_act" && v.compensationCents && v.compensationCents > 0) {
      doList.push(`pay ${kes(v.compensationCents)} as reasonable compensation for the breach`);
    }
    p.push(`You must ${doList.join(", and ")} by ${longDate(v.remedyBy!)}, which is ${daysBetween(v.issuedOn, v.remedyBy!)} days from the date of this notice.`);
    if (v.regime === "land_act") {
      p.push("If you do not, the landlord may end (forfeit) your tenancy. You will then get a separate written notice to vacate giving you at least one full rent month to leave.");
      p.push("You have the right to apply to court for relief against forfeiture under section 76 of the Land Act, 2012.");
    } else if (v.regime === "rent_restriction") {
      p.push("If you do not, the landlord may apply to the Rent Restriction Tribunal. Only the Tribunal can order you to leave this home.");
    } else {
      p.push("If you do not, the landlord may give you notice of termination in the prescribed form under Cap 301. Such a notice takes effect at least two months after you receive it, and you may refer it to the Business Premises Rent Tribunal.");
    }
  } else {
    const r = v.remedyNotice!;
    p.push(`On ${longDate(r.issuedOn)} you were given a notice to remedy (no. ${r.noticeId}) for ${v.unitCode}${v.buildingName ? `, ${v.buildingName}` : ""}, with until ${longDate(r.remedyBy)} to put things right. The breach was not remedied:`);
    v.breaches.forEach((b, i) => p.push(`(${String.fromCharCode(97 + i)}) ${breachLine(b, v.arrearsCents)}`));
    p.push(`The landlord therefore ends ${agreement}. You must leave the premises and hand back the keys on or before ${longDate(v.vacateBy!)}.`);
    p.push("Rent and charges remain payable until you leave. Your deposit will be settled as your agreement provides, after the unit is inspected.");
    p.push("If you have not left by that date, the landlord will apply to court for an order for possession. You may also apply to court for relief under section 76 of the Land Act, 2012.");
  }
  p.push("Nobody will lock you out, remove your belongings, or cut off your water or electricity because of this notice. Only a court bailiff acting on a court order can remove a tenant.");
  p.push(`If you have put things right, or disagree with this notice, contact ${v.agencyName}${v.agencyPhone ? ` on ${v.agencyPhone}` : ""} as soon as possible.`);
  return p;
}

/** The short SMS to the tenant. The full notice is in their app, by email, and on paper. */
export function tenantSms(v: NoticeView, firstName: string): string {
  const types = [...new Set(v.breaches.map((b) => b.type === "rent_arrears" ? `unpaid rent ${kes(v.arrearsCents)}` : BREACH_LABELS[b.type].toLowerCase()))].join(", ");
  if (v.stage === "remedy") {
    return `${v.agencyName}: ${firstName}, formal notice for ${v.unitCode}: breach of your tenancy (${types}). Please put it right by ${longDate(v.remedyBy!)}. Read the full notice in your tenant app or email.`;
  }
  return `${v.agencyName}: ${firstName}, notice to vacate ${v.unitCode} by ${longDate(v.vacateBy!)} as the breach was not remedied. Read the full notice in your tenant app or email, and call us with any questions.`;
}

/** The SMS to the building's caretaker(s): what is happening, and what not to do. */
export function caretakerSms(v: NoticeView): string {
  const what = v.stage === "remedy" ? `a notice to remedy (deadline ${longDate(v.remedyBy!)})` : `a notice to vacate by ${longDate(v.vacateBy!)}`;
  return `${v.agencyName}: ${v.unitCode}${v.buildingName ? ` (${v.buildingName})` : ""} has been given ${what}. Do not lock the tenant out, cut water or power, or move their things. Only a court bailiff with a court order can evict.`;
}

/** The SMS when a notice is closed. */
export function closedSms(v: Pick<NoticeView, "agencyName" | "unitCode">, firstName: string, how: "remedied" | "withdrawn", stage: Stage): string {
  const what = stage === "remedy" ? "notice to remedy" : "notice to vacate";
  return how === "remedied"
    ? `${v.agencyName}: ${firstName}, thank you. The ${what} for ${v.unitCode} is closed as the matter has been put right.`
    : `${v.agencyName}: ${firstName}, the ${what} for ${v.unitCode} has been withdrawn. Your tenancy continues as before.`;
}
