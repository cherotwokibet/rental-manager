// Mock SMS sender for demos and the emulator: records the message as sent,
// never contacts a network. Selected with AT_ENV=mock.
import type { SmsProvider } from "../reminders";
import { toE164 } from "./africastalking";

let n = 0;
export const mockSms: SmsProvider = {
  name: "mock",
  async send(to) {
    toE164(to); // same validation as the real adapter
    n += 1;
    return { id: `MOCK-${Date.now()}-${n}`, costCents: 80 }; // ~KES 0.80, a typical bulk SMS price
  },
};
