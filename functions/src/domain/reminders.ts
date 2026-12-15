// Which rent reminder (if any) a lease gets on a given day. Pure, no Firestore.
// Wording is a first draft: have an advocate approve it before wider rollout.
import { formatKes } from "./ledger";

export type ReminderKind = "due_soon" | "overdue_1" | "overdue_5";

/** Offsets from the due day: D-3, D+1, D+5. */
export const SCHEDULE: { kind: ReminderKind; offsetDays: number }[] = [
  { kind: "due_soon", offsetDays: -3 },
  { kind: "overdue_1", offsetDays: 1 },
  { kind: "overdue_5", offsetDays: 5 },
];

/** Nairobi calendar date (YYYY-MM-DD) of an instant. */
export const nairobiDate = (d: Date) => new Date(d.getTime() + 3 * 3_600_000).toISOString().slice(0, 10);

export function reminderDue(today: string, dueDay: number): { kind: ReminderKind; period: string } | null {
  for (const s of SCHEDULE) {
    // The due date this reminder would belong to: today - offset.
    const due = new Date(`${today}T00:00:00Z`);
    due.setUTCDate(due.getUTCDate() - s.offsetDays);
    if (due.getUTCDate() === dueDay) return { kind: s.kind, period: due.toISOString().slice(0, 7) };
  }
  return null;
}

export function reminderText(kind: ReminderKind, p: {
  tenantFirstName: string; unitCode: string; balanceCents: number; paybill: string | null; dueDate: string;
  /** One sentence on the late fee, when there is one and it has not been charged yet. */
  lateFee?: string | null;
}): string {
  const text = baseReminder(kind, p);
  return p.lateFee ? `${text} ${p.lateFee}` : text;
}

function baseReminder(kind: ReminderKind, p: {
  tenantFirstName: string; unitCode: string; balanceCents: number; paybill: string | null; dueDate: string;
}): string {
  const pay = p.paybill
    ? `Pay via M-Pesa Paybill ${p.paybill}, account ${p.unitCode}.`
    : `Use account ${p.unitCode} when paying.`;
  const amt = formatKes(p.balanceCents);
  switch (kind) {
    case "due_soon":
      return `Hello ${p.tenantFirstName}, your rent for ${p.unitCode} is due on ${p.dueDate}. Balance: ${amt}. ${pay}`;
    case "overdue_1":
      return `Hello ${p.tenantFirstName}, your rent for ${p.unitCode} was due on ${p.dueDate}. Balance: ${amt}. ${pay} If you have already paid, please ignore this message.`;
    case "overdue_5":
      return `Hello ${p.tenantFirstName}, ${p.unitCode} has an unpaid balance of ${amt}, due since ${p.dueDate}. ${pay} Please contact the office if you need to agree a payment date.`;
  }
}

export const firstName = (full: string | null | undefined) => {
  // Cells with two tenants ("A/B") use the first name of the first tenant.
  const first = String(full ?? "").split(/[\/(,&]/)[0].trim().split(/\s+/)[0] ?? "";
  return first ? first[0].toUpperCase() + first.slice(1).toLowerCase() : "tenant";
};
