// Meter readings (written by caretakers, offline-capable) and water bills.
import { DocumentReference, DocumentSnapshot, FieldValue, Firestore } from "firebase-admin/firestore";
import { checkReading, emptyWater, mostUnits, ReadingCheck, splitWater, unitsText, waterChargeCents, waterLine, WaterShare, WaterTenancy, wholeUnits } from "./domain/water";
import { nairobiDate } from "./domain/reminders";
import { termsFromDocs } from "./domain/charges";
import { AlreadyPosted, cancelInvoice, postInvoice } from "./ledger/post";
import { longDay } from "./domain/rent";
import { coversBuilding } from "./domain/team";
import { nextPeriod } from "./domain/lease";
import { closedMonths } from "./payouts";
import type { Invoice } from "./domain/types";

/** Runs when a reading is created: finds the previous one and records consumption and status. */
export async function processReading(db: Firestore, agencyId: string, readingId: string): Promise<void> {
  const a = db.collection("agencies").doc(agencyId);
  const ref = a.collection("meterReadings").doc(readingId);
  const r = await ref.get();
  if (!r.exists || r.get("status")) return; // already processed (triggers can repeat)
  const { prev, recent, change } = await earlierReadings(a, r);
  const check = belowChange(checkReading(r.get("readingM3"), prev?.m3 ?? null, recent), r.get("readingM3"), change);
  await ref.update({ ...check, ...startOf(prev), processedAt: new Date().toISOString() });
  await showTenant(a, await ref.get());
}

/**
 * The unit's last good reading and its recent use. A reading still held for checking is passed
 * over: the next good one then covers both months, instead of being compared with a mistake.
 * A unit with no monthly reading yet starts from the meter as read when a tenant last moved in or
 * out, so a new tenant's first weeks of water are billed too.
 */
async function earlierReadings(a: DocumentReference, r: DocumentSnapshot): Promise<{ prev: MeterStart | null; recent: number[]; change: Handover | null }> {
  const q = await a.collection("meterReadings")
    .where("unitId", "==", r.get("unitId")).where("period", "<", r.get("period"))
    .orderBy("period", "desc").limit(8).get();
  const good = q.docs.filter((d) => d.get("status") !== "check").slice(0, 4);
  const recent = good.map((d) => d.get("consumptionM3")).filter((c): c is number => typeof c === "number");
  const readOn = dayOf(r.get("readAt"), `${r.get("period")}-28`);
  const readAt = String(r.get("readAt") ?? "");
  // On the day itself, only a number typed before this one was read comes before it.
  const changes = handovers(await waterTenancies(a, r.get("unitId"))).filter((h) => h.day < readOn || (h.day === readOn && h.at <= readAt));
  if (good[0]) return { prev: { m3: good[0].get("readingM3"), period: good[0].get("period"), day: null }, recent, change: changes.at(-1) ?? null };
  // From the move-out before the last move-in, so water used while the unit was empty is seen too.
  const last = changes.at(-1), before = changes.at(-2);
  const change = last?.kind === "in" && before?.kind === "out" ? before : last;
  return { prev: change ? { m3: change.m3, day: change.day, period: null } : null, recent, change: last ?? null };
}

/**
 * Lower than the meter when the tenant changed: a typing mistake, though it may still be above the
 * last monthly reading. Asked about at once; otherwise the bill would wait with nobody told why.
 */
function belowChange(check: ReadingCheck, readingM3: number, change: Handover | null): ReadingCheck {
  if (!change || check.status === "check" || wholeUnits(readingM3) >= change.m3) return check;
  return { ...check, status: "check", reason: `Lower than the meter when a tenant moved ${change.kind} (${change.m3} on ${longDay(change.day)})` };
}

/** Where a reading counts from: the last monthly reading (period), or the meter at a move-in or move-out (day). */
interface MeterStart { m3: number; period: string | null; day: string | null }
const startOf = (prev: MeterStart | null) => ({ previousPeriod: prev?.period ?? null, previousDay: prev?.day ?? null });

