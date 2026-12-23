// One-time: gives bills posted before ledger entries carried a due date theirs, and refreshes balances.
// Safe to re-run (bills that have a date are skipped); amounts are never changed.
//   GCLOUD_PROJECT=<p> node lib/.../backfill-due-dates.js [--dry-run]
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { backfillDueDates } from "../../../functions/src/ledger/post";

async function main() {
  const dry = process.argv.includes("--dry-run");
  if (!dry && !process.env.FIRESTORE_EMULATOR_HOST && process.env.ALLOW_PRODUCTION !== "yes") {
    throw new Error("Set FIRESTORE_EMULATOR_HOST, or ALLOW_PRODUCTION=yes for a live project.");
  }
  initializeApp({ projectId: process.env.GCLOUD_PROJECT });
  const db = getFirestore();
  for (const agency of (await db.collection("agencies").get()).docs) {
    const leases = (await agency.ref.collection("leases").get()).docs;
    let entries = 0, changed = 0, off = 0;
    for (let i = 0; i < leases.length; i += 20) {
      for (const [n, r] of (await Promise.all(leases.slice(i, i + 20).map((l) => backfillDueDates(db, agency.id, l.id, dry)))).entries()) {
        entries += r.fixed;
        if (r.fixed) changed++;
        if (r.before && r.before.totalCents !== r.balance.totalCents) { off++; console.log(`  ${agency.id}/${leases[i + n].id}: balance would differ`); }
      }
    }
    console.log(`${agency.id}: ${entries} bill lines dated on ${changed} of ${leases.length} tenancies${dry ? " (dry run)" : ""}${off ? `, ${off} balances differ` : ""}`);
  }
}
main().catch((e) => { console.error(e); process.exit(1); });
