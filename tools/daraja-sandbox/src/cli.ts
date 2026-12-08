/**
 * Daraja C2B setup and sandbox test payments for one landlord paybill.
 *
 *   npm run daraja -- register --shortcode 600981 --functions https://africa-south1-<project>.cloudfunctions.net
 *   npm run daraja -- simulate --shortcode 600981 --account "kp 109" --amount 10
 *
 * Asks for the Daraja consumer key and secret (and, for register, the
 * DARAJA_CALLBACK_TOKEN set with `firebase functions:secrets:set`) unless they
 * are already in the environment. Nothing is written to disk.
 * Add --env production to register a live paybill (simulate is sandbox only),
 * or --env mock to use the local mock Daraja (npm run mock).
 */
import { createInterface } from "node:readline";
import { darajaClient, DarajaEnv, DarajaError } from "../../../functions/src/mpesa/daraja";

function args(argv: string[]) {
  const [cmd, ...rest] = argv;
  const o: Record<string, string> = {};
  for (let i = 0; i < rest.length; i += 2) o[rest[i].replace(/^--/, "")] = rest[i + 1];
  return { cmd, o };
}

/** Read a value without echoing it to the terminal. */
function secret(question: string): Promise<string> {
  return new Promise((resolve) => {
    const rl = createInterface({ input: process.stdin, output: process.stdout, terminal: true });
    const out = rl as unknown as { _writeToOutput: (s: string) => void; output: NodeJS.WriteStream };
    let asked = false;
    out._writeToOutput = (s: string) => { if (!asked) { out.output.write(s); asked = true; } };
    rl.question(question, (v) => { rl.close(); process.stdout.write("\n"); resolve(v.trim()); });
  });
}
const fromEnvOrAsk = async (name: string, label: string) => process.env[name] || secret(`${label}: `);

async function main() {
  const { cmd, o } = args(process.argv.slice(2));
  const env = (o.env ?? "sandbox") as DarajaEnv;
  if (!["register", "simulate"].includes(cmd) || !o.shortcode) {
    console.log("usage: register --shortcode N --functions URL [--response-type Completed|Cancelled] [--env sandbox|production|mock]");
    console.log("       simulate --shortcode N --account CODE --amount KES [--msisdn 2547...]");
    process.exit(2);
  }
  const mock = env === "mock"; // tools/daraja-sandbox mock server: any keys will do
  const d = darajaClient({
    consumerKey: mock ? "mock" : await fromEnvOrAsk("DARAJA_CONSUMER_KEY", "Daraja consumer key"),
    consumerSecret: mock ? "mock" : await fromEnvOrAsk("DARAJA_CONSUMER_SECRET", "Daraja consumer secret"),
  }, env);

  if (cmd === "register") {
    if (!o.functions) throw new Error("--functions is the Cloud Functions base URL, e.g. https://africa-south1-<project>.cloudfunctions.net");
    const token = encodeURIComponent(await fromEnvOrAsk("DARAJA_CALLBACK_TOKEN", "DARAJA_CALLBACK_TOKEN"));
    const base = o.functions.replace(/\/$/, "");
    const r = await d.registerUrls({
      shortcode: o.shortcode,
      responseType: (o["response-type"] ?? "Completed") as "Completed" | "Cancelled",
      validationUrl: `${base}/darajaValidation?token=${token}`,
      confirmationUrl: `${base}/darajaConfirmation?token=${token}`,
    });
    console.log("registered:", r.ResponseDescription ?? r);
  } else {
    const r = await d.simulate({ shortcode: o.shortcode, account: o.account ?? "", amountKes: Number(o.amount ?? 1), msisdn: o.msisdn });
    console.log("sent:", r.ResponseDescription ?? r, r.OriginatorCoversationID ?? r.OriginatorConversationID ?? "");
    console.log("Check agencies/<agency>/payments or reconciliationInbox in Firestore in a few seconds.");
  }
}

main().catch((e) => {
  console.error(e instanceof DarajaError ? `Daraja: ${e.message} ${JSON.stringify(e.body ?? "")}` : e.message);
  process.exit(1);
});
