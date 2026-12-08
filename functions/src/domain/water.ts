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
