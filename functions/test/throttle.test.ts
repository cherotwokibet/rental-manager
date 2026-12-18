import { test } from "node:test";
import assert from "node:assert/strict";
import { callerIp, minutesLeft, nextWindow } from "../src/throttle";

const MIN = 60_000;

test("allows up to the limit in one window, then refuses", () => {
  let w;
  for (let i = 1; i <= 3; i++) {
    const r = nextWindow(w, 1000 + i, 3, 15 * MIN);
    assert.equal(r.allowed, true, `try ${i}`);
    w = r.w;
  }
  const r = nextWindow(w, 2000, 3, 15 * MIN);
  assert.equal(r.allowed, false);
  assert.equal(minutesLeft(r.w, 2000, 15 * MIN), 15);
});

test("a new window starts once the old one has passed", () => {
  const r = nextWindow({ start: 0, count: 99 }, 15 * MIN, 3, 15 * MIN);
  assert.deepEqual(r, { w: { start: 15 * MIN, count: 1 }, allowed: true });
});

test("caller IP comes from the first forwarded address", () => {
  assert.equal(callerIp({ headers: { "x-forwarded-for": "41.90.1.2, 10.0.0.1" }, ip: "10.0.0.1" }), "41.90.1.2");
  assert.equal(callerIp({ ip: "127.0.0.1", headers: {} }), "127.0.0.1");
  assert.equal(callerIp(undefined), "unknown");
});
