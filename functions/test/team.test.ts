import { test } from "node:test";
import assert from "node:assert/strict";
import { checkChange, inviteText, kenyanMobile, localPhone, memberInput, memberStatus } from "../src/domain/team";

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

test("the invite says how to sign in, with no password or link that expires", () => {
  const byEmail = inviteText({ name: "Jane Wanjiku", agencyName: "Graneko", role: "accounts", email: "jane@x.co.ke", phone: null, appUrl: "https://app.test" });
  assert.match(byEmail, /^Hello Jane, you have been added to Graneko on the rental manager as office accounts\./);
  assert.match(byEmail, /First time\? Set your password".*jane@x\.co\.ke/);
  const byPhone = inviteText({ name: "Otieno", agencyName: "Graneko", role: "caretaker", email: null, phone: "+254712345678", appUrl: "https://app.test", buildings: ["Kilimani A", "Kilimani B"] });
  assert.match(byPhone, /as caretaker for Kilimani A and Kilimani B\./);
  assert.match(byPhone, /Sign in with your phone" and enter 0712 345 678/);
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
