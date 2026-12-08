import { test } from "node:test";
import assert from "node:assert/strict";
import { darajaTimestamp, parseStkCallback, stkPassword, stkPhone, stkRequestBody, stkResultText, validateStkAmount } from "../src/domain/stk";
import { mockStkCallback } from "../src/mpesa/stk";
import { darajaClient } from "../src/mpesa/daraja";

test("timestamp is Nairobi time; password is base64(shortcode+passkey+timestamp)", () => {
  assert.equal(darajaTimestamp(new Date("2026-12-08T21:30:05Z")), "20261209003005");
  assert.equal(Buffer.from(stkPassword("174379", "pk", "20261209003005"), "base64").toString(), "174379pk20261209003005");
});

test("phone numbers and amounts", () => {
  assert.equal(stkPhone("0712 345 678"), "254712345678");
  assert.equal(stkPhone("+254 110 123456"), "254110123456");
  assert.equal(stkPhone("712345678"), "254712345678");
  assert.equal(stkPhone("0201234567"), null);
  assert.equal(validateStkAmount(5000), null);
  assert.match(validateStkAmount(10.5)!, /whole number/);
  assert.match(validateStkAmount(0)!, /at least/);
  assert.match(validateStkAmount(300_000)!, /250,000/);
});

test("request body: account cut to 12 characters, amount whole shillings", () => {
  const b = stkRequestBody({ shortcode: "600100", passkey: "pk", amountKes: 6500, phone: "254712345678",
    account: "VERYLONGUNITCODE1", callbackUrl: "https://example.com/cb", at: new Date("2026-12-08T09:00:00Z") });
  assert.equal(b.AccountReference, "VERYLONGUNIT");
  assert.equal(b.TransactionType, "CustomerPayBillOnline");
  assert.equal(b.PartyB, "600100");
  assert.equal(b.Timestamp, "20261208120000");
});

test("callback parsing: paid and cancelled", () => {
  const ok = parseStkCallback(mockStkCallback("ws_CO_1", "paid", 6500, "254712345678", "sim123abc"))!;
  assert.equal(ok.resultCode, 0);
  assert.equal(ok.amountCents, 650_000);
  assert.equal(ok.receipt, "SIM123ABC");
  assert.ok(ok.paidAt);
  const no = parseStkCallback(mockStkCallback("ws_CO_2", "cancelled", 6500, "254712345678", "X"))!;
  assert.equal(no.resultCode, 1032);
  assert.equal(no.receipt, null);
  assert.equal(stkResultText(1032), "Cancelled on the phone");
  assert.equal(parseStkCallback({ nope: 1 }), null);
});

test("daraja client sends the STK request with a bearer token", async () => {
  const calls: { url: string; body?: string }[] = [];
  const f = (async (url: string, init?: RequestInit) => {
    calls.push({ url, body: init?.body as string | undefined });
    const body = url.includes("oauth") ? { access_token: "T", expires_in: 3599 }
      : { MerchantRequestID: "M1", CheckoutRequestID: "ws_CO_9", ResponseCode: "0" };
    return new Response(JSON.stringify(body), { status: 200 });
  }) as typeof fetch;
  const c = darajaClient({ consumerKey: "k", consumerSecret: "s" }, "sandbox", f);
  const r = await c.stkPush({ shortcode: "174379", passkey: "pk", amountKes: 1, phone: "254708374149", account: "SC-101",
    callbackUrl: "https://example.com/stk-result", at: new Date() });
  assert.equal(r.CheckoutRequestID, "ws_CO_9");
  assert.match(calls[1].url, /stkpush\/v1\/processrequest$/);
  await assert.rejects(c.stkPush({ shortcode: "1", passkey: "p", amountKes: 1, phone: "254708374149", account: "A",
    callbackUrl: "https://example.com/mpesa/cb", at: new Date() }), /mpesa/);
});
