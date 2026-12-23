// Meter readings (written by caretakers, offline-capable) and water bills.
import type { DocumentReference, DocumentSnapshot, Firestore } from "firebase-admin/firestore";
import { checkReading, splitWater, waterChargeCents, WaterShare, WaterTenancy } from "./domain/water";
import { nairobiDate } from "./domain/reminders";
import { termsFromDocs } from "./domain/charges";
import { AlreadyPosted, postInvoice } from "./ledger/post";
import type { Invoice } from "./domain/types";

/** Runs when a reading is created: finds the previous one and records consumption and status. */
export async function processReading(db: Firestore, agencyId: string, readingId: string): Promise<void> {
  const a = db.collection("agencies").doc(agencyId);
  const ref = a.collection("meterReadings").doc(readingId);
  const r = await ref.get();
  if (!r.exists || r.get("status")) return; // already processed (triggers can repeat)
  const earlier = await a.collection("meterReadings")
    .where("unitId", "==", r.get("unitId")).where("period", "<", r.get("period"))
    .orderBy("period", "desc").limit(4).get();
  const prev = earlier.docs[0];
  const recent = earlier.docs.map((d) => d.get("consumptionM3")).filter((c): c is number => typeof c === "number");
  const check = checkReading(r.get("readingM3"), prev ? prev.get("readingM3") : null, recent);
  await ref.update({ ...check, previousPeriod: prev?.get("period") ?? null, processedAt: new Date().toISOString() });
}

const dayOf = (iso: string | undefined, fallback: string) => {
  const d = new Date(iso ?? "");
  return Number.isNaN(d.getTime()) ? fallback : nairobiDate(d);
};

/** Every tenancy the unit has had, with the meter readings taken when it changed hands. */
async function waterTenancies(a: DocumentReference, unitId: string): Promise<WaterTenancy[]> {
  const q = await a.collection("leases").where("unitId", "==", unitId).get();
  return q.docs.map((l) => ({
    leaseId: l.id, start: l.get("startDate") ?? "",
    end: l.get("status") === "ended" ? l.get("endedAt") ?? "" : null,
    inM3: l.get("waterIn.readingM3") ?? null, outM3: l.get("waterOut.readingM3") ?? null,
  }));
}

/** One tenancy's water bill. The last bill of a tenancy that is over has one fixed id, whoever makes it first. */
async function postWater(
  a: DocumentReference, agency: DocumentSnapshot, unit: DocumentSnapshot, share: WaterShare, rate: number, period: string, now: Date,
): Promise<{ id: string; cents: number; posted: boolean }> {
  const lease = await a.collection("leases").doc(share.leaseId).get();
  const landlordId = (lease.get("landlordId") ?? unit.get("landlordId")) as string;
  const landlord = await a.collection("landlords").doc(landlordId).get();
  const amount = waterChargeCents(share.usedM3, rate);
  const [y, m] = period.split("-").map(Number);
  const next = new Date(Date.UTC(y, m, 1)).toISOString().slice(0, 7);
  const dueDay = String(termsFromDocs(agency, landlord.exists ? landlord : null).dueDay).padStart(2, "0");
  const inv: Invoice = {
    id: share.final ? `${share.leaseId}-water-final` : `${share.leaseId}-${period}-water`,
    leaseId: share.leaseId, unitId: unit.id, landlordId, period,
    lines: [{
      account: "water", amountCents: amount,
      description: `Water ${period}: ${share.usedM3} m³ at KES ${rate / 100}/m³${share.final ? ", up to moving out" : ""}`,
    }],
    totalCents: amount, issuedAt: now.toISOString(),
    // Someone who has left does not wait for next month's day to pay.
    dueDate: share.final ? nairobiDate(now) : `${next}-${dueDay}`, source: "scheduler",
  };
  try {
    await postInvoice(a.firestore, a.id, inv);
    return { id: inv.id, cents: amount, posted: true };
  } catch (e) {
    if (e instanceof AlreadyPosted) return { id: inv.id, cents: amount, posted: false };
    throw e;
  }
}