/** The meter when a tenant moved in or out. `at`: when it was typed. */
interface Handover { m3: number; day: string; at: string; kind: "in" | "out" }
type TypedTenancy = WaterTenancy & { inAt: string; outAt: string };

/** The meter as read at each move-in and move-out, oldest first. */
const handovers = (tenancies: TypedTenancy[]): Handover[] =>
  tenancies.flatMap((t) => [
    ...(t.inM3 !== null && t.start ? [{ m3: t.inM3, day: t.start, at: t.inAt, kind: "in" as const }] : []),
    ...(t.outM3 !== null && t.end ? [{ m3: t.outM3, day: t.end, at: t.outAt, kind: "out" as const }] : []),
  ]).sort((x, y) => x.day.localeCompare(y.day) || x.m3 - y.m3 || (x.kind === "out" ? -1 : 1));

/** Who used the water of a checked reading (null: the tenant changed and nobody read the meter). */
async function sharesOf(a: DocumentReference, r: DocumentSnapshot): Promise<WaterShare[] | null> {
  const period = r.get("period") as string;
  const before = r.get("previousPeriod") as string | null;
  const prev = before ? await a.collection("meterReadings").doc(`${r.get("unitId")}_${before}`).get() : null;
  return splitWater(
    { m3: wholeUnits(r.get("previousM3")), day: r.get("previousDay") ?? dayOf(prev?.get("readAt"), `${before ?? period}-28`) },
    { m3: wholeUnits(r.get("readingM3")), day: dayOf(r.get("readAt"), `${period}-28`) },
    await waterTenancies(a, r.get("unitId")),
  );
}

/**
 * Puts the reading on the current tenant's lease (leases/{l}.waterUse), so they see the units and
 * the amount the same day instead of when the bill comes. Tenants cannot read meterReadings: a
 * unit's readings include other tenants'.
 */
async function showTenant(a: DocumentReference, r: DocumentSnapshot, billed = false): Promise<void> {
  if (r.get("status") !== "ok" && r.get("status") !== "baseline") return;
  const [rate, unit] = await Promise.all([rateOf(a, r.get("propertyId")), a.collection("units").doc(r.get("unitId")).get()]);
  const leaseId = unit.get("currentLeaseId") as string | null | undefined;
  if (!rate || !leaseId) return;
  const lease = await a.collection("leases").doc(leaseId).get();
  const period = r.get("period") as string;
  if (!lease.exists || (lease.get("waterUse.period") ?? "") > period) return;
  const to = wholeUnits(r.get("readingM3"));
  const seen = { period, to, rateCents: rate, readAt: r.get("readAt") ?? null, billed };
  if (r.get("status") === "baseline") {
    await lease.ref.update({ waterUse: { ...seen, from: null, units: null, amountCents: null } });
    return;
  }
  const shares = await sharesOf(a, r);
  if (!shares) return;
  const mine = shares.find((s) => s.leaseId === leaseId);
  await lease.ref.update({
    waterUse: { ...seen, from: mine?.fromM3 ?? to, units: mine?.usedM3 ?? 0, amountCents: waterChargeCents(mine?.usedM3 ?? 0, rate) },
  });
}

const dayOf = (iso: string | undefined, fallback: string) => {
  const d = new Date(iso ?? "");
  return Number.isNaN(d.getTime()) ? fallback : nairobiDate(d);
};

/** Every tenancy the unit has had, with the meter readings taken when it changed hands. */
async function waterTenancies(a: DocumentReference, unitId: string): Promise<TypedTenancy[]> {
  const q = await a.collection("leases").where("unitId", "==", unitId).get();
  return q.docs.map((l) => ({
    leaseId: l.id, start: l.get("startDate") ?? "",
    end: l.get("status") === "ended" ? l.get("endedAt") ?? "" : null,
    inM3: whole(l.get("waterIn.readingM3")), outM3: whole(l.get("waterOut.readingM3")),
    inAt: l.get("waterIn.readAt") ?? "", outAt: l.get("waterOut.readAt") ?? "",
  }));
}
const whole = (n: unknown) => (typeof n === "number" ? wholeUnits(n) : null);

