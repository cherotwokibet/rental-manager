/**
 * Money that used to be counted wrongly: reversed and moved payments, payments placed after a
 * month was paid out, water when the tenant changes, rent paid ahead at move-out, long SMS
 * queues. Works on its own agency; only the Firestore emulator is needed:
 *   cd functions && npm run e2e:money
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { initializeApp } from "firebase-admin/app";
import { getFirestore } from "firebase-admin/firestore";
import { previewSettlement, settleDeposit } from "../src/damage";
import { agencyDashboard } from "../src/dashboard";
import { matchPayment } from "../src/inbox";
import { startLease } from "../src/leases";
import { NO_LISTING_APP } from "../src/listings";
import { AlreadyPosted, postPayment, reverseEntry } from "../src/ledger/post";
import { PossibleDuplicate, recordPayment, rehomePayment, undoPayment } from "../src/payments";
import { payoutStep } from "../src/payouts";
import { sendQueued } from "../src/reminders";
import { gatherInputs, generateStatement } from "../src/statements";
import { buildStatement } from "../src/domain/statement";
import { changeUnitStatus } from "../src/vacancy";
import { agencyChecks } from "../src/checks";
import { billFinalWater, billFirstReading, billWater, processReading, readAgain, lastMeter, recordHandover, replaceMeter, showStart } from "../src/water";

if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
initializeApp({ projectId: "demo-rental-manager" });
const db = getFirestore();
const AG = `money-${Date.now().toString(36)}`;
const A = db.collection("agencies").doc(AG);
const K = 100_000; // KES 1,000

let phone = 700_100_000;
/** Lets a unit on 1 Sep at KES 10,000 with a KES 10,000 deposit: a KES 20,000 move-in bill. */
async function let_(unitId: string, landlordId = "L", start = "2026-09-01", waterM3?: number) {
  const u = await A.collection("units").doc(unitId).get();
  if (!u.exists) await u.ref.set({ label: unitId, use: "residential", landlordId, propertyId: "P", propertyName: "P", status: "vacant", currentLeaseId: null, baseRentCents: 10 * K });
  const r = await startLease(db, NO_LISTING_APP, AG, unitId, {
    tenantName: `Tenant ${phone}`, phone: `0${phone++}`, rentCents: 10 * K, depositCents: 10 * K, startDate: start, waterM3,
  }, "me", new Date(`${start}T06:00:00Z`));
  return r.leaseId;
}
const mpesa = (id: string, leaseId: string, unitId: string, cents: number, paidAt: string, landlordId = "L") => postPayment(db, AG, {
  id, leaseId, unitId, landlordId, amountCents: cents, account: "rent", method: "mpesa", mpesaReceipts: [id],
  period: paidAt.slice(0, 7), paidAt, source: "daraja", flags: [],
});
const balance = async (leaseId: string) => (await A.collection("leases").doc(leaseId).get()).get("balance.totalCents") as number;
const totals = async (landlordId: string, period: string) => buildStatement(await gatherInputs(db, AG, landlordId, period)).totals;
const close = async (landlordId: string, period: string) => {
  await generateStatement(db, null, AG, landlordId, period, "me");
  await payoutStep(db, AG, landlordId, period, "check", "admin", "me");
  await payoutStep(db, AG, landlordId, period, "approve", "admin", "me");
};

test("setup", async () => {
  await A.set({ name: "Money test", settings: { dueDay: 5 } });
  for (const l of ["L", "L2", "LATE", "W"]) await A.collection("landlords").doc(l).set({ name: l, paybill: { shortcode: "600100" }, commissionBps: 1000 });
  await A.collection("properties").doc("P").set({ name: "P", landlordId: "L", waterRateCents: 15_000 });
});

test("a payment moved to the right unit: off one tenant, on the other, statements and Overview follow", async () => {
  const wrong = await let_("A-1"), right = await let_("B-1", "L2");
  const ownRight = await let_("A-2");
  await mpesa("TAAAAAAA01", wrong, "A-1", 20 * K, "2026-09-02T09:00:00Z");
  assert.equal((await totals("L", "2026-09")).rentCollectedCents, 10 * K);
  await assert.rejects(rehomePayment(db, AG, "TAAAAAAA01", "B-1", null, "typed the wrong unit", "me"), /another landlord/);
  await assert.rejects(rehomePayment(db, AG, "TAAAAAAA01", "A-2", null, " ", "me"), /Say why/);
  const r = await rehomePayment(db, AG, "TAAAAAAA01", "A-2", null, "typed the wrong unit", "me");
  assert.equal(r.paymentId, "TAAAAAAA01-r2");
  assert.equal(await balance(wrong), 20 * K);
  assert.equal(await balance(ownRight), 0);
  assert.equal((await A.collection("units").doc("A-1").get()).get("balance.totalCents"), 20 * K);
  const s = buildStatement(await gatherInputs(db, AG, "L", "2026-09"));
  assert.equal(s.totals.rentCollectedCents, 10 * K, "counted once");
  assert.equal(s.lines.find((l) => l.unitId === "A-2")!.rentCollectedCents, 10 * K);
  const old = await A.collection("payments").doc("TAAAAAAA01").get();
  assert.equal(old.get("reversed"), true);
  assert.equal(old.get("movedTo"), "TAAAAAAA01-r2");
  await assert.rejects(rehomePayment(db, AG, "TAAAAAAA01", "A-1", null, "again", "me"), /already been reversed or moved/);
  // Safaricom repeating its message changes nothing.
  await assert.rejects(mpesa("TAAAAAAA01", wrong, "A-1", 20 * K, "2026-09-02T09:00:00Z"), AlreadyPosted);
  assert.equal(await balance(right), 20 * K);
});

