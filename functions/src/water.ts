// Meter readings (written by caretakers, offline-capable) and water bills.
import { DocumentReference, DocumentSnapshot, FieldValue, Firestore } from "firebase-admin/firestore";
import { randomUUID } from "node:crypto";
import { checkReading, emptyWater, meterParts, MeterSwap, mostUnits, onNewMeter, ReadingCheck, runningM3, splitWater, unitsText, waterChargeCents, waterLine, WaterShare, WaterTenancy, wholeUnits } from "./domain/water";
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
  await ref.update({ ...(await judge(a, r, r.get("readingM3"), false)), processedAt: new Date().toISOString() });
  await showTenant(a, await ref.get());
}

/**
 * A reading checked against what came before it. `confirmed`: the same number was read twice, so
 * a lot of water is taken as used; a number that is lower than the last one is still held.
 */
async function judge(a: DocumentReference, r: DocumentSnapshot, readingM3: number, confirmed: boolean) {
  const { prev, recent, change, swaps } = await earlierReadings(a, r);
  const run = runningM3(wholeUnits(readingM3), readDay(r), swaps);
  let check = checkReading(run, prev?.run ?? null, recent);
  if (check.status === "check" && confirmed) {
    check = (check.consumptionM3 ?? 0) < 0
      ? { ...check, reason: "Still lower than the last reading: was the meter replaced? The office types that on the unit, under More, Water meter replaced" }
      : { ...check, status: "ok", reason: null };
  }
  // Worked out on the running scale; kept as the number the meter showed.
  return { ...belowChange(check, run, change), previousM3: prev?.m3 ?? null, ...startOf(prev) };
}

/** A water meter that was replaced, as kept on units/{u}.meterSwaps, oldest first. `oldRead` false: the old one could not be read. */
export interface UnitSwap extends MeterSwap { id: string; oldRead: boolean; at: string; by: string }
const swapsOf = (unit: DocumentSnapshot): UnitSwap[] =>
  [...((unit.get("meterSwaps") as UnitSwap[] | undefined) ?? [])].sort((x, y) => x.day.localeCompare(y.day));
const unitSwaps = async (a: DocumentReference, unitId: string) => swapsOf(await a.collection("units").doc(unitId).get());
const readDay = (r: DocumentSnapshot) => dayOf(r.get("readAt"), `${r.get("period")}-28`);

/**
 * The unit's last good reading and its recent use. A reading still held for checking is passed
 * over: the next good one then covers both months, instead of being compared with a mistake.
 * A unit with no monthly reading yet starts from the meter as read when a tenant last moved in or
 * out, so a new tenant's first weeks of water are billed too.
 */
async function earlierReadings(a: DocumentReference, r: DocumentSnapshot): Promise<{ prev: MeterStart | null; recent: number[]; change: Handover | null; swaps: UnitSwap[] }> {
  const q = await a.collection("meterReadings")
    .where("unitId", "==", r.get("unitId")).where("period", "<", r.get("period"))
    .orderBy("period", "desc").limit(8).get();
  const good = q.docs.filter((d) => d.get("status") !== "check").slice(0, 4);
  const recent = good.map((d) => d.get("consumptionM3")).filter((c): c is number => typeof c === "number");
  const swaps = await unitSwaps(a, r.get("unitId"));
  const readOn = readDay(r);
  const readAt = String(r.get("readAt") ?? "");
  // On the day itself, only a number typed before this one was read comes before it.
  const moves = handovers(await waterTenancies(a, r.get("unitId"), swaps)).filter((h) => h.day < readOn || (h.day === readOn && h.at <= readAt));
  const replaced = swaps.filter((s) => onNewMeter(wholeUnits(r.get("readingM3")), readOn, s)).map((s) => swapPoint(s, swaps));
  // Nothing this reading may be below: the number at the last change of tenant or of meter.
  const change = [...moves, ...replaced].sort((x, y) => x.run - y.run).at(-1) ?? null;
  if (good[0]) {
    const m3 = wholeUnits(good[0].get("readingM3"));
    return { prev: { m3, run: runningM3(m3, readDay(good[0]), swaps), period: good[0].get("period"), day: null }, recent, change, swaps };
  }
  // From the move-out before the last move-in, so water used while the unit was empty is seen too.
  const last = moves.at(-1), before = moves.at(-2);
  // A unit with no number at all before its new meter counts from where that one started.
  const start = (last?.kind === "in" && before?.kind === "out" ? before : last) ?? replaced[0];
  return { prev: start ? { m3: start.m3, run: start.run, day: start.day, period: null } : null, recent, change, swaps };
}

