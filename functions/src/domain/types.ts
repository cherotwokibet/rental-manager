// Core types shared by Cloud Functions and the import tool.
// All money is integer cents (KES x 100).

export type Cents = number;

export type Account = "rent" | "water" | "service" | "deposit" | "penalty" | "damage";
export const ACCOUNTS: Account[] = ["rent", "water", "service", "deposit", "penalty", "damage"];

/** archived: taken out of use from the office app (kept for its history; hidden from boards). */
export type UnitStatus = "occupied" | "vacant" | "notice" | "repair" | "not_rented" | "archived";
export type UnitUse = "residential" | "commercial" | "staff" | "unknown";

export type EntryType = "opening_balance" | "invoice" | "payment" | "adjustment" | "reversal";

/** One immutable line in a lease's ledger. amountCents > 0: tenant owes more; < 0: paid / credit. */
export interface LedgerEntry {
  id: string;
  leaseId: string;
  unitId: string;
  landlordId: string;
  type: EntryType;
  account: Account;
  amountCents: Cents;
  /** Billing period YYYY-MM the entry belongs to. */
  period: string;
  /** ISO date the entry takes effect (invoice date, payment date). */
  effectiveAt: string;
  /** Last day to pay (YYYY-MM-DD), copied from the bill. Charges only; opening balances have none. */
  dueDate?: string;
  /** Path of the invoice or payment document that created this entry. */
  ref?: string;
  reversesEntryId?: string;
  description?: string;
}

export interface InvoiceLine {
  account: Account;
  amountCents: Cents;
  description: string;
}

export interface Invoice {
  id: string;
  leaseId: string;
  unitId: string;
  landlordId: string;
  period: string;
  lines: InvoiceLine[];
  totalCents: Cents;
  issuedAt: string;
  dueDate: string;
  source: "scheduler" | "import" | "manual" | "moveout";
}

export type PaymentMethod = "mpesa" | "bank" | "cash" | "import" | "deposit";

export interface Payment {
  id: string;
  leaseId: string;
  unitId: string;
  landlordId: string;
  amountCents: Cents;
  account: Account;
  method: PaymentMethod;
  mpesaReceipts: string[];
  period: string;
  paidAt: string;
  source: "daraja" | "stk" | "import" | "manual" | "deposit";
  flags: string[];
  /** How the money was applied, set when posted (deposit owed first, then oldest bills). */
  allocation?: { account: Account; amountCents: Cents }[];
}

export interface BalanceProjection {
  totalCents: Cents;
  byAccount: Partial<Record<Account, Cents>>;
  /** Earliest period with an unpaid invoice amount after FIFO allocation, or null if nothing is owed. */
  oldestUnpaidPeriod: string | null;
  /**
   * Last day to pay of the earliest bill still unpaid (YYYY-MM-DD). A move-in bill is due when
   * the tenant moves in, not on that month's usual day. Null when nothing is owed, or when the
   * oldest debt has no bill behind it (balance brought forward).
   */
  oldestUnpaidDue: string | null;
  lastPaymentAt: string | null;
  entryCount: number;
}

export type AgeingBucket = "credit" | "clear" | "current" | "1-30" | "31-60" | "60+";