test("a reversed payment leaves the balance, the statement and Overview; every line of a split payment goes once", async () => {
  const lease = await let_("A-3");
  await mpesa("TAAAAAAA02", lease, "A-3", 20 * K, "2026-09-03T09:00:00Z");
  const before = await agencyDashboard(db, AG, "2026-09");
  const rent = (await totals("L", "2026-09")).rentCollectedCents;
  const lines = await A.collection(`leases/${lease}/ledgerEntries`).where("type", "==", "payment").get();
  assert.equal(lines.size, 2, "deposit and rent");
  await reverseEntry(db, AG, lease, lines.docs[0].id, "bounced", "me");
  await assert.rejects(reverseEntry(db, AG, lease, lines.docs[1].id, "bounced", "me"), AlreadyPosted);
  assert.equal(await balance(lease), 20 * K);
  assert.equal((await totals("L", "2026-09")).rentCollectedCents, rent - 10 * K);
  const after = await agencyDashboard(db, AG, "2026-09");
  assert.notDeepEqual(after, before);
  // The same code can now be typed in again, and only once.
  const again = { unitId: "A-3", amountKes: 20_000, method: "mpesa" as const, reference: "taaaaaaa02", paidOn: "2026-09-03" };
  assert.equal((await recordPayment(db, AG, again, "me", new Date("2026-09-20T09:00:00Z"))).paymentId, "TAAAAAAA02-r2");
  await assert.rejects(recordPayment(db, AG, again, "me", new Date("2026-09-20T09:00:00Z")), /already recorded on A-3/);
  assert.equal(await balance(lease), 0);
});

test("cash and bank payments: a second tap is one payment, a likely repeat is asked about", async () => {
  const lease = await let_("A-4");
  const now = new Date("2026-09-10T09:00:00Z");
  const cash = { unitId: "A-4", amountKes: 5_000, method: "cash" as const, paidOn: "2026-09-09", requestId: "form-0000-0000-0001" };
  await recordPayment(db, AG, cash, "me", now);
  await recordPayment(db, AG, cash, "me", now);
  assert.equal(await balance(lease), 15 * K);
  await assert.rejects(recordPayment(db, AG, { ...cash, requestId: "form-0000-0000-0002" }, "me", now), PossibleDuplicate);
  await recordPayment(db, AG, { ...cash, requestId: "form-0000-0000-0002", sureNotDuplicate: true }, "me", now);
  assert.equal(await balance(lease), 10 * K);
  const bank = await recordPayment(db, AG, { unitId: "A-4", amountKes: 10_000, method: "bank", reference: "FT-99", paidOn: "2026-09-10" }, "me", now);
  assert.equal(bank.statementPeriod, "2026-09");
  const doc = await A.collection("payments").doc(bank.paymentId).get();
  assert.equal(doc.get("reference"), "FT-99");
  assert.equal(await balance(lease), 0);
  const line = (await A.collection(`leases/${lease}/ledgerEntries`).where("ref", "==", `payments/${bank.paymentId}`).get()).docs[0];
  assert.equal(line.get("description"), "Bank ref FT-99");
  await A.collection("reconciliationInbox").doc("Q1").set({ status: "open", receipts: ["TQQQQQQQ01"], amountCents: K });
  await assert.rejects(recordPayment(db, AG, { unitId: "A-4", amountKes: 1000, method: "mpesa", reference: "TQQQQQQQ01", paidOn: "2026-09-10" }, "me", now), /Unmatched payments/);
});

test("a receipt or M-Pesa message is kept apart from the payment and follows it when moved", async () => {
  await let_("A-6"); await let_("A-7");
  const now = new Date("2026-09-10T09:00:00Z");
  const mpesaMessage = "TPPPPPPP01 Confirmed. You have received Ksh1,000.00 from JANE DEMO on 9/9/26 at 4:05 PM New M-PESA balance is Ksh90,000.00.";
  const file = { path: `paymentProofs/${AG}/me/a.png`, name: "screenshot.png" };
  const base = { unitId: "A-6", amountKes: 1000, method: "mpesa" as const, reference: "TPPPPPPP01", paidOn: "2026-09-09" };
  await assert.rejects(recordPayment(db, AG, { ...base, proofFiles: [{ path: "agreements/x", name: "x" }] }, "me", now), /cannot be attached/);
  const r = await recordPayment(db, AG, { ...base, mpesaMessage, proofFiles: [file] }, "me", now);
  const p = (await A.collection("payments").doc(r.paymentId).get()).data()!;
  assert.ok(!JSON.stringify(p).includes("90,000"), "the tenant can read the payment, not the message");
  const proof = (await A.collection("paymentProofs").doc(p.proofId).get()).data()!;
  assert.deepEqual([proof.message, proof.files, proof.addedBy], [mpesaMessage, [file], "me"]);
  const moved = await rehomePayment(db, AG, r.paymentId, "A-7", null, "wrong unit", "me");
  assert.equal((await A.collection("payments").doc(moved.paymentId).get()).get("proofId"), p.proofId);
});

