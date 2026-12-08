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

## First-version guesses (to confirm)

* One landlord per workbook (KCB Group, Graneko).
* Balance b/f is dated October, so it ages as 60+ days; the sheets do not say how old it is.
* November payments are dated 15 Nov (the sheets have no dates). Jan–Oct payments are kept as
  reference history only, since November's balance b/f already includes them.
* Rent is due on the 1st for ageing; invoices show the 5th as the due date.
* Water is its own account, so the rent balance matches the sheet and water is shown beside it.
* Region `africa-south1`; neutral theme until the Realtor Platform's `packages/ui` is wired in.
* Daraja validation/confirmation handlers are written but not yet tested against the sandbox.

```text
```

**Never commit pilot workbooks or exports**: they contain tenants' names and
phone numbers. `.gitignore` blocks `*.xlsx` and `*.csv`.
