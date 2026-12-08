/**
 * Demo of M-Pesa paybill matching on the local emulators, with the mock Daraja
 * standing in for Safaricom. Emulator only: refuses to run otherwise.
 *
 *   firebase emulators:start --only firestore,auth,functions,storage --project demo-rental-manager
 *   (load the mock dataset or the pilot import, see README), then:
 *   FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 npm run demo -- [agencyId]
 *
 * Gives every landlord without one a mock paybill, registers the mock URLs and
 * sends payments through the real darajaValidation / darajaConfirmation
 * functions: full and part payments typed in different ways, a repeated
 * callback, an unknown account, a vacant unit and another landlord's unit.
 */
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { darajaClient } from "../../../functions/src/mpesa/daraja";
import { mockDaraja } from "./mock-daraja";

if (!process.env.FIRESTORE_EMULATOR_HOST) { console.error("Emulator only: set FIRESTORE_EMULATOR_HOST"); process.exit(2); }
const PROJECT = process.env.GCLOUD_PROJECT ?? "demo-rental-manager";
const FUNCTIONS = process.env.FUNCTIONS_URL ?? `http://127.0.0.1:5001/${PROJECT}/africa-south1`;
const TOKEN = process.env.DARAJA_CALLBACK_TOKEN ?? "local-dev-token"; // functions/.secret.local
const PORT = Number(process.env.MOCK_PORT ?? 8089);
initializeApp({ projectId: PROJECT });
const db = getFirestore();
const kes = (cents: number | undefined) => `KES ${((cents ?? 0) / 100).toLocaleString("en-KE")}`;

/** How tenants really type unit codes: "SC-101" -> "sc 101" / "SC101". */
const typos = (code: string) => [code.toLowerCase().replace("-", " "), code.replace("-", ""), ` ${code} `];

async function main() {
  const agencyId = process.argv[2] ?? (await db.collection("agencies").limit(1).get()).docs[0]?.id;
  if (!agencyId) throw new Error("No agency in the emulator: load the mock dataset or the pilot import first");
  const A = db.collection("agencies").doc(agencyId);

  const landlords = (await A.collection("landlords").get()).docs;
  if (landlords.length === 0) throw new Error(`Agency ${agencyId} has no landlords`);
  const shortcodes = new Map<string, string>();
  for (const [i, l] of landlords.entries()) {
    let sc = l.get("paybill.shortcode") as string | undefined;
    if (!sc) { sc = String(600100 + i * 100); await l.ref.set({ paybill: { shortcode: sc, mock: true } }, { merge: true }); }
    shortcodes.set(l.id, sc);
  }

  const server = mockDaraja().listen(PORT, "127.0.0.1");
  process.env.DARAJA_MOCK_URL = `http://127.0.0.1:${PORT}`;
  const daraja = darajaClient({ consumerKey: "mock", consumerSecret: "mock" }, "mock");
  for (const sc of new Set(shortcodes.values())) {
    await daraja.registerUrls({
      shortcode: sc, responseType: "Completed",
      validationUrl: `${FUNCTIONS}/darajaValidation?token=${TOKEN}`,
      confirmationUrl: `${FUNCTIONS}/darajaConfirmation?token=${TOKEN}`,
    });
  }
  const token = await daraja.token();
  const pay = async (body: object) => {
    const r = await fetch(`http://127.0.0.1:${PORT}/mpesa/c2b/v1/simulate?wait=1`, {
      method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify({ CommandID: "CustomerPayBillOnline", Msisdn: "254708374149", ...body }),
    });
    return (await r.json()).Outcome;
  };

  const units = (await A.collection("units").get()).docs;
  const owing = units.filter((u) => u.get("currentLeaseId") && (u.get("balance.byAccount.rent") ?? 0) > 0);
  const vacant = units.find((u) => !u.get("currentLeaseId"));
  const [l1, l2] = landlords;
  const owingOf = (l: string) => owing.filter((u) => u.get("landlordId") === l);
  const picks = owingOf(l1.id).slice(0, 3);
  if (picks.length === 0) throw new Error("No owing units to pay");

  type Row = { what: string; unit?: string; typed: string; amount: number; dup?: number; skip?: boolean; landlord: string };
  const rows: Row[] = [];
  const t = typos(picks[0].id);
  rows.push({ what: "Full balance, typed loosely", unit: picks[0].id, typed: t[0], amount: picks[0].get("balance.byAccount.rent") / 100, landlord: l1.id });
  if (picks[1]) rows.push({ what: "Part payment", unit: picks[1].id, typed: typos(picks[1].id)[1], amount: Math.ceil(picks[1].get("balance.byAccount.rent") / 200), landlord: l1.id });
  if (picks[2]) rows.push({ what: "Daraja repeats the callback twice", unit: picks[2].id, typed: picks[2].id, amount: 1000, dup: 2, landlord: l1.id });
  rows.push({ what: "Unknown account: refused at the phone", typed: "room 7", amount: 3000, landlord: l1.id });
  rows.push({ what: "Unknown account, validation not yet enabled: lands in inbox", typed: "room 7", amount: 3000, skip: true, landlord: l1.id });
  if (vacant) rows.push({ what: "Vacant unit: refused", unit: vacant.id, typed: vacant.id, amount: 5000, landlord: vacant.get("landlordId") });
  const other = l2 && owingOf(l2.id)[0];
  if (other) rows.push({ what: "Another landlord's unit on this paybill: refused", unit: other.id, typed: other.id, amount: 5000, landlord: l1.id });

  console.log(`\nAgency ${agencyId}: paybills ${[...shortcodes].map(([l, s]) => `${l}=${s}`).join(", ")}\n`);
  for (const r of rows) {
    const before = r.unit ? (await A.collection("units").doc(r.unit).get()).get("balance.byAccount.rent") : undefined;
    const o = await pay({ ShortCode: shortcodes.get(r.landlord), BillRefNumber: r.typed, Amount: r.amount, Repeat: r.dup ?? 0, SkipValidation: r.skip ?? false });
    const after = r.unit ? (await A.collection("units").doc(r.unit).get()).get("balance.byAccount.rent") : undefined;
    const inbox = (await A.collection("reconciliationInbox").doc(o.transId).get()).exists;
    const result = o.status === "cancelled" ? "refused, no money taken"
      : inbox ? "in the unmatched payments inbox"
      : before !== after ? `posted to ${r.unit}: ${kes(before)} -> ${kes(after)}` : "no change";
    console.log(`- ${r.what}\n    typed "${r.typed}", ${kes(r.amount * 100)}, receipt ${o.transId}, ${o.confirmations.length} callback(s): ${result}`);
  }
  server.close();
}

main().catch((e) => { console.error(e.message ?? e); process.exit(1); });