test("money placed after the month was approved goes on the next open statement, once; a later reversal is taken back", async () => {
  const lease = await let_("C-1", "LATE");
  await mpesa("TCCCCCCC01", lease, "C-1", 20 * K, "2026-09-02T09:00:00Z");
  await close("LATE", "2026-09");
  await A.collection("reconciliationInbox").doc("X").set({ status: "open", amountCents: 4 * K, receipts: ["TCCCCCCC02"], paidAt: "2026-09-29T09:00:00Z", landlordId: "LATE", nameAsWritten: "Z" });
  await matchPayment(db, AG, "me", { inboxId: "X", parts: [{ unitId: "C-1" }] });

  const oct = buildStatement(await gatherInputs(db, AG, "LATE", "2026-10"));
  assert.equal(oct.totals.rentCollectedCents, 4 * K);
  assert.equal(oct.totals.commissionCents, 40_000, "commission on it too");
  assert.deepEqual(oct.carriedItems, [{ paymentId: "TCCCCCCC02", kind: "late", unitId: "C-1", period: "2026-09", amountCents: 4 * K }]);
  assert.equal((await totals("LATE", "2026-11")).rentCollectedCents, 0, "waits for October, not on both");
  await close("LATE", "2026-10");
  assert.equal((await totals("LATE", "2026-11")).rentCollectedCents, 0);

  // Reversed after both months are paid out: November takes it back.
  await undoPayment(db, AG, "TCCCCCCC02", "refunded by M-Pesa", "me");
  assert.equal((await totals("LATE", "2026-11")).rentCollectedCents, -4 * K);
  assert.equal((await agencyDashboard(db, AG, "2026-09")).payouts.byLandlord.find((p) => p.landlordId === "LATE")!.netPayoutCents,
    (await A.collection("payouts").doc("LATE-2026-09").get()).get("netPayoutCents"), "a closed month shows what was approved");
});

test("two drafts cannot both be approved with the same payment", async () => {
  const lease = await let_("D-1", "L2");
  await close("L2", "2026-09");
  await mpesa("TDDDDDDD01", lease, "D-1", 20 * K, "2026-09-28T09:00:00Z", "L2");
  await generateStatement(db, null, AG, "L2", "2026-10", "me"); // carries it
  await payoutStep(db, AG, "L2", "2026-09", "reopen", "admin", "me", { note: "late payment" });
  await close("L2", "2026-09"); // now counts it itself
  await payoutStep(db, AG, "L2", "2026-10", "check", "admin", "me");
  await assert.rejects(payoutStep(db, AG, "L2", "2026-10", "approve", "admin", "me"), /Make this statement again/);
  await payoutStep(db, AG, "L2", "2026-10", "reopen", "admin", "me", { note: "again" });
  await close("L2", "2026-10");
  assert.equal((await totals("L2", "2026-10")).rentCollectedCents, 0);
});

const read = async (unitId: string, period: string, m3: number, day = "28") => {
  const id = `${unitId}_${period}`;
  await A.collection("meterReadings").doc(id).set({ unitId, propertyId: "P", period, readingM3: m3, readAt: `${period}-${day}T08:00:00.000Z` });
  await processReading(db, AG, id);
};
const water = async (leaseId: string) => (await A.collection("invoices").where("leaseId", "==", leaseId).get()).docs
  .filter((d) => d.id.includes("water")).map((d) => [d.id.replace(`${leaseId}-`, ""), d.get("totalCents") / 15_000]);

test("water when the tenant changes: the old tenant pays up to the move-out reading, the new one from the move-in reading", async () => {
  const old = await let_("W-1", "W");
  await read("W-1", "2026-09", 100);
  const out = new Date("2026-10-10T09:00:00Z");
  await changeUnitStatus(db, NO_LISTING_APP, AG, "W-1", { to: "vacant", waterM3: 112 }, "me", out);
  assert.equal(await billFinalWater(db, AG, old, out), 12 * 15_000);
  const fresh = await let_("W-1", "W", "2026-10-15", 113);
  await read("W-1", "2026-10", 120);
  const n = await billWater(db, AG, "2026-10");
  assert.equal(n.billed, 1);
  assert.deepEqual(await water(old), [["water-final", 12]]);
  assert.deepEqual(await water(fresh), [["2026-10-water", 7]]);
  assert.equal((await billWater(db, AG, "2026-10")).billed, 0, "running it again bills nothing");
  // 112 to 113 while it stood empty: on the landlord's statement, on no bill, and not off the payout.
  assert.deepEqual((await emptyOf("W")).filter((e) => e.unitId === "W-1"), [{ unitId: "W-1", units: 1, parts: [{ from: 112, to: 113 }], amountCents: 15_000 }]);
  const inputs = await gatherInputs(db, AG, "W", "2026-10");
  assert.equal(buildStatement(inputs).totals.netPayoutCents, buildStatement({ ...inputs, emptyWater: [] }).totals.netPayoutCents);
});
const emptyOf = async (landlordId: string) => (await gatherInputs(db, AG, landlordId, "2026-10")).emptyWater!;

