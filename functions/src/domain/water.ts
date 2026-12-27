// Water from meter readings. Pure logic, no Firestore.
// People see "units", as on a Kenyan water bill: 1 unit = 1 m3 = 1,000 litres, the black numbers
// on the meter. (Field names keep M3.) Only whole units count; the litres left over fall into the
// next reading, so nothing is lost or billed twice.
import { formatKes } from "./ledger";
import { monthName } from "./statementEmail";
import type { Cents } from "./types";

/** "1 unit", "8 units". */
export const unitsText = (n: number) => `${n.toLocaleString("en-KE")} unit${n === 1 ? "" : "s"}`;

/** The black numbers of a reading: whole units. */
export const wholeUnits = (reading: number) => Math.floor(reading);

/** More than this in one go, with no history to compare with, is asked about before it is billed. */
export const MOST_UNITS_UNASKED = 100;

/** The meter at each end of some water. More than one part: the meter was replaced in between. */
export interface MeterPart { from: number; to: number }

/** "meter 120 to 128", or "old meter 120 to 130, new meter 0 to 5" when it was replaced in between. */
export function meterText(w: { from: number; to: number; parts?: MeterPart[] }): string {
  const parts = w.parts ?? [];
  if (parts.length < 2) return `meter ${w.from} to ${w.to}`;
  return parts.map((p, i) => `${i < parts.length - 1 ? "old" : "new"} meter ${p.from} to ${p.to}`).join(", ");
}

/** The line on the bill, SMS and statement: "Water November 2026: 8 units at KES 150 each (meter 120 to 128)". */
export function waterLine(period: string, w: { units: number; from: number; to: number; rateCents: Cents; parts?: MeterPart[] }, final = false): string {
  return `Water ${monthName(period)}: ${unitsText(w.units)} at ${formatKes(w.rateCents)} each (${meterText(w)}${final ? ", up to moving out" : ""})`;
}

/** A water meter taken out: its last number, and the number the new one started from. */
export interface MeterSwap { day: string; oldM3: number; newM3: number }

/**
 * Was this number read on the new meter? By the day; on the day itself, the nearer of the two
 * numbers says which meter it was.
 */
export const onNewMeter = (m3: number, day: string, s: MeterSwap): boolean =>
  day > s.day || (day === s.day && (m3 > s.oldM3 || (m3 >= s.newM3 && m3 - s.newM3 < s.oldM3 - m3)));

/**
 * The number the meter would show had it never been replaced. All water is worked out on this
 * scale, so units on the old and the new meter simply add up; people only see the real numbers
 * (meterParts). `swaps`: oldest first.
 */
export const runningM3 = (m3: number, day: string, swaps: MeterSwap[]): number =>
  swaps.reduce((n, s) => (onNewMeter(m3, day, s) ? n + s.oldM3 - s.newM3 : n), m3);

/** Two running numbers as the real numbers on each meter: one part, or one for each meter used. */
export function meterParts(from: number, to: number, swaps: MeterSwap[]): MeterPart[] {
  const parts: MeterPart[] = [];
  let ahead = 0, at = from;
  for (const s of swaps) {
    const end = s.oldM3 + ahead;
    if (end >= to) break;
    if (end > at) {
      parts.push({ from: at - ahead, to: s.oldM3 });
      at = end;
    }
    ahead += s.oldM3 - s.newM3;
  }
  return [...parts, { from: at - ahead, to: to - ahead }];
}

/**
 * What a water line says besides its month, for statements that already show the month.
 * Bills made before "units" said "Water 2026-10: 12 m\u00b3 at KES 150/m\u00b3"; those read the same way now.
 */
export function waterDetail(description: string): string {
  return description
    .replace(/^Water (?:\d{4}-\d{2}|[A-Z][a-z]+ \d{4})(?:: |$)/, "")
    .replace(/([\d.,]+) m\u00b3/g, (_, n: string) => `${n} unit${n === "1" ? "" : "s"}`)
    .replace(/\/m\u00b3/g, " each");
}

export type ReadingStatus = "baseline" | "ok" | "check";

export interface ReadingCheck {
  previousM3: number | null;
  consumptionM3: number | null;
  status: ReadingStatus;
  reason: string | null;
}

/** The most units that pass without asking: three times the unit's usual use, once it has one. */
export function mostUnits(recentConsumption: number[]): { most: number; usual: number | null } {
  const used = recentConsumption.filter((c) => c > 0);
  if (used.length < 2) return { most: MOST_UNITS_UNASKED, usual: null };
  const usual = used.reduce((s, c) => s + c, 0) / used.length;
  return { most: Math.max(usual * 3, usual + 10), usual };
}

