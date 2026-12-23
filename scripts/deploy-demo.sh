#!/usr/bin/env bash
# Deploy the mock-data demo to a real Firebase project, for trying it on a phone.
#   FIREBASE_SA_KEY='<service account JSON>' ./scripts/deploy-demo.sh [projectId] [--reseed]
# Mock only: DEMO_MODE=true, mock M-Pesa, SMS, email and listing app. Never load pilot data here.
# The project needs Blaze, a Firestore database (africa-south1), Storage, and Email + Phone sign-in.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="${1:-rems-cd240}"
RESEED="${2:-}"
# The private demo site for personal demo passes: a neutral name, so the address does not say whose demo it is.
if [ "$PROJECT" = rems-cd240 ]; then PASS_SITE="${PASS_SITE:-rent-office-preview}"; else PASS_SITE="${PASS_SITE:-$PROJECT-preview}"; fi
FLUTTER="${FLUTTER:-flutter}"
command -v "$FLUTTER" >/dev/null || FLUTTER=/home/user/flutter/bin/flutter
cd "$ROOT"

# The office's private site name must never be committed (the repo is public): .firebaserc is put back on exit.
RC_BACKUP="$(mktemp /tmp/firebaserc-XXXXXX)"; cp .firebaserc "$RC_BACKUP"
KEY=""
trap 'cp "$RC_BACKUP" .firebaserc; rm -f "$RC_BACKUP" ${KEY:+"$KEY"}' EXIT
# The key lives in a temp file outside the repo and is removed on exit.
if [ -n "${FIREBASE_SA_KEY:-}" ]; then
  KEY="$(mktemp /tmp/sa-XXXXXX.json)"; chmod 600 "$KEY"
  printf '%s' "$FIREBASE_SA_KEY" > "$KEY"
  export GOOGLE_APPLICATION_CREDENTIALS="$KEY"
fi
[ -n "${GOOGLE_APPLICATION_CREDENTIALS:-}" ] || { echo "Set FIREBASE_SA_KEY (or GOOGLE_APPLICATION_CREDENTIALS)"; exit 1; }
FB="firebase --project $PROJECT --non-interactive"

echo "1/6 Building functions and tools"
(cd functions && npm install --silent && npm run build --silent)
(cd tools/import-pilot && npm install --silent && npx tsc)

# Office staff use their own private site, apart from the tenant and caretaker app on $PROJECT.web.app.
# Its name is random and found again on later deploys (OFFICE_SITE overrides). It is served under Google's
# shared *.web.app certificate, so it is not published in certificate logs the way a custom domain is.
OFFICE_SITE="${OFFICE_SITE:-}"
if [ -z "$OFFICE_SITE" ]; then
  OFFICE_SITE="$($FB hosting:sites:list --json | node -e '
    const r=JSON.parse(require("fs").readFileSync(0)).result; const s=(r.sites||r||[]).map(x=>x.name.split("/").pop());
    process.stdout.write(s.find(n=>/^rmo-[a-z0-9]{12}$/.test(n))||"")')"
fi
if [ -z "$OFFICE_SITE" ]; then
  # (node, not tr | head: under pipefail the cut-off tr fails and stops the script)
  OFFICE_SITE="rmo-$(node -e 'const c="abcdefghijklmnopqrstuvwxyz0123456789";process.stdout.write([...require("crypto").randomBytes(12)].map(b=>c[b%36]).join(""))')"
  $FB hosting:sites:create "$OFFICE_SITE" >/dev/null
  echo "  created the private office site"
fi

# Tenants and caretakers also get a link each (the shared $PROJECT.web.app keeps working for both).
# Names of their own, unlike the project's, so the links do not look like each other.
if [ "$PROJECT" = rems-cd240 ]; then
  TENANT_SITE="${TENANT_SITE:-rent-tenant-home}"; CARETAKER_SITE="${CARETAKER_SITE:-rent-caretaker-desk}"
else
  TENANT_SITE="${TENANT_SITE:-$PROJECT-tenants}"; CARETAKER_SITE="${CARETAKER_SITE:-$PROJECT-caretakers}"