test("water bill paid by the agency: empty-unit water comes off the payout, on the next open month when typed late", async () => {
  await A.collection("landlords").doc("AP").set({ name: "AP", commissionBps: 1000 });
  await A.collection("properties").doc("PA").set({ name: "Agency Court", landlordId: "AP", waterRateCents: 15_000, waterPaidBy: "agency" });
  await A.collection("units").doc("X-1").set({ label: "X-1", use: "residential", landlordId: "AP", propertyId: "PA", propertyName: "PA", status: "vacant", currentLeaseId: null, baseRentCents: 10 * K });
  const readX = async (period: string, m3: number) => {
    await A.collection("meterReadings").doc(`X-1_${period}`).set({ unitId: "X-1", propertyId: "PA", period, readingM3: m3, readAt: `${period}-28T08:00:00.000Z` });
    await processReading(db, AG, `X-1_${period}`);
  };
  const old = await let_("X-1", "AP");
  await readX("2026-09", 100);
  await changeUnitStatus(db, NO_LISTING_APP, AG, "X-1", { to: "vacant" }, "me", new Date("2026-10-10T09:00:00Z"));
  await readX("2026-10", 118);
  assert.equal((await billWater(db, AG, "2026-10")).held, 1);
  await close("AP", "2026-10");
  await recordHandover(db, AG, old, "out", 112, "me", new Date("2026-11-05T08:00:00Z"));
  assert.equal((await totals("AP", "2026-10")).emptyWaterCents, 0, "October is closed");
  const s = buildStatement(await gatherInputs(db, AG, "AP", "2026-11"));
  assert.deepEqual([s.emptyWater!.map((e) => [e.unitId, e.units, e.deducted]), s.totals.emptyWaterCents, s.totals.netPayoutCents], [[["X-1", 6, true]], 90_000, -90_000]);
});

test("the move-in number typed after the first monthly reading: that first water is billed then", async () => {
  const l = await let_("W-7", "W", "2026-10-05");
  assert.equal((await A.collection("units").doc("W-7").get()).get("meterDue.in.day"), "2026-10-05");
  await read("W-7", "2026-10", 209);
  await billWater(db, AG, "2026-10");
  await read("W-7", "2026-11", 215);
  assert.deepEqual(await water(l), []);
  assert.equal((await recordHandover(db, AG, l, "in", 200, "me", new Date("2026-11-29T08:00:00Z"))).billedCents, 9 * 15_000);
  await billWater(db, AG, "2026-11");
  assert.deepEqual(await water(l), [["2026-10-water", 9], ["2026-11-water", 6]]);
  assert.equal((await A.collection("units").doc("W-7").get()).get("meterDue.in"), undefined);
  assert.equal(await billFirstReading(db, AG, "W-7"), 0);
  await assert.rejects(recordHandover(db, AG, l, "in", 190, "me"), /already billed/);
});

test("the new tenant sees their starting number at once; a unit empty all month is all the landlord's", async () => {
  const old = await let_("W-8", "W", "2026-08-01", 40);
  await showStart(db, AG, old);
  const u = await waterUse(old);
  assert.deepEqual([u.to, u.units, u.amountCents, u.period], [40, null, null, "2026-08"]);
  await read("W-8", "2026-08", 44);
  assert.equal((await waterUse(old)).units, 4);
  const out = new Date("2026-09-10T09:00:00Z");
  await changeUnitStatus(db, NO_LISTING_APP, AG, "W-8", { to: "vacant", waterM3: 50 }, "me", out);
  await billFinalWater(db, AG, old, out);
  await read("W-8", "2026-09", 50);
  await read("W-8", "2026-10", 53);
  await billWater(db, AG, "2026-08"); await billWater(db, AG, "2026-09"); await billWater(db, AG, "2026-10");
  assert.deepEqual(await water(old), [["2026-08-water", 4], ["water-final", 6]]);
  assert.deepEqual((await emptyOf("W")).filter((e) => e.unitId === "W-8").map((e) => e.units), [3]);
});

test("no reading at the change: nobody is billed until the office types it", async () => {
  const old = await let_("W-2", "W");
  await read("W-2", "2026-09", 50);
  await changeUnitStatus(db, NO_LISTING_APP, AG, "W-2", { to: "vacant" }, "me", new Date("2026-10-10T09:00:00Z"));
  const fresh = await let_("W-2", "W", "2026-10-15");
  await read("W-2", "2026-10", 70);
  assert.equal((await billWater(db, AG, "2026-10")).held, 1);
  assert.deepEqual([...await water(old), ...await water(fresh)], []);
  const check = (await agencyChecks(db, AG, "2026-11", "2026-11-02")).find((c) => c.id === "water-held")!;
  const w2 = check.items.filter((i) => i.label === "W-2");
  await assert.rejects(recordHandover(db, AG, old, "out", 45, "me"), /already at 50 on 28 September 2026/);
  await assert.rejects(recordHandover(db, AG, old, "out", 75, "me"), /only at 70/);
  assert.equal(w2.length, 3, "both numbers are asked for, and the water that waits");
  assert.equal((await recordHandover(db, AG, old, "out", 62, "me")).billedCents, 12 * 15_000);
  assert.deepEqual(await water(old), [["water-final", 12]]);
  assert.deepEqual(await water(fresh), [], "the unit was empty for five days: the new tenant's number is still needed");
  assert.equal((await recordHandover(db, AG, fresh, "in", 63, "me")).billedCents, 7 * 15_000);
  assert.deepEqual(await water(fresh), [["2026-10-water", 7]]);
  assert.deepEqual((await emptyOf("W")).filter((e) => e.unitId === "W-2"), [{ unitId: "W-2", units: 1, parts: [{ from: 62, to: 63 }], amountCents: 15_000 }]);
  await assert.rejects(recordHandover(db, AG, fresh, "in", 65, "me"), /already billed/);
  assert.equal((await agencyChecks(db, AG, "2026-11", "2026-11-02")).find((c) => c.id === "water-held")!.items.filter((i) => i.label === "W-2").length, 0);
});

