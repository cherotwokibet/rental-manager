import { test } from "node:test";
import assert from "node:assert/strict";
import { africasTalking, parseCostCents, toE164 } from "../src/sms/africastalking";

test("Kenyan numbers to E.164", () => {
  assert.equal(toE164("254724003244"), "+254724003244");
  assert.equal(toE164("0724003244"), "+254724003244");
  assert.equal(toE164("110075955"), "+254110075955");
  assert.throws(() => toE164("12345"));
});

test("cost parsing", () => {
  assert.equal(parseCostCents("KES 0.8000"), 80);
  assert.equal(parseCostCents(undefined), undefined);
});

const fakeFetch = (status: number, json: object, seen: { url?: string; init?: RequestInit }) =>
  (async (url: string, init: RequestInit) => {
    seen.url = url; seen.init = init;
    return new Response(JSON.stringify(json), { status });
  }) as unknown as typeof fetch;

test("sandbox send: form body, apiKey header, message id and cost returned", async () => {
  const seen: { url?: string; init?: RequestInit } = {};
  const p = africasTalking({
    username: "sandbox", apiKey: "k", env: "sandbox",
    fetchImpl: fakeFetch(201, { SMSMessageData: { Recipients: [{ statusCode: 101, status: "Success", messageId: "ATXid_1", cost: "KES 0.8000" }] } }, seen),
  });
  const r = await p.send("0724003244", "hello");
  assert.deepEqual(r, { id: "ATXid_1", costCents: 80 });
  assert.equal(seen.url, "https://api.sandbox.africastalking.com/version1/messaging");
  assert.equal((seen.init!.headers as Record<string, string>).apiKey, "k");
  const body = seen.init!.body as URLSearchParams;
  assert.equal(body.get("to"), "+254724003244");
  assert.equal(body.get("from"), null);
});

test("a rejected recipient is a failure", async () => {
  const p = africasTalking({
    username: "u", apiKey: "k", env: "live", senderId: "AGENCY",
    fetchImpl: fakeFetch(201, { SMSMessageData: { Recipients: [{ statusCode: 405, status: "InsufficientBalance" }] } }, {}),
  });
  await assert.rejects(p.send("254724003244", "x"), /405 InsufficientBalance/);
});