/**
 * Compares a reading with the unit's last one. The first reading is a baseline
 * (nothing to bill). A lower reading, or one far above the unit's usual use,
 * is held for the office to check instead of being billed.
 */
export function checkReading(reading: number, previous: number | null, recentConsumption: number[] = []): ReadingCheck {
  const readingM3 = wholeUnits(reading);
  const previousM3 = previous == null ? null : wholeUnits(previous);
  if (previousM3 == null) return { previousM3: null, consumptionM3: null, status: "baseline", reason: "First reading for this unit" };
  const used = readingM3 - previousM3;
  if (used < 0) return { previousM3, consumptionM3: used, status: "check", reason: "Lower than the last reading (meter replaced, or a typing mistake?)" };
  const { most, usual } = mostUnits(recentConsumption);
  if (used > most) {
    return {
      previousM3, consumptionM3: used, status: "check",
      reason: usual === null ? `${unitsText(used)} used is a lot (were the red numbers typed too?)` : `${unitsText(used)} used, over 3 times the usual ${Math.round(usual)} here (leak?)`,
    };
  }
  return { previousM3, consumptionM3: used, status: "ok", reason: null };
}

/** The price per unit is set per building; result in cents, rounded to the shilling. */
export function waterChargeCents(consumptionM3: number, rateCentsPerM3: Cents): Cents {
  return Math.round((consumptionM3 * rateCentsPerM3) / 100) * 100;
}

/** A tenancy of the unit, with the meter as read when it began and ended (null: not read). Days are YYYY-MM-DD. */
export interface WaterTenancy {
  leaseId: string;
  start: string;
  end: string | null;
  inM3: number | null;
  outM3: number | null;
}

export interface WaterShare { leaseId: string; usedM3: number; /** The meter at each end of their part. */ fromM3: number; toM3: number; /** The tenancy was over by the reading: its last water bill. */ final: boolean }

/** Out one day and in by the next: the unit never stood empty, so one meter reading serves both. */
export const straightAfter = (left: string, came: string) => Date.parse(came) - Date.parse(left) <= 86_400_000;

/**
 * Who used the water between two meter readings. With one tenant all along it is theirs. When
 * the tenant changed, each pays up to and from the meter reading taken at the change; water used
 * while the unit stood empty is the landlord's (see emptyWater). Returns null when a change has
 * no reading: the bill then waits for the number instead of going to the wrong person. One of
 * the two numbers is enough only when the next tenant came straight after.
 */
export function splitWater(
  prev: { m3: number; day: string }, now: { m3: number; day: string }, tenancies: WaterTenancy[],
): WaterShare[] | null {
  const all = [...tenancies].sort((a, b) => a.start.localeCompare(b.start));
  const here = all.filter((t) => t.start <= now.day
    && !(t.end !== null && (t.end < prev.day || (t.end === prev.day && (t.outM3 === null || t.outM3 <= prev.m3)))));
  const out: WaterShare[] = [];
  let reached = prev.m3;
  for (const [i, t] of here.entries()) {
    const before = here[i - 1], after = here[i + 1];
    const from = before ? t.inM3 ?? (before.end !== null && straightAfter(before.end, t.start) ? before.outM3 : null)
      : t.start < prev.day ? prev.m3
      : t.inM3 !== null ? Math.max(t.inM3, prev.m3)
      : straightAfter(prev.day, t.start) ? prev.m3 : null;
    const left = t.outM3 ?? (after && t.end !== null && straightAfter(t.end, after.start) ? after.inM3 : null);
    // On the day of the reading itself, the meter says which came first.
    const over = !!after || (t.end !== null && (t.end < now.day || (t.end === now.day && left !== null && left <= now.m3)));
    const to = over ? left : now.m3;
    if (from === null || to === null || from < reached || to < from || to > now.m3) return null;
    reached = to;
    if (to > from) out.push({ leaseId: t.leaseId, usedM3: to - from, fromM3: from, toM3: to, final: over });
  }
  return out;
}

export interface EmptyWater { units: number; /** The meter at each end of every empty stretch. */ parts: { from: number; to: number }[] }

/** What no tenant used between two readings: the unit stood empty, so it is the landlord's. */
export function emptyWater(prevM3: number, nowM3: number, shares: WaterShare[]): EmptyWater {
  const parts: EmptyWater["parts"] = [];
  let reached = prevM3;
  for (const s of [...shares].sort((x, y) => x.fromM3 - y.fromM3)) {
    if (s.fromM3 > reached) parts.push({ from: reached, to: s.fromM3 });
    reached = Math.max(reached, s.toM3);
  }
  if (nowM3 > reached) parts.push({ from: reached, to: nowM3 });
  return { units: parts.reduce((n, p) => n + p.to - p.from, 0), parts };
}