test("a new tenant's first water counts from the meter at move-in, and a typing mistake is asked about", async () => {
  const l = await let_("W-4", "W", "2026-10-05", 200);
  await read("W-4", "2026-10", 209);
  assert.deepEqual([(await waterUse(l)).from, (await waterUse(l)).units], [200, 9]);
  assert.equal((await billWater(db, AG, "2026-10")).billed, 1);
  assert.deepEqual(await water(l), [["2026-10-water", 9]]);

  const m = await let_("W-5", "W", "2026-10-05", 200);
  await read("W-5", "2026-10", 20945);
  const r = () => A.collection("meterReadings").doc("W-5_2026-10").get();
  assert.equal((await r()).get("status"), "check");
  assert.equal((await readAgain(db, AG, caretaker, "W-5", "2026-10", 209, new Date("2026-10-29T08:00:00Z"))).units, 9);
  assert.equal((await r()).get("previousDay"), "2026-10-05");
  assert.equal((await waterUse(m)).units, 9);
});

test("a move-out number typed wrong: asked about first, then corrected by cancelling the bill", async () => {
  await A.collection("landlords").doc("Y").set({ name: "Y", commissionBps: 1000 });
  const old = await let_("Y-1", "Y");
  await read("Y-1", "2026-09", 100);
  await changeUnitStatus(db, NO_LISTING_APP, AG, "Y-1", { to: "vacant" }, "me", new Date("2026-10-10T09:00:00Z"));
  assert.equal((await previewSettlement(db, AG, old, [], true)).waterWaits, true, "the office is told before it settles the deposit");
  await assert.rejects(recordHandover(db, AG, old, "out", 1080, "me"), /980 units since 28 September 2026 is a lot/);
  assert.equal((await recordHandover(db, AG, old, "out", 1080, "me", new Date(), true)).billedCents, 980 * 15_000);
  assert.equal((await previewSettlement(db, AG, old, [], true)).waterWaits, false);
  assert.deepEqual(await recordHandover(db, AG, old, "out", 108, "me"), { billedCents: 8 * 15_000, cancelledCents: 980 * 15_000 });
  assert.equal((await A.collection("units").doc("Y-1").get()).get("meterAt.m3"), 108);
  assert.equal(await balance(old), 20 * K + 8 * 15_000);
  const [first, second] = await Promise.all(["water-final", "water-final-2"].map((x) => A.collection("invoices").doc(`${old}-${x}`).get()));
  assert.deepEqual([first.get("cancelled"), second.get("corrects"), second.get("water.to")], [true, first.id, 108]);
  const t = await totals("Y", "2026-10");
  assert.deepEqual([t.waterUnits, t.waterBilledCents], [8, 8 * 15_000], "the cancelled bill is not on the landlord's statement");
  assert.deepEqual(await recordHandover(db, AG, old, "out", 108, "me"), { billedCents: 0, cancelledCents: 0 }, "the same number again changes nothing");
  await recordHandover(db, AG, old, "out", 100, "me");
  assert.equal(await balance(old), 20 * K, "nothing used: no bill");
  assert.equal((await recordHandover(db, AG, old, "out", 105, "me")).billedCents, 5 * 15_000);
  // Billing the month later neither bills them again nor changes it.
  const fresh = await let_("Y-1", "Y", "2026-10-15", 106);
  await read("Y-1", "2026-10", 110);
  await billWater(db, AG, "2026-10");
  assert.equal(await balance(old), 20 * K + 5 * 15_000);
  assert.deepEqual(await water(fresh), [["2026-10-water", 4]]);
  await assert.rejects(recordHandover(db, AG, old, "out", 104, "me"), /already billed/);
});

test("a monthly reading below the move-in number is asked about, and one noticed as wrong is corrected before it is billed", async () => {
  await let_("Y-2", "Y");
  await read("Y-2", "2026-09", 100);
  await changeUnitStatus(db, NO_LISTING_APP, AG, "Y-2", { to: "vacant", waterM3: 110 }, "me", new Date("2026-10-10T09:00:00Z"));
  const l = await let_("Y-2", "Y", "2026-10-11", 110);
  await read("Y-2", "2026-10", 107); // over September's number, under the move-in one
  const r = await A.collection("meterReadings").doc("Y-2_2026-10").get();
  assert.deepEqual([r.get("status"), r.get("reason")], ["check", "Lower than the meter when a tenant moved in (110 on 11 October 2026)"]);
  const oct = new Date("2026-10-29T08:00:00Z");
  assert.equal((await readAgain(db, AG, caretaker, "Y-2", "2026-10", 117, oct)).status, "ok");
  assert.equal((await waterUse(l)).units, 7);
  assert.equal((await readAgain(db, AG, caretaker, "Y-2", "2026-10", 113, oct)).status, "ok", "a slip noticed the same day");
  assert.equal((await waterUse(l)).units, 3);
  await billWater(db, AG, "2026-10");
  assert.deepEqual(await water(l), [["2026-10-water", 3]]);
  await assert.rejects(readAgain(db, AG, caretaker, "Y-2", "2026-10", 114, oct), /already billed/);
});

test("the unit's first tenant left before any monthly reading: each pays their own part", async () => {
  const old = await let_("W-6", "W", "2026-10-02", 50);
  const out = new Date("2026-10-12T09:00:00Z");
  await changeUnitStatus(db, NO_LISTING_APP, AG, "W-6", { to: "vacant", waterM3: 56 }, "me", out);
  await billFinalWater(db, AG, old, out);
  const fresh = await let_("W-6", "W", "2026-10-15", 57);
  await read("W-6", "2026-10", 60);
  await billWater(db, AG, "2026-10");
  assert.deepEqual(await water(old), [["water-final", 6]]);
  assert.deepEqual(await water(fresh), [["2026-10-water", 3]]);
  assert.deepEqual((await emptyOf("W")).filter((e) => e.unitId === "W-6").map((e) => [e.units, e.parts]), [[1, [{ from: 56, to: 57 }]]]);
});

