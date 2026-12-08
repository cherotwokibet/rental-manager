/**
 * Emulator only: create dev logins with the custom claims Firestore rules expect.
 *   FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 \
 *     node lib/tools/import-pilot/src/dev-user.js [agencyId]
 * Always: admin@{agency}.test. With FIRESTORE_EMULATOR_HOST also a caretaker for the
 * first landlord's buildings and a tenant for one occupied unit. Password: pilot-dev-only.
 */
import { initializeApp } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";
import { getFirestore } from "firebase-admin/firestore";

async function main() {
  if (!process.env.FIREBASE_AUTH_EMULATOR_HOST) throw new Error("emulator only: set FIREBASE_AUTH_EMULATOR_HOST");
  const agencyId = process.argv[2] ?? "pilot";
  initializeApp({ projectId: process.env.GCLOUD_PROJECT ?? "demo-rental-manager" });
  const auth = getAuth();
  const login = async (email: string, displayName: string, claims: object) => {
    const user = await auth.getUserByEmail(email).catch(() => auth.createUser({ email, password: "pilot-dev-only", displayName }));
    await auth.setCustomUserClaims(user.uid, { agencyId, ...claims });
    console.log(`dev login: ${email} / pilot-dev-only`);
  };
  await login(`admin@${agencyId}.test`, "Agency admin (dev)", { role: "admin" });
  if (!process.env.FIRESTORE_EMULATOR_HOST) return;

  const a = getFirestore().collection("agencies").doc(agencyId);
  const landlord = (await a.collection("landlords").orderBy("name").limit(1).get()).docs[0];
  if (!landlord) return;
  // Demo only: a made-up address (example.com is reserved) so statement emails work at once.
  if (agencyId === "demo" && !landlord.get("email")) await landlord.ref.update({ email: "landlord@example.com", emailStatements: false });
  const props = await a.collection("properties").where("landlordId", "==", landlord.id).get();
  await login(`caretaker@${agencyId}.test`, "Caretaker (dev)", { role: "caretaker", propertyIds: props.docs.map((d) => d.id) });
  const unit = (await a.collection("units").where("landlordId", "==", landlord.id).where("status", "==", "occupied").orderBy("code").limit(1).get()).docs[0];
  if (unit) {
    await login(`tenant@${agencyId}.test`, unit.get("tenantName") ?? "Tenant (dev)",
      { role: "tenant", leaseId: unit.get("currentLeaseId"), unitId: unit.id });
    console.log(`  tenant is in unit ${unit.id}`);
  }
}
main().catch((e) => { console.error(e); process.exit(1); });
