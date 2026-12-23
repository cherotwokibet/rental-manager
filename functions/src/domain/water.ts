// Water from meter readings. Pure logic, no Firestore.
import type { Cents } from "./types";

export type ReadingStatus = "baseline" | "ok" | "check";

export interface ReadingCheck {
  previousM3: number | null;
  consumptionM3: number | null;
  status: ReadingStatus;
  reason: string | null;
}

/**
 * Compares a reading with the unit's last one. The first reading is a baseline
 * (nothing to bill). A lower reading, or one far above the unit's usual use,
 * is held for the office to check instead of being billed.
 */
export function checkReading(readingM3: number, previousM3: number | null, recentConsumption: number[] = []): ReadingCheck {
  if (previousM3 == null) return { previousM3: null, consumptionM3: null, status: "baseline", reason: "First reading for this unit" };
  const used = round3(readingM3 - previousM3);
  if (used < 0) return { previousM3, consumptionM3: used, status: "check", reason: "Lower than the last reading (meter changed, or a typing mistake?)" };
  const usual = recentConsumption.filter((c) => c > 0);
  if (usual.length >= 2) {
    const avg = usual.reduce((s, c) => s + c, 0) / usual.length;
    if (used > Math.max(avg * 3, avg + 10)) {
      return { previousM3, consumptionM3: used, status: "check", reason: `${used} m³ is over 3 times this unit's usual ${round3(avg)} m³ (leak?)` };
    }
  }
  return { previousM3, consumptionM3: used, status: "ok", reason: null };
}

/** KES per m³ is set per building; result in cents, rounded to the shilling. */
export function waterChargeCents(consumptionM3: number, rateCentsPerM3: Cents): Cents {
  return Math.round((consumptionM3 * rateCentsPerM3) / 100) * 100;
}

const round3 = (n: number) => Math.round(n * 1000) / 1000;

/** A tenancy of the unit, with the meter as read when it began and ended (null: not read). Days are YYYY-MM-DD. */
export interface WaterTenancy {
  leaseId: string;
  start: string;
  end: string | null;
  inM3: number | null;
  outM3: number | null;
}

export interface WaterShare { leaseId: string; usedM3: number; /** The tenancy was over by the reading: its last water bill. */ final: boolean }

/**
 * Who used the water between two meter readings. With one tenant all along it is theirs. When
 * the tenant changed, each pays up to and from the meter reading taken at the change; water used
 * while the unit stood empty is nobody's. Returns null when a change has no reading: the bill
 * then waits for the office instead of going to the wrong person.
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
    const from = before ? t.inM3 ?? before.outM3 : t.inM3 !== null && t.start >= prev.day ? Math.max(t.inM3, prev.m3) : prev.m3;
    const left = t.outM3 ?? after?.inM3 ?? null;
    // On the day of the reading itself, the meter says which came first.
    const over = !!after || (t.end !== null && (t.end < now.day || (t.end === now.day && left !== null && left <= now.m3)));
    const to = over ? left : now.m3;
    if (from === null || to === null || from < reached || to < from || to > now.m3) return null;
    reached = to;
    if (to > from) out.push({ leaseId: t.leaseId, usedM3: round3(to - from), final: over });
  }
  return out;
}