const waterUse = async (leaseId: string) => (await A.collection("leases").doc(leaseId).get()).get("waterUse");
const caretaker = { uid: "c", role: "caretaker", propertyIds: ["P"] };

test("the tenant sees units and amount from the reading, before and after the bill; the landlord's statement too", async () => {
  await A.collection("landlords").doc("U").set({ name: "U", commissionBps: 1000 });
  const l = await let_("U-1", "U");
  await read("U-1", "2026-09", 120);
  assert.deepEqual([(await waterUse(l)).to, (await waterUse(l)).units], [120, null], "first reading: nothing to pay");
  await read("U-1", "2026-10", 128.7);
  const u = await waterUse(l);
  assert.deepEqual([u.from, u.to, u.units, u.amountCents, u.billed], [120, 128, 8, 120_000, false]);
  await billWater(db, AG, "2026-10");
  assert.equal((await waterUse(l)).billed, true);
  const inv = await A.collection("invoices").doc(`${l}-2026-10-water`).get();
  assert.equal(inv.get("lines")[0].description, "Water October 2026: 8 units at KES 150 each (meter 120 to 128)");
  const t = await totals("U", "2026-10");
  assert.deepEqual([t.waterUnits, t.waterBilledCents], [8, 120_000]);
});

test("a reading that looks wrong: read again to correct or confirm it", async () => {
  const l = await let_("U-2", "U");
  await read("U-2", "2026-09", 120);
  await read("U-2", "2026-10", 128456);
  assert.equal((await waterUse(l)).period, "2026-09", "the tenant is not shown a mistake");
  assert.deepEqual((await agencyChecks(db, AG, "2026-10", "2026-10-29")).find((c) => c.id === "water-check")!.items.map((i) => i.label), ["U-2"]);
  await assert.rejects(readAgain(db, AG, { ...caretaker, propertyIds: ["Q"] }, "U-2", "2026-10", 128), /not in your buildings/);
  // Corrected in November: October's bill day has passed, so it is billed at once.
  const r = await readAgain(db, AG, caretaker, "U-2", "2026-10", 128, new Date("2026-11-03T08:00:00Z"));
  assert.deepEqual([r.status, r.units], ["ok", 8]);
  assert.deepEqual(await water(l), [["2026-10-water", 8]]);
  await assert.rejects(readAgain(db, AG, caretaker, "U-2", "2026-10", 129), /already billed/);

  const leak = await let_("U-3", "U");
  await read("U-3", "2026-09", 10);
  await read("U-3", "2026-10", 160);
  assert.equal((await readAgain(db, AG, caretaker, "U-3", "2026-10", 160, new Date("2026-10-29T08:00:00Z"))).status, "ok", "same number twice: a real leak");
  assert.equal((await waterUse(leak)).units, 150);
  assert.deepEqual(await water(leak), [], "billed on the 1st with everyone else");

  await let_("U-4", "U");
  await read("U-4", "2026-09", 500);
  await read("U-4", "2026-10", 3);
  assert.equal((await readAgain(db, AG, caretaker, "U-4", "2026-10", 3)).status, "check", "a changed meter is for the office");
});

test("a replaced meter: held readings are billed, old and new units together, in one bill a month", async () => {
  await A.collection("landlords").doc("M").set({ name: "M", commissionBps: 1000 });
  const l = await let_("M-1", "M");
  await read("M-1", "2026-09", 120);
  await read("M-1", "2026-10", 3); // new meter, nobody told the office
  await read("M-1", "2026-11", 11);
  await billWater(db, AG, "2026-10");
  assert.deepEqual(await water(l), []);
  const nov = new Date("2026-11-29T08:00:00Z");
  const swap = (day: string, oldM3: number | null, newM3 = 0) => ({ swap: { day, oldM3, newM3 } });
  await assert.rejects(replaceMeter(db, AG, "M-1", "me", swap("2026-10-15", 110), nov), /already at 120 on 28 September 2026/);
  await assert.rejects(replaceMeter(db, AG, "M-1", "me", swap("2026-12-15", 125), nov), /cannot be in the future/);
  await assert.rejects(replaceMeter(db, AG, "M-1", "me", swap("2026-10-15", 1250), nov), /1,130 units on the old meter since 28 September 2026 is a lot/);
  const r = await replaceMeter(db, AG, "M-1", "me", swap("2026-10-15", 125), nov);
  assert.deepEqual(r, { oldUnits: 5, billedCents: 8 * 15_000, cancelledCents: 0, stillHeld: [] });
  assert.deepEqual(await water(l), [["2026-10-water", 8]], "November waits for the 1st like everyone's");
  const inv = await A.collection("invoices").doc(`${l}-2026-10-water`).get();
  assert.equal(inv.get("lines")[0].description, "Water October 2026: 8 units at KES 150 each (old meter 120 to 125, new meter 0 to 3)");
  const u = await waterUse(l);
  assert.deepEqual([u.period, u.from, u.to, u.units, u.parts], ["2026-11", 3, 11, 8, undefined]);
  assert.equal((await agencyChecks(db, AG, "2026-11", "2026-11-29")).find((c) => c.id === "water-check")!.items.filter((i) => i.label === "M-1").length, 0);
  await assert.rejects(replaceMeter(db, AG, "M-1", "me", swap("2026-10-15", 125), nov), /already replaced on 15 October 2026/);
  await billWater(db, AG, "2026-11");
  assert.deepEqual(await water(l), [["2026-10-water", 8], ["2026-11-water", 8]]);

  // Typed wrong: the bill made from it is cancelled and made again; November's is right already.
  const id = (await A.collection("units").doc("M-1").get()).get("meterSwaps")[0].id;
  const fixed = await replaceMeter(db, AG, "M-1", "me", { ...swap("2026-10-15", 122), replaces: id }, nov);
  assert.deepEqual([fixed.cancelledCents, fixed.billedCents], [8 * 15_000, 5 * 15_000]);
  assert.equal(await balance(l), 20 * K + 13 * 15_000);
  assert.equal((await A.collection("invoices").doc(`${l}-2026-10-water-2`).get()).get("corrects"), `${l}-2026-10-water`);
  assert.equal((await billWater(db, AG, "2026-10")).billed, 0, "running it again bills nothing");
  assert.equal(await balance(l), 20 * K + 13 * 15_000);
  // A later replacement cannot reach back over billed water.
  await assert.rejects(replaceMeter(db, AG, "M-1", "me", swap("2026-11-10", 6), nov), /already billed/);
});

