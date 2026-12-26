# rental-manager

Rental management for agencies that manage buildings for landlords: every
unit's status and every tenant's balance, M-Pesa paybill collection, reminders
and landlord statements.

Status: **v0.1, first build.** Core data model, append-only ledger, Cloud
Functions and an admin board that shows unit status and balances, loaded from
the pilot import. See [docs/data-model.md](docs/data-model.md).

| Folder | What |
|---|---|
| `functions/` | Cloud Functions (TypeScript). `src/domain` is pure ledger logic with tests; `src/ledger/post.ts` is the only code that writes money |
| `app/` | Flutter web admin (unit board, balances) |
| `tools/import-pilot/` | Loads the converted pilot workbook through the same ledger code |
| `tools/daraja-sandbox/` | Registers a paybill's C2B URLs on Daraja, sends sandbox test payments, and runs a mock Daraja for demos |
| `firestore.rules` | Ledger collections are read-only to every client |

## Demo on mock data (start here)

```bash
./scripts/demo.sh
cd app && flutter run -d chrome      # sign in as admin@demo.test / pilot-dev-only
```

`scripts/demo.sh` starts the emulators, generates an invented dataset (two
landlords, three buildings, 72 units, test paybills 600100 and 600200) and
loads it into agency `demo`. Nothing real is used: no pilot data, no M-Pesa,
no SMS. The **Demo** screen in the app lets a presenter:

1. issue a month's rent invoices,
2. pay by M-Pesa as a tenant (through the real paybill validation and
   confirmation code: loose typing is matched, wrong units are refused,
   repeated receipts are not double counted, unknown accounts go to the inbox),
3. run the reminder job for any date (sent through a mock SMS sender),
4. generate landlord statements (placeholder 10% commission, flagged on the statement),
5. set each landlord's agreed commission on the Landlords screen,
6. record notices, move-outs and repairs, and advertise vacant units (to a mock listing app) on the Vacancies screen.

`cd functions && npm run e2e:demo` checks this whole flow.

Mock switches, all off in a real project: `DEMO_MODE=true` (demo callables),
`AT_ENV=mock` (SMS), `LISTINGS_ENV=mock` (listing app), `commissionPlaceholder` on landlords created by the
importer (`PLACEHOLDER_COMMISSION_BPS`, default 1000 = 10%).

## Hosted demo for phones (mock data)

`scripts/deploy-demo.sh [projectId] [--reseed]` puts the mock demo on a real Firebase
project (default `rems-cd240`) at `https://<projectId>.web.app`. Everything stays mock:
`DEMO_MODE=true` and mock M-Pesa, SMS, email and listing app. The two function secrets
get random placeholder values. Never load pilot data into this project.

The project needs, once, in the console: the Blaze plan, a Firestore database in
africa-south1, Storage, Email/Password and Phone sign-in (add test number +254700000001
so tenant sign-in needs no real SMS), and a service account key with deploy rights, given
to the script as `FIREBASE_SA_KEY` (never in the repo). The first run loads the mock
agency `demo` and the demo logins; later runs keep its data unless you pass `--reseed`.

## Office link and tenant app: two separate sites

The web app is built twice from the same code, with `--dart-define=APP_KIND=...`:

| Build | Who | Where | Sign-in |
|---|---|---|---|
| `office` | office admins and accounts | a private site with a random name (`rmo-xxxxxxxxxxxx.web.app` on the demo) | email and password only |
| `resident` | tenants and caretakers | the public site (`<projectId>.web.app`, later the agency's own domain) | phone code, or email for caretakers |
| `tenant` | tenants only | `rent-tenant-home.web.app` on the demo (`TENANT_SITE`) | phone code (or email) |
| `caretaker` | caretakers only | `rent-caretaker-desk.web.app` on the demo (`CARETAKER_SITE`) | email or phone code |
| `all` (default) | everyone | local development and tests | both |

- The tenant and caretaker download does not contain the office screens (the `residentOnly` constant lets the compiler drop them).
- Staff who open a public app, tenants or caretakers who open the office link, and caretakers or tenants who open each other's app, see "This is the ... app" and a Sign out button. Demo passes and "Sign in as" still open tenant and caretaker screens inside the office.
- Invites send office staff the office link (`OFFICE_SITE_URL`) and caretakers their own app (`CARETAKER_SITE_URL`, else `APP_SITE_URL`). Office staff need an email address, because the office link has no phone sign-in.
- The office site sends `X-Robots-Tag: noindex` and `Referrer-Policy: no-referrer`, is not added to Firebase's authorised sign-in domains (that list can be read with the app's public key), and is never written into `.firebaserc` in the repo: `deploy-demo.sh` finds or creates it and puts `.firebaserc` back afterwards.
- A secret link is a second lock, not the first: the Firestore rules and functions check every user's role whatever site they come from.

