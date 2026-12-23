// A sitting tenant's rent changed from a chosen month, and leases renewed.
// Every change is kept in agencies/{a}/leaseChanges (office staff only).
import { FieldValue, type DocumentReference, type Firestore } from "firebase-admin/firestore";
import { tenantOf } from "./alerts";
import { kesToCents, PropertyError } from "./domain/property";
import { firstName, nairobiDate } from "./domain/reminders";
import { dayAfter, increaseCautions, longDay, longMonth, nextMonth, rentFor, rentKeptText, RentStep, TermsChange, termsText } from "./domain/rent";
import { regimeFor } from "./domain/tenancyNotice";
import { LeaseError } from "./leases";
import { isMonthlyInvoice } from "./tenantInvoices";

/** Allowed only when the tenant has agreed: the office is told why and asked. */
export class NeedsAgreement extends Error {}

export interface TermsInput {
  rentKes?: unknown;
  /** YYYY-MM: the first month billed at the new rent. */
  rentFrom?: unknown;
  renew?: boolean;
  /** With renew: YYYY-MM-DD, or null to run month to month. */
  endDate?: unknown;
  /** The office confirmed the tenant agreed, after NeedsAgreement. */
  agreed?: boolean;
  tellTenant?: boolean;
}

const isDay = (d: string) => /^\d{4}-\d{2}-\d{2}$/.test(d) && !Number.isNaN(Date.parse(d)) && new Date(Date.parse(d)).toISOString().startsWith(d);

export async function changeTerms(db: Firestore, agencyId: string, leaseId: string, input: TermsInput, by: string, now = new Date()) {
  const a = db.collection("agencies").doc(agencyId);
  const today = nairobiDate(now);
  const thisMonth = today.slice(0, 7);
  const lref = a.collection("leases").doc(leaseId);
  const wantsRent = input.rentKes != null && String(input.rentKes).trim() !== "";
  if (!wantsRent && !input.renew) throw new LeaseError("Type the new rent");

  const change = await db.runTransaction(async (tx) => {
    const l = await tx.get(lref);
    if (!l.exists || l.get("status") !== "active") throw new LeaseError("This tenancy has ended");
    const uref = a.collection("units").doc(l.get("unitId"));
    const u = await tx.get(uref);
    if (u.get("status") === "notice") throw new LeaseError("The tenant has given notice to leave. If they are staying, take the notice back first");
    const termStart = (l.get("termStart") ?? l.get("startDate") ?? null) as string | null;
    const termEnd = (l.get("endDate") ?? null) as string | null;
    const lease: Record<string, unknown> = {}, unit: Record<string, unknown> = {};
    const done: TermsChange = {};

    if (input.renew) {
      const end = input.endDate ? String(input.endDate) : null;
      if (end !== null) {
        if (!isDay(end)) throw new LeaseError("Pick the day the renewed lease ends");
        if (end <= today || (termEnd && end <= termEnd)) throw new LeaseError(`The new end date must be after ${longDay(termEnd && termEnd > today ? termEnd : today)}`);
        if (Date.parse(end) - Date.parse(today) > 30 * 366 * 86_400_000) throw new LeaseError("That end date is over 30 years away; check the year");
      } else if (!termEnd) throw new LeaseError("This lease already runs month to month");
      lease.endDate = end;
      // Each term counts by itself: renewing a three-year shop lease does not make it a six-year one (Cap 301).
      lease.termStart = termEnd ? dayAfter(termEnd) : today;
      lease.renewedAt = now.toISOString();
      done.renewed = { endDate: end };
    }

    if (wantsRent) {
      let newCents: number | null;
      try { newCents = kesToCents(input.rentKes, "Rent"); } catch (e) { throw e instanceof PropertyError ? new LeaseError(e.message) : e; }
      if (!newCents) throw new LeaseError("Rent must be more than zero");
      const from = String(input.rentFrom ?? "");
      if (!/^\d{4}-(0[1-9]|1[0-2])$/.test(from)) throw new LeaseError("Pick the first month at the new rent");
      if (from < thisMonth) throw new LeaseError(`${longMonth(from)} has passed. Pick ${longMonth(thisMonth)} or later`);
      const billFrom = l.get("billFrom") as string | undefined;
      if (billFrom && from < billFrom) throw new LeaseError(`${longMonth(from)} is on the move-in bill. Pick ${longMonth(billFrom)} or later`);
      const invoices = await tx.get(a.collection("invoices").where("leaseId", "==", leaseId));
      const billed = invoices.docs.filter((d) => isMonthlyInvoice(d.id, leaseId, d.get("period"))).map((d) => d.get("period") as string).sort().pop();
      if (billed && from <= billed) throw new LeaseError(`${longMonth(billed)} is already billed at the old rent. Pick ${longMonth(nextMonth(billed))} or later`);

      const was = { rentCents: l.get("rentCents") as number, rentSteps: (l.get("rentSteps") ?? []) as RentStep[] };
      // One change can wait at a time: a new one takes the place of one that has not started.
      const kept = was.rentSteps.filter((s) => s.from <= thisMonth && s.from < from);
      const nowCents = kept.length ? kept[kept.length - 1].rentCents : (was.rentSteps[0]?.wasCents ?? was.rentCents);
      if (newCents === nowCents) throw new LeaseError("That is the rent now");
      const cautions = increaseCautions({
        regime: regimeFor({ use: u.get("use") }, { rentCents: nowCents, startDate: termStart, endDate: termEnd }), today, from, nowCents, newCents, termEnd,
      });
      if (cautions.length && input.agreed !== true) throw new NeedsAgreement(cautions.join(" "));
      lease.rentSteps = [...kept, { from, rentCents: newCents, wasCents: nowCents }];
      if (from <= thisMonth) {
        Object.assign(lease, { rentCents: newCents, nextRentFrom: null });
        Object.assign(unit, { baseRentCents: newCents, nextRent: FieldValue.delete() });
      } else {
        Object.assign(lease, { rentCents: nowCents, nextRentFrom: from });
        Object.assign(unit, { baseRentCents: nowCents, nextRent: { from, rentCents: newCents } });
      }
      done.rent = { nowCents, newCents, from };
    }

    tx.update(lref, lease);
    if (Object.keys(unit).length) tx.update(uref, unit);
    const log = a.collection("leaseChanges").doc();
    tx.create(log, {
      leaseId, unitId: l.get("unitId"), at: now.toISOString(), by, agreed: input.agreed === true,
      ...(done.renewed ? { renewedTo: done.renewed.endDate, wasTo: termEnd } : {}),
      ...(done.rent ? { rentCents: done.rent.newCents, wasCents: done.rent.nowCents, rentFrom: done.rent.from } : {}),
    });
    return { ...done, id: log.id, unitId: l.get("unitId") as string };
  });
  const message = input.tellTenant === false ? null
    : await tell(a, leaseId, `terms-${change.id}`, (name) => termsText(change, { firstName: name, unitCode: change.unitId }));
  return { change, message };
}

