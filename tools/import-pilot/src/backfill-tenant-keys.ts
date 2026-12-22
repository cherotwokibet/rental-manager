/**
 * Once, after the "one person, one tenant record" change: gives older tenant
 * records the idKey field (ID number without spaces/dashes, upper case) and a
 * lower-case email, so the duplicate checks find them. Changes nothing else and
 * can be run again. Lists details that more than one current tenant shares, for
 * the office to sort out (the month-end checks list them too).
 *   node lib/tools/import-pilot/src/backfill-tenant-keys.js [agencyId]
 */
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { idKey, sharedDetails } from "../../../functions/src/domain/tenantIdentity";

async function main() {
  if (!process.env.FIRESTORE_EMULATOR_HOST && process.env.ALLOW_PRODUCTION !== "yes") {
    throw new Error("Set FIRESTORE_EMULATOR_HOST, or ALLOW_PRODUCTION=yes for a real project.");
  }
  initializeApp({ projectId: process.env.GCLOUD_PROJECT ?? "demo-rental-manager" });
  const db = getFirestore();
  const only = process.argv[2];
  const agencies = only ? [db.collection("agencies").doc(only)] : (await db.collection("agencies").listDocuments());
  for (const a of agencies) {
    const [tenants, leases] = await Promise.all([a.collection("tenants").get(), a.collection("leases").where("status", "==", "active").get()]);
    let changed = 0;
    for (const t of tenants.docs) {
      const update: Record<string, unknown> = {};
      const key = idKey(t.get("idNumber"));
      if ((t.get("idKey") ?? null) !== key) update.idKey = key;
      const email = t.get("email");
      if (typeof email === "string" && email !== email.trim().toLowerCase()) update.email = email.trim().toLowerCase() || null;
      if (Object.keys(update).length) { await t.ref.update(update); changed++; }
    }
    const units = new Map<string, string[]>();
    for (const l of leases.docs) units.set(l.get("tenantId"), [...(units.get(l.get("tenantId")) ?? []), l.get("unitId")]);
    const shared = sharedDetails(tenants.docs.filter((t) => !t.get("mergedInto")).map((t) => ({
      tenantId: t.id, name: t.get("name") ?? "Tenant", units: units.get(t.id) ?? [],
      phones: t.get("phones") ?? [], email: t.get("email") ?? null, idNumber: t.get("idNumber") ?? null,
    })));
    console.log(`  ${a.id}: ${tenants.size} tenant records, ${changed} updated, ${shared.length} shared details`);
    for (const s of shared.slice(0, 20)) console.log(`    ${s.field} ${s.value}: ${s.tenants.map((t) => `${t.name} (${t.units.join(", ")})`).join(" / ")}`);
  }
}
main().catch((e) => { console.error(e); process.exit(1); });
