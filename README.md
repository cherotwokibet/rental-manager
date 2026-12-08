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
| `firestore.rules` | Ledger collections are read-only to every client |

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
unknown units, other landlords' units and bad tokens; a confirmation posts once
even when Daraja repeats it; an unknown account lands in the inbox and matching
it posts the payment; a landlord statement and PDF are generated; reminders are
queued once per tenant per stage.

## M-Pesa setup per landlord (not done yet)

1. Landlord's paybill goes live on Daraja; store `paybill.shortcode` on the landlord
   and the Daraja keys in Secret Manager (never in Firestore).
2. Register C2B URLs with `ResponseType: Cancelled` so validation is enforced:
   `.../darajaValidation?token=…` and `.../darajaConfirmation?token=…`.
3. Ask Safaricom to enable external validation on the shortcode.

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

## Decided (8 Dec 2026)

One landlord per workbook; balance b/f dated October; November payments dated
15 Nov; water a separate account.

## First-version guesses (to confirm)

* Jan–Oct payments are kept as reference history only, since November's balance b/f already includes them.
* Commission is charged on rent collected (not billed), and not on water. Water collected passes to the landlord.
* Units with unknown use are taxed as residential when MRI withholding is on, so tax is never under-withheld.
* Landlord statement PDFs list units and amounts but not tenant names.
* Reminder wording is a first draft; an advocate should approve it before wider rollout.
* Rent is due on the 1st for ageing; invoices show the 5th as the due date.
* Water is its own account, so the rent balance matches the sheet and water is shown beside it.
* Region `africa-south1`; neutral theme until the Realtor Platform's `packages/ui` is wired in.
* Daraja handlers are tested on the emulator with Daraja-shaped payloads, not yet against the real sandbox.

```text
```

**Never commit pilot workbooks or exports**: they contain tenants' names and
phone numbers. `.gitignore` blocks `*.xlsx` and `*.csv`.