## Personal demo passes (for prospects)

A pass is a link for one prospect, like `https://rent-office-preview.web.app/demo/NA3jdV6Vex5X`:

- it opens on the first phone or computer that uses it; any other device is refused, so a forwarded link is no use;
- it ends at the time you chose (1 hour to 1 week); after that it opens nowhere, and every rule and function refuses it;
- it runs on its own copy of the sample data (`agencies/pass-<code>`, copied from `agencies/template`), so prospects never see each other's changes or the main demo; the copy is deleted a week after the pass ends;
- inside, a maroon band says whose demo it is and when it ends, with **Agency office**, **Tenant app** and **Caretaker app** to switch between the three sides.

To make one: sign in to the main demo as the owner (your own email, given to `deploy-demo.sh` as `OWNER_EMAIL`), open **Demo passes**, **New demo pass**, type their name (and, if you like, their agency and mobile), pick how long, **Make the pass**. Copy the invite or open it in WhatsApp; nothing is sent for you. Each pass shows whether it was opened and how often, with **More time**, **Allow a new device** and **End now**.

Only the owner (`passOwner` claim, set by `dev-user.js` for `OWNER_EMAIL`) sees **Demo passes**; the shared `admin@demo.test` login does not, since its password is public. The private demo site shows nothing but "This is a private demo" without a pass's link. Code: `functions/src/demoPass.ts`, `app/lib/demo_pass.dart`; check with `cd functions && npm run e2e:pass`.

## Tenant invoices and SMS to tenants

Each landlord has an **invoice day** (1st to 28th, default the 1st; set under **Tenant invoices** or
**Landlords**). At 06:00 Nairobi time that day, every current tenant of that landlord gets the month's
invoice: rent and monthly charges, plus anything unpaid from before (or less their credit). An invoice
day on or before the rent due day bills that month; a later one bills the next month in advance
(the 25th bills next month, due on the 5th). Each invoice is rendered as a PDF, emailed with the PDF
attached when the tenant has an email address, and sent by SMS with the total due and the paybill.
Nothing is sent twice; **Send now** issues a landlord's month by hand, and each invoice can be sent
again by SMS or email. Water is still billed on the 1st for last month's meter readings.

**SMS to tenants** (on Tenant invoices, Messages, and each unit) sends one message to the tenants
picked, filtered by building, owing or notice given, with `{name}`, `{unit}`, `{balance}` and
`{paybill}` filled in for each. Tenants' phone and email are set when a unit is let, or with
**Phone and email** on a unit. Every SMS and email is in **Messages**.

Senders are mock in the demo (`AT_ENV=mock`, `EMAIL_ENV=mock`); with Africa's Talking keys the SMS
go out for real. Code: `functions/src/tenantInvoices.ts`, `functions/src/domain/tenantInvoice.ts`,
`app/lib/invoices.dart`; check with `cd functions && npm run e2e:invoices`.

## Last day to pay and late fees

The agency has a default last day to pay (`settings.dueDay`, the 5th) and a default late fee (off
until switched on, on **Landlords**). Each landlord can have their own (**Payment terms** on the
landlord: last day 1st to 28th; late fee agency default, none, or their own % of the month's unpaid
rent or fixed amount, with grace days, up to 20%). A tenancy whose signed agreement has no late-fee
clause is exempted under **Late fees** on its unit, where an admin can also waive a fee with a reason
(the bill is reversed in the ledger; `penaltyWaivers/{invoiceId}` keeps why). The fee is charged once
a month, on the day after the last day to pay plus the grace days, as its own `penalty` account (not
rent, so no commission). Invoices (SMS, email, PDF) and the D-3 and D+1 reminders say the fee and
the date it is added. Only charge a fee written in the tenancy agreement; tenancies at KES 2,500 a
month or less fall under the Rent Restriction Act. Code: `functions/src/penalties.ts`,
`paymentTerms` in `functions/src/domain/charges.ts`, `app/lib/payment_terms.dart`.

## Properties and units

**Properties and units** in the office app is where buildings and units are added after the
first import. An office admin adds a **landlord** (name, their own M-Pesa paybill, which no other
landlord may use, and the agreed commission or a flagged placeholder) and a **building** (name,
landlord, unit code prefix such as KIL, location, water rate). Office admins and accounts then add
**units**: one at a time, a numbered range (B1 to B10, optionally 01 to 10), or an **Excel/CSV sheet**
(Download template, fill in, Upload sheet; columns code, label, floor, type, use, rent, deposit,
status). Codes get the building's prefix (KIL-B4); a code is the M-Pesa account, so codes that
clash, or that M-Pesa would read as the same account for one paybill (KIL-B4 and KILB4), are refused
before anything is saved. New units start vacant or not rented; tenants are added with **Let this
unit**, which now offers the unit's deposit. Units can be edited (not their code), and removed:
deleted if never let, otherwise kept as out of use. A building can stop being managed once every
unit is empty. Code: `functions/src/property.ts`, `app/lib/properties.dart`; check with
`cd functions && npm run e2e:property`.