test("a meter replaced before the reading: the caretaker's next number is right first time; unreadable and taken off again", async () => {
  const l = await let_("M-2", "M");
  await read("M-2", "2026-09", 120);
  await replaceMeter(db, AG, "M-2", "me", { swap: { day: "2026-10-15", oldM3: 126, newM3: 40 } }, new Date("2026-10-16T08:00:00Z"));
  const at = (await A.collection("units").doc("M-2").get()).get("meterAt");
  assert.deepEqual([at.m3, at.day, at.carried], [40, "2026-10-15", 6]);
  const m = await lastMeter(db, AG, "M-2", "2026-10-20");
  assert.deepEqual([m.last, m.swap], [{ m3: 40, day: "2026-10-15" }, { units: 6, sinceM3: 120, sinceDay: "2026-09-28" }]);
  await read("M-2", "2026-10", 38);
  const r = () => A.collection("meterReadings").doc("M-2_2026-10").get();
  assert.match((await r()).get("reason"), /Lower than the new meter started from \(40 on 15 October 2026\)/);
  assert.equal((await readAgain(db, AG, caretaker, "M-2", "2026-10", 43, new Date("2026-10-29T08:00:00Z"))).units, 9);
  assert.deepEqual((await waterUse(l)).parts, [{ from: 120, to: 126 }, { from: 40, to: 43 }]);
  const id = (await A.collection("units").doc("M-2").get()).get("meterSwaps")[0].id;
  const oct = new Date("2026-10-30T08:00:00Z");
  await replaceMeter(db, AG, "M-2", "me", { swap: { day: "2026-10-15", oldM3: null, newM3: 40 }, replaces: id }, oct);
  assert.equal((await waterUse(l)).units, 3, "the old meter could not be read: only the new one's units");
  const again = (await A.collection("units").doc("M-2").get()).get("meterSwaps");
  assert.deepEqual([again.length, again[0].oldM3, again[0].oldRead], [1, 120, false]);
  const off = await replaceMeter(db, AG, "M-2", "me", { swap: null, replaces: again[0].id }, oct);
  assert.deepEqual(off.stillHeld.map((h) => h.readingM3), [43]);
  assert.equal(await waterUse(l), undefined, "the tenant is not shown units in doubt");
  assert.equal((await A.collection("units").doc("M-2").get()).get("meterAt"), undefined);
});

test("replaced on the day of the monthly reading: correcting it still counts from the old meter's last number", async () => {
  const l = await let_("M-5", "M");
  await read("M-5", "2026-09", 120);
  await read("M-5", "2026-10", 11);
  const oct = new Date("2026-10-28T14:00:00Z");
  await replaceMeter(db, AG, "M-5", "me", { swap: { day: "2026-10-28", oldM3: 135, newM3: 0 } }, oct);
  assert.equal((await waterUse(l)).units, 26);
  const id = async () => (await A.collection("units").doc("M-5").get()).get("meterSwaps")[0].id;
  assert.deepEqual((await lastMeter(db, AG, "M-5", "2026-10-28", await id())).last, { m3: 120, day: "2026-09-28" });
  await replaceMeter(db, AG, "M-5", "me", { swap: { day: "2026-10-28", oldM3: 125, newM3: 0 }, replaces: await id() }, oct);
  assert.equal((await waterUse(l)).units, 16);
  await replaceMeter(db, AG, "M-5", "me", { swap: { day: "2026-10-28", oldM3: null, newM3: 0 }, replaces: await id() }, oct);
  assert.equal((await waterUse(l)).units, 11, "could not be read: from 120, not from the new meter's 11");
});

