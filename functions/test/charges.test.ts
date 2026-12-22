import { test } from "node:test";
import assert from "node:assert/strict";
import { chargeName, chargesFromList, chargeTypeId, chargeTypeName, monthlyLines, penaltyCents, penaltyDate, validatePenalty, PENALTY_OFF } from "../src/domain/charges";
import { buildStatement } from "../src/domain/statement";

test("monthly bill: rent then service charge and garbage", () => {
  const l = monthlyLines(800_000, [{ kind: "service", amountCents: 50_000 }, { kind: "garbage", amountCents: 20_000 }, { kind: "garbage", amountCents: 0 }], "2027-02");
  assert.deepEqual(l.map((x) => [x.account, x.amountCents, x.description]), [
    ["rent", 800_000, "Rent 2027-02"], ["service", 50_000, "Service charge 2027-02"], ["service", 20_000, "Garbage collection 2027-02"],
  ]);
});

test("penalty rule", () => {
  const on = { enabled: true, type: "percent" as const, value: 1000, graceDays: 2 };
  assert.equal(penaltyDate("2027-01", 5, 2), "2027-01-08");
  assert.equal(penaltyDate("2027-01", 5, 0), "2027-01-06", "never on the last day to pay itself");
  assert.equal(penaltyCents(on, 750_000), 75_000);
  assert.equal(penaltyCents({ ...on, type: "flat", value: 50_000 }, 1), 50_000);
  assert.equal(penaltyCents(PENALTY_OFF, 750_000), 0);
  assert.equal(penaltyCents(on, 0), 0);
  assert.deepEqual(validatePenalty(on), []);
  assert.equal(validatePenalty({ ...on, value: 2500 }).length, 1);
  assert.equal(validatePenalty({ ...on, graceDays: 40 }).length, 1);
});

test("statement: service charge and penalties go to the landlord without commission", () => {
  const s = buildStatement({
    landlord: { id: "x", name: "X", commission: { rateBps: 1000, basis: "rent_collected", flatMonthlyCents: 0, vatBps: 0, effectiveFrom: "2026-01", placeholder: false }, residency: "resident", mriWithholding: false },
    period: "2027-02", units: [{ code: "A", use: "residential", tenantName: null, balanceCents: 0 }], billed: [], expenses: [],
    collected: [{ unitId: "A", account: "rent", amountCents: 800_000 }, { unitId: "A", account: "service", amountCents: 70_000 }, { unitId: "A", account: "penalty", amountCents: 75_000 }],
  });
  assert.equal(s.totals.commissionCents, 80_000);
  assert.equal(s.totals.netPayoutCents, 800_000 + 70_000 + 75_000 - 80_000);
});

test("payment terms: landlord's own day and fee win over the agency's; an exempt lease has no fee", async () => {
  const { paymentTerms, lateFeeText, validateDueDay } = await import("../src/domain/charges");
  const agency = { dueDay: 5, penalty: { enabled: true, type: "percent" as const, value: 1000, graceDays: 2 } };
  assert.equal(paymentTerms(agency).dueDay, 5);
  assert.equal(paymentTerms(undefined).dueDay, 5);
  const own = paymentTerms(agency, { dueDay: 10, penalty: { enabled: true, type: "flat", value: 50_000, graceDays: 0 } });
  assert.deepEqual([own.dueDay, own.penalty.type, own.source.penalty], [10, "flat", "landlord"]);
  const noFee = paymentTerms(agency, { penalty: { enabled: false, type: "percent", value: 0, graceDays: 0 } });
  assert.deepEqual([noFee.dueDay, noFee.penalty.enabled], [5, false]);
  const exempt = paymentTerms(agency, null, { penaltyExempt: true });
  assert.deepEqual([exempt.penalty.enabled, exempt.source.penalty], [false, "lease"]);
  assert.equal(lateFeeText(agency.penalty, "2027-01", 5), "A late fee of 10% of unpaid rent is added if rent is still unpaid on 8 Jan.");
  assert.equal(lateFeeText(own.penalty, "2027-01", 10), "A late fee of KES 500 is added if rent is still unpaid on 11 Jan.");
  assert.equal(lateFeeText(noFee.penalty, "2027-01", 5), null);
  assert.equal(validateDueDay(28), null);
  assert.ok(validateDueDay(29));
});

test("custom charge types: named lines on the bill, on the service account", () => {
  const l = monthlyLines(800_000, [{ kind: "security", name: "Security", amountCents: 30_000 }, { kind: "parking", amountCents: 10_000 }], "2027-02");
  assert.deepEqual(l.slice(1).map((x) => [x.account, x.description]), [["service", "Security 2027-02"], ["service", "parking 2027-02"]]);
  assert.equal(chargeName({ kind: "garbage" }), "Garbage collection");
});

test("charges typed by staff", () => {
  assert.deepEqual(chargesFromList([
    { kind: "service", amountKes: "1,500" }, { kind: "garbage", amountKes: 0 }, { kind: "security", name: " Night  guard ", amountKes: 300 },
  ]), [
    { kind: "service", name: "Service charge", amountCents: 150_000 },
    { kind: "security", name: "Night guard", amountCents: 30_000 },
  ]);
  assert.deepEqual(chargesFromList(undefined), []);
  assert.throws(() => chargesFromList([{ kind: "service", amountKes: 1 }, { kind: "service", amountKes: 2 }]), /twice/);
  assert.throws(() => chargesFromList([{ kind: "service", amountKes: -1 }]), /zero or more/);
  assert.throws(() => chargesFromList([{ kind: "Bad Id", amountKes: 1 }]), /charge type/);
});

test("new charge type names", () => {
  assert.equal(chargeTypeName("  Security   & CCTV "), "Security & CCTV");
  assert.equal(chargeTypeId("Security & CCTV"), "security-cctv");
  assert.throws(() => chargeTypeName("x"), /Type a name/);
  assert.throws(() => chargeTypeName("Deposit top-up"), /own place/);
});

test("late fee on a move-in bill waits for its own due date and grace days", async () => {
  const { billPenaltyDate } = await import("../src/domain/charges");
  const terms = { dueDay: 10, penalty: { graceDays: 2 } };
  assert.equal(billPenaltyDate("2026-12", terms), "2026-12-13");
  assert.equal(billPenaltyDate("2026-12", terms, "2026-12-10"), "2026-12-13");
  assert.equal(billPenaltyDate("2026-12", terms, "2026-12-23"), "2026-12-26", "moved in after the due day");
  assert.equal(billPenaltyDate("2026-12", terms, "2026-12-30"), "2027-01-02", "grace runs into the next month");
  assert.equal(billPenaltyDate("2026-12", terms, "2026-12-01"), "2026-12-13", "moved in before it: the usual date");
});
