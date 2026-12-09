import { test } from "node:test";
import assert from "node:assert/strict";
import { canOpen, extendUntil, isPassCode, nairobiDateTime, newPassCode, passInvite, rewriteAgency, sandboxShortcode, swapPaybills } from "../src/domain/demoPass";

const now = new Date("2026-12-08T10:00:00Z");
const later = new Date("2026-12-08T14:28:00Z");

test("a pass code is 12 letters and digits", () => {
  const c = newPassCode(new Uint8Array(12).map((_, i) => i * 21));
  assert.equal(c.length, 12);
  assert.ok(isPassCode(c));
  assert.ok(!isPassCode("../x"));
});

test("the first device keeps the pass; another device is refused", () => {
  assert.deepEqual(canOpen({ until: later, device: null }, "device-aaaaaaaaaaaa", now), { ok: true, bindDevice: true });
  assert.deepEqual(canOpen({ until: later, device: "device-aaaaaaaaaaaa" }, "device-aaaaaaaaaaaa", now), { ok: true, bindDevice: false });
  const other = canOpen({ until: later, device: "device-aaaaaaaaaaaa" }, "device-bbbbbbbbbbbb", now);
  assert.equal(other.ok, false);
  assert.equal(!other.ok && other.code, "other-device");
});

test("an ended pass opens nowhere", () => {
  const r = canOpen({ until: now, device: null }, "device-aaaaaaaaaaaa", now);
  assert.equal(!r.ok && r.code, "ended");
  const ended = canOpen({ until: later, endedAt: now, device: null }, "device-aaaaaaaaaaaa", now);
  assert.equal(!ended.ok && ended.code, "ended");
});

test("more time counts from the end, or from now when it has passed", () => {
  assert.equal(extendUntil(later, 24, now).toISOString(), "2026-12-09T14:28:00.000Z");
  assert.equal(extendUntil(new Date("2026-12-01T00:00:00Z"), 1, now).toISOString(), "2026-12-08T11:00:00.000Z");
  assert.throws(() => extendUntil(later, 3, now));
});

test("the invite reads like the Realtor Platform's", () => {
  assert.equal(nairobiDateTime(later), "8 Dec 2026, 17:28");
  const text = passInvite({ name: "Collins Otieno", product: "Realtime Estates Rental Manager", link: "https://x.web.app/demo/NA3jdV6Vex5X", until: later });
  assert.match(text, /^Hello Collins, here is your personal demo of Realtime Estates Rental Manager\.\n\nhttps:\/\/x\.web\.app\/demo\/NA3jdV6Vex5X\n\n/);
  assert.match(text, /works on that one device, ends on 8 Dec 2026, 17:28 and uses sample data\./);
  assert.match(text, /Please keep the link to yourself\.$/);
});

test("copied data points at the pass's agency", () => {
  const d = rewriteAgency({ agencyId: "template", name: "template", lines: [{ agencyId: "template" }], other: { agencyId: "elsewhere" } }, "template", "pass-X");
  assert.deepEqual(d, { agencyId: "pass-X", name: "template", lines: [{ agencyId: "pass-X" }], other: { agencyId: "elsewhere" } });
  const s = sandboxShortcode(0.5);
  assert.match(s, /^[7-9]\d{5}$/);
});

test("copied SMS texts get the copy's own paybills", () => {
  const renamed = new Map([["600100", "776025"], ["600200", "808130"]]);
  assert.equal(
    swapPaybills("Total to pay KES 6,500. Pay via M-Pesa Paybill 600100, account SC-410.", renamed),
    "Total to pay KES 6,500. Pay via M-Pesa Paybill 776025, account SC-410.");
  assert.equal(swapPaybills("Paybill 600200, account JF-1", renamed), "Paybill 808130, account JF-1");
  assert.equal(swapPaybills("Paybill 123456 and KES 600100", renamed), "Paybill 123456 and KES 600100");
});