/** Bills one checked reading, to whoever used the water. */
async function billReading(
  a: DocumentReference, agency: DocumentSnapshot, r: DocumentSnapshot, rate: number, now: Date,
): Promise<{ result: "billed" | "skipped" | "held"; cents: number }> {
  const period = r.get("period") as string;
  if (r.get("billedInvoiceId") || !r.get("consumptionM3")) return { result: "skipped", cents: 0 };
  const unit = await a.collection("units").doc(r.get("unitId")).get();
  const before = r.get("previousPeriod") as string | null;
  const prev = before ? await a.collection("meterReadings").doc(`${unit.id}_${before}`).get() : null;
  const shares = splitWater(
    { m3: r.get("previousM3"), day: dayOf(prev?.get("readAt"), `${before ?? period}-28`) },
    { m3: r.get("readingM3"), day: dayOf(r.get("readAt"), `${period}-28`) },
    await waterTenancies(a, unit.id),
  );
  if (!shares) {
    await r.ref.update({ billingHold: "tenant_changed" });
    return { result: "held", cents: 0 };
  }
  const made = [];
  for (const s of shares) made.push(await postWater(a, agency, unit, s, rate, period, now));
  if (made.length) {
    await r.ref.update({
      billedInvoiceId: made[made.length - 1].id, billedInvoiceIds: made.map((m) => m.id),
      billedCents: made.reduce((s, m) => s + m.cents, 0), billingHold: null,
    });
  } else if (r.get("billingHold")) await r.ref.update({ billingHold: null });
  const posted = made.filter((m) => m.posted);
  return { result: posted.length ? "billed" : "skipped", cents: posted.reduce((s, m) => s + m.cents, 0) };
}

const rateOf = async (a: DocumentReference, propertyId: string): Promise<number | null> =>
  (await a.collection("properties").doc(propertyId).get()).get("waterRateCents") ?? null;

/**
 * Bills water for one month's checked readings, in buildings billed by meter
 * (properties/{p}.waterRateCents set). One invoice per lease per month, id
 * {leaseId}-{period}-water, so re-running never bills twice. When the tenant changed during the
 * month, each pays their own part (domain/water splitWater); without a reading at the change
 * the bill is held and shows in the month-end checks.
 */
export async function billWater(db: Firestore, agencyId: string, period: string, now = new Date()) {
  const a = db.collection("agencies").doc(agencyId);
  const agency = await a.get();
  const readings = await a.collection("meterReadings").where("period", "==", period).where("status", "==", "ok").get();
  const rates = new Map<string, number | null>();
  const n = { billed: 0, skipped: 0, held: 0 };
  for (const r of readings.docs) {
    const propertyId = r.get("propertyId");
    if (!rates.has(propertyId)) rates.set(propertyId, await rateOf(a, propertyId));
    const rate = rates.get(propertyId);
    if (rate) n[(await billReading(a, agency, r, rate, now)).result]++; else n.skipped++;
  }
  return { ...n, readings: readings.size };
}

export class ReadingError extends Error {}

/** What the meter showed last before the end of a day, and next after it: monthly readings, move-ins and move-outs. */
async function meterRange(a: DocumentReference, unitId: string, day: string, except?: { leaseId: string; kind: "in" | "out" }) {
  const [q, tenancies] = await Promise.all([a.collection("meterReadings").where("unitId", "==", unitId).get(), waterTenancies(a, unitId)]);
  const known = (leaseId: string, kind: "in" | "out", m3: number | null, on: string | null) =>
    (m3 !== null && on && !(except?.leaseId === leaseId && except.kind === kind) ? [{ m3, day: on }] : []);
  const good = [
    ...q.docs.filter((d) => d.get("status") === "ok" || d.get("status") === "baseline")
      .map((d) => ({ m3: d.get("readingM3") as number, day: dayOf(d.get("readAt"), `${d.get("period")}-28`) })),
    ...tenancies.flatMap((t) => [...known(t.leaseId, "in", t.inM3, t.start), ...known(t.leaseId, "out", t.outM3, t.end)]),
  ].sort((x, y) => x.day.localeCompare(y.day) || x.m3 - y.m3);
  return { last: good.filter((g) => g.day <= day).at(-1) ?? null, next: good.find((g) => g.day > day) ?? null };
}

