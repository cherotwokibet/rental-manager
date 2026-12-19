import { test } from "node:test";
import assert from "node:assert/strict";
import { ALL_BUILDINGS, checkChange, coversBuilding, inviteText, kenyanMobile, localPhone, memberInput, memberStatus, siteFor } from "../src/domain/team";

const PROPS = ["kil-a", "kil-b"];

test("Kenyan mobiles in any usual form", () => {
  for (const s of ["0712 345 678", "712345678", "254712345678", "+254 712-345-678"]) assert.equal(kenyanMobile(s), "+254712345678");
  assert.equal(kenyanMobile("0110123456"), "+254110123456");
  assert.equal(kenyanMobile("020 123 4567"), null);
  assert.equal(kenyanMobile("+14155550100"), null);
  assert.equal(localPhone("+254712345678"), "0712 345 678");
});

test("an invite needs a name, a way to sign in and a role", () => {
  assert.throws(() => memberInput({ name: "J", email: "j@x.co.ke", role: "admin" }, PROPS), /name/);
  assert.throws(() => memberInput({ name: "Jane", role: "admin" }, PROPS), /email address or a mobile/);
  assert.throws(() => memberInput({ name: "Jane", email: "jane@", role: "admin" }, PROPS), /email address does not/);
  assert.throws(() => memberInput({ name: "Jane", phone: "12345", role: "admin" }, PROPS), /Safaricom or Airtel/);
  assert.throws(() => memberInput({ name: "Jane", email: "j@x.co.ke", role: "tenant" }, PROPS), /Choose a role/);
  const m = memberInput({ name: "  Jane   Wanjiku ", email: "Jane@X.co.ke", role: "accounts", propertyIds: ["kil-a"] }, PROPS);
  assert.deepEqual(m, { name: "Jane Wanjiku", email: "jane@x.co.ke", phone: null, role: "accounts", propertyIds: [] });
});

test("caretakers need known buildings", () => {
  assert.throws(() => memberInput({ name: "Otieno", phone: "0712345678", role: "caretaker" }, PROPS), /Pick the buildings/);
  assert.throws(() => memberInput({ name: "Otieno", phone: "0712345678", role: "caretaker", propertyIds: ["nope"] }, PROPS), /Unknown building/);
  const m = memberInput({ name: "Otieno", phone: "0712345678", role: "caretaker", propertyIds: ["kil-b", "kil-a", "kil-b"] }, PROPS);
  assert.deepEqual(m.propertyIds, ["kil-a", "kil-b"]);
  assert.equal(m.phone, "+254712345678");
});

test("caretakers for many buildings: All buildings, and a size limit on picking one by one", () => {
  const all = memberInput({ name: "Otieno", phone: "0712345678", role: "caretaker", propertyIds: ["kil-a", ALL_BUILDINGS] }, PROPS);
  assert.deepEqual(all.propertyIds, [ALL_BUILDINGS]);
  assert.equal(coversBuilding(all.propertyIds, "any-new-building"), true);
  assert.equal(coversBuilding(["kil-a"], "kil-a"), true);
  assert.equal(coversBuilding(["kil-a"], "kil-b"), false);
  assert.equal(coversBuilding(undefined, "kil-a"), false);
  const many = Array.from({ length: 60 }, (_, i) => `landlord-number-${i}-court`);
  assert.throws(() => memberInput({ name: "Otieno", phone: "0712345678", role: "caretaker", propertyIds: many }, many), /too many buildings to pick one by one \(60\)/);
  const some = many.slice(0, 20);
  assert.equal(memberInput({ name: "Otieno", phone: "0712345678", role: "caretaker", propertyIds: some }, many).propertyIds.length, 20);
  const invite = (b: string[]) => inviteText({ name: "Otieno", agencyName: "Graneko", role: "caretaker", email: null, phone: "+254712345678", appUrl: "https://c.test", buildings: b });
  assert.match(invite([ALL_BUILDINGS]), /as caretaker for all our buildings\./);
  assert.match(invite(["A", "B", "C", "D", "E", "F", "G"]), /for 7 buildings, including A, B and C\./);
  assert.match(invite(["A", "B"]), /for A and B\./);
});

