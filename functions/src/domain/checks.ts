// Month-end checks: things to fix before statements and payouts go out.
// Pure logic; functions/src/checks.ts gathers the inputs.

export type Severity = "fix" | "look";

export interface CheckItem { ref: string; label: string; detail: string }
export interface Check {
  id: string;
  title: string;
  why: string;
  severity: Severity;
  /** Office page that fixes it (matches the app's section names). */
  page: "units" | "unmatched" | "landlords" | "statements" | "vacancies" | "messages";
  items: CheckItem[];
}

export interface ChecksInputs {
  period: string; // this month, YYYY-MM
  today: string; // YYYY-MM-DD, Nairobi
  leases: { leaseId: string; unitId: string; rentCents: number; billFrom: string | null; tenantName: string | null; hasPhone: boolean }[];
  invoicedLeaseIds: string[];
  openInbox: { id: string; amountCents: number; account: string | null; receivedAt: string }[];
  landlords: { id: string; name: string; commission: "agreed" | "placeholder" | "none" }[];
  /** Last month's latest statement and payout step per landlord. */
  lastMonth: { landlordId: string; hasStatement: boolean; payout: string | null }[];
  vacant: { unitId: string; since: string | null; advertised: boolean }[];
  failedMessages: { id: string; unitId: string; kind: string; at: string }[];
  /** Water readings not billed: the tenant changed and nobody read the meter that day. */
  heldWater?: { unitId: string; period: string; usedM3: number }[];
  /** Move-ins and move-outs whose water meter nobody has read yet. */
  metersDue?: { unitId: string; kind: "in" | "out"; day: string }[];
  /** Meter readings that look wrong, with no later reading to put them right. */
  waterChecks?: { unitId: string; period: string; reading: number; reason: string }[];
  /** Phones, emails or ID numbers on more than one current tenant's record. */
  shared?: SharedDetail[];
}

import { shortDate } from "./alerts";
import type { SharedDetail } from "./tenantIdentity";
import { monthName } from "./statementEmail";
import { unitsText } from "./water";

const kes = (c: number) => `KES ${(c / 100).toLocaleString("en-KE", { maximumFractionDigits: 0 })}`;
const daysBetween = (a: string, b: string) => Math.round((Date.parse(b) - Date.parse(a.slice(0, 10))) / 86_400_000);