fi
for S in "$TENANT_SITE" "$CARETAKER_SITE"; do
  $FB hosting:sites:get "$S" >/dev/null 2>&1 || { $FB hosting:sites:create "$S" >/dev/null; echo "  created site $S"; }
done

echo "2/6 Demo settings for $PROJECT (all mock)"
cat > "functions/.env.$PROJECT" <<ENV
DEMO_MODE=true
AT_ENV=mock
LISTINGS_ENV=mock
EMAIL_ENV=mock
STK_ENV=mock
AT_USERNAME=
AT_SENDER_ID=
DEMO_SITE_URL=https://$PASS_SITE.web.app
APP_SITE_URL=https://$PROJECT.web.app
OFFICE_SITE_URL=https://$OFFICE_SITE.web.app
CARETAKER_SITE_URL=https://$CARETAKER_SITE.web.app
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

echo "  private demo site $PASS_SITE"
$FB hosting:sites:get "$PASS_SITE" >/dev/null 2>&1 || $FB hosting:sites:create "$PASS_SITE" >/dev/null
$FB target:apply hosting app "$PROJECT" >/dev/null
$FB target:apply hosting pass "$PASS_SITE" >/dev/null
$FB target:apply hosting office "$OFFICE_SITE" >/dev/null
$FB target:apply hosting tenant "$TENANT_SITE" >/dev/null
$FB target:apply hosting caretaker "$CARETAKER_SITE" >/dev/null

echo "4/6 Building the web apps: tenant and caretaker together, tenant, caretaker, office (private link and demo passes)"
for KIND in resident tenant caretaker office; do
  (cd app && "$FLUTTER" build web --no-web-resources-cdn -o "build/$KIND" --dart-define=APP_KIND=$KIND \
    --dart-define=USE_EMULATORS=false --dart-define=DEMO=true --dart-define=AGENCY_ID=demo \
    --dart-define=FIREBASE_PROJECT_ID="$PROJECT" --dart-define=FIREBASE_API_KEY="$API_KEY" \
    --dart-define=FIREBASE_APP_ID="$APP_ID" --dart-define=FIREBASE_STORAGE_BUCKET="$BUCKET" \
    --dart-define=FIREBASE_SENDER_ID="$SENDER" --dart-define=PASS_SITE_HOST="$PASS_SITE.web.app" \
    --dart-define=RESIDENT_SITE_URL="https://$PROJECT.web.app" \
    --dart-define=TENANT_SITE_URL="https://$TENANT_SITE.web.app" --dart-define=CARETAKER_SITE_URL="https://$CARETAKER_SITE.web.app")
done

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
# Bills posted before ledger entries carried a due date (does nothing once they all have one).
node tools/import-pilot/lib/tools/import-pilot/src/backfill-due-dates.js
# OWNER_EMAIL: your own login, the owner and root admin (the only one who sees Demo passes).
OWNER_EMAIL="${OWNER_EMAIL:-}" node tools/import-pilot/lib/tools/import-pilot/src/dev-user.js demo
node tools/import-pilot/lib/tools/import-pilot/src/demo-emails.js demo
node tools/import-pilot/lib/tools/import-pilot/src/demo-inbox.js demo
# The sample data each personal demo pass gets a copy of (never signed in to directly).
TEMPLATE="$(cd tools/import-pilot && node -e '
  const {initializeApp}=require("firebase-admin/app");const {getFirestore}=require("firebase-admin/firestore");
  initializeApp({projectId:process.env.GCLOUD_PROJECT});
  getFirestore().doc("agencies/template").get().then(d=>process.stdout.write(d.exists?"yes":"no"));' 2>/dev/null || echo no)"
if [ "$TEMPLATE" = no ]; then
  MOCK="$(mktemp /tmp/rental-mock-XXXXXX.xlsx)"
  node tools/import-pilot/lib/tools/import-pilot/src/mock-data.js "$MOCK"
  AGENCY_NAME="Sample agency" node tools/import-pilot/lib/tools/import-pilot/src/import.js "$MOCK" template
  rm -f "$MOCK"
