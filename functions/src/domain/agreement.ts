// Agreements: the tenancy agreement (landlord and tenant), the management agreement
// (landlord and agency) and the caretaker's agreement, plus house rules for a building.
// Signed copies are uploaded as PDF or photos; a tenancy agreement can also be drafted
// from the tenancy's own figures, to print and sign. Pure: no Firestore.

export class AgreementError extends Error {}

export type AgreementKind = "tenancy" | "management" | "caretaker" | "house_rules";

export const KIND_LABELS: Record<AgreementKind, string> = {
  tenancy: "Tenancy agreement",
  management: "Landlord's management agreement",
  caretaker: "Caretaker's agreement",
  house_rules: "House rules",
};

/** Who may see an agreement besides office staff. */
export function audienceNote(kind: AgreementKind): string {
  return {
    tenancy: "The tenant sees it in their app.",
    management: "Only the office, unless you share it with the building's tenants.",
    caretaker: "The caretaker sees it in their app. Tenants only if you share it.",
    house_rules: "Every tenant in the building sees it in their app.",
  }[kind];
}

export const MAX_BYTES = 8 * 1024 * 1024;
export const FILE_TYPES = ["application/pdf", "image/jpeg", "image/png", "image/webp"];

export interface AgreementInput {
  kind: AgreementKind; leaseId?: string | null; landlordId?: string | null; memberUid?: string | null;
  propertyIds?: string[]; signedOn?: string | null; title?: string | null; sharedWithTenants?: boolean;
}

export function checkAgreement(raw: Record<string, unknown>): AgreementInput {
  const kind = String(raw.kind ?? "") as AgreementKind;
  if (!(kind in KIND_LABELS)) throw new AgreementError("Choose the kind of agreement");
  const s = (k: string) => (raw[k] == null || raw[k] === "" ? null : String(raw[k]).trim());
  const signedOn = s("signedOn");
  if (signedOn && !/^\d{4}-\d{2}-\d{2}$/.test(signedOn)) throw new AgreementError("Signed on: a date (YYYY-MM-DD)");
  const propertyIds = Array.isArray(raw.propertyIds) ? raw.propertyIds.map(String).filter(Boolean).slice(0, 30) : [];
  const out: AgreementInput = {
    kind, signedOn, title: s("title")?.slice(0, 120) ?? null, propertyIds,
    // A tenancy agreement and house rules are for tenants already; a caretaker's or landlord's only if chosen.
    sharedWithTenants: kind === "house_rules" || (kind !== "tenancy" && raw.sharedWithTenants === true),
  };
  if (kind === "tenancy") {
    if (!s("leaseId")) throw new AgreementError("Which tenancy?");
    out.leaseId = s("leaseId");
  } else if (kind === "management") {
    if (!s("landlordId")) throw new AgreementError("Which landlord?");
    out.landlordId = s("landlordId");
  } else if (kind === "caretaker") {
    if (!s("memberUid")) throw new AgreementError("Which caretaker?");
    out.memberUid = s("memberUid");
  } else if (!propertyIds.length) {
    throw new AgreementError("Which building are the house rules for?");
  }
  return out;
}

export function checkFile(name: unknown, contentType: unknown, size: unknown) {
  const n = String(name ?? "").trim();
  if (!n) throw new AgreementError("Choose a file");
  if (!FILE_TYPES.includes(String(contentType))) throw new AgreementError("Upload a PDF or a photo (JPEG or PNG)");
  if (typeof size !== "number" || size <= 0 || size > MAX_BYTES) throw new AgreementError("The file must be under 8 MB");
  return n.replace(/[^\w.\- ]+/g, "_").slice(0, 100);
}

export interface TenancyTerms {
  agencyName: string; landlordName: string; tenantName: string; tenantId?: string | null; tenantPhone?: string | null;
  unitCode: string; unitLabel?: string | null; buildingName: string; use: string;
  /** Null when the office never recorded it (imported tenancies): the draft leaves a blank to fill in. */
  startDate: string | null; endDate?: string | null; rentCents: number; depositCents: number;
  charges: { name: string; amountCents: number }[];
  dueDay: number; lateFee: string | null; paybill?: string | null;
  /** Which law governs ending it (see tenancyNotice.ts regimeFor). */
  regime: "land_act" | "rent_restriction" | "business_premises";
}

const MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
const longDate = (iso: string) => `${Number(iso.slice(8, 10))} ${MONTHS[Number(iso.slice(5, 7)) - 1]} ${iso.slice(0, 4)}`;
const kes = (c: number) => `KES ${(c / 100).toLocaleString("en-KE")}`;
const ord = (n: number) => `${n}${n % 10 === 1 && n !== 11 ? "st" : n % 10 === 2 && n !== 12 ? "nd" : n % 10 === 3 && n !== 13 ? "rd" : "th"}`;

export interface Clause { n: string; title: string; text: string }

/**
 * The draft tenancy agreement's clauses, filled with this tenancy's figures. Numbered,
 * so a breach notice can name the clause. Plain words; an advocate should review the
 * template before wider use (decided 8 Dec 2026).
 */
