import { test, after } from "node:test";
import assert from "node:assert/strict";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { mockDaraja } from "../src/mock-daraja";
import { darajaClient } from "../../../functions/src/mpesa/daraja";

// A fake "functions" server: accepts account KP-109 only, counts confirmations.
const confirmed: string[] = [];
const fn = createServer((req, res) => {
  let s = ""; req.on("data", (c) => (s += c)); req.on("end", () => {
    const b = JSON.parse(s);
    if (req.url!.startsWith("/v")) return res.end(JSON.stringify({ ResultCode: b.BillRefNumber === "KP-109" ? "0" : "C2B00012" }));
    confirmed.push(b.TransID); res.end(JSON.stringify({ ResultCode: 0 }));
  });
}).listen(0);
const mock = mockDaraja().listen(0);
after(() => { fn.close(); mock.close(); });

async function setup() {
  const fport = (fn.address() as AddressInfo).port, mport = (mock.address() as AddressInfo).port;
  process.env.DARAJA_MOCK_URL = `http://127.0.0.1:${mport}`;
  // DARAJA_HOST is read at import; pass a fetch that rewrites the host instead.
  const f = ((u: string, i?: RequestInit) => fetch(u.replace(/^http:\/\/127\.0\.0\.1:8089/, process.env.DARAJA_MOCK_URL!), i)) as typeof fetch;
  const d = darajaClient({ consumerKey: "k", consumerSecret: "s" }, "mock", f);
  await d.registerUrls({ shortcode: "600100", responseType: "Completed", validationUrl: `http://127.0.0.1:${fport}/v`, confirmationUrl: `http://127.0.0.1:${fport}/c` });
  const token = await d.token();
  return (body: object) => fetch(`http://127.0.0.1:${mport}/mpesa/c2b/v1/simulate?wait=1`, {
    method: "POST", headers: { authorization: `Bearer ${token}` },
    body: JSON.stringify({ ShortCode: "600100", Amount: 100, ...body }),
  }).then((r) => r.json()).then((j) => j.Outcome);
}

test("mock Daraja: validation decides, repeats are sent, skipped validation confirms anyway", async () => {
  const pay = await setup();
  const ok = await pay({ BillRefNumber: "KP-109", Repeat: 2 });
  assert.equal(ok.status, "completed");
  assert.match(ok.transId, /^[A-Z0-9]{10}$/);
  assert.equal(confirmed.filter((t) => t === ok.transId).length, 3);
  const refused = await pay({ BillRefNumber: "room 7" });
  assert.equal(refused.status, "cancelled");
  assert.ok(!confirmed.includes(refused.transId));
  const unvalidated = await pay({ BillRefNumber: "room 7", SkipValidation: true });
  assert.equal(unvalidated.validation, "off");
  assert.ok(confirmed.includes(unvalidated.transId));
});

test("mock Daraja refuses calls without a token", async () => {
  const mport = (mock.address() as AddressInfo).port;
  const r = await fetch(`http://127.0.0.1:${mport}/mpesa/c2b/v1/simulate`, { method: "POST", body: "{}" });
  assert.equal(r.status, 401);
});