test("a replaced meter and a change of tenant in the same month: each pays their own part", async () => {
  const old = await let_("M-3", "M");
  await read("M-3", "2026-09", 100);
  await replaceMeter(db, AG, "M-3", "me", { swap: { day: "2026-10-05", oldM3: 104, newM3: 0 } }, new Date("2026-10-06T08:00:00Z"));
  const out = new Date("2026-10-10T09:00:00Z");
  await changeUnitStatus(db, NO_LISTING_APP, AG, "M-3", { to: "vacant", waterM3: 2 }, "me", out);
  assert.equal(await billFinalWater(db, AG, old, out), 6 * 15_000);
  const fresh = await let_("M-3", "M", "2026-10-15", 3);
  await read("M-3", "2026-10", 10);
  await billWater(db, AG, "2026-10");
  assert.deepEqual(await water(old), [["water-final", 6]]);
  assert.deepEqual(await water(fresh), [["2026-10-water", 7]]);
  assert.deepEqual((await emptyOf("M")).filter((e) => e.unitId === "M-3").map((e) => [e.units, e.parts]), [[1, [{ from: 2, to: 3 }]]]);
  const id = (await A.collection("units").doc("M-3").get()).get("meterSwaps")[0].id;
  await assert.rejects(replaceMeter(db, AG, "M-3", "me", { swap: null, replaces: id }), /last water bill/);

  // Replaced while the unit stood empty: the landlord's part runs over both meters.
  const gone = await let_("M-4", "M");
  await read("M-4", "2026-09", 100);
  await changeUnitStatus(db, NO_LISTING_APP, AG, "M-4", { to: "vacant", waterM3: 105 }, "me", out);
  await billFinalWater(db, AG, gone, out);
  await replaceMeter(db, AG, "M-4", "me", { swap: { day: "2026-10-12", oldM3: 107, newM3: 0 } }, new Date("2026-10-12T12:00:00Z"));
  await assert.rejects(recordHandover(db, AG, gone, "out", 108, "me"), /only at 107 when it was replaced/);
  const next = await let_("M-4", "M", "2026-10-15", 1);
  await read("M-4", "2026-10", 5);
  await billWater(db, AG, "2026-10");
  assert.deepEqual([await water(gone), await water(next)], [[["water-final", 5]], [["2026-10-water", 4]]]);
  assert.deepEqual((await emptyOf("M")).filter((e) => e.unitId === "M-4").map((e) => [e.units, e.parts]), [[3, [{ from: 105, to: 107 }, { from: 0, to: 1 }]]]);
});

test("a held reading nobody fixed: the next good one covers both months, once", async () => {
  const l = await let_("U-5", "U");
  await read("U-5", "2026-09", 100);
  await read("U-5", "2026-10", 10);
  await billWater(db, AG, "2026-10");
  await read("U-5", "2026-11", 115);
  await billWater(db, AG, "2026-11");
  assert.deepEqual(await water(l), [["2026-11-water", 15]]);
  await assert.rejects(readAgain(db, AG, caretaker, "U-5", "2026-10", 107), /later month/);
});

test("rent paid ahead goes back with the deposit, and comes off the landlord's statement", async () => {
  await A.collection("landlords").doc("R").set({ name: "R", commissionBps: 1000 });
  const lease = await let_("R-1", "R");
  await mpesa("TRRRRRRR01", lease, "R-1", 30 * K, "2026-09-02T09:00:00Z", "R");
  assert.equal(await balance(lease), -10 * K);
  const now = new Date("2026-09-25T09:00:00Z");
  await changeUnitStatus(db, NO_LISTING_APP, AG, "R-1", { to: "vacant" }, "me", now);
  const { settlement } = await settleDeposit(db, AG, lease, [{ description: "Door lock", amountKes: 1500 }], false, "me", now);
  assert.equal(settlement.refundCents, 18.5 * K);
  assert.equal(await balance(lease), 0);
  const t = await totals("R", "2026-09");
  assert.equal(t.rentCollectedCents, 10 * K, "September's rent only");
  assert.equal(t.damageCollectedCents, 1.5 * K);
  await assert.rejects(undoPayment(db, AG, `${lease}-credit`, "oops", "me"), /deposit settlement/);
});

test("every queued SMS goes out in one run, each once", async () => {
  const b = db.batch();
  for (let i = 0; i < 450; i++) b.set(A.collection("messages").doc(`q${i}`), { status: "queued", to: "254700000001", text: `m${i}`, createdAt: new Date().toISOString() });
  b.set(A.collection("messages").doc("stale"), { status: "queued", to: "254700000001", text: "stale", createdAt: "2026-01-01T00:00:00Z" });
  await b.commit();
  const got: string[] = [];
  await sendQueued(db, { name: "fake", send: async (_to, text) => { got.push(text); if (text === "m7") throw new Error("no"); return { id: "1" }; } });
  const mine = got.filter((t) => /^m\d+$/.test(t));
  assert.equal(mine.length, 450);
  assert.equal(new Set(mine).size, 450);
  assert.equal((await A.collection("messages").doc("q7").get()).get("status"), "failed");
  assert.equal((await A.collection("messages").doc("stale").get()).get("status"), "expired");
});

test("the unit lines of a statement add up, and one month's balance is brought forward to the next", async () => {
  await A.collection("landlords").doc("T").set({ name: "T", paybill: { shortcode: "600100" }, commissionBps: 1000 });
  const lease = await let_("T-1", "T"); // September: 20,000 with the deposit
  await mpesa("TSTATEMT01", lease, "T-1", 15 * K, "2026-09-03T09:00:00Z", "T");
  await mpesa("TSTATEMT02", lease, "T-1", 2 * K, "2026-10-03T09:00:00Z", "T");
  const line = async (period: string) => (await generateStatement(db, null, AG, "T", period, "me")).statement.lines[0];
  const sep = await line("2026-09"), oct = await line("2026-10");
  const row = (l: typeof sep) => [l.broughtForwardCents, l.rentBilledCents, l.otherBilledCents, l.dueCents, l.paidCents, l.balanceCents].map((c) => c! / K);
  assert.deepEqual(row(sep), [0, 10, 10, 20, 15, 5], "October's payment is not in September's balance");
  assert.deepEqual(row(oct), [5, 0, 0, 5, 2, 3]);
  // The tenant leaves owing: the landlord still sees it on the unit.
  await A.collection("leases").doc(lease).set({ status: "ended", endedAt: "2026-10-31" }, { merge: true });
  assert.equal((await line("2026-10")).pastTenantsCents, 3 * K);
});
