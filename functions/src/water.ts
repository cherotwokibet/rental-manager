// Meter readings (written by caretakers, offline-capable) and water bills.
import type { Firestore } from "firebase-admin/firestore";
import { checkReading, waterChargeCents } from "./domain/water";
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

/**
 * Bills water for one month's checked readings, in buildings billed by meter
 * (properties/{p}.waterRateCents set). One invoice per lease per month, id
 * {leaseId}-{period}-water, so re-running never bills twice.
 */
export async function billWater(db: Firestore, agencyId: string, period: string, now = new Date()) {
  const a = db.collection("agencies").doc(agencyId);
  const agency = await a.get();
  const landlords = new Map((await a.collection("landlords").get()).docs.map((d) => [d.id, d]));
  const dueDayOf = (landlordId: string) => String(termsFromDocs(agency, landlords.get(landlordId) ?? null).dueDay).padStart(2, "0");
  const readings = await a.collection("meterReadings").where("period", "==", period).where("status", "==", "ok").get();
  const rates = new Map<string, number | null>();
  let billed = 0, skipped = 0;
  for (const r of readings.docs) {
    const propertyId = r.get("propertyId");
    if (!rates.has(propertyId)) rates.set(propertyId, (await a.collection("properties").doc(propertyId).get()).get("waterRateCents") ?? null);
    const rate = rates.get(propertyId);
    const unit = await a.collection("units").doc(r.get("unitId")).get();
    const leaseId = unit.get("currentLeaseId");
    const used = r.get("consumptionM3") as number;
    if (!rate || !leaseId || !used) { skipped++; continue; }
    const amount = waterChargeCents(used, rate);
    const [y, m] = period.split("-").map(Number);
    const next = new Date(Date.UTC(y, m, 1)).toISOString().slice(0, 7);
    const inv: Invoice = {
      id: `${leaseId}-${period}-water`, leaseId, unitId: unit.id, landlordId: unit.get("landlordId"), period,
      lines: [{ account: "water", amountCents: amount, description: `Water ${period}: ${used} m³ at KES ${rate / 100}/m³` }],
      totalCents: amount, issuedAt: now.toISOString(), dueDate: `${next}-${dueDayOf(unit.get("landlordId"))}`, source: "scheduler",
    };
    try {
      await postInvoice(db, agencyId, inv);
      await r.ref.update({ billedInvoiceId: inv.id, billedCents: amount });
      billed++;
    } catch (e) { if (!(e instanceof AlreadyPosted)) throw e; }
  }
  return { billed, skipped, readings: readings.size };
}
