/**
 * A local stand-in for Safaricom's Daraja C2B API, for demos and tests without
 * a Daraja app or a deployed Firebase project.
 *
 *   npm run mock            # listens on http://127.0.0.1:8089 (PORT to change)
 *
 * Same endpoints as the real API: /oauth/v1/generate, /mpesa/c2b/v1/registerurl,
 * /mpesa/c2b/v1/simulate. Unlike the real sandbox it always calls the
 * validation URL first (as a live paybill with external validation would),
 * applies ResponseType when validation errors or takes over 8 s, then sends
 * the confirmation and retries it if it fails.
 *
 * Mock-only extras on simulate: "Repeat": n sends the confirmation n extra
 * times, as Daraja sometimes does; "SkipValidation": true behaves like a paybill
 * where Safaricom has not enabled external validation; ?wait=1 answers after the
 * callbacks instead of at once. GET /mock/transactions lists outcomes.
 */
import { createServer, IncomingMessage, ServerResponse } from "node:http";
import { createHash, randomBytes } from "node:crypto";

type Reg = { validation: string; confirmation: string; responseType: string };
type Outcome = {
  transId: string; shortcode: string; account: string; amount: number; at: string;
  validation: string; status: "completed" | "cancelled"; confirmations: number[];
};

const VALIDATION_TIMEOUT_MS = 8_000;
const registered = new Map<string, Reg>();
const outcomes: Outcome[] = [];
let tokens = new Set<string>();

const json = (res: ServerResponse, code: number, body: object) => {
  res.writeHead(code, { "content-type": "application/json" }).end(JSON.stringify(body));
};
const readJson = (req: IncomingMessage) => new Promise<any>((resolve) => {
  let s = ""; req.on("data", (c) => (s += c)); req.on("end", () => { try { resolve(JSON.parse(s || "{}")); } catch { resolve({}); } });
});

/** Daraja-style receipt: 10 upper-case letters and digits, e.g. TLA3K9Q2XZ. */
const transId = () => "TL" + randomBytes(8).toString("base64").replace(/[^A-Z0-9]/gi, "").toUpperCase().padEnd(8, "X").slice(0, 8);
/** Nairobi local time, YYYYMMDDHHmmss. */
const transTime = (d = new Date()) => new Date(d.getTime() + 3 * 3_600_000).toISOString().replace(/\D/g, "").slice(0, 14);

async function postJson(url: string, body: object, timeoutMs: number) {
  const r = await fetch(url, {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body),
    signal: AbortSignal.timeout(timeoutMs),
  });
  return { status: r.status, body: await r.json().catch(() => ({})) };
}

export async function runPayment(reg: Reg, p: { shortcode: string; amount: number; account: string; msisdn: string; repeat: number; skipValidation?: boolean }) {
  const cb = {
    TransactionType: "Pay Bill", TransID: transId(), TransTime: transTime(), TransAmount: p.amount.toFixed(2),
    BusinessShortCode: p.shortcode, BillRefNumber: p.account, InvoiceNumber: "", OrgAccountBalance: "",
    ThirdPartyTransID: "", MSISDN: createHash("sha256").update(p.msisdn).digest("hex"), // hashed, as Daraja now sends
    FirstName: "MOCK", MiddleName: "", LastName: "TENANT",
  };
  const o: Outcome = {
    transId: cb.TransID, shortcode: p.shortcode, account: p.account, amount: p.amount, at: new Date().toISOString(),
    validation: "", status: "completed", confirmations: [],
  };
  outcomes.push(o);
  // No validation URL, or the mock-only SkipValidation flag: like a paybill where Safaricom has not enabled external validation.
  if (!reg.validation || p.skipValidation) o.validation = "off";
  else try {
    const v = await postJson(reg.validation, cb, VALIDATION_TIMEOUT_MS);
    o.validation = `${v.status} ${v.body.ResultCode ?? ""}`.trim();
    if (v.status === 200 && String(v.body.ResultCode) !== "0") { o.status = "cancelled"; return o; }
    if (v.status !== 200 && reg.responseType === "Cancelled") { o.status = "cancelled"; return o; }
  } catch (e) {
    o.validation = `no answer (${(e as Error).name})`;
    if (reg.responseType === "Cancelled") { o.status = "cancelled"; return o; }
  }
  for (let n = 0; n <= p.repeat; n++) {
    for (let attempt = 0; attempt < 3; attempt++) {
      const c = await postJson(reg.confirmation, cb, 30_000).catch(() => ({ status: 0, body: {} }));
      o.confirmations.push(c.status);
      if (c.status === 200) break;
      await new Promise((r) => setTimeout(r, 500 * (attempt + 1)));
    }
  }
  return o;
}

