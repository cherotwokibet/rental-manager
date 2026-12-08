// Africa's Talking SMS adapter (form-encoded Messaging API).
// Sandbox: username "sandbox" against api.sandbox.africastalking.com; messages
// show in the AT simulator, not on real phones. Live: your app username and
// an approved sender ID. Docs: https://developers.africastalking.com/docs/sms/sending
import type { SmsProvider } from "../reminders";

export interface AtConfig {
  username: string;
  apiKey: string;
  senderId?: string; // alphanumeric sender ID; leave empty in sandbox or until approved
  env: "sandbox" | "live";
  fetchImpl?: typeof fetch;
}

/** 2547XXXXXXXX / 07XXXXXXXX / +2547… -> +2547… (Kenya). */
export function toE164(phone: string): string {
  const d = String(phone).replace(/\D/g, "");
  if (d.length === 12 && d.startsWith("254")) return `+${d}`;
  if (d.length === 10 && d.startsWith("0")) return `+254${d.slice(1)}`;
  if (d.length === 9 && /^[71]/.test(d)) return `+254${d}`;
  throw new Error(`not a Kenyan mobile number: ${phone}`);
}

/** "KES 0.8000" -> 80 cents (rounded). */
export const parseCostCents = (cost: string | undefined): number | undefined => {
  const n = Number(String(cost ?? "").replace(/[^0-9.]/g, ""));
  return Number.isFinite(n) && cost ? Math.round(n * 100) : undefined;
};

// 100 Processed, 101 Sent, 102 Queued. Anything else (401 RiskHold, 403 InvalidPhoneNumber,
// 405 InsufficientBalance, 406 UserInBlacklist, 407 CouldNotRoute, 500 InternalServerError …) is a failure.
const OK_CODES = new Set([100, 101, 102]);

export function africasTalking(cfg: AtConfig): SmsProvider {
  const host = cfg.env === "live" ? "https://api.africastalking.com" : "https://api.sandbox.africastalking.com";
  const doFetch = cfg.fetchImpl ?? fetch;
  return {
    name: `africastalking-${cfg.env}`,
    async send(to, text) {
      const body = new URLSearchParams({ username: cfg.username, to: toE164(to), message: text });
      if (cfg.senderId) body.set("from", cfg.senderId);
      const r = await doFetch(`${host}/version1/messaging`, {
        method: "POST",
        headers: { apiKey: cfg.apiKey, Accept: "application/json", "Content-Type": "application/x-www-form-urlencoded" },
        body,
      });
      const raw = await r.text();
      if (!r.ok) throw new Error(`Africa's Talking HTTP ${r.status}: ${raw.slice(0, 200)}`);
      const rec = JSON.parse(raw)?.SMSMessageData?.Recipients?.[0];
      if (!rec) throw new Error(`Africa's Talking: no recipient in response: ${raw.slice(0, 200)}`);
      if (!OK_CODES.has(Number(rec.statusCode))) throw new Error(`Africa's Talking ${rec.statusCode} ${rec.status}`);
      return { id: rec.messageId, costCents: parseCostCents(rec.cost) };
    },
  };
}