## Users (office staff and caretakers)

An office admin opens **Users** to add people: name, email and/or mobile, and a role:
**Office admin** (everything, including users), **Office accounts** (units, payments, statements,
repairs; not users) or **Caretaker** (chosen buildings only, on their phone). The account is made at
once with the matching claims; the invite goes out by email and/or SMS (mock in the demo) and can also
be copied or sent by WhatsApp. It holds no password: email users tap **First time? Set your password**
on the sign-in page (Firebase emails a link), phone users sign in with an SMS code. Each person can be
edited (role, buildings), sent the invite again, have access turned off and on, or be removed. Nobody
can change their own access or the owner's; a demo pass cannot add users. Tenants are not added here:
they sign in with the phone number on their lease. Code: `functions/src/team.ts`, `app/lib/users.dart`;
check with `cd functions && npm run e2e:team`. `APP_SITE_URL` sets the address in invites (default
`https://<project>.web.app`).

## Run locally (emulators, no real Firebase project needed)

```bash
npm i -g firebase-tools
(cd functions && npm i && npm test)
firebase emulators:start --only firestore,auth --project demo-rental-manager
# in another shell: load the pilot workbook (kept outside the repo) and a dev login
cd tools/import-pilot && npm i && npx tsc
FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 GCLOUD_PROJECT=demo-rental-manager \
  node lib/tools/import-pilot/src/import.js "/path/to/Pilot Import Test.xlsx"
FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 node lib/tools/import-pilot/src/dev-user.js
cd ../../app && flutter run -d chrome     # sign in as admin@pilot.test / pilot-dev-only
```

The import checks every unit's rent balance against the sheet's closing
balance and exits non-zero if any differ. On the pilot file: 176 units, 169
leases, 446 ledger entries, 0 mismatches. Re-running it changes nothing.

## End-to-end check (emulators)

With the emulators running (`--only firestore,auth,functions,storage`), the pilot
data and dev user loaded, and `functions/.secret.local` containing
`DARAJA_CALLBACK_TOKEN=local-dev-token`:

```bash
cd functions && npm run e2e
```

It checks: paybill validation accepts `kp 109` / `KP-109` / `Kp109` and refuses
unknown units, other landlords' units, zero amounts and bad tokens; a confirmation
posts once even when Daraja repeats it; an unknown account lands in the inbox,
matching it posts the payment, and a repeat does not reopen it; a payment to an
unknown paybill is kept in `unroutedPayments`; a landlord statement and PDF are generated; reminders are
queued once per tenant per stage.

## M-Pesa (Daraja C2B), per landlord paybill

Each landlord has their own paybill. A payment is matched to a unit by the
paybill (`paybill.shortcode` on the landlord) plus the account number the tenant
typed, normalised so `kp 109`, `KP-109` and `Kp109` all mean unit KP-109.
Daraja's `TransID` is the payment id, so a repeated callback never counts twice.
A payment whose account matches no let unit goes to the agency's
`reconciliationInbox`; one to a paybill no landlord has goes to
`unroutedPayments`. Neither is ever dropped.

`tools/daraja-sandbox` registers the URLs and sends sandbox test payments. It
asks for the Daraja consumer key and secret (or reads `DARAJA_CONSUMER_KEY` /
`DARAJA_CONSUMER_SECRET` from the environment) and writes nothing to disk.

### Mock M-Pesa demo (no Safaricom or Blaze needed)

`npm run mock` in `tools/daraja-sandbox` starts a local stand-in for Daraja with
the same register, simulate and token endpoints. Unlike the real sandbox it
calls the validation URL first, as a live paybill with validation enabled
would, and it can repeat a confirmation to show the duplicate guard.

With the emulators running and data loaded (pilot import or the mock dataset):

```bash
cd tools/daraja-sandbox && npm i
FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 npm run demo -- <agencyId>
```

It gives each landlord without one a mock paybill (600100, 600200, …), registers
the emulator's callback URLs and pays through them: a full balance typed
loosely, a part payment, a callback repeated twice (counted once), an unknown
account (refused at the phone, or in the inbox where validation is off), a
vacant unit and another landlord's unit (both refused). The CLI also works
against the mock: `npm run daraja -- simulate --env mock --shortcode 600100 --account "sc 101" --amount 500`.

