/**
 * Create dev logins with the custom claims Firestore rules expect. Emulator by default;
 * a hosted demo project (mock data only) needs ALLOW_PRODUCTION=yes on purpose.
 *   FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 \
 *     node lib/tools/import-pilot/src/dev-user.js [agencyId]
 * Always: admin@{agency}.test. With FIRESTORE_EMULATOR_HOST also a caretaker for the
 * first landlord's buildings and a tenant for one occupied unit. Password: pilot-dev-only.
 */
import { initializeApp } from "firebase-admin/app";
import { getAuth } from "firebase-admin/auth";
import { getFirestore } from "firebase-admin/firestore";

async function main() {
  const hosted = process.env.ALLOW_PRODUCTION === "yes";
  if (!process.env.FIREBASE_AUTH_EMULATOR_HOST && !hosted) {
    throw new Error("Refusing to create logins on a real project. Set FIREBASE_AUTH_EMULATOR_HOST, or ALLOW_PRODUCTION=yes for a mock-data demo project.");
  }
  const agencyId = process.argv[2] ?? "pilot";
  initializeApp({ projectId: process.env.GCLOUD_PROJECT ?? "demo-rental-manager" });
  const auth = getAuth();
  const login = async (email: string, displayName: string, claims: object) => {
    const user = await auth.getUserByEmail(email).catch(() => auth.createUser({ email, password: "pilot-dev-only", displayName }));
    await auth.setCustomUserClaims(user.uid, { agencyId, ...claims });
    console.log(`dev login: ${email} / pilot-dev-only`);
    return user.uid;
  };
  await login(`admin@${agencyId}.test`, "Agency admin (dev)", { role: "admin" });
  // The owner (root admin): office admin who also makes personal demo passes. Their own email,
  // given as OWNER_EMAIL (never committed); made without a password, they set it from a reset link.
  const ownerEmail = process.env.OWNER_EMAIL?.trim().toLowerCase();
  if (ownerEmail) {
    const auth2 = getAuth();
    const owner = await auth2.getUserByEmail(ownerEmail).catch(() => auth2.createUser({ email: ownerEmail, displayName: "Owner" }));
    await auth2.setCustomUserClaims(owner.uid, { agencyId, role: "admin", owner: true, passOwner: true });
    console.log(`owner: ${ownerEmail} (admin, demo passes)`);
    if (!owner.passwordHash && !owner.providerData.some((p) => p.providerId === "password")) {
      console.log(`  set a password here: ${await auth2.generatePasswordResetLink(ownerEmail)}`);
    }
  }
  if (!process.env.FIRESTORE_EMULATOR_HOST && !hosted) return;

  const a = getFirestore().collection("agencies").doc(agencyId);
  const landlord = (await a.collection("landlords").orderBy("name").limit(1).get()).docs[0];
  if (!landlord) return;
  // Demo only: a made-up address (example.com is reserved) so statement emails work at once.
  if (agencyId === "demo" && !landlord.get("email")) await landlord.ref.update({ email: "landlord@example.com", emailStatements: false });
  const props = await a.collection("properties").where("landlordId", "==", landlord.id).get();
  const propertyIds = props.docs.map((d) => d.id);
  const caretakerUid = await login(`caretaker@${agencyId}.test`, "Caretaker (dev)", { role: "caretaker", propertyIds });
  // A member record, as an invite makes, so the caretaker is told about notices in their buildings.
  // The phone is made up (mock SMS only) and not on the login, so it can't clash with a tenant's.
  await a.collection("members").doc(caretakerUid).set(
    { name: "Caretaker (dev)", email: `caretaker@${agencyId}.test`, phone: "+254700000009", role: "caretaker", propertyIds },
    { merge: true },
  );
  // Sorted here rather than in the query, so a real project needs no extra index.
  const occupied = (await a.collection("units").where("landlordId", "==", landlord.id).where("status", "==", "occupied").get()).docs;
  const unit = occupied.sort((x, y) => String(x.get("code")).localeCompare(String(y.get("code"))))[0];
  if (unit) {
    await login(`tenant@${agencyId}.test`, unit.get("tenantName") ?? "Tenant (dev)",
      { role: "tenant", leaseId: unit.get("currentLeaseId"), unitId: unit.id });
    console.log(`  tenant is in unit ${unit.id}`);
  }
}
main().catch((e) => { console.error(e); process.exit(1); });