/** Every last water bill made for a tenancy: the one that stands, and any the office cancelled to correct the number. */
async function lastBills(a: DocumentReference, leaseId: string) {
  const base = `${leaseId}-water-final`;
  const all = (await a.collection("invoices").where("leaseId", "==", leaseId).get()).docs.filter((d) => d.id === base || d.id.startsWith(`${base}-`));
  const stands = all.find((d) => d.get("cancelled") !== true) ?? null;
  return { stands, nextId: all.length ? `${base}-${all.length + 1}` : base, corrects: all.length ? (all.length === 1 ? base : `${base}-${all.length}`) : null };
}

/** One tenancy's water bill. The last bill of a tenancy that is over is made once, whoever makes it first. */
async function postWater(
  a: DocumentReference, agency: DocumentSnapshot, unit: DocumentSnapshot, share: WaterShare, rate: number, period: string, now: Date,
): Promise<{ id: string; cents: number; posted: boolean }> {
  const lease = await a.collection("leases").doc(share.leaseId).get();
  const landlordId = (lease.get("landlordId") ?? unit.get("landlordId")) as string;
  const landlord = await a.collection("landlords").doc(landlordId).get();
  const amount = waterChargeCents(share.usedM3, rate);
  const last = share.final ? await lastBills(a, share.leaseId) : null;
  if (last?.stands) return { id: last.stands.id, cents: amount, posted: false };
  const water = { units: share.usedM3, from: share.fromM3, to: share.toM3, rateCents: rate };
  const [y, m] = period.split("-").map(Number);
  const next = new Date(Date.UTC(y, m, 1)).toISOString().slice(0, 7);
  const dueDay = String(termsFromDocs(agency, landlord.exists ? landlord : null).dueDay).padStart(2, "0");
  const inv: Invoice = {
    id: last ? last.nextId : `${share.leaseId}-${period}-water`, ...(last?.corrects ? { corrects: last.corrects } : {}),
    leaseId: share.leaseId, unitId: unit.id, landlordId, period,
    lines: [{ account: "water", amountCents: amount, description: waterLine(period, water, share.final) }],
    water,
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
  const shares = await sharesOf(a, r);
  if (!shares) {
    await r.ref.update({ billingHold: "tenant_changed" });
    return { result: "held", cents: 0 };
  }
  const made = [];
  for (const s of shares) made.push(await postWater(a, agency, unit, s, rate, period, now));
  // Used while the unit stood empty: no tenant's bill, shown to the landlord on the month's statement.
  const empty = emptyWater(wholeUnits(r.get("previousM3")), wholeUnits(r.get("readingM3")), shares);
  if (empty.units) {
    // Worked out late, after that month's payout was approved: it goes on the next open month, once.
    const landlordId = unit.get("landlordId") as string;
    const closed = await closedMonths(a.firestore, a.id, landlordId);
    let on = period;
    while (closed.has(on)) on = nextPeriod(on);
    if (!r.get("emptyWater")) {
      await r.ref.update({ emptyWater: { ...empty, rateCents: rate, amountCents: waterChargeCents(empty.units, rate), landlordId, period: on } });
    }
  }
  if (made.length) {
    await r.ref.update({
      billedInvoiceId: made[made.length - 1].id, billedInvoiceIds: made.map((m) => m.id),
      billedCents: made.reduce((s, m) => s + m.cents, 0), billingHold: null,
    });
    await showTenant(a, r, true);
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

/**
 * A reading is read again at the meter: one held for checking, or one typed wrong and noticed
 * before it is billed. A different number replaces the typing
 * mistake and is checked afresh; the same number confirms it (a leak is still water used). A
 * reading below the last one stays held even when confirmed: the meter was changed, and the
 * office has to say what to bill. Last month's reading is billed at once, its bill day has passed.
 */
export async function readAgain(
  db: Firestore, agencyId: string, who: { uid: string; role?: string; propertyIds?: string[] },
  unitId: string, period: string, typed: unknown, now = new Date(),
): Promise<{ status: string; reason: string | null; units: number | null }> {
  const a = db.collection("agencies").doc(agencyId);
  const m3 = typeof typed === "number" ? wholeUnits(typed) : Number.NaN;
  if (!Number.isFinite(m3) || m3 < 0 || m3 > 10_000_000) throw new ReadingError("Type the number on the water meter");
  const ref = a.collection("meterReadings").doc(`${unitId}_${period}`);
  const r = await ref.get();
  if (!r.exists) throw new ReadingError("There is no reading to correct for this month");
  if (who.role === "caretaker" && !coversBuilding(who.propertyIds, r.get("propertyId"))) throw new ReadingError("This unit is not in your buildings");
  if (r.get("billedInvoiceId") || r.get("emptyWater")) throw new ReadingError("This water is already billed. Ask the office");
  const held = r.get("status") === "check";
  const later = await a.collection("meterReadings").where("unitId", "==", unitId).where("period", ">", period).orderBy("period", "desc").limit(1).get();
  if (!later.empty) throw new ReadingError("A later month has been read since; it covers this one");
  const { prev, recent, change } = await earlierReadings(a, r);
  let check = checkReading(m3, prev?.m3 ?? null, recent);
  const same = held && m3 === wholeUnits(r.get("readingM3"));
  if (check.status === "check" && same) {
    check = (check.consumptionM3 ?? 0) < 0
      ? { ...check, reason: "Read twice and still lower than the last reading: was the meter changed? The office will sort it out" }
      : { ...check, status: "ok", reason: null };
  }
  check = belowChange(check, m3, change);
  await ref.update({
    ...check, readingM3: m3, ...startOf(prev), readAt: now.toISOString(), processedAt: now.toISOString(),
    readAgain: { by: who.uid, at: now.toISOString(), firstReadingM3: r.get("readAgain.firstReadingM3") ?? r.get("readingM3"), confirmed: same },
  });
  const fixed = await ref.get();
  await showTenant(a, fixed);
  if (check.status === "ok" && period < nairobiDate(now).slice(0, 7)) {
    const rate = await rateOf(a, r.get("propertyId"));
    if (rate) await billReading(a, await a.get(), fixed, rate, now);
  }
  return { status: check.status, reason: check.reason, units: check.consumptionM3 };
}

/** What the meter showed last before the end of a day, and next after it: monthly readings, move-ins and move-outs. */
async function meterRange(a: DocumentReference, unitId: string, day: string, except?: { leaseId: string; kind: "in" | "out" }) {
  const [q, tenancies] = await Promise.all([a.collection("meterReadings").where("unitId", "==", unitId).get(), waterTenancies(a, unitId)]);
  const known = (leaseId: string, kind: "in" | "out", m3: number | null, on: string | null) =>
    (m3 !== null && on && !(except?.leaseId === leaseId && except.kind === kind) ? [{ m3, day: on }] : []);
  const good = [
    ...q.docs.filter((d) => d.get("status") === "ok" || d.get("status") === "baseline")
      .map((d) => ({ m3: wholeUnits(d.get("readingM3")), day: dayOf(d.get("readAt"), `${d.get("period")}-28`) })),
    ...tenancies.flatMap((t) => [...known(t.leaseId, "in", t.inM3, t.start), ...known(t.leaseId, "out", t.outM3, t.end)]),
  ].sort((x, y) => x.day.localeCompare(y.day) || x.m3 - y.m3);
  const recent = q.docs.filter((d) => d.get("status") === "ok" && dayOf(d.get("readAt"), `${d.get("period")}-28`) <= day)
    .sort((x, y) => String(y.get("period")).localeCompare(x.get("period"))).slice(0, 4)
    .map((d) => d.get("consumptionM3")).filter((c): c is number => typeof c === "number");
  return { last: good.filter((g) => g.day <= day).at(-1) ?? null, next: good.find((g) => g.day > day) ?? null, recent };
}

/** Far more water than usual at a change of tenant: saved only once whoever typed it says the number is right. */
export class SureOfReading extends ReadingError {}

/**
 * Checks a move-in or move-out reading before it is saved. It is billed at once, so a number far
 * too high (the red digits typed too) needs `sure`.
 */
export async function checkHandover(
  db: Firestore, agencyId: string, unitId: string, readingM3: unknown, day: string, own?: { leaseId: string; kind: "in" | "out" }, sure = false,
): Promise<number> {
  const m3 = typeof readingM3 === "number" ? wholeUnits(readingM3) : Number.NaN;
  if (!Number.isFinite(m3) || m3 < 0 || m3 > 10_000_000) throw new ReadingError("Type the number on the water meter");
  const { last, next, recent } = await meterRange(db.collection("agencies").doc(agencyId), unitId, day, own);
  if (last && m3 < last.m3) throw new ReadingError(`The meter was already at ${last.m3} on ${longDay(last.day)}. Check the number`);
  if (next && m3 > next.m3) throw new ReadingError(`The meter was only at ${next.m3} on ${longDay(next.day)}. Check the number`);
  if (last && !sure && m3 - last.m3 > mostUnits(recent).most) {
    throw new SureOfReading(`${unitsText(m3 - last.m3)} since ${longDay(last.day)} is a lot. Check the number, and leave out the red ones`);
  }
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

/** For the move-out and move-in pop-ups: what the meter showed last, so the units and the amount are seen before saving. */
export async function lastMeter(db: Firestore, agencyId: string, unitId: string, day: string) {
  const a = db.collection("agencies").doc(agencyId);
  const unit = await a.collection("units").doc(unitId).get();
  const [rate, { last, recent }] = await Promise.all([rateOf(a, unit.get("propertyId")), meterRange(a, unitId, day)]);
  return { rateCents: rate, last, recent, outDue: !!unit.get("meterDue.out") };
}

/** units/{u}.meterAt: the meter when a tenant last moved in or out, so the caretaker's next reading counts from there. */
export async function noteMeterAt(db: Firestore, agencyId: string, unitId: string): Promise<void> {
  const a = db.collection("agencies").doc(agencyId);
  const today = nairobiDate(new Date());
  const last = handovers(await waterTenancies(a, unitId)).filter((h) => h.day <= today).at(-1);
  if (last) await a.collection("units").doc(unitId).update({ meterAt: { m3: last.m3, day: last.day, at: last.at } });
}

/** The new tenant sees the number they start from as soon as they move in. */
export async function showStart(db: Firestore, agencyId: string, leaseId: string): Promise<void> {
  const a = db.collection("agencies").doc(agencyId);
  const lease = await a.collection("leases").doc(leaseId).get();
  const m3 = lease.get("waterIn.readingM3");
  if (typeof m3 !== "number" || lease.get("status") !== "active") return;
  const unit = await a.collection("units").doc(lease.get("unitId")).get();
  const rate = await rateOf(a, unit.get("propertyId"));
  const seen = lease.get("waterUse");
  if (!rate || (seen && seen.start !== true)) return;
  await lease.ref.update({
    waterUse: {
      period: String(lease.get("startDate")).slice(0, 7), to: wholeUnits(m3), rateCents: rate, readAt: lease.get("startDate"),
      from: null, units: null, amountCents: null, billed: false, start: true,
    },
  });
}

/**
 * A number typed after the unit's first monthly reading: that reading had nothing to count from
 * and billed nothing. Now it does. Its bill goes out at once when its bill day has passed.
 */
export async function billFirstReading(db: Firestore, agencyId: string, unitId: string, now = new Date()): Promise<number> {
  const a = db.collection("agencies").doc(agencyId);
  const q = await a.collection("meterReadings").where("unitId", "==", unitId).get();
  const first = q.docs.filter((d) => d.get("status") === "ok" || d.get("status") === "baseline")
    .sort((x, y) => String(x.get("period")).localeCompare(y.get("period")))[0];
  if (first?.get("status") !== "baseline") return 0;
  const { prev } = await earlierReadings(a, first);
  const used = prev ? wholeUnits(first.get("readingM3")) - prev.m3 : -1;
  if (!prev || used < 0) return 0;
  await first.ref.update({ status: "ok", reason: null, previousM3: prev.m3, consumptionM3: used, ...startOf(prev), processedAt: now.toISOString() });
  const r = await first.ref.get();
  await showTenant(a, r);
  const rate = await rateOf(a, r.get("propertyId"));
  if (!rate || r.get("period") >= nairobiDate(now).slice(0, 7)) return 0;
  return (await billReading(a, await a.get(), r, rate, now)).cents;
}

/**
 * Office or caretaker: the meter at a move-in or move-out, entered afterwards. Bills that were
 * waiting for it go out. A move-out number typed wrong can be put right until later water is
 * billed: the last bill made from it is cancelled and made again.
 */
export async function recordHandover(
  db: Firestore, agencyId: string, leaseId: string, kind: "in" | "out", readingM3: unknown, by: string, now = new Date(), sure = false,
): Promise<{ billedCents: number; cancelledCents: number }> {
  const a = db.collection("agencies").doc(agencyId);
  const lease = await a.collection("leases").doc(leaseId).get();
  if (!lease.exists) throw new ReadingError("No such tenancy");
  if (kind === "out" && lease.get("status") !== "ended") throw new ReadingError("This tenant has not moved out yet");
  const { stands } = await lastBills(a, leaseId);
  if (stands && kind === "in") throw new ReadingError("This tenant's last water bill is already made");
  const unitId = lease.get("unitId") as string;
  const day = (kind === "in" ? lease.get("startDate") : lease.get("endedAt")) ?? nairobiDate(now);
  const m3 = await checkHandover(db, agencyId, unitId, readingM3, day, { leaseId, kind }, sure);
  const after = await a.collection("meterReadings").where("unitId", "==", unitId).get();
  const billed = after.docs.some((d) => {
    if (!d.get("billedInvoiceId") && !d.get("emptyWater")) return false;
    const on = dayOf(d.get("readAt"), `${d.get("period")}-28`);
    return on > day || (on === day && wholeUnits(d.get("readingM3")) > m3);
  });
  if (billed) throw new ReadingError("Water after this day is already billed, so this number can no longer change");
  const typed = lease.get(`${kind === "in" ? "waterIn" : "waterOut"}.readingM3`) as number | undefined;
  if (stands && typed !== undefined && wholeUnits(typed) === m3) return { billedCents: 0, cancelledCents: 0 };
  if (stands) await cancelInvoice(db, agencyId, stands.id, `Meter at move-out was ${m3}, not ${typed ?? "the number"} typed first`, by);
  await lease.ref.update({ [kind === "in" ? "waterIn" : "waterOut"]: { readingM3: m3, readAt: now.toISOString(), by } });
  const unit = a.collection("units").doc(unitId);
  if ((await unit.get()).get(`meterDue.${kind}.leaseId`) === leaseId) await unit.update({ [`meterDue.${kind}`]: FieldValue.delete() });
  if (kind === "in") await showStart(db, agencyId, leaseId);
  await noteMeterAt(db, agencyId, unitId);
  let cents = await billFinalWater(db, agencyId, leaseId, now);
  cents += await billFirstReading(db, agencyId, unitId, now);
  const agency = await a.get();
  const held = await a.collection("meterReadings").where("unitId", "==", unitId).where("billingHold", "==", "tenant_changed").get();
  for (const r of held.docs) {
    const rate = await rateOf(a, r.get("propertyId"));
    if (rate) cents += (await billReading(a, agency, r, rate, now)).cents;
  }
  return { billedCents: cents, cancelledCents: stands ? (stands.get("totalCents") as number) : 0 };
}
