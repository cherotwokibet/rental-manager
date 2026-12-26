# Data model (v0.1)

Firestore, multi-agency from day one. Everything an agency owns lives under
`agencies/{agencyId}/…`. Money is always **integer cents** (KES × 100).
Items marked **GUESS** are first-version assumptions to confirm.

## Principles

1. **Append-only money.** `invoices`, `payments` and `ledgerEntries` are created
   once and never edited or deleted. A mistake is fixed by a new
   `reversal` or `adjustment` entry. Firestore rules forbid update/delete on
   these collections, and forbid client writes to them at all.
2. **Only Cloud Functions write money.** Apps read, and submit requests
   (callable functions). The import tool uses the same `postInvoice` /
   `postPayment` / `postOpening` code path as the functions.
3. **Balances are projections.** `leases/{id}.balance` and `units/{id}.balance`
   are recomputed inside the same transaction that writes the ledger entry, so
   the screen never needs to sum the ledger. They can always be rebuilt from the
   ledger (`rebuildBalances`).
4. **Sign convention.** Ledger `amountCents` > 0 means the tenant owes more
   (invoice, opening arrears); < 0 means money received or credit.
   Balance = Σ amountCents. A negative balance is a tenant in credit.

## Collections

| Path | Written by | Mutable | Key fields |
|---|---|---|---|
| `agencies/{agencyId}` | admin | yes | name, settings.invoiceDay, settings.mriWithholding (false), settings.penalty {enabled, type `percent`/`flat`, value (bps or cents), graceDays} (off); listingApp {provider, agencyName, autoPublish, areas[], connectedAt, problem} while Realtor Platform is connected (functions only, never the key) |
| `…/private/listingApp` | functions only | yes | url and key of the agency's Realtor Platform; no client can read it |
| `…/landlords/{landlordId}` | admin | yes | name, residency (`resident`/`non_resident`), paybill {shortcode, secretRef}, commission (latest terms; mirrored commissionBps, commissionPlaceholder), mriWithholding (switch, off), email, emailStatements (monthly auto-send; both set by `updateLandlordContact` only) |
| `…/meterReadings/{unit}_{YYYY-MM}` | caretaker (create-only) + functions | no | unitId, propertyId, period, readingM3, readAt, by; **set by function:** previousM3, consumptionM3, status (`baseline`/`ok`/`check`), reason, billedInvoiceId, emptyWater{units, parts[{from, to}], rateCents, amountCents, landlordId, period (the statement it goes on)} (used while no tenant was in; the landlord's), readAgain{by, at, firstReadingM3, confirmed}. Readings are whole units (1 unit = 1 m³); the current tenant sees theirs as `leases/{l}.waterUse` {period, from, to, units, rateCents, amountCents, billed} |
| `…/repairs/{id}` | functions | no | unitId, propertyId, leaseId (tenant's tickets), title, description, photoPaths, reportedBy, reportedByRole, status (`open`/`in_progress`/`done`/`cancelled`), history[], **office:** costs[{expenseId, amountCents, period, description, what}], totalCostCents |
| `…/units/{u}/statusHistory/{id}` | functions only | no | from, to, at, by, note, moveOutDate, leaseEnded |
| `…/landlords/{id}/commissionTerms/{YYYY-MM}` | functions only | no | rateBps, basis (`rent_collected`/`rent_billed`), flatMonthlyCents, vatBps (0 or 1600), effectiveFrom, placeholder, setBy, setAt |
| `…/properties/{propertyId}` | functions (saveAgencyProperty) + import | yes | landlordId, name, prefix (KP, MG…), location, waterRateCents, waterPaidBy (`landlord` default, `agency`), advertPlace{area, pin} (for adverts), archived (no longer managed) |
| `…/units/{unitCode}` | admin + functions | yes | propertyId, landlordId, code (= M-Pesa account), accountKey (code with only A–Z0–9, what validation matches), label, floor, unitType (bedsitter, 1 bedroom, shop…), use (`residential`/`commercial`/`staff`/`unknown`), baseRentCents, depositCents (usual deposit, prefills Let this unit), status, currentLeaseId, moveOutDate, vacantSince, lastLeaseId, meterDue{out, in: {leaseId, day}} (water meter still to be read at a move-out or move-in), meterAt{m3, day, at} (the water meter when the tenant or the meter itself last changed; after a new meter also swap, carried: units the old one had still counted), meterSwaps[{id, day, oldM3, newM3, oldRead, at, by}] (water meters replaced, oldest first; functions only), listing{live, externalId, availableFrom, provider, app{status, url, editPending, reason}, problem, photoProblem, takeDownDue, …}, advert{kind, description, photos[{path, id}]} (functions only), **projection:** balance{totalCents, byAccount{rent, water}}, oldestUnpaidPeriod, lastPaymentAt |
| `…/tenants/{tenantId}` | admin | yes | name, phones[], needsConfirm (several names in cell), notes |
| `…/leases/{leaseId}` | admin + functions | yes (terms only) | unitId, tenantId, status (`active`/`ended`), rentCents, depositHeldCents, startDate, endDate, billFrom (first month of monthly invoices), charges[{kind `service`/`garbage`, amountCents}], agreement (`signed`/`unsigned`/`unknown`), agreementDate, **projection:** balance (same shape as unit) |
| `…/invoices/{invoiceId}` | functions | **no** | leaseId, unitId, landlordId, period `YYYY-MM`, lines[{account, amountCents, description}], totalCents, dueDate, source, cancelled/cancelledReason (a wrong bill taken off), corrects (the bill it replaces) |
| `…/payments/{paymentId}` | functions | **no** | leaseId, unitId, landlordId, amountCents, account, method (`mpesa`/`bank`/`cash`/`import`), mpesaReceipts[], period, paidAt, source (`daraja`/`stk`/`import`/`manual`/`deposit`: paid from the deposit at move-out, with allocation), flags[] |
| `…/leases/{leaseId}/ledgerEntries/{entryId}` | functions | **no** | agencyId, leaseId, unitId, landlordId, type (`opening_balance`/`invoice`/`payment`/`adjustment`/`reversal`), account (`rent`/`water`/`service`/`penalty`/`deposit`/`damage`), amountCents, period, effectiveAt, ref (invoice/payment path), reversesEntryId |
| `…/reconciliationInbox/{id}` | functions | status only | payments that could not be matched to a unit: nameAsWritten, amountCents (or null), receipts[], status (`open`/`matched`/`ignored`), matchedPaymentId |
| `…/landlordStatements/{landlordId}-{period}-v{n}` | functions | **no** | snapshot of the calculation (lines, totals, tax rule, warnings), version, pdfPath in Storage |
| `…/stkRequests/{CheckoutRequestID}` | functions | status only | leaseId, unitId, landlordId, shortcode, phone, amountCents, status (`pending`/`paid`/`cancelled`/`failed`), provider, receipt, paidCents, resultCode, resultText, requestedBy, requestedAt, completedAt. Tenant reads own. Top-level `stkIndex/{CheckoutRequestID}` {agencyId} routes the callback. |
| `…/depositSettlements/{leaseId}` | functions | refund status only | leaseId, unitId, landlordId, tenantId, tenantName, phone, items[{description, amountCents}], deductUnpaid, heldCents, damageCents, applied[{account, amountCents}], appliedCents, refundCents, stillOwedCents, status (`posting`/`settled`), refundStatus (`due`/`paid`/`none`), refundMethod, refundReference, settledBy/At |
| `…/statementEmails/{statementId}` | functions | status only | landlordId, period, version, to, subject, text, attachment, provider, status (`sent`/`failed`), messageId, error, sendCount, sentAt |
| `…/statementLog/{id}` | functions | **no** | who downloaded which tenant or unit statement, and as what `format` (`pdf`/`xlsx`/`csv`) |
| `…/messages/{leaseId}-{period}-{kind}` | functions | status only | reminder outbox: to, channel, kind (`due_soon`/`overdue_1`/`overdue_5`), text, status (`queued`/`sent`/`failed`) |
| `…/expenses/{id}` | admin + functions | yes | landlordId, unitId, period, description, amountCents, source (`repair` from addRepairCost, with repairId); deducted and listed on statements (`expenseItems`) |
| `…/importIssues/{id}` | import tool | status only | source file/sheet/row, unitCode, text, status (`open`/`resolved`) |
| `…/importBatches/{id}` | import tool | no | file, loadedAt, counts, checks |

### Unit status

`occupied`, `vacant`, `notice` (notice given), `repair` (under repair),
`not_rented` (store, washroom, meter space, staff room), `archived` (taken out of
use on Properties and units; kept for its history, hidden from boards; a unit
that was never let is deleted instead). The board's
"arrears" colour is derived from the balance, not a status.

### Idempotency

* Live M-Pesa payments use the Daraja `TransID` as the payment document id,
  so a repeated callback is a no-op (`create()` fails on an existing doc).
* Imported payments use `import-{batch}-{unit}-{period}-{n}`, because the pilot
  sheets have the same code on two units 17 times; those are flagged
  (`flags: ['duplicate_code']`) for review rather than silently dropped.

### Allocation

Payments are applied to the oldest unpaid invoice first (FIFO), per account.
Allocation is computed (`domain/ledger.ts → allocate`) rather than stored, so
it can never drift from the entries. `oldestUnpaidPeriod` on the projection
drives arrears ageing (current, 1–30, 31–60, 60+ days).

## Pilot import mapping (Pilot Import Test.xlsx)

| Sheet | Becomes |
|---|---|
| Properties | `landlords` (one per portfolio, **GUESS**) + `properties` (id `{landlord}-{prefix}`, since Kongonyot Plaza appears under both portfolios) |
| Units | `units` (id = unit code) |
| Tenants | `tenants` + one active `lease` per occupied unit |
| Opening balances (Nov 2026) | ledger: `opening_balance` at 1 Nov = balance_bf; Nov `invoice` (rent, plus a water line where billed); Nov `payments` from the Payments sheet (rent) and water_paid (water) |
| Payments 2026, Jan–Oct | Stored as `paymentHistory` reference rows, **not** posted to the ledger, because Nov's balance_bf already includes them (**GUESS**) |
| Unmatched payments | `reconciliationInbox`; amounts that look like phone numbers (> KES 1,000,000 or 9 digits starting 7/1) are set to null and flagged (known converter bug) |
| Issues to confirm | `importIssues` |

Check after load: for every unit, the rent balance must equal the sheet's
`closing_balance`. The import tool fails loudly if any does not.
