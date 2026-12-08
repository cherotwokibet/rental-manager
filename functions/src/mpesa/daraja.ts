// Minimal Daraja (Safaricom M-Pesa API) client for C2B paybills.
// Keys are passed in by the caller: they come from Secret Manager or a prompt,
// never from a file in this repository. fetch is injectable for tests.

/** "mock" is tools/daraja-sandbox's local stand-in for Safaricom (DARAJA_MOCK_URL). */
export type DarajaEnv = "sandbox" | "production" | "mock";
export const DARAJA_HOST: Record<DarajaEnv, string> = {
  sandbox: "https://sandbox.safaricom.co.ke",
  production: "https://api.safaricom.co.ke",
  mock: process.env.DARAJA_MOCK_URL ?? "http://127.0.0.1:8089",
};

export interface DarajaKeys { consumerKey: string; consumerSecret: string }
type Fetch = typeof fetch;
import { StkInput, stkRequestBody } from "../domain/stk";

/**
 * Daraja refuses callback URLs containing these words (in any case), so check
 * before registering rather than decode a vague error afterwards.
 */
const FORBIDDEN = ["mpesa", "m-pesa", "safaricom", "exe", "exec", "cmd", "sql", "query"];

export function checkCallbackUrl(url: string, env: DarajaEnv): string[] {
  const problems: string[] = [];
  let u: URL;
  try { u = new URL(url); } catch { return [`not a URL: ${url}`]; }
  if (env === "production" && u.protocol !== "https:") problems.push("production callback URLs must use https");
  if (env !== "mock" && /^(localhost|127\.|10\.|192\.168\.)/.test(u.hostname)) problems.push("Daraja cannot reach a private address");
  if (/ngrok|mockbin|requestbin/i.test(u.hostname)) problems.push("Daraja usually blocks public URL testers such as ngrok");
  const lower = url.toLowerCase();
  for (const w of FORBIDDEN) if (lower.includes(w)) problems.push(`contains the word "${w}", which Daraja refuses`);
  return problems;
}

export class DarajaError extends Error {
  constructor(message: string, public status: number, public body: unknown) { super(message); }
}

export function darajaClient(keys: DarajaKeys, env: DarajaEnv = "sandbox", f: Fetch = fetch) {
  const host = DARAJA_HOST[env];
  let cached: { token: string; until: number } | undefined;

  async function token(): Promise<string> {
    if (cached && cached.until > Date.now()) return cached.token;
    const basic = Buffer.from(`${keys.consumerKey}:${keys.consumerSecret}`).toString("base64");
    const r = await f(`${host}/oauth/v1/generate?grant_type=client_credentials`, { headers: { authorization: `Basic ${basic}` } });
    const body = await readBody(r);
    if (!r.ok || !body?.access_token) throw new DarajaError("Daraja refused the consumer key and secret", r.status, body);
    // expires_in is in seconds (3599); refresh a minute early.
    cached = { token: body.access_token, until: Date.now() + (Number(body.expires_in ?? 3599) - 60) * 1000 };
    return cached.token;
  }

  async function post(path: string, payload: object) {
    const r = await f(`${host}${path}`, {
      method: "POST",
      headers: { authorization: `Bearer ${await token()}`, "content-type": "application/json" },
      body: JSON.stringify(payload),
    });
    const body = await readBody(r);
    const code = body?.ResponseCode ?? body?.responseCode;
    if (!r.ok || (code !== undefined && String(code) !== "0")) {
      throw new DarajaError(body?.errorMessage ?? body?.ResponseDescription ?? `Daraja ${path} failed (${r.status})`, r.status, body);
    }
    return body;
  }

  return {
    token,
    /**
     * Register this paybill's validation and confirmation URLs.
     * responseType is what M-Pesa does when validation cannot be reached in time:
     * "Completed" takes the money (it then lands in the inbox if unmatched),
     * "Cancelled" refuses it.
     */
    registerUrls(o: { shortcode: string; validationUrl: string; confirmationUrl: string; responseType: "Completed" | "Cancelled" }) {
      const problems = [...checkCallbackUrl(o.validationUrl, env), ...checkCallbackUrl(o.confirmationUrl, env)];
      if (problems.length) throw new DarajaError(problems.join("; "), 0, null);
      return post("/mpesa/c2b/v1/registerurl", {
        ShortCode: o.shortcode, ResponseType: o.responseType,
        ConfirmationURL: o.confirmationUrl, ValidationURL: o.validationUrl,
      });
    },
    /** M-Pesa Express: PIN prompt on the payer's phone. Needs the paybill's passkey (from Safaricom, kept in Secret Manager). */
    async stkPush(i: StkInput): Promise<{ MerchantRequestID: string; CheckoutRequestID: string; ResponseCode: string; CustomerMessage?: string }> {
      const problems = checkCallbackUrl(i.callbackUrl, env);
      if (problems.length) throw new DarajaError(problems.join("; "), 0, null);
      return post("/mpesa/stkpush/v1/processrequest", stkRequestBody(i));
    },
    /** Sandbox only: make Daraja send a test paybill payment to the registered URLs. */
    simulate(o: { shortcode: string; amountKes: number; account: string; msisdn?: string }) {
      if (env === "production") throw new DarajaError("simulate works on the sandbox only", 0, null);
      return post("/mpesa/c2b/v1/simulate", {
        ShortCode: o.shortcode, CommandID: "CustomerPayBillOnline", Amount: Math.round(o.amountKes),
        Msisdn: o.msisdn ?? "254708374149", // Daraja's sandbox test number
        BillRefNumber: o.account,
      });
    },
  };
}

async function readBody(r: Response): Promise<any> {
  const text = await r.text();
  try { return JSON.parse(text); } catch { return { raw: text }; }
}
