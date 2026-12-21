/**
 * Mock data only: gives two in three demo tenants a made-up email address
 * (example.com is reserved and never delivers) so emailed invoices show in the
 * demo, while the rest show "no email". Leaves any tenant that has an email field alone.
 *   node lib/tools/import-pilot/src/demo-emails.js demo|template
 */
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";

async function main() {
  const agencyId = process.argv[2] ?? "";
  if (!["demo", "template"].includes(agencyId)) throw new Error("Only for the mock agencies 'demo' and 'template'");
  if (!process.env.FIRESTORE_EMULATOR_HOST && process.env.ALLOW_PRODUCTION !== "yes") {
    throw new Error("Set FIRESTORE_EMULATOR_HOST, or ALLOW_PRODUCTION=yes for a mock-data demo project.");
  }
  initializeApp({ projectId: process.env.GCLOUD_PROJECT ?? "demo-rental-manager" });
  const tenants = await getFirestore().collection(`agencies/${agencyId}/tenants`).get();
  let n = 0, set = 0;
  // One person, one email: two demo tenants with the same name get different addresses.
  const used = new Set(tenants.docs.map((t) => t.get("email")).filter(Boolean));
  for (const t of tenants.docs.sort((a, b) => a.id.localeCompare(b.id))) {
    if (t.get("email") !== undefined) continue;
    const slug = String(t.get("name") ?? "tenant").toLowerCase().replace(/[^a-z]+/g, ".").replace(/^\.|\.$/g, "") || "tenant";
    let email = `${slug}@example.com`;
    for (let i = 2; used.has(email); i++) email = `${slug}.${i}@example.com`;
    const none = n++ % 3 === 2;
    if (!none) used.add(email);
    await t.ref.update({ email: none ? null : email });
    set++;
  }
  console.log(`  demo tenant emails (${agencyId}): ${set} set`);
}
main().catch((e) => { console.error(e); process.exit(1); });
