// Unit status changes (notice, move-out, repair) and what a vacant unit's public
// listing may contain. Pure logic, no Firestore.
import type { Cents, UnitStatus, UnitUse } from "./types";

/** Allowed changes. Move-in (vacant -> occupied) happens when a lease starts, not here. */
const NEXT: Record<UnitStatus, UnitStatus[]> = {
  occupied: ["notice", "vacant"],
  notice: ["occupied", "vacant"], // withdraw the notice, or move out
  vacant: ["repair", "not_rented"],
  repair: ["vacant", "not_rented"],
  not_rented: ["vacant", "repair"],
  archived: [], // back into use only through restoreUnit
};

export function canChange(from: UnitStatus, to: UnitStatus): boolean {
  return NEXT[from]?.includes(to) ?? false;
}

export const isMoveOut = (from: UnitStatus, to: UnitStatus) => (from === "occupied" || from === "notice") && to === "vacant";

/** A unit can be advertised when it is empty and lettable, or a tenant has given notice. */
export const listable = (s: UnitStatus) => s === "vacant" || s === "notice";

/** Statuses that end an advertisement automatically. */
export const endsListing = (s: UnitStatus) => !listable(s);

/** Whole days between an ISO date and `asOf`, never negative. null when unknown. */
export function daysVacant(vacantSince: string | null | undefined, asOf: Date): number | null {
  if (!vacantSince) return null;
  const d = Math.floor((asOf.getTime() - new Date(vacantSince).getTime()) / 86_400_000);
  return Math.max(d, 0);
}

/** Rent not earned while empty, pro rata by 30-day months, in whole shillings. */
export function rentLostCents(baseRentCents: Cents, days: number | null): Cents {
  if (!days) return 0;
  return Math.round((baseRentCents * days) / 3000) * 100;
}

export interface UnitForListing {
  code: string; label: string; propertyName: string; floor: string | null; use: UnitUse;
  baseRentCents: Cents; status: UnitStatus; moveOutDate?: string | null;
}

export interface Listing {
  unitId: string;
  title: string;
  propertyName: string;
  floor: string | null;
  use: UnitUse;
  rentCents: Cents;
  /** ISO date the unit can be moved into: now if vacant, the move-out date if under notice. */
  availableFrom: string;
  description: string;
}

/**
 * What goes to the agency's listing app. Built from an allow-list of unit fields so
 * no tenant data (names, phones, balances) can leak into a public listing.
 */
export function toListing(u: UnitForListing, today: string, extra?: { description?: string }): Listing {
  const kind = u.use === "commercial" ? "Shop / office" : "Rental unit";
  return {
    unitId: u.code,
    title: `${kind} ${u.label} at ${u.propertyName}`,
    propertyName: u.propertyName,
    floor: u.floor,
    use: u.use,
    rentCents: u.baseRentCents,
    availableFrom: u.status === "notice" && u.moveOutDate ? u.moveOutDate : today,
    description: (extra?.description ?? "").slice(0, 1000),
  };
}
