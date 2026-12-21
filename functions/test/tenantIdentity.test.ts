import { test } from "node:test";
import assert from "node:assert/strict";
import { canTakeFromFormer, clashMessage, idKey, joinProblem, nameKey, sameName, samePersonProblem, sharedDetails, showPhone, storedPhoneForms } from "../src/domain/tenantIdentity";

test("ID numbers compare without spaces, dashes or case", () => {
  assert.equal(idKey(" 12 345-678 "), "12345678");
  assert.equal(idKey("a1234567"), "A1234567");
  assert.equal(idKey("12"), null);
  assert.equal(idKey(null), null);
});

test("a phone is found however it was stored", () => {
  assert.deepEqual(storedPhoneForms("254788999888"), ["254788999888", "0788999888", "+254788999888"]);
  assert.equal(showPhone("254788999888"), "0788 999 888");
});

test("clash message names the other tenant and the way out", () => {
  const m = clashMessage([{ tenantId: "t1", name: "John Kibera", fields: ["email"], units: ["KS-5"], formerUnits: [], sameName: true }]);
  assert.match(m, /John Kibera \(KS-5\) already has this email/);
  assert.match(m, /Same person/);
  const two = clashMessage([{ tenantId: "t1", name: "A", fields: ["phone", "email"], units: ["X-1", "X-2"], formerUnits: [] }]);
  assert.match(two, /A \(X-1 and X-2\) already has this phone and email/);
  const former = clashMessage([{ tenantId: "t1", name: "B", fields: ["phone"], units: [], formerUnits: ["Y-1"], sameName: true }]);
  assert.match(former, /B, a former tenant of Y-1/);
  assert.match(former, /returning tenant/);
});

test("only a former tenant's phone or email can be handed on, never an ID number", () => {
  const former = { tenantId: "t", name: "B", fields: ["phone" as const], units: [], formerUnits: ["Y-1"] };
  assert.equal(canTakeFromFormer([former]), true);
  assert.equal(canTakeFromFormer([{ ...former, fields: ["idNumber"] }]), false);
  assert.equal(canTakeFromFormer([{ ...former, units: ["Y-2"] }]), false);
  assert.equal(canTakeFromFormer([]), false);
});

test("names compare without case, punctuation, spacing or word order", () => {
  assert.equal(nameKey("  Kibera,  JOHN "), "john kibera");
  assert.ok(sameName("John Kibera", "kibera john"));
  assert.ok(!sameName("John Kibera", "Wairimu Stores (demo)"));
  assert.ok(!sameName("", ""));
});

test("a different name is never offered as the same person", () => {
  const m = clashMessage([{ tenantId: "t1", name: "John Kibera", fields: ["email"], units: ["KS-5"], formerUnits: [], sameName: false }]);
  assert.match(m, /names are different, so this is a different person/);
  assert.doesNotMatch(m, /Same person/);
});

test("records join only with the same name and agreeing ID numbers", () => {
  const n = "John Kibera";
  assert.match(joinProblem({ name: n, idNumber: "123 456" }, { name: n, idNumber: "999999" })!, /different people/);
  assert.equal(joinProblem({ name: n, idNumber: "123456" }, { name: "kibera john", idNumber: "123 456" }), null);
  assert.equal(joinProblem({ name: n, idNumber: null }, { name: n, idNumber: "123456" }), null);
  assert.match(joinProblem({ name: "Wairimu Stores (demo)" }, { name: "Chebet Enterprises (demo)" })!, /names are different/);
});

test("same person when letting: same name, and only details already on their record", () => {
  const rec = { name: "John Kibera", phones: ["254788999888"], email: "john@x.com", idNumber: "12345678" };
  assert.equal(samePersonProblem({ name: "JOHN KIBERA", phone: "254788999888", email: "John@x.com", idNumber: "12 345 678" }, rec), null);
  assert.equal(samePersonProblem({ name: "John Kibera", phone: "254788999888" }, rec), null);
  assert.match(samePersonProblem({ name: "Peter Otieno", phone: "254788999888" }, rec)!, /different person/);
  assert.match(samePersonProblem({ name: "John Kibera", phone: "254711111111", email: "other@x.com" }, rec)!, /phone and email typed are not/);
});

test("month-end check finds details shared by current tenants only", () => {
  const rows = [
    { tenantId: "a", name: "John Kibera", units: ["KS-5"], phones: ["254788999888"], email: "kib@x.com", idNumber: null },
    { tenantId: "b", name: "Wairimu Stores", units: ["KS-8"], phones: ["0700000042"], email: "KIB@x.com", idNumber: null },
    { tenantId: "c", name: "Old", units: [], phones: ["254788999888"], email: null, idNumber: null },
    { tenantId: "d", name: "Two units", units: ["A-1", "A-2"], phones: ["0711111111"], email: null, idNumber: "1234 5678" },
    { tenantId: "e", name: "Other", units: ["B-1"], phones: ["+254711111111"], email: null, idNumber: "12345678" },
  ];
  const s = sharedDetails(rows);
  assert.equal(s.length, 3);
  const email = s.find((d) => d.field === "email")!;
  assert.deepEqual(email.tenants.map((t) => t.tenantId).sort(), ["a", "b"]);
  assert.ok(s.find((d) => d.field === "phone" && d.tenants.length === 2 && d.tenants.some((t) => t.tenantId === "e")));
  assert.ok(s.find((d) => d.field === "idNumber"));
  assert.ok(!s.some((d) => d.tenants.some((t) => t.tenantId === "c")));
});