### Sandbox test (needs a deployed Firebase project on Blaze)

1. On developer.safaricom.co.ke create an app with M-Pesa Sandbox; note its
   consumer key and secret, and the test paybill shortcode on the Test Credentials page.
2. `firebase functions:secrets:set DARAJA_CALLBACK_TOKEN` (any long random string), then
   `firebase deploy --only functions,firestore`.
3. Put the sandbox shortcode on a test landlord: `paybill.shortcode = "<shortcode>"`.
4. Register and pay:
   ```bash
   cd tools/daraja-sandbox && npm i
   npm run daraja -- register --shortcode <shortcode> --functions https://africa-south1-<project>.cloudfunctions.net
   npm run daraja -- simulate --shortcode <shortcode> --account "kp 109" --amount 10
   npm run daraja -- simulate --shortcode <shortcode> --account "room 7" --amount 10   # lands in the inbox
   ```
5. Check `agencies/<agency>/payments` and `reconciliationInbox` in the console.

The sandbox only calls the confirmation URL: external validation is off by
default on every shortcode, and the emulator test above is where validation is
checked. Callback URLs must not contain the words M-Pesa, Safaricom, exe, exec,
cmd, SQL or query; the tool checks this before registering.

### Going live per landlord

1. The landlord's paybill gets a production Daraja app (C2B product); keep its
   keys in Secret Manager, named by `paybill.secretRef`, never in Firestore or files.
2. Register with `--env production`. Production registration is one-time; to
   change URLs, delete them in the Daraja portal's URL management first.
3. Ask Safaricom (apisupport@safaricom.co.ke) to enable external validation on
   the shortcode, so payments to unknown units are refused at the phone.
4. `--response-type` decides what happens if validation does not answer within
   about 8 seconds: `Completed` (default) takes the money and it lands in the
   inbox if unmatched; `Cancelled` refuses it. With `Cancelled`, set
   `minInstances: 1` on `darajaValidation` so a cold start cannot refuse a tenant's rent.

## SMS reminders (Africa's Talking)

Chosen 8 Dec 2026. Reminders queue daily at 08:00 Nairobi (D-3, D+1, D+5) and
are sent through Africa's Talking when `AT_USERNAME` is set; a reminder older
than 2 days is marked expired instead of being sent late.

1. Create an Africa's Talking account; in the **sandbox** app, generate an API key.
2. `firebase functions:secrets:set AT_API_KEY`, and set `AT_USERNAME=sandbox`,
   `AT_ENV=sandbox` in `functions/.env.<project-id>` (see `functions/.env.example`).
3. Call `sendTestSms` (admin only) and watch the message arrive in the AT simulator.
4. For live: create a live app, top up, apply for an alphanumeric sender ID,
   then set `AT_ENV=live`, `AT_USERNAME=<app username>`, `AT_SENDER_ID=<id>`.

## Commission per landlord

Admins set each landlord's terms on the **Landlords** screen (callable
`setLandlordCommission`): a rate, charged on rent collected or rent billed, an
optional flat monthly fee, and 16% VAT on commission for VAT-registered
agencies. Terms apply from a chosen month and are kept as a history in
`landlords/{id}/commissionTerms/{YYYY-MM}`, so regenerating an older statement
uses the rate that applied then. The importer's placeholder rate stays in the
history as "From import" and is flagged on statements until real terms are set.
Clients cannot write commission fields directly (see `firestore.rules`).

## Vacancies and the listing app

Unit status changes go through `updateUnitStatus` (admins, accounts and
caretakers): occupied → notice (with a move-out date) → vacant (move-out), and
vacant ↔ under repair ↔ not rented. Each change is kept in
`units/{u}/statusHistory`. A move-out ends the lease; the lease keeps its
ledger, so a former tenant's arrears are still owed and a late payment updates
their lease, not the unit card. Move-in happens when a new lease starts.

`publishUnitListing` sends a vacant unit (or one under notice, available from
the move-out date) to the agency's listing app, built from an allow-list of
unit fields so no tenant data can leave. Letting the unit, a repair or taking it
off the market takes the listing down.

**Realtor Platform.** An agency that has both connects them once: the owner makes
a code in Realtor Platform (Users, Rental system) and an office admin pastes it
under Vacancies, *Connect Realtor Platform*. Then:

- **Advertise** opens a form with the photos, kind of home, area, map pin and
  text. Rent, deposit and monthly charges come from the unit. The answers are kept
  (`units/{u}.advert`, and `properties/{p}.advertPlace` for the whole building).
- Editing the unit or building updates the listing at once.
- An advert may wait for a manager's approval there; Vacancies shows that, and
  the reason if it is sent back.
