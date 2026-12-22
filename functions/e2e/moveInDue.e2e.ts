/**
 * Someone who moves in after the monthly due day is not late before they arrive:
 * due date, late fee, reminders, and the repair for bills posted earlier.
 * Works on its own agency; only the Firestore emulator is needed:
 *   cd functions && npm run e2e:moveIn
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { initializeApp } from "firebase-admin/app";
import { FieldValue, getFirestore } from "firebase-admin/firestore";
import { startLease } from "../src/leases";
import { generateInvoices } from "../src/invoicing";
import { applyPenalties } from "../src/penalties";
import { queueReminders } from "../src/reminders";
import { backfillDueDates } from "../src/ledger/post";

if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error("emulator only");
initializeApp({ projectId: "demo-rental-manager" });
const db = getFirestore();
const AG = `movein-${Date.now().toString(36)}`;
const A = db.collection("agencies").doc(AG);
const sink = { withdraw: async () => {} } as never;
let lease = "";
const balance = async () => (await A.collection("leases").doc(lease).get()).get("balance");
const reminded = async (date: string) => (await queueReminders(db, new Date(`${date}T05:00:00Z`)))[AG];

test("moving in on the 23rd: due that day, not on the 10th", async () => {
  await A.set({ name: "Move-in test", settings: { dueDay: 5 } });
  await A.collection("landlords").doc("l").set({ name: "L", dueDay: 10, penalty: { enabled: true, type: "flat", value: 50_000, graceDays: 2 } });
  await A.collection("units").doc("KS-7").set({ status: "vacant", landlordId: "l", label: "KS-7" });
  // 00:05 on 23 Dec in Nairobi is still 22 Dec in UTC.
  const r = await startLease(db, sink, AG, "KS-7", {
    tenantName: "Kiprono Testa", phone: "0700000011", rentCents: 2_000_000, depositCents: 2_000_000, startDate: "2026-12-23",
  }, "test", new Date("2026-12-22T21:05:00Z"));
  lease = r.leaseId;
  assert.equal((await balance()).oldestUnpaidDue, "2026-12-23");
  assert.equal((await A.collection("units").doc("KS-7").get()).get("balance.oldestUnpaidDue"), "2026-12-23");
});

test("no late fee on arrival; one after their own grace days", async () => {
  for (const d of ["2026-12-23", "2026-12-25"]) assert.equal((await applyPenalties(db, d, AG))[AG], 0, d);
  assert.equal((await applyPenalties(db, "2026-12-26", AG))[AG], 1);
  assert.equal((await applyPenalties(db, "2026-12-27", AG))[AG], 0, "once");
});

test("no reminder about a due date before they moved in; the next month's go out as usual", async () => {
  assert.equal(await reminded("2026-12-11"), 0);
  assert.equal(await reminded("2026-12-15"), 0);
  await generateInvoices(db, "2027-01", { agencyId: AG });
  assert.equal(await reminded("2027-01-07"), 1);
  assert.equal(await reminded("2027-01-11"), 1);
});

test("a tenancy entered late is due on the day it is entered", async () => {
  await A.collection("units").doc("KS-8").set({ status: "vacant", landlordId: "l", label: "KS-8" });
  const r = await startLease(db, sink, AG, "KS-8", {
    tenantName: "Late Entry", phone: "0700000012", rentCents: 100_000, depositCents: 0, startDate: "2026-12-02",
  }, "test", new Date("2026-12-20T09:00:00Z"));
  assert.equal((await A.collection("invoices").doc(r.moveInInvoiceId).get()).get("dueDate"), "2026-12-20");
});

test("the repair dates older bills from their invoices, once, and leaves the money alone", async () => {
  const before = await balance();
  const entries = await A.collection("leases").doc(lease).collection("ledgerEntries").get();
  for (const e of entries.docs) await e.ref.update({ dueDate: FieldValue.delete() });
  await A.collection("leases").doc(lease).update({ "balance.oldestUnpaidDue": FieldValue.delete() });
  assert.equal((await backfillDueDates(db, AG, lease, true)).fixed, entries.size);
  assert.equal((await balance()).oldestUnpaidDue, undefined, "a dry run writes nothing");
  assert.equal((await backfillDueDates(db, AG, lease)).fixed, entries.size);
  assert.deepEqual(await balance(), before);
  assert.equal((await backfillDueDates(db, AG, lease)).fixed, 0);
});
