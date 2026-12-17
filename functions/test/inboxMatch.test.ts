import { test } from "node:test";
import assert from "node:assert/strict";
import { accountFit, checkAllocations, MatchCandidate, partIds, payerKey, phoneLast3, suggestMatches, typedKeys } from "../src/domain/inboxMatch";

const c = (unitId: string, tenantName: string, extra: Partial<MatchCandidate> = {}): MatchCandidate => ({
  unitId, leaseId: `${unitId}-L1`, landlordId: "baraka", propertyName: "Sunrise Court", tenantName,
  phones: [], rentCents: 6_500_00, owedCents: 0, former: false, ...extra,
});
const units = [
  c("SC-101", "Amani Demo", { phones: ["254700000001"] }),
  c("SC-102", "Chebet Jepkosgei", { phones: ["254700000123"], owedCents: 3_000_00 }),
  c("SC-103", "Otieno Demo"),
  c("SC-104", "Wanjiru Sample", { rentCents: 7_000_00 }),
  c("KS-3", "Kamau Traders (demo)", { rentCents: 12_000_00, propertyName: "Kilima Shops" }),
  c("KS-4", "Kamau Traders (demo)", { rentCents: 15_000_00, propertyName: "Kilima Shops" }),
  c("JF-101", "Nekesa Mfano", { landlordId: "mwangaza", propertyName: "Jacaranda Flats" }),
];

test("what the tenant typed, read loosely", () => {
  assert.deepEqual(typedKeys("room SC 1O2"), ["SC1O2", "SC102"]);
  assert.equal(accountFit("sc-102", "SC-102"), "exact");
  assert.equal(accountFit("SC 1O2", "SC-102"), "exact");
  assert.equal(accountFit("SC10", "SC-102"), "close");
  assert.equal(accountFit("CS102", "SC-102"), null); // two letters swapped is two edits
  assert.equal(accountFit("room 102", "SC-102"), "room");
  assert.equal(accountFit("rent", "SC-102"), null);
});

test("a typo in the account with the rent amount is a strong match", () => {
  const s = suggestMatches({ nameAsWritten: "CHEBET J", accountAsTyped: "SC 1O2", amountCents: 3_000_00, landlordId: "baraka" }, units);
  assert.equal(s[0].unitId, "SC-102");
  assert.equal(s[0].level, "strong");
  assert.ok(s[0].reasons.some((r) => r.includes("Clears exactly")));
});

test("a rare first name plus the last three phone digits, no account typed", () => {
  const s = suggestMatches({ nameAsWritten: "CHEBET", phoneLast3: "123", amountCents: 6_500_00 }, units);
  assert.equal(s[0].unitId, "SC-102");
  assert.equal(s[0].level, "strong");
});

test("a shared surname alone is never a strong match", () => {
  const s = suggestMatches({ nameAsWritten: "PETER DEMO", amountCents: 6_500_00 }, units);
  assert.ok(s.every((x) => x.level !== "strong"));
});

test("the same amount alone is not a suggestion", () => {
  assert.deepEqual(suggestMatches({ nameAsWritten: "JOHN MWANGI", amountCents: 6_500_00 }, units), []);
});

test("money on one landlord's paybill only goes to that landlord's units", () => {
  const s = suggestMatches({ nameAsWritten: "NEKESA MFANO", landlordId: "baraka" }, units);
  assert.ok(s.every((x) => x.unitId !== "JF-101"));
});

test("two units that fit equally are flagged, not strong", () => {
  const s = suggestMatches({ nameAsWritten: "KAMAU TRADERS", accountAsTyped: "KS", amountCents: 27_000_00 }, units);
  assert.deepEqual(s.map((x) => x.unitId).sort(), ["KS-3", "KS-4"]);
  assert.ok(s.every((x) => x.level !== "strong"));
});

test("one payment for two units: the pair is flagged for a split, and neither is strong", () => {
  const s = suggestMatches({ nameAsWritten: "KAMAU", accountAsTyped: "KS 3 4", amountCents: 27_000_00, landlordId: "baraka" }, units);
  const ks3 = s.find((x) => x.unitId === "KS-3")!;
  assert.equal(ks3.splitWith, "KS-4");
  assert.ok(s.every((x) => x.level !== "strong"));
});

test("only the best suggestion can be strong", () => {
  const two = [c("SC-206", "Mwende Mfano"), c("SC-406", "Nekesa Mfano")];
  const s = suggestMatches({ nameAsWritten: "MWENDE MFANO", accountAsTyped: "SC 2O6", amountCents: 6_500_00 }, two);
  assert.equal(s[0].unitId, "SC-206");
  assert.equal(s[0].level, "strong");
  assert.notEqual(s[1].level, "strong");
});

test("memory: a payer matched before is suggested again", () => {
  const memory = { [payerKey("JOHN MWANGI")]: [{ unitId: "SC-104", leaseId: "SC-104-L1", at: "2026-11-05" }] };
  const s = suggestMatches({ nameAsWritten: "John  Mwangi", amountCents: 7_000_00 }, units, memory);
  assert.equal(s[0].unitId, "SC-104");
  assert.equal(s[0].level, "likely");
});

test("a former tenancy is suggested only while it still owes", () => {
  const former = [...units, c("SC-105", "Barasa Kielelezo", { leaseId: "SC-105-L1", former: true, owedCents: 4_000_00 }),
    c("SC-106", "Barasa Kielelezo", { leaseId: "SC-106-L1", former: true, owedCents: 0 })];
  const s = suggestMatches({ nameAsWritten: "BARASA KIELELEZO", amountCents: 4_000_00 }, former);
  assert.deepEqual(s.map((x) => x.unitId), ["SC-105"]);
  assert.ok(s[0].former);
});

test("a split must add up to the payment", () => {
  assert.equal(checkAllocations(27_000_00, [{ unitId: "KS-3", amountCents: 12_000_00 }, { unitId: "KS-4", amountCents: 15_000_00 }]), null);
  assert.match(checkAllocations(27_000_00, [{ unitId: "KS-3", amountCents: 12_000_00 }])!, /add up/);
  assert.match(checkAllocations(100, [{ unitId: "KS-3", amountCents: 50 }, { unitId: "KS-3", amountCents: 50 }])!, /twice/);
  assert.equal(checkAllocations(100, [{ unitId: "KS-3", amountCents: 50 }, { unitId: "KS-3", leaseId: "KS-3-L1", amountCents: 50 }]), null);
  assert.deepEqual(partIds("TKD0000205", 3), ["TKD0000205", "TKD0000205-2", "TKD0000205-3"]);
});

test("phone digits from M-Pesa, masked or hashed", () => {
  assert.equal(phoneLast3("254712345678"), "678");
  assert.equal(phoneLast3("2547*****678"), "678");
  assert.equal(phoneLast3("0712 XXX 678"), "678");
  assert.equal(phoneLast3("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"), null);
  assert.equal(phoneLast3(null), null);
});