- If Realtor Platform does not answer, nothing here fails: the unit is marked, and
  `syncListingApps` (hourly) sends it again or takes it down. The same job reads
  back what was approved, sent back or closed there.
- Disconnecting takes every advert down first.

The address and key are in `agencies/{a}/private/listingApp`, which no client can
read. A code may point only to Google's function addresses, or to the hosts in
`LISTING_APP_HOSTS` (comma-separated). Demo passes cannot connect. Without a
connection the Advertise button is hidden, except in the demo, where
`LISTINGS_ENV=mock` writes listings to `agencies/{a}/mockListingApp`.

The code is `functions/src/listingApp.ts` and `functions/src/domain/advert.ts`.
`npm run e2e:listings` runs it against a stand-in for Realtor Platform.

## Overview (agency dashboard)

The office app opens on **Overview** (`getDashboard`, any month): rent collected
against rent billed, total owed and the top 10 debtors, occupancy, units empty
over 30 days, and net due to each landlord so far (the same calculation as the
landlord statement, run live and flagged when commission is a placeholder).

## Tenant SMS: receipts, bills, reminders, notices

All tenant SMS go through the outbox `agencies/{a}/messages` and the same
provider switch (`AT_ENV=mock` in the demo). A receipt is sent as soon as a
payment posts (M-Pesa or staff-entered) and an alert as soon as a bill posts
(monthly rent, water, move-in), each with the balance after it; ids
`receipt-{payment}` and `bill-{invoice}` make repeats harmless. Imported history
never sends anything. Office staff can send a notice to every current tenant of
one building (`sendNotice`, kept in `notices`). Reminders at D-3, D+1, D+5 are
unchanged. Wording is a first draft for the advocate review.

## Letting a unit (move-in)

`letUnit` (office staff) lets a vacant unit: it creates the tenant (phone
normalised to 2547…) and lease `{unit}-L{n}` with rent, deposit, start and
optional end date, marks the unit occupied, takes down its listing, and posts a
move-in bill: deposit plus rent for the rest of the first month (prorated by
day, to the shilling). Monthly invoices start the month after (`lease.billFrom`).
The Vacancies screen lists leases ending in the next 60 days.

Each payment (M-Pesa or entered by staff) is split when posted: any unpaid
deposit first, then the oldest unpaid bills (rent, water) by month, and the rest
as rent in advance. The payment keeps its `allocation`, so landlord statements
count only the rent part as rent collected and show deposits received on their
own line, outside the payout (GUESS: the agency holds deposits). Imported
history keeps the sheet's accounts. Reversing a split payment reverses all of it.

## Service charge, garbage and late penalties

A lease can carry monthly `charges` (service charge, garbage). They go on the
same monthly bill as rent, on the `service` account, set at move-in or later with
"Monthly charges" on the unit (`updateLeaseCharges`). Statements show service
collected as its own line and pass it to the landlord (GUESS: no commission on it).

Late penalties are one rule per agency (`settings.penalty`), **off by default**:
a percent of the unpaid rent (at most 20%) or a fixed amount, charged once per
month when that month's rent is still unpaid a set number of days after the due
day. The daily job posts `{lease}-{period}-penalty` on the `penalty` account, so
it never charges twice. Set it on the Landlords screen (`setPenaltyRule`, admin
only). Only switch it on when the tenancy agreements provide for a penalty.

## Emailing landlord statements

Each landlord can have an `email` and an `emailStatements` switch (Landlords
screen, `updateLandlordContact`, admin only). "Email to landlord" on a statement
(`emailLandlordStatement`) sends a short summary of the totals with the PDF
attached; tenant names are never in the email. Each statement version is sent
once (sending again needs a deliberate "Send again"), and the result is kept in
`statementEmails/{statementId}`. With the switch on, the monthly job on the 3rd
emails each new statement.

Only a mock sender exists (`EMAIL_ENV=mock`, set by `scripts/demo.sh`). With no
`EMAIL_ENV`, sending is refused, so nothing goes out until a provider is chosen.
The demo's first landlord gets the made-up address landlord@example.com.

## Repair costs

Office staff add what a repair cost on the Repairs screen ("Add cost",
`addRepairCost`): an amount, what it was for, and the statement month (this
month by default). Each cost becomes an expense (`expenses/repair-{id}-{n}`,
source `repair`) for the unit's landlord and is deducted on that month's
statement, where it is listed item by item (screen and PDF). A repair can have
several costs, such as parts and labour. Costs are shown to office staff only.
GUESS: the landlord pays every repair unless the office charges the tenant for damage (below).

## Paying from the tenant app (M-Pesa Express)