/**
 * Lower than the meter when the tenant or the meter changed: a typing mistake, though it may still
 * be above the last monthly reading. Asked about at once; otherwise the bill would wait with nobody told why.
 */
function belowChange(check: ReadingCheck, run: number, change: Handover | null): ReadingCheck {
  if (!change || check.status === "check" || run >= change.run) return check;
  return {
    ...check, status: "check",
    reason: change.kind === "swap" ? `Lower than the new meter started from (${change.m3} on ${longDay(change.day)})`
      : `Lower than the meter when a tenant moved ${change.kind} (${change.m3} on ${longDay(change.day)})`,
  };
}

/** Where a reading counts from: the last monthly reading (period), or the meter at a move-in or move-out (day). */
interface MeterStart { m3: number; run: number; period: string | null; day: string | null }
const startOf = (prev: MeterStart | null) => ({ previousPeriod: prev?.period ?? null, previousDay: prev?.day ?? null });

/** The meter when a tenant moved in or out, or when it was replaced. `m3`: as it showed; `run`: on the running scale; `at`: when it was typed. */
interface Handover { m3: number; run: number; day: string; at: string; kind: "in" | "out" | "swap" }
/** inM3 and outM3 are on the running scale; inShown and outShown are what the meter showed. */
type TypedTenancy = WaterTenancy & { inAt: string; outAt: string; inShown: number | null; outShown: number | null };

/** The new meter's first number, as a point the next readings start from. */
const swapPoint = (s: UnitSwap, swaps: UnitSwap[]): Handover => {
  const before = swaps.filter((x) => x.day < s.day);
  return { m3: s.newM3, run: before.reduce((n, x) => n + x.oldM3 - x.newM3, s.oldM3), day: s.day, at: s.at, kind: "swap" };
};

/** The meter as read at each move-in and move-out, oldest first. */
const handovers = (tenancies: TypedTenancy[]): Handover[] =>
  tenancies.flatMap((t) => [
    ...(t.inM3 !== null && t.start ? [{ m3: t.inShown!, run: t.inM3, day: t.start, at: t.inAt, kind: "in" as const }] : []),
    ...(t.outM3 !== null && t.end ? [{ m3: t.outShown!, run: t.outM3, day: t.end, at: t.outAt, kind: "out" as const }] : []),
  ]).sort((x, y) => x.day.localeCompare(y.day) || x.run - y.run || (x.kind === "out" ? -1 : 1));

/** Who used the water of a checked reading, on the running scale (shares null: the tenant changed and nobody read the meter). */
async function sharesOf(a: DocumentReference, r: DocumentSnapshot): Promise<{ shares: WaterShare[] | null; from: number; to: number; swaps: UnitSwap[] }> {
  const swaps = await unitSwaps(a, r.get("unitId"));
  const period = r.get("period") as string;
  const before = r.get("previousPeriod") as string | null;
  const prev = before ? await a.collection("meterReadings").doc(`${r.get("unitId")}_${before}`).get() : null;
  const on = r.get("previousDay") ?? dayOf(prev?.get("readAt"), `${before ?? period}-28`), day = readDay(r);
  const from = runningM3(wholeUnits(r.get("previousM3")), on, swaps), to = runningM3(wholeUnits(r.get("readingM3")), day, swaps);
  return { shares: splitWater({ m3: from, day: on }, { m3: to, day }, await waterTenancies(a, r.get("unitId"), swaps)), from, to, swaps };
}