fi
node tools/import-pilot/lib/tools/import-pilot/src/demo-emails.js template
node tools/import-pilot/lib/tools/import-pilot/src/demo-inbox.js template
# Older tenant records get the keys the duplicate checks use (safe to run again); lists shared details.
node tools/import-pilot/lib/tools/import-pilot/src/backfill-tenant-keys.js demo
node tools/import-pilot/lib/tools/import-pilot/src/backfill-tenant-keys.js template
# This month's rent on the sample data (the daily invoice-day job keeps it current after that), so a new pass opens on a live month.
(cd functions && node -e '
  const {initializeApp}=require("firebase-admin/app");const {getFirestore}=require("firebase-admin/firestore");
  initializeApp({projectId:process.env.GCLOUD_PROJECT});
  const p=new Date(Date.now()+3*3600e3).toISOString().slice(0,7);
  require("./lib/src/invoicing").generateInvoices(getFirestore(),p,{agencyId:"template"}).then(r=>console.log("  template invoices",p,r));')
# Demo passes sign in with custom tokens: the functions' service account must be allowed to sign them,
# and the private demo site must be an authorised sign-in domain.
# Phone sign-in needs the public sites on the list too; never the office site (the list is public).
(cd tools/import-pilot && PASS_HOST="$PASS_SITE.web.app $TENANT_SITE.web.app $CARETAKER_SITE.web.app" node -e '
  const {applicationDefault}=require("firebase-admin/app");
  (async()=>{
    const p=process.env.GCLOUD_PROJECT; const {access_token:t}=await applicationDefault().getAccessToken();
    const H={authorization:"Bearer "+t,"content-type":"application/json"};
    const num=(await (await fetch(`https://cloudresourcemanager.googleapis.com/v1/projects/${p}`,{headers:H})).json()).projectNumber;
    const sa=`${num}-compute@developer.gserviceaccount.com`, url=`https://iam.googleapis.com/v1/projects/${p}/serviceAccounts/${sa}`;
    const pol=await (await fetch(url+":getIamPolicy",{method:"POST",headers:H})).json();
    const role="roles/iam.serviceAccountTokenCreator", m=`serviceAccount:${sa}`;
    pol.bindings=pol.bindings||[]; let b=pol.bindings.find(x=>x.role===role);
    if(!b){b={role,members:[]};pol.bindings.push(b);}
    if(!b.members.includes(m)){ b.members.push(m); const r=await fetch(url+":setIamPolicy",{method:"POST",headers:H,body:JSON.stringify({policy:pol})}); console.log("  token signing for",sa,r.status); }
    const cfgUrl=`https://identitytoolkit.googleapis.com/admin/v2/projects/${p}/config`;
    const cfg=await (await fetch(cfgUrl,{headers:{...H,"x-goog-user-project":p}})).json();
    const doms=cfg.authorizedDomains||[];
    const add=process.env.PASS_HOST.split(" ").filter(h=>h&&!doms.includes(h));
    if(add.length){ const r=await fetch(cfgUrl+"?updateMask=authorizedDomains",{method:"PATCH",headers:{...H,"x-goog-user-project":p},body:JSON.stringify({authorizedDomains:[...doms,...add]})}); console.log("  authorised domains",add.join(" "),r.status); }
  })().catch(e=>{console.error("  pass setup:",e.message);process.exit(1)});')

cat <<TXT
Done.
  office (staff only, keep this link private): https://$OFFICE_SITE.web.app
  tenants and caretakers: https://$PROJECT.web.app
  tenants only: https://$TENANT_SITE.web.app
  caretakers only: https://$CARETAKER_SITE.web.app
  personal demo passes: sign in as the owner (OWNER_EMAIL), then Demo passes (links open on https://$PASS_SITE.web.app)
  admin@demo.test, caretaker@demo.test or tenant@demo.test, password pilot-dev-only
  tenant phone sign-in: 0700 000 001 with the test code set in the console
TXT