"Pay with M-Pesa" in the tenant app (`payWithMpesa`) asks M-Pesa to send a PIN
prompt to the tenant's phone for their landlord's paybill, with the unit code as
the account. The amount defaults to what they owe; the phone defaults to the
number on file. One prompt at a time per lease (two minutes). The request is
kept in `stkRequests/{CheckoutRequestID}` and the app follows it live.

Daraja reports the result to `darajaStkResult?token=…`. Paid: the payment is
posted keyed by the M-Pesa receipt, the same key as the paybill's C2B
confirmation, so a payment reported both ways counts once. Cancelled, wrong PIN,
no money or no answer: nothing is posted and the tenant sees why.

Only a mock exists (`STK_ENV=mock`, set by `scripts/demo.sh`; in the demo the
"PIN" is entered for you after four seconds). Going live needs each landlord's
paybill enabled for M-Pesa Express, its passkey and Daraja app keys in Secret
Manager, and the callback URL. `darajaClient().stkPush` is built and unit
tested but not yet wired per landlord. Without `STK_ENV` the button is hidden
and tenants see the paybill instructions only.

## Tenant sign-in with a phone number

Tenants need no email or password: "Tenant? Sign in with your phone number" on
the sign-in screen sends an SMS code (Firebase phone auth). After sign-in the app
calls `linkMyTenancy`, which takes the number Firebase verified (from the ID
token, never from the app), finds the tenant with that number (stored as
2547…, 07… or +2547…) and their active lease, and sets the tenant claims. With
several current tenancies the tenant picks one. Staff accounts are never changed.
A number with no current tenancy is told to ask the office to check their number.

On the emulators no SMS is sent: the code is in the Auth emulator
(`/emulator/v1/projects/demo-rental-manager/verificationCodes`, or the Emulator
UI). In the demo, try 0700 000 001 (unit SC-101). Going live needs phone sign-in
switched on in the Firebase console (Blaze plan; Google charges for each SMS
code it sends) and the app's domain in the authorised domains for reCAPTCHA.

## Damage and the deposit at move-out

Decided with the agency (8 Dec 2026): while the tenant still lives in the unit,
damage is billed as an extra charge with the rent; when they move out, the
agency assesses the damage, takes it from the deposit and refunds the rest.

* **Current tenant**: "Charge for damage" on the unit (`chargeTenantDamage`)
  bills one or more items on the `damage` account, due on the next rent due
  date. The tenant gets the usual bill SMS.
* **Moving out**: once the tenant has given notice or moved out, "Deposit at
  move-out" (`previewDepositSettlement`, then `settleTenantDeposit`) lists the
  damage found, works out deposit held, damage, refund and anything still owed,
  then posts it: the damage bill, a payment "from deposit" that clears it
  (unpaid damage billed earlier counts too), and optionally unpaid rent and
  bills. The rest is a refund due to the tenant, who gets an SMS with the
  figures. Once per lease (`depositSettlements/{leaseId}`). "Refund paid"
  (`recordDepositRefund`) records the M-Pesa code, bank reference or cash.
* Deposit held = deposit billed at move-in minus any still unpaid; for leases
  loaded from the pilot sheet, the sheet's deposit held.
* Damage paid (with rent or from the deposit) goes to the landlord: it is a
  line on the statement and in the payout, like rent but with no commission
  (GUESS, like service charge).

## Expenses, advances and landlord payouts

**Expenses and advances** (office sidebar, under Landlords):

- **Add expense**: building, optional unit, category, what for, amount, statement month, paid to and a
  receipt or M-Pesa reference. It comes off that landlord's statement for the month. **Repeat every month**
  makes it a monthly cost (guard, caretaker wage) added to every statement until **Stop**.
  Admins can remove an expense with a reason (it stays listed, struck through). Repair costs still come from the repair ticket.
- **Advances to landlords** (admin): money the agency paid a landlord upfront, with a monthly amount to take
  back. Each statement takes the instalment after commission, tax and expenses, never pushing the payout
  below zero (a short month takes less and the rest waits). The statement and PDF show what was taken and what is still owed.

**Payout steps** on the latest version of each statement: **Mark checked** (office) → **Approve** (admin
only) → **Record payment** (M-Pesa, bank, cheque or cash, with a reference and date). An advance recovery
counts only once the payout is approved. Approved and paid months are frozen: no new statement version, no
new expense for that landlord and month, until an admin reopens it (a paid payout cannot be reopened).

**Month-end checks** (under Money): rent due with no bill, payments waiting to be matched, landlords without
agreed commission, last month's payouts not finished, tenants with no phone, units vacant over two weeks and
not advertised, failed SMS. Each opens the page that fixes it.

Code: `functions/src/domain/payouts.ts`, `functions/src/domain/checks.ts`, `functions/src/payouts.ts`,
`functions/src/checks.ts`, `app/lib/expenses.dart`, `app/lib/checks.dart`. Check with `cd functions && npm run e2e:payouts`
(on fresh emulator data from `scripts/demo.sh`).

