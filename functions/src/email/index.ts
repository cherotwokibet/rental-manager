// Email sending. Only a mock exists until the agency chooses a provider
// (EMAIL_ENV=mock); any other value refuses to send, so nothing goes out by accident.
import { isEmail } from "../domain/statementEmail";

export interface EmailMessage {
  to: string;
  subject: string;
  text: string;
  attachments?: { filename: string; contentType: string; content: Buffer }[];
}
export interface EmailProvider {
  name: string;
  send(m: EmailMessage): Promise<{ id: string }>;
}

let n = 0;
/** Records the email as sent; never contacts a network. */
export const mockEmail: EmailProvider = {
  name: "mock",
  async send(m) {
    if (!isEmail(m.to)) throw new Error(`not an email address: ${m.to}`);
    n += 1;
    return { id: `MOCK-MAIL-${Date.now()}-${n}` };
  },
};

export const NO_EMAIL: EmailProvider = {
  name: "none",
  async send() {
    throw new Error("no email provider configured (set EMAIL_ENV=mock for demos)");
  },
};