export function monthChecks(i: ChecksInputs): Check[] {
  const day = Number(i.today.slice(8, 10));
  const invoiced = new Set(i.invoicedLeaseIds);
  const names = new Map(i.landlords.map((l) => [l.id, l.name]));
  const out: Check[] = [];

  // Invoices go out on the 1st at 06:00; from the 2nd a missing one is a real gap.
  if (day >= 2) {
    out.push({
      id: "no-invoice", title: "Rent due but no bill this month", severity: "fix", page: "units",
      why: "These tenants have not been billed, so their balance and the landlord's statement will be short.",
      items: i.leases.filter((l) => l.rentCents > 0 && !(l.billFrom && i.period < l.billFrom) && !invoiced.has(l.leaseId))
        .map((l) => ({ ref: l.unitId, label: l.unitId, detail: `${l.tenantName ?? "Tenant"} · rent ${kes(l.rentCents)}` })),
    });
  }
  out.push({
    id: "unmatched", title: "Payments waiting to be matched", severity: "fix", page: "unmatched",
    why: "Money received but not on any tenant's balance yet. Statements leave it out until it is matched.",
    items: i.openInbox.map((p) => ({ ref: p.id, label: kes(p.amountCents), detail: `${p.account ? `Account typed "${p.account}"` : "No account number typed"} · ${shortDate(p.receivedAt)}` })),
  });
  out.push({
    id: "commission", title: "Landlords without an agreed commission", severity: "fix", page: "landlords",
    why: "Statements use 0 or a placeholder rate until the agreed terms are entered.",
    items: i.landlords.filter((l) => l.commission !== "agreed")
      .map((l) => ({ ref: l.id, label: l.name, detail: l.commission === "none" ? "No rate set" : "Placeholder rate in use" })),
  });
  out.push({
    id: "payouts", title: "Last month's landlord payouts not finished", severity: day >= 10 ? "fix" : "look", page: "statements",
    why: "Each landlord's statement should be checked, approved and paid. Advances are only taken back once a payout is approved.",
    items: i.lastMonth.filter((m) => m.payout !== "paid").map((m) => ({
      ref: m.landlordId, label: names.get(m.landlordId) ?? m.landlordId,
      detail: !m.hasStatement ? "No statement yet" : m.payout === "approved" ? "Approved, not marked paid" : m.payout === "checked" ? "Checked, waiting for approval" : "Not checked yet",
    })),
  });
  out.push({
    id: "water-held", title: "Water meter not read when the tenant changed", severity: "fix", page: "units",
    why: "The leaving tenant pays up to the number at move-out, the next one from the number at move-in, and the landlord bears what is used in between. Until the number is typed, that water is not billed. Open the unit, then More, Water meter at change of tenant. The caretaker can also type it on their Meters page.",
    items: [
      ...(i.metersDue ?? []).map((d) => ({ ref: d.unitId, label: d.unitId, detail: `Meter not read at move-${d.kind}, ${shortDate(d.day)}` })),
      ...(i.heldWater ?? []).map((w) => ({ ref: w.unitId, label: w.unitId, detail: `${unitsText(w.usedM3)} in ${monthName(w.period)} not billed` })),
    ],
  });
  out.push({
    id: "water-check", title: "Water meter readings to read again", severity: "fix", page: "units",
    why: "The number looks wrong, so this water is not billed yet. The caretaker taps Read again on their Meters page: a new number replaces it, the same number confirms it. If the meter was replaced, open the unit, then More, Water meter replaced.",
    items: (i.waterChecks ?? []).map((w) => ({ ref: w.unitId, label: w.unitId, detail: `${monthName(w.period)}, meter ${w.reading}: ${w.reason}` })),
  });
  out.push({
    id: "no-phone", title: "Tenants with no phone number", severity: "look", page: "units",
    why: "They get no receipts, bills or reminders by SMS, and cannot sign in to the tenant app.",
    items: i.leases.filter((l) => !l.hasPhone).map((l) => ({ ref: l.unitId, label: l.unitId, detail: l.tenantName ?? "Tenant" })),
  });
  const FIELD = { phone: "Phone", email: "Email", idNumber: "ID number" } as const;
  out.push({
    id: "shared-contact", title: "Same phone, email or ID on different tenants", severity: "fix", page: "units",
    why: "Each person's details must be their own: SMS, invoices and the tenant app would reach the wrong person. Open a unit's contact details to fix it, or choose \"Same person\" if one person rents these units.",
    items: (i.shared ?? []).map((d) => ({
      ref: `${d.field}:${d.value}`, label: d.tenants.flatMap((t) => t.units)[0] ?? d.value,
      detail: `${FIELD[d.field]} ${d.value} · ${d.tenants.map((t) => `${t.name} (${t.units.join(", ")})`).join(" and ")}`,
    })),
  });
  out.push({
    id: "not-advertised", title: "Vacant for over two weeks and not advertised", severity: "look", page: "vacancies",
    why: "Every empty month is lost rent for the landlord and lost commission for the agency.",
    items: i.vacant.filter((v) => !v.advertised && v.since && daysBetween(v.since, i.today) > 14)
      .map((v) => ({ ref: v.unitId, label: v.unitId, detail: `Vacant ${daysBetween(v.since!, i.today)} days` })),
  });
  out.push({
    id: "sms-failed", title: "SMS that failed in the last 30 days", severity: "look", page: "messages",
    why: "The tenant did not get this message; check the number or send again.",
    items: i.failedMessages.filter((m) => daysBetween(m.at, i.today) <= 30)
      .map((m) => ({ ref: m.id, label: m.unitId, detail: `${m.kind} · ${shortDate(m.at)}` })),
  });
  return out;
}
