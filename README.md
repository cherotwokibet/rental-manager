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
firebase emulators:start --project demo-rental-manager
# in another shell: load the pilot workbook (kept outside the repo)
cd tools/import-pilot && npm i
FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 GCLOUD_PROJECT=demo-rental-manager \
  npm run import -- "/path/to/Pilot Import Test.xlsx"
cd ../../app && flutter run -d chrome
```

**Never commit pilot workbooks or exports**: they contain tenants' names and
phone numbers. `.gitignore` blocks `*.xlsx` and `*.csv`.
