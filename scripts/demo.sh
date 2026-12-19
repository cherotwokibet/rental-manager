#!/usr/bin/env bash
# One-command demo on mock data: no pilot data, no real M-Pesa, no real SMS.
#   ./scripts/demo.sh          start emulators, load mock data, print next steps
# Needs: Node 22, firebase-tools, Java (for the Firestore emulator), Flutter for the app.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT=demo-rental-manager
cd "$ROOT"

echo "1/5 Building functions and tools"
(cd functions && npm install --silent && npm run build --silent)
(cd tools/import-pilot && npm install --silent && npx tsc)

echo "2/5 Demo settings (mock SMS, mock email, mock M-Pesa prompts, mock listing app, demo controls on)"
[ -f functions/.env.local ] || cat > functions/.env.local <<ENV
DEMO_MODE=true
AT_ENV=mock
LISTINGS_ENV=mock
EMAIL_ENV=mock
STK_ENV=mock
AT_USERNAME=
AT_SENDER_ID=
APP_SITE_URL=http://localhost:8090
ENV
# Older demo setups: add the newer mock switches.
grep -q LISTINGS_ENV functions/.env.local || echo LISTINGS_ENV=mock >> functions/.env.local
grep -q EMAIL_ENV functions/.env.local || echo EMAIL_ENV=mock >> functions/.env.local
grep -q STK_ENV functions/.env.local || echo STK_ENV=mock >> functions/.env.local
grep -q APP_SITE_URL functions/.env.local || echo APP_SITE_URL=http://localhost:8090 >> functions/.env.local
grep -q DEMO_SITE_URL functions/.env.local || echo DEMO_SITE_URL=http://localhost:8090 >> functions/.env.local
grep -q OFFICE_SITE_URL functions/.env.local || echo OFFICE_SITE_URL=http://localhost:8090 >> functions/.env.local
grep -q CARETAKER_SITE_URL functions/.env.local || echo CARETAKER_SITE_URL=http://localhost:8090 >> functions/.env.local
[ -f functions/.secret.local ] || printf 'DARAJA_CALLBACK_TOKEN=local-dev-token\nAT_API_KEY=not-used-in-mock\n' > functions/.secret.local

echo "3/5 Starting emulators (log: /tmp/rental-emulators.log)"
: > /tmp/rental-emulators.log
firebase emulators:start --only firestore,auth,functions,storage --project "$PROJECT" > /tmp/rental-emulators.log 2>&1 &
for _ in $(seq 1 60); do grep -q "All emulators ready" /tmp/rental-emulators.log && break; sleep 3; done
grep -q "All emulators ready" /tmp/rental-emulators.log || { echo "emulators did not start; see the log"; exit 1; }

echo "4/5 Generating and loading mock data into agency 'demo'"
MOCK=/tmp/rental-mock-data.xlsx
node tools/import-pilot/lib/tools/import-pilot/src/mock-data.js "$MOCK"
FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 GCLOUD_PROJECT=$PROJECT AGENCY_NAME="Demo agency" \
  node tools/import-pilot/lib/tools/import-pilot/src/import.js "$MOCK" demo
FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 GCLOUD_PROJECT=$PROJECT \
  node tools/import-pilot/lib/tools/import-pilot/src/dev-user.js demo
FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 GCLOUD_PROJECT=$PROJECT \
  node tools/import-pilot/lib/tools/import-pilot/src/demo-emails.js demo
FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 GCLOUD_PROJECT=$PROJECT \
  node tools/import-pilot/lib/tools/import-pilot/src/demo-inbox.js demo

echo "5/5 Ready."
cat <<TXT
  Admin app:   cd app && flutter run -d chrome
               sign in as admin@demo.test / pilot-dev-only, then open the Demo screen
               or as caretaker@demo.test or tenant@demo.test (same password) for their phone screens;
               Demo controls > "Sign in as" opens any tenant's or caretaker's app
  Emulator UI: http://127.0.0.1:4000
  Check flow:  cd functions && npm run e2e:demo
  Stop:        kill the 'firebase emulators' process (or close this terminal)
TXT