/**
 * Puts the reading on the current tenant's lease (leases/{l}.waterUse), so they see the units and
 * the amount the same day instead of when the bill comes. Tenants cannot read meterReadings: a
 * unit's readings include other tenants'.
 */
async function showTenant(a: DocumentReference, r: DocumentSnapshot, billed = false): Promise<void> {
  const [rate, unit] = await Promise.all([rateOf(a, r.get("propertyId")), a.collection("units").doc(r.get("unitId")).get()]);
  const leaseId = unit.get("currentLeaseId") as string | null | undefined;
  if (!rate || !leaseId) return;
  const lease = await a.collection("leases").doc(leaseId).get();
  const period = r.get("period") as string;
  if (!lease.exists || (lease.get("waterUse.period") ?? "") > period) return;
  if (r.get("status") === "check") {
    // Shown before, and now in doubt: the units come back once the number is settled.
    if (lease.get("waterUse.period") === period && lease.get("waterUse.start") !== true) await lease.ref.update({ waterUse: FieldValue.delete() });
    return;
  }
  const to = wholeUnits(r.get("readingM3"));
  const seen = { period, to, rateCents: rate, readAt: r.get("readAt") ?? null, billed };
  if (r.get("status") === "baseline") {
    await lease.ref.update({ waterUse: { ...seen, from: null, units: null, amountCents: null } });
    return;
  }
  const { shares, swaps } = await sharesOf(a, r);
  if (!shares) return;
  const mine = shares.find((s) => s.leaseId === leaseId);
  await lease.ref.update({
    waterUse: { ...seen, ...(mine ? endsOf(mine, swaps) : { from: to }), to, units: mine?.usedM3 ?? 0, amountCents: waterChargeCents(mine?.usedM3 ?? 0, rate) },
  });
}

const dayOf = (iso: string | undefined, fallback: string) => {
  const d = new Date(iso ?? "");
  return Number.isNaN(d.getTime()) ? fallback : nairobiDate(d);
};

/** What the meter showed at each end of someone's water, and each meter's numbers when it was replaced in between. */
function endsOf(s: { fromM3: number; toM3: number }, swaps: MeterSwap[]) {
  const parts = meterParts(s.fromM3, s.toM3, swaps);
  return { from: parts[0].from, to: parts[parts.length - 1].to, ...(parts.length > 1 ? { parts } : {}) };
}

/** Every tenancy the unit has had, with the meter readings taken when it changed hands. */
async function waterTenancies(a: DocumentReference, unitId: string, swaps: MeterSwap[]): Promise<TypedTenancy[]> {
  const q = await a.collection("leases").where("unitId", "==", unitId).get();
  const run = (m3: number | null, day: string | null) => (m3 === null ? null : runningM3(m3, day ?? "", swaps));
  return q.docs.map((l) => {
    const start = l.get("startDate") ?? "", end = l.get("status") === "ended" ? l.get("endedAt") ?? "" : null;
    const inShown = whole(l.get("waterIn.readingM3")), outShown = whole(l.get("waterOut.readingM3"));
    return {
      leaseId: l.id, start, end, inM3: run(inShown, start), outM3: run(outShown, end), inShown, outShown,
      inAt: l.get("waterIn.readAt") ?? "", outAt: l.get("waterOut.readAt") ?? "",
    };
  });
}
const whole = (n: unknown) => (typeof n === "number" ? wholeUnits(n) : null);

/** Every version of one water bill: the one that stands, and any the office cancelled to correct a number. */
async function billsOf(a: DocumentReference, leaseId: string, base: string) {
  const all = (await a.collection("invoices").where("leaseId", "==", leaseId).get()).docs.filter((d) => d.id === base || d.id.startsWith(`${base}-`));
  const stands = all.find((d) => d.get("cancelled") !== true) ?? null;
  return { stands, nextId: all.length ? `${base}-${all.length + 1}` : base, corrects: all.length ? (all.length === 1 ? base : `${base}-${all.length}`) : null };
}
const lastBills = (a: DocumentReference, leaseId: string) => billsOf(a, leaseId, `${leaseId}-water-final`);

