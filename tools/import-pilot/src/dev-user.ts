/**
 * Emulator only: create a staff login with the custom claims Firestore rules expect.
 *   FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 node lib/tools/import-pilot/src/dev-user.js [agencyId]
 */
import { initializeApp } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";

async function main() {
  if (!process.env.FIREBASE_AUTH_EMULATOR_HOST) throw new Error("emulator only: set FIREBASE_AUTH_EMULATOR_HOST");
  const agencyId = process.argv[2] ?? "pilot";
  initializeApp({ projectId: process.env.GCLOUD_PROJECT ?? "demo-rental-manager" });
  const auth = getAuth();
  const email = `admin@${agencyId}.test`;
  const user = await auth.getUserByEmail(email).catch(() =>
    auth.createUser({ email, password: "pilot-dev-only", displayName: "Agency admin (dev)" }));
  await auth.setCustomUserClaims(user.uid, { agencyId, role: "admin" });
  console.log(`dev login: ${email} / pilot-dev-only`);
}
main().catch((e) => { console.error(e); process.exit(1); });
