import { test } from "node:test";
import assert from "node:assert/strict";
import { checkCallbackUrl, darajaClient, DarajaError } from "../src/mpesa/daraja";

type Call = { url: string; init?: RequestInit };
function fakeFetch(replies: Record<string, { status?: number; body: object }>) {
  const calls: Call[] = [];
  const f = (async (url: string, init?: RequestInit) => {
    calls.push({ url, init });
    const key = Object.keys(replies).find((k) => url.includes(k))!;
    const r = replies[key];
    return new Response(JSON.stringify(r.body), { status: r.status ?? 200 });
  }) as unknown as typeof fetch;
  return { f, calls };
}
const OK_TOKEN = { "/oauth/": { body: { access_token: "tok", expires_in: "3599" } } };
const URLS = {
  shortcode: "600981", responseType: "Completed" as const,
  validationUrl: "https://africa-south1-x.cloudfunctions.net/darajaValidation?token=t",
  confirmationUrl: "https://africa-south1-x.cloudfunctions.net/darajaConfirmation?token=t",
};

test("callback URL check catches words Daraja refuses and unreachable hosts", () => {
  assert.deepEqual(checkCallbackUrl(URLS.validationUrl, "production"), []);
  assert.match(checkCallbackUrl("https://x.example/mpesa/confirm", "sandbox").join(), /mpesa/);
  assert.match(checkCallbackUrl("https://x.example/c?query=1", "sandbox").join(), /query/);
  assert.match(checkCallbackUrl("http://x.example/c", "production").join(), /https/);
  assert.match(checkCallbackUrl("http://127.0.0.1:5001/c", "sandbox").join(), /private/);
  assert.match(checkCallbackUrl("https://ab12.ngrok.app/c", "sandbox").join(), /ngrok/);
});

test("register sends basic auth for the token, then the URLs with a bearer token; token is cached", async () => {
  const { f, calls } = fakeFetch({ ...OK_TOKEN, registerurl: { body: { ResponseCode: "0", ResponseDescription: "success" } } });
  const d = darajaClient({ consumerKey: "k", consumerSecret: "s" }, "sandbox", f);
  await d.registerUrls(URLS);
  await d.registerUrls(URLS);
  assert.equal(calls.filter((c) => c.url.includes("/oauth/")).length, 1);
  assert.equal((calls[0].init!.headers as Record<string, string>).authorization, `Basic ${Buffer.from("k:s").toString("base64")}`);
  assert.ok(calls[1].url.startsWith("https://sandbox.safaricom.co.ke/mpesa/c2b/v1/registerurl"));
  assert.deepEqual(JSON.parse(String(calls[1].init!.body)), {
    ShortCode: "600981", ResponseType: "Completed", ConfirmationURL: URLS.confirmationUrl, ValidationURL: URLS.validationUrl,
  });
});

test("Daraja errors surface their message; bad keys are explained", async () => {
  const bad = fakeFetch({ "/oauth/": { status: 400, body: { errorMessage: "Invalid credentials" } } });
  await assert.rejects(darajaClient({ consumerKey: "k", consumerSecret: "x" }, "sandbox", bad.f).token(), /consumer key and secret/);
  const dup = fakeFetch({ ...OK_TOKEN, registerurl: { status: 500, body: { errorCode: "500.003.1001", errorMessage: "Urls are already registered" } } });
  await assert.rejects(darajaClient({ consumerKey: "k", consumerSecret: "s" }, "sandbox", dup.f).registerUrls(URLS), /already registered/);
});

test("simulate is sandbox only and sends the unit code as the account", async () => {
  const { f, calls } = fakeFetch({ ...OK_TOKEN, simulate: { body: { ResponseCode: "0", ResponseDescription: "Accept the service request successfully." } } });
  await darajaClient({ consumerKey: "k", consumerSecret: "s" }, "sandbox", f).simulate({ shortcode: "600981", amountKes: 5500, account: "kp 109" });
  const sent = JSON.parse(String(calls[1].init!.body));
  assert.equal(sent.CommandID, "CustomerPayBillOnline");
  assert.equal(sent.BillRefNumber, "kp 109");
  assert.throws(() => darajaClient({ consumerKey: "k", consumerSecret: "s" }, "production", f).simulate({ shortcode: "1", amountKes: 1, account: "x" }), DarajaError);
});