test("the invite says how to sign in, with no password or link that expires", () => {
  const byEmail = inviteText({ name: "Jane Wanjiku", agencyName: "Graneko", role: "accounts", email: "jane@x.co.ke", phone: null, appUrl: "https://app.test" });
  assert.match(byEmail, /^Hello Jane, you have been added to Graneko on the rental manager as office accounts\./);
  assert.match(byEmail, /First time\? Set your password".*jane@x\.co\.ke/);
  const byPhone = inviteText({ name: "Otieno", agencyName: "Graneko", role: "caretaker", email: null, phone: "+254712345678", appUrl: "https://app.test", buildings: ["Kilimani A", "Kilimani B"] });
  assert.match(byPhone, /as caretaker for Kilimani A and Kilimani B\./);
  assert.match(byPhone, /Sign in with your phone" and enter 0712 345 678/);
  assert.doesNotMatch(byPhone, /office staff only/);
});

test("office staff need an email: the office link has no phone sign-in", () => {
  assert.throws(() => memberInput({ name: "Jane", phone: "0712345678", role: "admin" }, PROPS), /office link: add their email/);
  assert.throws(() => memberInput({ name: "Jane", phone: "0712345678", role: "accounts" }, PROPS), /office link/);
  assert.equal(memberInput({ name: "Jane", email: "j@x.co.ke", phone: "0712345678", role: "admin" }, PROPS).phone, "+254712345678");
});

test("staff are sent the private office link, caretakers the public app", () => {
  const sites = { office: "https://office.test", resident: "https://app.test" };
  assert.equal(siteFor("admin", sites), "https://office.test");
  assert.equal(siteFor("accounts", sites), "https://office.test");
  assert.equal(siteFor("caretaker", sites), "https://app.test");
  assert.equal(siteFor("caretaker", { ...sites, caretaker: "https://caretakers.test" }), "https://caretakers.test");
  assert.equal(siteFor("admin", { ...sites, caretaker: "https://caretakers.test" }), "https://office.test");
  const staff = inviteText({ name: "Jane", agencyName: "Graneko", role: "admin", email: "jane@x.co.ke", phone: "+254712345678", appUrl: sites.office });
  assert.match(staff, /Open https:\/\/office\.test and tap "First time\? Set your password"/);
  assert.doesNotMatch(staff, /Sign in with your phone/, "no phone sign-in on the office link");
  assert.match(staff, /Graneko office staff only\. Bookmark it and do not share it\./);
  const caretaker = inviteText({ name: "Otieno", agencyName: "Graneko", role: "caretaker", email: "o@x.co.ke", phone: "+254712345678", appUrl: sites.resident });
  assert.match(caretaker, /Or tap "Sign in with your phone"/);
});

test("nobody locks themselves out, and the owner is left alone", () => {
  assert.throws(() => checkChange({ uid: "a" }, { uid: "a" }, "disable"), /your own access/);
  assert.throws(() => checkChange({ uid: "a" }, { uid: "a" }, "role"), /your own access/);
  assert.doesNotThrow(() => checkChange({ uid: "a" }, { uid: "a" }, "edit"));
  assert.throws(() => checkChange({ uid: "a" }, { uid: "o", owner: true }, "remove"), /owner/);
  assert.doesNotThrow(() => checkChange({ uid: "a" }, { uid: "o", owner: true }, "resend"));
  assert.doesNotThrow(() => checkChange({ uid: "a" }, { uid: "b" }, "remove"));
});

test("status: invited until the first sign-in", () => {
  assert.equal(memberStatus({ disabled: false, lastSignIn: null }), "invited");
  assert.equal(memberStatus({ disabled: false, lastSignIn: "2026-12-10T08:00:00Z" }), "active");
  assert.equal(memberStatus({ disabled: true, lastSignIn: null }), "disabled");
});

test("signed in: the first sign-in counts even in the same second as the invite", async () => {
  const { signedInAt } = await import("../src/team");
  const t = "Thu, 10 Dec 2026 09:23:53 GMT";
  assert.equal(signedInAt({ creationTime: t, lastSignInTime: t, lastRefreshTime: null }), null, "emulator: created, never signed in");
  assert.equal(signedInAt({ creationTime: t, lastSignInTime: null, lastRefreshTime: null }), null, "production: never signed in");
  assert.equal(signedInAt({ creationTime: t, lastSignInTime: t, lastRefreshTime: t }), "2026-12-10T09:23:53.000Z");
  assert.equal(signedInAt({ creationTime: t, lastSignInTime: "Thu, 10 Dec 2026 10:00:00 GMT", lastRefreshTime: null }), "2026-12-10T10:00:00.000Z");
});