export function mockDaraja() {
  return createServer(async (req, res) => {
    const url = new URL(req.url ?? "/", "http://x");
    const auth = req.headers.authorization ?? "";
    if (url.pathname === "/oauth/v1/generate") {
      if (!auth.startsWith("Basic ") || !Buffer.from(auth.slice(6), "base64").toString().includes(":")) {
        return json(res, 400, { errorCode: "400.008.01", errorMessage: "Invalid Authentication passed" });
      }
      const t = randomBytes(16).toString("hex"); tokens.add(t);
      return json(res, 200, { access_token: t, expires_in: "3599" });
    }
    if (url.pathname === "/mock/transactions") return json(res, 200, { registered: Object.fromEntries(registered), outcomes });
    if (!tokens.has(auth.replace(/^Bearer /, ""))) {
      return json(res, 401, { errorCode: "404.001.03", errorMessage: "Invalid Access Token" });
    }
    const b = await readJson(req);
    if (url.pathname === "/mpesa/c2b/v1/registerurl") {
      if (!b.ShortCode || !b.ConfirmationURL || !["Completed", "Cancelled"].includes(b.ResponseType)) {
        return json(res, 400, { errorCode: "400.002.02", errorMessage: "Bad Request - Invalid ShortCode, ResponseType or URLs" });
      }
      registered.set(String(b.ShortCode), { validation: b.ValidationURL, confirmation: b.ConfirmationURL, responseType: b.ResponseType });
      return json(res, 200, { OriginatorCoversationID: randomBytes(6).toString("hex"), ResponseCode: "0", ResponseDescription: "success" });
    }
    if (url.pathname === "/mpesa/c2b/v1/simulate") {
      const reg = registered.get(String(b.ShortCode));
      if (!reg) return json(res, 400, { errorCode: "400.002.02", errorMessage: "Bad Request - No URLs registered for this ShortCode" });
      if (!(Number(b.Amount) > 0)) return json(res, 400, { errorCode: "400.002.02", errorMessage: "Bad Request - Invalid Amount" });
      const p = { shortcode: String(b.ShortCode), amount: Number(b.Amount), account: String(b.BillRefNumber ?? ""), msisdn: String(b.Msisdn ?? "254708374149"), repeat: Number(b.Repeat ?? 0), skipValidation: Boolean(b.SkipValidation) };
      // Real Daraja answers at once and calls back later; ?wait=1 (mock only) answers after the callbacks.
      if (url.searchParams.get("wait")) {
        const o = await runPayment(reg, p);
        return json(res, 200, { ResponseCode: "0", ResponseDescription: "Accept the service request successfully.", Outcome: o });
      }
      void runPayment(reg, p);
      return json(res, 200, { OriginatorCoversationID: randomBytes(6).toString("hex"), ResponseCode: "0", ResponseDescription: "Accept the service request successfully." });
    }
    json(res, 404, { errorMessage: "not found" });
  });
}

if (require.main === module) {
  const port = Number(process.env.PORT ?? 8089);
  mockDaraja().listen(port, "127.0.0.1", () => console.log(`mock Daraja on http://127.0.0.1:${port} (GET /mock/transactions for outcomes)`));
}
