/**
 * Mock data only: puts a few realistic M-Pesa payments in the demo's Unmatched
 * inbox, made from the demo's own (invented) tenants, so the matching screen has
 * something to show: a mistyped account, a first name with masked phone digits,
 * one payment for two shops, and one that belongs to nobody. Each is created
 * once; a payment staff already matched or set aside is left alone.
 *   node lib/tools/import-pilot/src/demo-inbox.js demo|template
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
  const db = getFirestore();
  const a = db.collection("agencies").doc(agencyId);
  const [units, tenants, landlords] = await Promise.all([a.collection("units").get(), a.collection("tenants").get(), a.collection("landlords").get()]);
  const paybill = new Map(landlords.docs.map((l) => [l.id, String(l.get("paybill.shortcode") ?? l.get("paybill") ?? "")]));
  const let_ = units.docs.filter((u) => u.get("currentLeaseId") && u.get("tenantName")).sort((x, y) => x.id.localeCompare(y.id));
  const first = (u: FirebaseFirestore.QueryDocumentSnapshot) => String(u.get("tenantName")).split(" ")[0];
  const firstCount = new Map<string, number>();
  for (const u of let_) firstCount.set(first(u), (firstCount.get(first(u)) ?? 0) + 1);
  const unique = let_.filter((u) => firstCount.get(first(u)) === 1 && !String(u.get("tenantName")).includes("(demo)"));
  const shops = let_.filter((u) => String(u.get("tenantName")).includes("(demo)"));
  const lease = async (u: FirebaseFirestore.QueryDocumentSnapshot) => (await a.collection("leases").doc(u.get("currentLeaseId")).get()).data() ?? {};
  const phoneOf = async (u: FirebaseFirestore.QueryDocumentSnapshot) => {
    const l = await lease(u);
    const tdoc = tenants.docs.find((x) => x.id === l.tenantId);
    return String((tdoc?.get("phones") as string[] | undefined)?.[0] ?? "");
  };
  const daysAgo = (d: number) => new Date(Date.now() - d * 86_400_000).toISOString();
  const rent = (u: FirebaseFirestore.QueryDocumentSnapshot) => (u.get("baseRentCents") as number) ?? 0;
  const items: { id: string; data: Record<string, unknown> }[] = [];
  const base = (u: FirebaseFirestore.QueryDocumentSnapshot) => ({
    landlordId: u.get("landlordId"), source: `M-Pesa paybill ${paybill.get(u.get("landlordId")) ?? ""}`.trim(),
    status: "open", flags: ["unknown_account"],
  });

  // 1. Account mistyped (a zero typed as the letter O): strong match.
  const typo = unique.find((u) => /0/.test(u.id));
  if (typo) items.push({ id: "TLQ4B7K2PA", data: { ...base(typo), nameAsWritten: String(typo.get("tenantName")).toUpperCase(),
    accountAsTyped: typo.id.replace("-", " ").replace("0", "O"), amountCents: rent(typo), receipts: ["TLQ4B7K2PA"], phoneLast3: null,
    paidAt: daysAgo(1), createdAt: daysAgo(1) } });
  // 2. First name only and the last three phone digits (M-Pesa masking), account "rent".
  const masked = unique.find((u) => u !== typo && u.id.startsWith("JF")) ?? unique.find((u) => u !== typo);
  if (masked) items.push({ id: "TLR8D3M5QB", data: { ...base(masked), nameAsWritten: first(masked).toUpperCase(),
    accountAsTyped: "rent", amountCents: rent(masked), receipts: ["TLR8D3M5QB"], phoneLast3: (await phoneOf(masked)).slice(-3) || null,
    paidAt: daysAgo(3), createdAt: daysAgo(3) } });
  // 3. One trader pays for two shops in one go: split it.
  const [s1, s2] = shops;
  if (s1 && s2) items.push({ id: "TLS2F6N8RC", data: { ...base(s1), nameAsWritten: String(s1.get("tenantName")).replace(/\s*\(demo\)/, "").toUpperCase(),
    accountAsTyped: `${s1.id.split("-")[0]} ${s1.id.split("-")[1]} ${s2.id.split("-")[1]}`, amountCents: rent(s1) + rent(s2),
    receipts: ["TLS2F6N8RC"], phoneLast3: null, paidAt: daysAgo(2), createdAt: daysAgo(2) } });
  // 4. Nobody's: not a tenant, odd amount. Set it aside (refund) or match by hand.
  const any = let_[0];
  if (any) items.push({ id: "TLT5H9P3SD", data: { ...base(any), nameAsWritten: "JOHN MWANGI", accountAsTyped: "WATER BILL",
    amountCents: 2_350_00, receipts: ["TLT5H9P3SD"], phoneLast3: "418", paidAt: daysAgo(6), createdAt: daysAgo(6) } });

  let made = 0;
  for (const it of items) {
    try { await a.collection("reconciliationInbox").doc(it.id).create(it.data); made++; }
    catch (e) { if ((e as { code?: number }).code !== 6) throw e; }
  }
  console.log(`  demo unmatched payments (${agencyId}): ${made} added`);
}
main().catch((e) => { console.error(e); process.exit(1); });