/** One tenancy's water bill. The last bill of a tenancy that is over is made once, whoever makes it first. */
async function postWater(
  a: DocumentReference, agency: DocumentSnapshot, unit: DocumentSnapshot, share: WaterShare, swaps: MeterSwap[], rate: number, period: string, now: Date,
): Promise<{ id: string; cents: number; posted: boolean }> {
  const lease = await a.collection("leases").doc(share.leaseId).get();
  const landlordId = (lease.get("landlordId") ?? unit.get("landlordId")) as string;
  const landlord = await a.collection("landlords").doc(landlordId).get();
  const amount = waterChargeCents(share.usedM3, rate);
  const base = share.final ? `${share.leaseId}-water-final` : `${share.leaseId}-${period}-water`;
  const bills = await billsOf(a, share.leaseId, base);
  if (bills.stands) return { id: bills.stands.id, cents: amount, posted: false };
  const water = { units: share.usedM3, ...endsOf(share, swaps), rateCents: rate };
  const [y, m] = period.split("-").map(Number);
  const next = new Date(Date.UTC(y, m, 1)).toISOString().slice(0, 7);
  const dueDay = String(termsFromDocs(agency, landlord.exists ? landlord : null).dueDay).padStart(2, "0");
  const inv: Invoice = {
    id: bills.nextId, ...(bills.corrects ? { corrects: bills.corrects } : {}),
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
  const { shares, from, to, swaps } = await sharesOf(a, r);
  if (!shares) {
    await r.ref.update({ billingHold: "tenant_changed" });
    return { result: "held", cents: 0 };
  }
  const made = [];
  for (const s of shares) made.push(await postWater(a, agency, unit, s, swaps, rate, period, now));
  // Used while the unit stood empty: no tenant's bill, shown to the landlord on the month's statement.
  const unlet = emptyWater(from, to, shares);
  const empty = { units: unlet.units, parts: unlet.parts.flatMap((p) => meterParts(p.from, p.to, swaps)) };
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
 * reading below the last one stays held even when confirmed: the meter was replaced, and the
 * office types its numbers (replaceMeter). Last month's reading is billed at once, its bill day has passed.
 */
export async function readAgain(
  db: Firestore, agencyId: string, who: { uid: string; role?: string; propertyIds?: string[] },
  unitId: string, period: string, typed: unknown, now = new Date(),
): Promise<{ status: string; reason: string | null; units: number | null }> {
  const a = db.collection("agencies").doc(agencyId);
  const m3 = typedNumber(typed);
  const ref = a.collection("meterReadings").doc(`${unitId}_${period}`);
  const r = await ref.get();
  if (!r.exists) throw new ReadingError("There is no reading to correct for this month");
  if (who.role === "caretaker" && !coversBuilding(who.propertyIds, r.get("propertyId"))) throw new ReadingError("This unit is not in your buildings");
  if (r.get("billedInvoiceId") || r.get("emptyWater")) throw new ReadingError("This water is already billed. Ask the office");
  const held = r.get("status") === "check";
  const later = await a.collection("meterReadings").where("unitId", "==", unitId).where("period", ">", period).orderBy("period", "desc").limit(1).get();
  if (!later.empty) throw new ReadingError("A later month has been read since; it covers this one");
  const same = held && m3 === wholeUnits(r.get("readingM3"));
  const check = await judge(a, r, m3, same);
  await ref.update({
    ...check, readingM3: m3, readAt: now.toISOString(), processedAt: now.toISOString(),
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

/** A number the unit's meter is known to have shown. */
interface MeterPoint { m3: number; run: number; day: string; kind: "reading" | "in" | "out"; leaseId?: string }

/** Every number known for a unit's meter, oldest first: good monthly readings, move-ins and move-outs. */
async function meterPoints(a: DocumentReference, unitId: string, swaps: MeterSwap[]) {
  const [q, tenancies] = await Promise.all([a.collection("meterReadings").where("unitId", "==", unitId).get(), waterTenancies(a, unitId, swaps)]);
  const points: MeterPoint[] = [
    ...q.docs.filter((d) => d.get("status") === "ok" || d.get("status") === "baseline").map((d) => {
      const m3 = wholeUnits(d.get("readingM3")), day = readDay(d);
      return { m3, run: runningM3(m3, day, swaps), day, kind: "reading" as const };
    }),
    ...tenancies.flatMap((t) => [
      ...(t.inShown !== null && t.start ? [{ m3: t.inShown, run: t.inM3!, day: t.start, kind: "in" as const, leaseId: t.leaseId }] : []),
      ...(t.outShown !== null && t.end ? [{ m3: t.outShown, run: t.outM3!, day: t.end, kind: "out" as const, leaseId: t.leaseId }] : []),
    ]),
  ].sort((x, y) => x.day.localeCompare(y.day) || x.run - y.run);
  return { points, readings: q.docs };
}

/** Units used in the last few months up to a day, newest first. */
const recentUse = (readings: DocumentSnapshot[], day: string): number[] =>
  readings.filter((d) => d.get("status") === "ok" && readDay(d) <= day)
    .sort((x, y) => String(y.get("period")).localeCompare(x.get("period"))).slice(0, 4)
    .map((d) => d.get("consumptionM3")).filter((c): c is number => typeof c === "number");

type Numbered = Pick<MeterPoint, "m3" | "run" | "day">;

/**
 * What the meter showed last before the end of a day, and next after it. A unit with no number
 * before its new meter counts from where that one started. `wrong`: a replacement being corrected,
 * left out of `swaps`; numbers read on its new meter say nothing about the old one.
 */
async function meterRange(a: DocumentReference, unitId: string, day: string, swaps: UnitSwap[], except?: { leaseId: string; kind: "in" | "out" }, wrong?: UnitSwap) {
  const { points, readings } = await meterPoints(a, unitId, swaps);
  const good = points.filter((p) => !(except && p.leaseId === except.leaseId && p.kind === except.kind) && !(wrong && onNewMeter(p.m3, p.day, wrong)));
  const first = swaps.filter((s) => s.day <= day).map((s) => swapPoint(s, swaps))[0] ?? null;
  const last: Numbered | null = good.filter((g) => g.day <= day).at(-1) ?? first;
  return { last, next: good.find((g) => g.day > day) ?? null, recent: recentUse(readings, day) };
}

const typedNumber = (typed: unknown, what = "Type the number on the water meter"): number => {
  const m3 = typeof typed === "number" ? wholeUnits(typed) : Number.NaN;
  if (!Number.isFinite(m3) || m3 < 0 || m3 > 10_000_000) throw new ReadingError(what);
  return m3;
};

/** Far more water than usual at a change of tenant: saved only once whoever typed it says the number is right. */
export class SureOfReading extends ReadingError {}

/**
 * Checks a move-in or move-out reading before it is saved. It is billed at once, so a number far
 * too high (the red digits typed too) needs `sure`.
 */
export async function checkHandover(
  db: Firestore, agencyId: string, unitId: string, readingM3: unknown, day: string, own?: { leaseId: string; kind: "in" | "out" }, sure = false,
): Promise<number> {
  const m3 = typedNumber(readingM3);
  const a = db.collection("agencies").doc(agencyId);
  const swaps = await unitSwaps(a, unitId);
  const { last, next, recent } = await meterRange(a, unitId, day, swaps, own);
  const run = runningM3(m3, day, swaps);
  // A replaced meter: not under the new one's first number after it, nor over the old one's last number before it.
  for (const s of swaps) {
    const at = swapPoint(s, swaps);
    if (onNewMeter(m3, day, s) ? run < at.run : run > at.run) {
      throw new ReadingError(onNewMeter(m3, day, s) ? `The new meter started from ${s.newM3} on ${longDay(s.day)}. Check the number`
        : `The old meter was only at ${s.oldM3} when it was replaced on ${longDay(s.day)}. Check the number`);
    }
  }
  if (last && run < last.run) throw new ReadingError(`The meter was already at ${last.m3} on ${longDay(last.day)}. Check the number`);
  if (next && run > next.run) throw new ReadingError(`The meter was only at ${next.m3} on ${longDay(next.day)}. Check the number`);
  if (last && !sure && run - last.run > mostUnits(recent).most) {
    throw new SureOfReading(`${unitsText(run - last.run)} since ${longDay(last.day)} is a lot. Check the number, and leave out the red ones`);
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
  const swaps = swapsOf(unit);
  const { last } = await meterRange(a, unit.id, day, swaps, { leaseId, kind: "out" });
  if (!rate || !last) return 0;
  const share = splitWater({ m3: last.run, day: last.day }, { m3: runningM3(wholeUnits(m3), day, swaps), day }, (await waterTenancies(a, unit.id, swaps)).filter((t) => t.start <= day && t.leaseId !== unit.get("currentLeaseId")))
    ?.find((s) => s.leaseId === leaseId);
  if (!share) return 0;
  const r = await postWater(a, await a.get(), unit, { ...share, final: true }, swaps, rate, day.slice(0, 7), now);
  return r.posted ? r.cents : 0;
}

/**
 * For the pop-ups that ask for a meter number: what the meter showed last, so the units and the
 * amount are seen before saving. When the meter was replaced since, `last` is where the new one
 * started and `swap.units` what the old one had still counted. `withoutSwap`: as if that
 * replacement had not been typed, to correct it.
 */
export async function lastMeter(db: Firestore, agencyId: string, unitId: string, day: string, withoutSwap?: string) {
  const a = db.collection("agencies").doc(agencyId);
  const unit = await a.collection("units").doc(unitId).get();
  const all = swapsOf(unit), swaps = all.filter((s) => s.id !== withoutSwap);
  const [rate, { last, recent }] = await Promise.all([rateOf(a, unit.get("propertyId")), meterRange(a, unitId, day, swaps, undefined, all.find((s) => s.id === withoutSwap))]);
  const s = swaps.filter((x) => x.day <= day && last && !onNewMeter(last.m3, last.day, x)).at(-1);
  const from = s && last ? { last: { m3: s.newM3, day: s.day }, swap: { units: swapPoint(s, swaps).run - last.run, sinceM3: last.m3, sinceDay: last.day } } : null;
  return { rateCents: rate, last: last && { m3: last.m3, day: last.day }, ...from, recent, outDue: !!unit.get("meterDue.out") };
}

/**
 * units/{u}.meterAt: the meter when the tenant or the meter itself last changed, so the caretaker's
 * next reading counts from there. `carried`: units the old meter had counted since its last known number.
 */
export async function noteMeterAt(db: Firestore, agencyId: string, unitId: string): Promise<void> {
  const a = db.collection("agencies").doc(agencyId);
  const today = nairobiDate(new Date());
  const ref = a.collection("units").doc(unitId);
  const swaps = await unitSwaps(a, unitId);
  const move = handovers(await waterTenancies(a, unitId, swaps)).filter((h) => h.day <= today).at(-1);
  const swap = swaps.at(-1);
  if (swap && !(move && onNewMeter(move.m3, move.day, swap))) {
    const at = swapPoint(swap, swaps);
    const { points } = await meterPoints(a, unitId, swaps);
    const before = points.filter((p) => !onNewMeter(p.m3, p.day, swap)).at(-1);
    // Read on the new meter that same day: that reading is the one to count from.
    const readSince = points.some((p) => p.day === swap.day && onNewMeter(p.m3, p.day, swap));
    await ref.update({ meterAt: { m3: at.m3, day: at.day, at: readSince ? "" : at.at, swap: true, carried: before ? at.run - before.run : 0 } });
  } else await ref.update({ meterAt: move ? { m3: move.m3, day: move.day, at: move.at } : FieldValue.delete() });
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
  const { prev, swaps } = await earlierReadings(a, first);
  const used = prev ? runningM3(wholeUnits(first.get("readingM3")), readDay(first), swaps) - prev.run : -1;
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
  const swaps = await unitSwaps(a, unitId);
  const billed = after.docs.some((d) => {
    if (!isBilled(d)) return false;
    const on = readDay(d);
    return on > day || (on === day && runningM3(wholeUnits(d.get("readingM3")), on, swaps) > runningM3(m3, day, swaps));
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

const isBilled = (r: DocumentSnapshot) => !!r.get("billedInvoiceId") || !!r.get("emptyWater");

export interface MeterReplaced {
  /** Units the old meter had counted since its last known number; they go on the tenant's next water bill. */
  oldUnits: number;
  /** Water that was waiting for this and is billed now, and bills taken back to correct them. */
  billedCents: number;
  cancelledCents: number;
  /** Readings that still look wrong with the new meter counted in. */
  stillHeld: { period: string; readingM3: number; reason: string }[];
}

/**
 * Office: the unit's water meter was replaced. The next bill adds the units on the old meter, up to
 * its last number, to those on the new one from where it started. Readings held because the new
 * meter is lower are checked again, and billed at once when their bill day has passed.
 *
 * `replaces`: corrects (or, with no `swap`, takes off) the last replacement typed. Water already
 * billed from the wrong numbers is cancelled and billed again.
 */
export async function replaceMeter(
  db: Firestore, agencyId: string, unitId: string, by: string,
  input: { swap: { day: string; /** null: the old meter could not be read. */ oldM3: unknown; newM3: unknown } | null; replaces?: string; sure?: boolean }, now = new Date(),
): Promise<MeterReplaced> {
  const a = db.collection("agencies").doc(agencyId);
  const ref = a.collection("units").doc(unitId);
  const unit = await ref.get();
  if (!unit.exists) throw new ReadingError("No such unit");
  const was = swapsOf(unit);
  const wrong = input.replaces ? was.at(-1) : undefined;
  if (input.replaces && wrong?.id !== input.replaces) throw new ReadingError("Only the last replacement can be corrected. Close this and open it again");
  if (!input.swap && !wrong) throw new ReadingError("Type the numbers of the old and the new meter");
  const kept = was.filter((s) => s !== wrong);
  const { points, readings } = await meterPoints(a, unitId, kept);
  let swap: UnitSwap | null = null, oldUnits = 0;
  if (input.swap) {
    const { day } = input.swap;
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || Number.isNaN(Date.parse(day))) throw new ReadingError("Choose the day the meter was replaced");
    if (day > nairobiDate(now)) throw new ReadingError("The day the meter was replaced cannot be in the future");
    const earlier = kept.at(-1);
    if (earlier && earlier.day >= day) throw new ReadingError(`This meter was already replaced on ${longDay(earlier.day)}. Choose a later day`);
    const newM3 = typedNumber(input.swap.newM3, "Type the first number on the new meter");
    const oldRead = input.swap.oldM3 !== null && input.swap.oldM3 !== undefined;
    const typed = oldRead ? typedNumber(input.swap.oldM3, "Type the last number on the old meter") : null;
    // Without the old meter's last number, numbers from the day itself are taken as the old meter's,
    // unless they were already known to be the new one's.
    const isAfter = (p: Numbered) => (typed === null ? p.day > day || (!!wrong && onNewMeter(p.m3, p.day, wrong)) : onNewMeter(p.m3, p.day, { day, oldM3: typed, newM3 }));
    const start = earlier ? swapPoint(earlier, kept) : null;
    const last: Numbered | null = points.filter((p) => !isAfter(p)).at(-1) ?? start;
    const shown = last && start && last.run < start.run ? start : last;
    const oldM3 = typed ?? shown?.m3 ?? newM3;
    const run = runningM3(oldM3, day, kept);
    if (shown && run < shown.run) throw new ReadingError(`The old meter was already at ${shown.m3} on ${longDay(shown.day)}. Check its last number`);
    oldUnits = last ? run - last.run : 0;
    if (oldUnits > mostUnits(recentUse(readings, day)).most && !input.sure) {
      throw new SureOfReading(`${unitsText(oldUnits)} on the old meter since ${longDay(last!.day)} is a lot. Check its last number, and leave out the red ones`);
    }
    const under = points.find((p) => p.kind !== "reading" && isAfter(p) && p.m3 < newM3);
    if (under) throw new ReadingError(`The meter was at ${under.m3} when a tenant moved ${under.kind} on ${longDay(under.day)}, lower than the new meter's first number. Check the number and the day`);
    swap = { id: randomUUID().slice(0, 8), day, oldM3, newM3, oldRead, at: now.toISOString(), by };
    if (wrong && wrong.day === day && wrong.oldM3 === oldM3 && wrong.newM3 === newM3 && wrong.oldRead === oldRead) return { oldUnits, billedCents: 0, cancelledCents: 0, stillHeld: [] };
  }
  const touched = [wrong, swap].filter((s): s is UnitSwap => !!s);
  const since = (m3: number, day: string) => touched.some((s) => onNewMeter(m3, day, s));
  const moved = points.filter((p) => p.kind !== "reading" && since(p.m3, p.day));
  for (const p of moved) {
    if (p.kind === "out" && (await lastBills(a, p.leaseId!)).stands) throw new ReadingError(`A tenant's last water bill was made on ${longDay(p.day)}, after this day, so it can no longer change`);
  }
  if (!swap && moved.length) throw new ReadingError("A tenant has moved in or out since, by the new meter. Correct the numbers instead of removing them");
  const affected = readings.filter((r) => r.get("status") && since(wholeUnits(r.get("readingM3")), readDay(r)))
    .sort((x, y) => String(x.get("period")).localeCompare(y.get("period")));
  if (!wrong && affected.some(isBilled)) {
    throw new ReadingError("Water after this day is already billed. Choose the day the meter was really replaced, after the last billed reading");
  }
  if (affected.some((r) => r.get("emptyWater"))) throw new ReadingError("Water after this day is already on the landlord's statement as used while the unit was empty, so this can no longer change");

  const next = [...kept, ...(swap ? [swap] : [])];
  await db.runTransaction(async (tx) => {
    const fresh = swapsOf(await tx.get(ref));
    if (fresh.map((s) => s.id).join() !== was.map((s) => s.id).join()) throw new ReadingError("Someone else has just changed this meter. Close this and open it again");
    tx.update(ref, { meterSwaps: next });
  });

  const out: MeterReplaced = { oldUnits, billedCents: 0, cancelledCents: 0, stillHeld: [] };
  const agency = await a.get(), rate = await rateOf(a, unit.get("propertyId"));
  for (const r of affected) {
    // Someone has already looked twice at a number that was confirmed, or billed.
    const checked = await judge(a, r, r.get("readingM3"), r.get("readAgain.confirmed") === true || isBilled(r));
    if (isBilled(r)) {
      if (checked.status === "ok" && checked.consumptionM3 === r.get("consumptionM3")) continue;
      for (const id of (r.get("billedInvoiceIds") as string[] | undefined) ?? [r.get("billedInvoiceId")]) {
        const inv = await a.collection("invoices").doc(id).get();
        if (!inv.exists || inv.get("cancelled") === true || id.includes("-water-final")) continue;
        await cancelInvoice(db, agencyId, id, "Numbers of a replaced water meter corrected", by);
        out.cancelledCents += inv.get("totalCents") as number;
      }
    }
    await r.ref.update({ ...checked, billedInvoiceId: null, billedInvoiceIds: null, billedCents: null, processedAt: now.toISOString() });
    const fixed = await r.ref.get();
    await showTenant(a, fixed);
    if (checked.status === "check") out.stillHeld.push({ period: r.get("period"), readingM3: wholeUnits(r.get("readingM3")), reason: checked.reason ?? "" });
    else if (rate && r.get("period") < nairobiDate(now).slice(0, 7)) out.billedCents += (await billReading(a, agency, fixed, rate, now)).cents;
  }
  await noteMeterAt(db, agencyId, unitId);
  return out;
}