/** Checks a move-in or move-out reading before it is saved. */
export async function checkHandover(
  db: Firestore, agencyId: string, unitId: string, readingM3: unknown, day: string, own?: { leaseId: string; kind: "in" | "out" },
): Promise<number> {
  const m3 = typeof readingM3 === "number" ? readingM3 : Number.NaN;
  if (!Number.isFinite(m3) || m3 < 0 || m3 > 10_000_000) throw new ReadingError("Type the number on the water meter");
  const { last, next } = await meterRange(db.collection("agencies").doc(agencyId), unitId, day, own);
  if (last && m3 < last.m3) throw new ReadingError(`The meter was already at ${last.m3} m³ on ${last.day}. Check the number`);
  if (next && m3 > next.m3) throw new ReadingError(`The meter was only at ${next.m3} m³ on ${next.day}. Check the number`);
  return m3;
}

/**
 * The leaving tenant's water since the last monthly reading, billed as soon as the meter is read,
 * so it is there when the deposit is settled.
 */
export async function billFinalWater(db: Firestore, agencyId: string, leaseId: string, now = new Date()): Promise<number> {
  const a = db.collection("agencies").doc(agencyId);
  const lease = await a.collection("leases").doc(leaseId).get();
  const m3 = lease.get("waterOut.readingM3") as number | undefined;
  if (m3 === undefined || lease.get("status") !== "ended") return 0;
  const unit = await a.collection("units").doc(lease.get("unitId")).get();
  const rate = await rateOf(a, unit.get("propertyId"));
  const day = lease.get("endedAt") as string;
  const { last } = await meterRange(a, unit.id, day, { leaseId, kind: "out" });
  if (!rate || !last) return 0;
  const share = splitWater(last, { m3, day }, (await waterTenancies(a, unit.id)).filter((t) => t.start <= day && t.leaseId !== unit.get("currentLeaseId")))
    ?.find((s) => s.leaseId === leaseId);
  if (!share) return 0;
  const r = await postWater(a, await a.get(), unit, { ...share, final: true }, rate, day.slice(0, 7), now);
  return r.posted ? r.cents : 0;
}

/** Office: the meter at a move-in or move-out, entered afterwards. Bills that were waiting for it go out. */
export async function recordHandover(
  db: Firestore, agencyId: string, leaseId: string, kind: "in" | "out", readingM3: unknown, by: string, now = new Date(),
): Promise<{ billedCents: number }> {
  const a = db.collection("agencies").doc(agencyId);
  const lease = await a.collection("leases").doc(leaseId).get();
  if (!lease.exists) throw new ReadingError("No such tenancy");
  if (kind === "out" && lease.get("status") !== "ended") throw new ReadingError("This tenant has not moved out yet");
  if ((await a.collection("invoices").doc(`${leaseId}-water-final`).get()).exists) throw new ReadingError("This tenant's last water bill is already made");
  const unitId = lease.get("unitId") as string;
  const day = (kind === "in" ? lease.get("startDate") : lease.get("endedAt")) ?? nairobiDate(now);
  const m3 = await checkHandover(db, agencyId, unitId, readingM3, day, { leaseId, kind });
  await lease.ref.update({ [kind === "in" ? "waterIn" : "waterOut"]: { readingM3: m3, readAt: now.toISOString(), by } });
  let cents = kind === "out" ? await billFinalWater(db, agencyId, leaseId, now) : 0;
  const agency = await a.get();
  const held = await a.collection("meterReadings").where("unitId", "==", unitId).where("billingHold", "==", "tenant_changed").get();
  for (const r of held.docs) {
    const rate = await rateOf(a, r.get("propertyId"));
    if (rate) cents += (await billReading(a, agency, r, rate, now)).cents;
  }
  return { billedCents: cents };
}