## Changing the rent and renewing a lease

- **Change the rent** (unit page, More) sets a sitting tenant's rent from a chosen month
  (`changeTenancyTerms`). The month must not be billed yet. `lease.rentSteps` keeps each change, so
  `rentFor` (`domain/rent.ts`) bills every month at its own rent; the daily invoice run also puts a new
  rent on the lease and unit when its month comes (`startDueRents`). Until then it can be cancelled.
- A higher rent with short notice is saved only after the office confirms it is settled: 30 days for
  homes (our own guide, not a fixed legal period), two months and the prescribed form for business
  premises (Cap 301 s.4), Tribunal approval at KES 2,500 or less (Rent Restriction Act), and any
  increase inside a fixed term.
- **Renew** (unit page, or Leases ending soon) sets a new end date or month to month, with a new rent if
  wanted. `lease.termStart` is the first day of the present term.
- The tenant is told by SMS and sees a coming change on their Home. `leaseChanges` keeps who changed what.

Check: `cd functions && npm run e2e:terms` (Firestore emulator only).

## Putting payments right

- **Record payment** (unit page, or a past tenancy): cash, bank or an M-Pesa message typed in by the
  office (`recordManualPayment`). A repeated tap is one payment; a likely repeat is asked about; an
  M-Pesa code already in the books or in Unmatched payments is refused. A receipt or bank slip
  (PDF or photo, up to 3) can be attached, and a pasted M-Pesa message fills in the code, amount and
  day. They are kept in `paymentProofs` (files in Storage under the same name), office staff only,
  and open from the payment on the statement; a moved payment keeps them.
- Open a payment on a tenant's statement to **move** it to the right tenant (`moveTenantPayment`, both
  sides in one transaction) or **reverse** it (`reverseTenantPayment`). Admins only. Nothing is deleted:
  the first payment stays, marked `reversed`, so a repeated M-Pesa callback still cannot post twice.
- A month whose payout is approved or paid is closed. A payment recorded for it later is counted on
  the landlord's first open month, and one reversed later is taken back there
  (`domain/statementCarry.ts`; each statement keeps `countedPaymentIds` and `carriedItems`).
- **Water when the tenant changes** (buildings with a price per unit of water): the move-out and move-in pop-ups
  ask for the meter and show the units and amount before saving (`unitMeterNow`). The leaving tenant is
  billed up to their number at once and the new one from theirs, which they see on their Home straight away.
  Water used in between, while the unit is empty, is the landlord's: no bill, but listed on that month's
  statement (`meterReadings.emptyWater`). What happens to the payout is set per building, under Edit building,
  "Who pays the building's water bill?" (`properties/{p}.waterPaidBy`). Landlord (default): tenants' water money
  is passed on and empty units are only shown, as they are in the landlord's own bill. Agency: it keeps the
  tenants' water money and empty units come off the payout at the tenants' price; the bill is then not an
  expense too (the statement warns). Worked out after the month was approved, it goes on the next open month.
  A number left out waits in `units/{u}.meterDue`: it shows on the caretaker's Meters
  page and in the month-end checks, and that water is held until it is typed there or under More, Water meter
  at change of tenant. One number serves both only when the next tenant came the same or the next day. A
  move-in number typed after the first monthly reading bills that first water then.
  Far more water than usual is asked about before it is saved ("Is the meter number right?"; the server throws
  `SureOfReading` until it is sent with `sure`). The office can correct a move-out number until later water is
  billed: the wrong bill is cancelled (`cancelInvoice`: reversal entries, `invoices/{i}.cancelled`) and the right one
  is made and sent (`…-water-final-2`, `corrects`). Settling a deposit warns when the last water is not billed yet.
  Not covered: a deposit already settled against the wrong bill is not settled again; the tenant shows in credit.
- **A replaced water meter** (unit page, More, Water meter replaced; `recordMeterReplacement`, office only): the day, the
  old meter's last number (or "could not be read") and the new one's first go on `units/{u}.meterSwaps`. All water is worked
  out on a running scale (`runningM3` in `domain/water.ts`), so units on both meters add up in one bill, while bills, the
  tenant's Home and statements show the real numbers ("old meter 120 to 125, new meter 0 to 3"). Readings held because the
  new meter is lower are checked again at once, and billed when their bill day has passed. The last replacement can be
  corrected or taken off: monthly water bills made from it are cancelled and made again (`…-water-2`, `corrects`). Refused
  once a later tenant's last bill, or empty-unit water, was made from it, and when water after that day is already billed.
- **Rent paid ahead** covers what a leaving tenant owes, then goes back with the deposit, and comes off
  the landlord's statement (a `payments` document with a minus amount, source `refund`).