export function tenancyClauses(t: TenancyTerms): Clause[] {
  const start = t.startDate ? longDate(t.startDate) : "____________________ (the date the tenancy began)";
  const term = t.endDate
    ? `from ${start} to ${longDate(t.endDate)}, then month to month unless renewed`
    : `from ${start}, month to month`;
  const pay = t.paybill ? ` by M-Pesa to paybill ${t.paybill}, account ${t.unitCode},` : "";
  const extras = t.charges.length ? ` The tenant also pays ${t.charges.map((c) => `${c.name.toLowerCase()} of ${kes(c.amountCents)}`).join(", ")} a month, and water as metered.` : " The tenant also pays for water as metered.";
  const commercial = t.use === "commercial";
  return [
    { n: "1", title: "Premises and term", text: `The landlord lets ${t.unitLabel || t.unitCode} (account ${t.unitCode}), ${t.buildingName}, to the tenant ${term}.` },
    { n: "2", title: "Rent", text: `Rent is ${kes(t.rentCents)} a month, paid in advance${pay} by the ${ord(t.dueDay)} of each month.${extras}` },
    { n: "3", title: "Late payment", text: t.lateFee ? `${t.lateFee} This is a genuine pre-estimate of the cost of late payment, not a penalty.` : "No late fee is charged." },
    { n: "4", title: "Deposit", text: `The tenant pays a deposit of ${kes(t.depositCents)}. It earns no interest, is not rent, and is refunded within 30 days of the tenant leaving, less unpaid rent and charges and the cost of repairing damage beyond fair wear and tear, with a written statement of any deduction.` },
    { n: "5", title: "Use", text: commercial ? "The tenant uses the premises only for the business agreed in writing and only lawfully." : "The tenant uses the premises only as a private home for the tenant and household, and only lawfully." },
    { n: "6", title: "Subletting", text: "The tenant does not sublet, assign or share possession of the premises without the landlord's written consent." },
    { n: "7", title: "Care and damage", text: "The tenant keeps the inside of the premises clean and in good order, reports repairs promptly, and pays for damage caused by the tenant, household or visitors beyond fair wear and tear." },
    { n: "8", title: "Neighbours", text: "The tenant does not cause nuisance or annoyance to neighbours, and follows the building's house rules." },
    { n: "9", title: "Alterations", text: "The tenant makes no structural changes or alterations without the landlord's written consent." },
    { n: "10", title: "Landlord's duties", text: "The landlord keeps the structure, roof, common areas and supply pipes and wiring in repair, and lets the tenant enjoy the premises in peace." },
    { n: "11", title: "Access", text: "The landlord, agent or caretaker may enter to inspect or repair at reasonable times after giving at least 7 days' notice (Land Act s.65), or at once in an emergency." },
    ...endingClauses(t.regime),
    ...tail(t.agencyName),
  ];
}

function endingClauses(regime: TenancyTerms["regime"]): Clause[] {
  if (regime === "rent_restriction") {
    return [
      { n: "12", title: "Breach", text: "If the tenant breaches this agreement, the landlord's agent gives written notice naming the breach and allowing at least 30 days to remedy it. This tenancy is controlled by the Rent Restriction Act (Cap 296): only the Rent Restriction Tribunal can order the tenant to leave." },
      { n: "13", title: "Ending the tenancy", text: "The tenant may end the tenancy by written notice of at least one full rent month. The landlord may end it only as the Rent Restriction Act allows, through the Tribunal." },
    ];
  }
  if (regime === "business_premises") {
    return [
      { n: "12", title: "Breach", text: "If the tenant breaches this agreement, the landlord's agent gives written notice naming the breach and allowing at least 30 days to remedy it." },
      { n: "13", title: "Ending the tenancy", text: "This is a controlled tenancy under Cap 301. The landlord may end it only by notice in the prescribed form, taking effect at least two months after the tenant receives it, on a ground in section 7 of that Act; the tenant may refer the notice to the Business Premises Rent Tribunal." },
    ];
  }
  return [
    { n: "12", title: "Breach", text: "If the tenant breaches this agreement, the landlord's agent gives written notice naming the breach and allowing at least 30 days to remedy it (Land Act s.75). If it is not remedied, the landlord may end the tenancy by written notice of at least one full rent month. A tenant who does not leave is removed only by court order. The tenant may apply to court for relief (Land Act s.76)." },
    { n: "13", title: "Ending the tenancy", text: "Either party may end a month-to-month tenancy by written notice of at least one full rent month, ending on the last day of a month (Land Act s.57)." },
  ];
}

const tail = (agencyName: string): Clause[] => [
    { n: "14", title: "Notices", text: "Notices are in writing, delivered by hand or registered post to the premises or the address given, and also sent by SMS, email or the tenant app. A notice delivered by hand counts from that day." },
    { n: "15", title: "Agent", text: `${agencyName} manages the premises for the landlord and may act for the landlord under this agreement, including receiving rent and giving notices.` },
    { n: "16", title: "Personal data", text: "The agent keeps the tenant's contact and payment details to manage this tenancy and for as long as the law requires afterwards (Data Protection Act, 2019)." },
];
