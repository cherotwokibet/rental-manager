import { test } from "node:test";
import assert from "node:assert/strict";
import { AdvertError, advertHash, advertPhotoPaths, advertTitle, allowedUrl, guessKind, homeKind, parseConnectionCode, parsePin, toAppListing } from "../src/domain/advert";

const code = (o: object) => `rpc1.${Buffer.from(JSON.stringify(o)).toString("base64url")}`;
const URL_ = "https://europe-west1-homes.cloudfunctions.net/partnerApi";
const KEY = `abcdefghij0123456789.${"k".repeat(43)}`;

test("a connection code: pasted with stray spaces it works; anything else is refused", () => {
  const good = code({ u: URL_, k: KEY });
  assert.deepEqual(parseConnectionCode(` ${good.slice(0, 40)}\n${good.slice(40)} `), { url: URL_, key: KEY });
  for (const bad of [undefined, "", "hello", "rpc1.zzzzzzzzzzzzzzzzzzzzzzzzz", code({ u: URL_ }), code({ u: URL_, k: "x y" })]) assert.throws(() => parseConnectionCode(bad), AdvertError);
});

test("a code cannot point the server at another address", () => {
  for (const u of ["http://169.254.169.254/x", "https://evil.example/x", "https://evilcloudfunctions.net/x", "http://a.run.app/", "https://a.run.app:8443/", "https://u:p@a.run.app/", "http://127.0.0.1:5001/p", "file:///etc/passwd", "x"]) {
    assert.equal(allowedUrl(u), false, u);
  }
  assert.ok(allowedUrl(URL_) && allowedUrl("https://partnerapi-abc.a.run.app/"));
  assert.ok(allowedUrl("https://api.homes.example/p", { hosts: ["api.homes.example"] }));
  assert.ok(allowedUrl("http://127.0.0.1:5001/p", { local: true }), "emulators only");
});

test("the kind of home is guessed from what staff typed", () => {
  const g = (t: string | null, use: "residential" | "commercial" = "residential") => { const k = guessKind(t, use); return [k.type, k.commercialUse, k.beds]; };
  assert.deepEqual(g("2 bedroom"), ["apartment", null, 2]);
  assert.deepEqual(g("Two bedroom maisonette"), ["maisonette", null, 2]);
  assert.deepEqual(g("3BR"), ["apartment", null, 3]);
  assert.deepEqual(g("Bedsitter"), ["bedsitter", null, 0]);
  assert.deepEqual(g("Bed-sitter"), ["bedsitter", null, 0]);
  assert.deepEqual(g("Single room"), ["single-room", null, 0]);
  assert.deepEqual(g("Godown"), ["commercial", "warehouse", 0]);
  assert.deepEqual(g(null, "commercial"), ["commercial", "shop", 0]);
  assert.deepEqual(g(null), ["apartment", null, 1]);
});

test("the form's kind of home is checked", () => {
  assert.deepEqual(homeKind({ type: "apartment", beds: 2, baths: 1 }), { type: "apartment", commercialUse: null, beds: 2, baths: 1 });
  assert.equal(homeKind({ type: "studio", beds: 3, baths: 1 }).beds, 0);
  for (const bad of [{}, { type: "castle" }, { type: "toString" }, { type: "apartment", beds: 1.5, baths: 1 }, { type: "commercial", commercialUse: "zoo" }]) assert.throws(() => homeKind(bad), AdvertError);
});

test("a map pin from Google Maps, or none", () => {
  assert.deepEqual(parsePin("-1.2921, 36.7856"), { lat: -1.2921, lng: 36.7856 });
  assert.deepEqual(parsePin("https://www.google.com/maps/place/X/@-1.30,36.70,17z/data=!3d-1.2921!4d36.7856"), { lat: -1.2921, lng: 36.7856 }, "the place, not the middle of the screen");
  assert.equal(parsePin("  "), null);
  assert.throws(() => parsePin("36.7856, -1.2921"), /outside Kenya/);
  assert.throws(() => parsePin("Kilimani"), /should look like/);
});

const unit = {
  propertyName: "Acacia Court", floor: "2", baseRentCents: 4_500_000, depositCents: 9_000_000, status: "vacant" as const, moveOutDate: null,
  charges: [{ kind: "service", amountCents: 300_000 }, { kind: "garbage", name: "Garbage", amountCents: 50_000 }],
  tenantName: "Barasa Testa", phone: "0700000000", balance: { totalCents: 780_000 }, code: "AC-1",
};
const details = { kind: { type: "apartment" as const, commercialUse: null, beds: 2, baths: 1 }, description: "Bright.", area: "kilimani", pin: null };

test("the listing: shillings, deposit in months, charges; nothing about the tenant and no unit code", () => {
  const l = toAppListing(unit, details);
  assert.deepEqual(l, {
    title: "2 bedroom apartment at Acacia Court", type: "apartment", beds: 2, baths: 1, priceKES: 45000, depositMonths: 2, serviceChargeKES: 3000,
    extraCharges: [{ name: "Garbage", amountKES: 500, per: "month" }], area: "kilimani", estate: "Acacia Court", description: "Bright.",
  });
  assert.doesNotMatch(JSON.stringify(l), /Barasa|0700|780|AC-1/);
  assert.match(toAppListing({ ...unit, status: "notice", moveOutDate: "2026-12-31" }, details).description!, /Available from 31 December 2026\./);
  assert.throws(() => toAppListing({ ...unit, baseRentCents: 0 }, details), /rent first/);
  assert.throws(() => toAppListing(unit, { ...details, area: "" }), /area/);
  assert.equal(advertTitle({ type: "commercial", commercialUse: "shop", beds: 0, baths: 0 }, "Acacia Court"), "Shop at Acacia Court");
});

test("the hash changes with the rent or a photo, not otherwise", () => {
  const h = advertHash(toAppListing(unit, details), ["a"]);
  assert.equal(advertHash(toAppListing({ ...unit, floor: "9" }, details), ["a"]), h);
  assert.notEqual(advertHash(toAppListing({ ...unit, baseRentCents: 4_600_000 }, details), ["a"]), h);
  assert.notEqual(advertHash(toAppListing(unit, details), ["a", "b"]), h);
});

test("photos are this unit's own", () => {
  const ok = "unitPhotos/demo/AC-1/1.jpg";
  assert.deepEqual(advertPhotoPaths([ok, ok], "demo", "AC-1"), [ok]);
  for (const bad of ["unitPhotos/other/AC-1/1.jpg", "unitPhotos/demo/AC-2/1.jpg", "unitPhotos/demo/AC-1/../AC-2/1.jpg", "agreements/demo/x/1.pdf"]) assert.throws(() => advertPhotoPaths([bad], "demo", "AC-1"), AdvertError);
  assert.throws(() => advertPhotoPaths(Array.from({ length: 13 }, (_, i) => `unitPhotos/demo/AC-1/${i}.jpg`), "demo", "AC-1"), /At most/);
});