Check: `cd functions && npm run e2e:money` (Firestore emulator only).

## Caretakers and tenants (one app, three homes)

The same Flutter app shows a different home by the sign-in's role claim:
office staff (`admin`, `accounts`) get the board; a `caretaker` (with
`propertyIds`) gets phone screens for their buildings; a `tenant` (with
`leaseId`, `unitId`) gets their own balance, how to pay (paybill and account),
statement and repairs. `firestore.rules` limit each role to its own data:
caretakers see only their buildings and no payments or landlords; tenants see
only their own unit, lease, bills, payments and repair tickets.

* **Water in units**: everyone sees units, as on a Kenyan water bill (1 unit = 1 m³ = 1,000 litres,
  the black numbers on the meter). The caretaker types only the meter number. Units and amount show
  on the tenant's Home the same day (`leases/{l}.waterUse`), then on the bill, SMS, invoice list and
  statements, and per unit on the landlord's statement. Only whole units are billed; litres left over
  fall into the next reading. Field names still end in M3 / `waterRateCents` is the price of one unit.
* **Landlord statement, unit by unit**: each line adds up across, in the order of a rent book: brought forward,
  the month's charges (rent, water, other), to be paid, paid, balance, with a totals row. Balances are the
  month's own, worked out from the ledger (`tenancyMonth` in `domain/statement.ts`), so a statement's balance is
  the next one's brought forward and paying in December does not change November's. Tenants who have moved
  out are in their unit's line, marked with a star.
* **Statement files**: landlord, tenant and unit statements share one PDF look (`pdfKit.ts`: colours, Poppins and
  Inter from `functions/assets/fonts`, page header and footer), and each can also be downloaded as Excel or CSV.
  `domain/statementExport.ts` builds the tables; `xlsx.ts` writes the workbook with no extra package. Excel has
  live totals, real dates and a frozen heading row. CSV is one plain table with no totals, so accounting software can
  read it. Text that starts like a formula is made harmless in both. A landlord's file is made from the saved
  statement (`exportLandlordStatement`), so its figures match the PDF. Statements made earlier keep their old PDF.
* **A reading that looks wrong** (lower than the last, over 3 times the usual, or over 100 units with
  no history) is not billed. The caretaker taps Read again (`readMeterAgain`): a new number replaces it,
  the same number confirms it. One still lower stays held until the office types that the meter was replaced. Left alone, the next good
  reading covers both months. It also shows in the month-end checks. A reading below the number at the
  last move-in or move-out is held too. An accepted number typed wrong can be changed (the pencil on
  the Read list, same callable) until it is billed.
* **Meter readings**: caretakers write `meterReadings/{unit}_{YYYY-MM}` straight
  to Firestore (create-only), so readings save on the phone with no signal and
  sync later. A function compares each with the last one: first reading is a
  baseline, a lower reading or a jump over 3x usual use is held for checking.
  Checked readings are billed as a water invoice (`{lease}-{month}-water`) on the
  1st, in buildings with `properties/{p}.waterRateCents` (mock data: KES 150 a unit).
* **Repairs**: tenants and caretakers report with photos (`reportRepairTicket`);
  caretakers and the office move them to being fixed / fixed (`updateRepairTicket`).
  Costs on landlord statements come later (Phase 2 expenses).
* Demo logins: `caretaker@demo.test` and `tenant@demo.test`, password `pilot-dev-only`.
  Real tenants will sign in by phone number (not built yet).

## Decided (8 Dec 2026)

One landlord per workbook; balance b/f dated October; November payments dated
15 Nov; water a separate account.

## First-version guesses (to confirm)

* Jan–Oct payments are kept as reference history only, since November's balance b/f already includes them.
* Commission defaults to rent collected (rent billed is an option per landlord), never on water. Water collected passes to the landlord.
* Units with unknown use are taxed as residential when MRI withholding is on, so tax is never under-withheld.
* Landlord statement PDFs list units and amounts but not tenant names.
* Reminder wording is a first draft; an advocate should approve it before wider rollout.
* Rent is due on the 1st for ageing; invoices show the 5th as the due date.
* Water is its own account, so the rent balance matches the sheet and water is shown beside it.
* Region `africa-south1`; neutral theme until the Realtor Platform's `packages/ui` is wired in.
* Service charge and garbage pass to the landlord with no commission; penalties go to the landlord too. Commission is on rent only.
* Daraja handlers are tested on the emulator with Daraja-shaped payloads, not yet against the real sandbox.

```text
```

**Never commit pilot workbooks or exports**: they contain tenants' names and
phone numbers. `.gitignore` blocks `*.xlsx` and `*.csv`.