/** Takes back a change of rent that has not started. */
export async function cancelRentChange(db: Firestore, agencyId: string, leaseId: string, by: string, tellTenant = true, now = new Date()) {
  const a = db.collection("agencies").doc(agencyId);
  const lref = a.collection("leases").doc(leaseId);
  const r = await db.runTransaction(async (tx) => {
    const l = await tx.get(lref);
    const from = l.get("nextRentFrom") as string | null | undefined;
    if (!l.exists || l.get("status") !== "active" || !from) throw new LeaseError("No change of rent is waiting");
    const billed = await tx.get(a.collection("invoices").doc(`${leaseId}-${from}`));
    if (billed.exists) throw new LeaseError(`${longMonth(from)} is already billed at the new rent`);
    tx.update(lref, { rentSteps: ((l.get("rentSteps") ?? []) as RentStep[]).filter((s) => s.from < from), nextRentFrom: null });
    tx.update(a.collection("units").doc(l.get("unitId")), { nextRent: FieldValue.delete() });
    const log = a.collection("leaseChanges").doc();
    tx.create(log, { leaseId, unitId: l.get("unitId"), at: now.toISOString(), by, cancelledRentFrom: from });
    return { id: log.id, from, unitId: l.get("unitId") as string, rentCents: l.get("rentCents") as number };
  });
  const message = tellTenant ? await tell(a, leaseId, `terms-${r.id}`, (name) => rentKeptText({ firstName: name, unitCode: r.unitId, rentCents: r.rentCents, from: r.from })) : null;
  return { from: r.from, message };
}

async function tell(a: DocumentReference, leaseId: string, id: string, text: (firstName: string) => string): Promise<DocumentReference | null> {
  const t = await tenantOf(a, leaseId);
  if (!t?.phone) return null;
  const ref = a.collection("messages").doc(id);
  await ref.create({
    leaseId, unitId: t.lease.get("unitId"), tenantId: t.tenant.id, to: t.phone, kind: "tenancy_terms", channel: "sms",
    status: "queued", createdAt: new Date().toISOString(), text: text(firstName(t.tenant.get("name"))),
  });
  return ref;
}

/**
 * Each morning: a new rent whose month has come becomes the rent shown everywhere. Bills do not
 * wait for this (generateInvoices works out each month's rent from the steps).
 */
export async function startDueRents(db: Firestore, today: string, opts: { agencyId?: string } = {}): Promise<number> {
  const month = today.slice(0, 7);
  let started = 0;
  const agencies = opts.agencyId ? [await db.collection("agencies").doc(opts.agencyId).get()] : (await db.collection("agencies").get()).docs;
  for (const ag of agencies) {
    for (const d of (await ag.ref.collection("leases").where("nextRentFrom", "<=", month).get()).docs) {
      await db.runTransaction(async (tx) => {
        const l = await tx.get(d.ref);
        const from = l.get("nextRentFrom") as string | null;
        if (!from || from > month) return;
        const uref = ag.ref.collection("units").doc(l.get("unitId"));
        const u = await tx.get(uref);
        const rentCents = rentFor({ rentCents: l.get("rentCents"), rentSteps: l.get("rentSteps") }, month);
        const active = l.get("status") === "active";
        tx.update(d.ref, { nextRentFrom: null, ...(active ? { rentCents } : {}) });
        if (active && u.get("currentLeaseId") === d.id) tx.update(uref, { baseRentCents: rentCents, nextRent: FieldValue.delete() });
        if (active) started++;
      });
    }
  }
  return started;
}
