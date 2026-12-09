#!/usr/bin/env bash
# Deploy the mock-data demo to a real Firebase project, for trying it on a phone.
#   FIREBASE_SA_KEY='<service account JSON>' ./scripts/deploy-demo.sh [projectId] [--reseed]
# Mock only: DEMO_MODE=true, mock M-Pesa, SMS, email and listing app. Never load pilot data here.
# The project needs Blaze, a Firestore database (africa-south1), Storage, and Email + Phone sign-in.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="${1:-rems-cd240}"
RESEED="${2:-}"
FLUTTER="${FLUTTER:-flutter}"
command -v "$FLUTTER" >/dev/null || FLUTTER=/home/user/flutter/bin/flutter
cd "$ROOT"

# The key lives in a temp file outside the repo and is removed on exit.
if [ -n "${FIREBASE_SA_KEY:-}" ]; then
  KEY="$(mktemp /tmp/sa-XXXXXX.json)"; chmod 600 "$KEY"; trap 'rm -f "$KEY"' EXIT
  printf '%s' "$FIREBASE_SA_KEY" > "$KEY"
  export GOOGLE_APPLICATION_CREDENTIALS="$KEY"
fi
[ -n "${GOOGLE_APPLICATION_CREDENTIALS:-}" ] || { echo "Set FIREBASE_SA_KEY (or GOOGLE_APPLICATION_CREDENTIALS)"; exit 1; }
FB="firebase --project $PROJECT --non-interactive"

echo "1/6 Building functions and tools"
(cd functions && npm install --silent && npm run build --silent)
(cd tools/import-pilot && npm install --silent && npx tsc)

echo "2/6 Demo settings for $PROJECT (all mock)"
cat > "functions/.env.$PROJECT" <<ENV
DEMO_MODE=true
AT_ENV=mock
LISTINGS_ENV=mock
EMAIL_ENV=mock
STK_ENV=mock
AT_USERNAME=
AT_SENDER_ID=
ENV
for s in DARAJA_CALLBACK_TOKEN AT_API_KEY; do
  if ! $FB functions:secrets:access "$s" >/dev/null 2>&1; then
    # Not used by the mock providers; a random value so nothing guessable is deployed.
    openssl rand -hex 24 | tr -d '\n' | $FB functions:secrets:set "$s" --data-file - >/dev/null
    echo "  set secret $s (random placeholder)"
  fi
done

echo "3/6 Web app config"
APP_ID="$($FB apps:list WEB --json | node -e 'const r=JSON.parse(require("fs").readFileSync(0));const a=(r.result||[])[0];process.stdout.write(a?a.appId:"")')"
if [ -z "$APP_ID" ]; then
  APP_ID="$($FB apps:create WEB "Rental manager demo" --json | node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(0)).result.appId)')"
fi
CFG="$($FB apps:sdkconfig WEB "$APP_ID" --json)"
get() { node -e 'const r=JSON.parse(process.argv[1]).result;const c=r.sdkConfig||r;process.stdout.write(c[process.argv[2]]||"")' "$CFG" "$1"; }
API_KEY="$(get apiKey)"; BUCKET="$(get storageBucket)"; SENDER="$(get messagingSenderId)"

echo "4/6 Building the web app"
(cd app && "$FLUTTER" build web --no-web-resources-cdn \
  --dart-define=USE_EMULATORS=false --dart-define=DEMO=true --dart-define=AGENCY_ID=demo \
  --dart-define=FIREBASE_PROJECT_ID="$PROJECT" --dart-define=FIREBASE_API_KEY="$API_KEY" \
  --dart-define=FIREBASE_APP_ID="$APP_ID" --dart-define=FIREBASE_STORAGE_BUCKET="$BUCKET" \
  --dart-define=FIREBASE_SENDER_ID="$SENDER")

echo "5/6 Deploying rules, indexes, functions, storage rules and hosting"
$FB deploy --only firestore,functions,storage,hosting --force

echo "6/6 Mock data and demo logins"
export GCLOUD_PROJECT="$PROJECT" ALLOW_PRODUCTION=yes
SEEDED="$(cd tools/import-pilot && node -e '
  const {initializeApp}=require("firebase-admin/app");const {getFirestore}=require("firebase-admin/firestore");
  initializeApp({projectId:process.env.GCLOUD_PROJECT});
  getFirestore().doc("agencies/demo").get().then(d=>process.stdout.write(d.exists?"yes":"no"));' 2>/dev/null || echo no)"
if [ "$SEEDED" = no ] || [ "$RESEED" = --reseed ]; then
  MOCK="$(mktemp /tmp/rental-mock-XXXXXX.xlsx)"
  node tools/import-pilot/lib/tools/import-pilot/src/mock-data.js "$MOCK"
  AGENCY_NAME="Demo agency" node tools/import-pilot/lib/tools/import-pilot/src/import.js "$MOCK" demo
  rm -f "$MOCK"
else
  echo "  agency 'demo' already has data (pass --reseed to load it again)"
fi
node tools/import-pilot/lib/tools/import-pilot/src/dev-user.js demo

cat <<TXT
Done. Open https://$PROJECT.web.app
  admin@demo.test, caretaker@demo.test or tenant@demo.test, password pilot-dev-only
  tenant phone sign-in: 0700 000 001 with the test code set in the console
TXT
