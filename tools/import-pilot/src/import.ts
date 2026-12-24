/**
 * Load the converted pilot workbook into Firestore.
 *
 *   FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 GCLOUD_PROJECT=demo-rental-manager \
 *     npm run import -- "/path/to/Pilot Import Test.xlsx" [agencyId]
 *
 * Money goes through functions/src/ledger/post.ts (the same code Cloud
 * Functions use), so imported balances obey the same append-only rules.
 * Safe to re-run: every write is create-only and keyed by a stable id.
 * The workbook holds tenant personal data: keep it out of the repository.
 */
import ExcelJS from "exceljs";
import { initializeApp } from "firebase-admin/app";
import { getFirestore, Firestore } from "firebase-admin/firestore";
import { AlreadyPosted, postInvoice, postOpeningBalance, postPayment } from "../../../functions/src/ledger/post";
import { MPESA_RECEIPT, toCents } from "../../../functions/src/domain/ledger";
import { accountKey } from "../../../functions/src/domain/mpesa";
import type { Invoice, InvoiceLine, Payment, UnitStatus, UnitUse } from "../../../functions/src/domain/types";

type Row = Record<string, unknown>;
const BATCH = "pilot-2026-11";
const PERIOD = "2026-11";
const OPENING_PERIOD = "2026-10";          // balance b/f belongs to before November
const INVOICE_DATE = "2026-11-01T00:00:00+03:00";
const PAYMENT_DATE = "2026-11-15T12:00:00+03:00"; // GUESS: sheets have no payment dates
const PREFIX: Record<string, string> = { "Kongonyot Plaza": "KP", "Moi Gardens": "MG", "Kaptebengwet": "KB", "Nyagacho": "NY" };

const slug = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/(^-|-$)/g, "");
const str = (v: unknown) => (v == null ? "" : String(v).trim());
const numOrNull = (v: unknown) => (v == null || v === "" ? null : Number(v));

async function readSheets(path: string): Promise<Record<string, Row[]>> {
  const wb = new ExcelJS.Workbook();
  await wb.xlsx.readFile(path);
  const out: Record<string, Row[]> = {};
  wb.eachSheet((ws) => {
    const rows: Row[] = [];
    let header: string[] = [];
    ws.eachRow({ includeEmpty: false }, (row, i) => {
      const vals = (row.values as unknown[]).slice(1).map((v) =>
        v && typeof v === "object" && "result" in (v as object) ? (v as { result: unknown }).result : v);
      if (i === 1) { header = vals.map(str); return; }
      const r: Row = {};
      header.forEach((h, j) => { r[h] = vals[j] ?? null; });
      rows.push(r);
    });
    out[ws.name] = rows;
  });
  return out;
}

async function pool<T>(items: T[], n: number, fn: (t: T) => Promise<void>) {
  let i = 0;
  await Promise.all(Array.from({ length: n }, async () => { while (i < items.length) await fn(items[i++]); }));
}

const ignoreDup = async (p: Promise<void>) => { try { await p; } catch (e) { if (!(e instanceof AlreadyPosted)) throw e; } };

async function main() {
  const [file, agencyId = "pilot"] = process.argv.slice(2);
  if (!file) throw new Error("usage: import <Pilot Import Test.xlsx> [agencyId]");
  if (!process.env.FIRESTORE_EMULATOR_HOST && process.env.ALLOW_PRODUCTION !== "yes") {
    throw new Error("Refusing to write to a real project. Set FIRESTORE_EMULATOR_HOST, or ALLOW_PRODUCTION=yes on purpose.");
  }
  initializeApp({ projectId: process.env.GCLOUD_PROJECT ?? "demo-rental-manager" });
  const db: Firestore = getFirestore();
  const s = await readSheets(file);
  const a = db.collection("agencies").doc(agencyId);
  const now = new Date().toISOString();

  // --- reference data -------------------------------------------------------
  await a.set({ name: process.env.AGENCY_NAME ?? "Pilot agency", settings: { invoiceDay: 1, dueDay: 5, mriWithholding: false, currency: "KES" } }, { merge: true });
  const landlordIds = new Map<string, string>();
  for (const p of s["Properties"]) {
    const portfolio = str(p.portfolio);
    const landlordId = slug(portfolio);
    landlordIds.set(portfolio, landlordId);
    // GUESS: one landlord per workbook/portfolio (open question for the agency).
    const lref = a.collection("landlords").doc(landlordId);
    if (!(await lref.get()).exists) {
      // Placeholder until the agency confirms each landlord's rate; statements flag it.
      await lref.set({
        name: portfolio, residency: "resident", paybill: { shortcode: str(p.paybill) || null, secretRef: null },
        commissionBps: Number(process.env.PLACEHOLDER_COMMISSION_BPS ?? 1000), commissionPlaceholder: true,
        mriWithholding: false,
      });
    }
    await a.collection("properties").doc(`${landlordId}-${PREFIX[str(p.property)] ?? slug(str(p.property))}`).set({
      landlordId, name: str(p.property), prefix: PREFIX[str(p.property)] ?? null,
      unitsInSheet: p.units, occupiedInSheet: p.occupied,
      // Water billed from meter readings only where the sheet gives a rate per m³.
      ...(numOrNull(p.water_rate) ? { waterRateCents: toCents(numOrNull(p.water_rate)!) } : {}),
    }, { merge: true });
  }

  const tenants = new Map(s["Tenants"].map((t) => [str(t.unit), t]));
  const opening = new Map(s["Opening balances"].map((o) => [str(o.unit), o]));
  const novPayments = new Map<string, Row[]>();
  const history: Row[] = [];
  for (const p of s["Payments 2026"]) {
    if (str(p.month) === PERIOD) novPayments.set(str(p.unit), [...(novPayments.get(str(p.unit)) ?? []), p]);
    else history.push(p);
  }
  // Same receipt on two units in the same month: flag, don't drop.
  const codeUse = new Map<string, Set<string>>();
  for (const p of s["Payments 2026"]) {
    for (const c of str(p.mpesa_codes).split(/[,\s/]+/).filter(Boolean)) {
      const k = `${str(p.month)}|${c}`;
      codeUse.set(k, (codeUse.get(k) ?? new Set()).add(str(p.unit)));
    }
  }

  const units = s["Units"];
  const mismatches: string[] = [];
  const counts = { units: 0, leases: 0, invoices: 0, payments: 0, openings: 0, history: 0, inbox: 0, issues: 0 };
  const statusMap: Record<string, UnitStatus> = { occupied: "occupied", vacant: "vacant", "not rented": "not_rented" };
  const useMap: Record<string, UnitUse> = { residential: "residential", commercial: "commercial", staff: "staff" };

  await pool(units, Number(process.env.IMPORT_CONCURRENCY ?? 1), async (u) => {
    const code = str(u.unit);
    const landlordId = landlordIds.get(str(u.portfolio))!;
    const t = tenants.get(code);
    const o = opening.get(code);
    const status = statusMap[str(u.status)] ?? "vacant";
    const leaseId = t ? `${code}-L1` : null;
    const rentCents = toCents(numOrNull(u.base_rent) ?? numOrNull(o?.rent) ?? 0);

    await a.collection("units").doc(code).set({
      code, accountKey: accountKey(code), label: str(u.room_as_written) || code, landlordId, landlordName: str(u.portfolio),
      propertyId: `${landlordId}-${PREFIX[str(u.property)] ?? slug(str(u.property))}`, propertyName: str(u.property),
      floor: str(u.floor) || null, use: useMap[str(u.use)] ?? "unknown", baseRentCents: rentCents,
      status, currentLeaseId: leaseId, tenantName: t ? str(t.tenant_names) : null,
      vacantSince: status === "vacant" && /^\d{4}-\d{2}-\d{2}$/.test(str(u.vacant_since)) ? str(u.vacant_since) : null,
      importBatch: BATCH,
    }, { merge: true });
    counts.units++;
    if (!t || !leaseId) {
      // Vacant / not rented: no lease, so nothing to bill. A non-zero sheet balance becomes an issue.
      if (o && (numOrNull(o.balance_bf) || numOrNull(o.paid) || (status !== "vacant" && numOrNull(o.rent)))) {
        await a.collection("importIssues").doc(`${BATCH}-${code}-nolease`).set({
          source: "import", unitCode: code, status: "open", createdAt: now,
          text: `Sheet shows money for ${code} but it has no tenant (bf ${o.balance_bf}, rent ${o.rent}, paid ${o.paid}). Not loaded.`,
        });
        counts.issues++;
      }
      return;
    }

    const phones = [t.phone_1, t.phone_2].map(str).filter(Boolean);
    const tenantId = `t-${code}`;
    await a.collection("tenants").doc(tenantId).set({
      name: str(t.tenant_names), phones, needsConfirm: str(t.multiple_names) === "yes",
      notes: str(t.notes) || null, importBatch: BATCH,
    }, { merge: true });
    await a.collection("leases").doc(leaseId).set({
      unitId: code, tenantId, tenantName: str(t.tenant_names) || null, propertyName: str(u.property) || null, landlordId, status: "active", rentCents,
      depositHeldCents: numOrNull(t.deposit_held) == null ? null : toCents(numOrNull(t.deposit_held)),
      agreement: str(t.agreement) || "unknown", agreementDate: str(t.agreement_date) || null, importBatch: BATCH,
    }, { merge: true });
    counts.leases++;
    if (!o) return;

    // 1. Balance brought forward (rent account).
    const bf = toCents(numOrNull(o.balance_bf));
    if (bf !== 0) {
      await ignoreDup(postOpeningBalance(db, agencyId, {
        leaseId, unitId: code, landlordId, account: "rent", amountCents: bf,
        period: OPENING_PERIOD, effectiveAt: INVOICE_DATE, batchId: BATCH,
      }));
      counts.openings++;
    }
    // 2. November invoice: rent, plus water where billed.
    const lines: InvoiceLine[] = [];
    const rent = toCents(numOrNull(o.rent));
    if (rent > 0) lines.push({ account: "rent", amountCents: rent, description: `Rent ${PERIOD}` });
    const water = toCents(numOrNull(o.water_billed));
    if (water > 0) lines.push({ account: "water", amountCents: water, description: `Water ${PERIOD}` });
    if (lines.length) {
      const inv: Invoice = {
        id: `${leaseId}-${PERIOD}`, leaseId, unitId: code, landlordId, period: PERIOD, lines,
        totalCents: lines.reduce((x, l) => x + l.amountCents, 0), issuedAt: INVOICE_DATE,
        dueDate: `${PERIOD}-05`, source: "import",
      };
      await ignoreDup(postInvoice(db, agencyId, inv));
      counts.invoices++;
    }
    // 3. November payments (rent) from the Payments sheet, then water paid.
    const pays = novPayments.get(code) ?? [];
    for (const [i, p] of pays.entries()) {
      const receipts = str(p.mpesa_codes).toUpperCase().split(/[,\s/]+/).filter(Boolean);
      const flags: string[] = [];
      if (receipts.length === 0) flags.push("no_code");
      if (receipts.some((c) => !MPESA_RECEIPT.test(c))) flags.push("code_not_10_chars");
      if (receipts.some((c) => (codeUse.get(`${PERIOD}|${c}`)?.size ?? 0) > 1)) flags.push("duplicate_code");
      const pay: Payment = {
        id: `import-${BATCH}-${code}-${i + 1}`, leaseId, unitId: code, landlordId,
        amountCents: toCents(Number(p.amount)), account: "rent", method: "import", mpesaReceipts: receipts,
        period: PERIOD, paidAt: PAYMENT_DATE, source: "import", flags,
      };
      if (pay.amountCents > 0) { await ignoreDup(postPayment(db, agencyId, pay)); counts.payments++; }
    }
    const waterPaid = toCents(numOrNull(o.water_paid));
    if (waterPaid > 0) {
      await ignoreDup(postPayment(db, agencyId, {
        id: `import-${BATCH}-${code}-water`, leaseId, unitId: code, landlordId, amountCents: waterPaid,
        account: "water", method: "import", mpesaReceipts: [], period: PERIOD, paidAt: PAYMENT_DATE,
        source: "import", flags: ["no_code"],
      }));
      counts.payments++;
    }

    // 4. Check: the computed rent balance must equal the sheet's closing balance.
    const unit = await a.collection("units").doc(code).get();
    const got = unit.get("balance.byAccount.rent") ?? 0;
    const want = toCents(numOrNull(o.closing_balance));
    if (numOrNull(o.closing_balance) != null && got !== want) mismatches.push(`${code}: system ${got / 100} vs sheet ${want / 100}`);
  });

  // --- Jan–Oct payments: reference history only (already inside Nov's balance b/f) ---
  const hb = db.bulkWriter();
  history.forEach((p, i) => {
    hb.set(a.collection("paymentHistory").doc(`${BATCH}-${i}`), {
      portfolio: str(p.portfolio), period: str(p.month), unitId: str(p.unit),
      amountCents: toCents(Number(p.amount)), receipts: str(p.mpesa_codes).toUpperCase().split(/[,\s/]+/).filter(Boolean),
      codesValid: str(p.codes_valid),
    });
    counts.history++;
  });

  // --- Payments with no room -> reconciliation inbox ------------------------
  for (const [i, r] of s["Unmatched payments"].entries()) {
    const raw = numOrNull(r.amount);
    // Known converter bug: a phone number (e.g. 715871318) lands in the amount column.
    const looksLikePhone = raw != null && (raw >= 1_000_000 || /^(7|1)\d{8}$/.test(String(raw)) || /^0?\d{9}$/.test(String(raw)));
    hb.set(a.collection("reconciliationInbox").doc(`${BATCH}-u${i}`), {
      nameAsWritten: str(r.name_as_written), accountAsTyped: null,
      amountCents: looksLikePhone || raw == null ? null : toCents(raw),
      amountAsRead: raw, receipts: str(r.codes_found).toUpperCase().split(/[,\s/]+/).filter(Boolean),
      source: `${str(r.file)} / ${str(r.sheet)} row ${str(r.row)}`, status: "open", createdAt: now,
      flags: looksLikePhone ? ["amount_looks_like_phone"] : [],
    });
    counts.inbox++;
  }
  for (const [i, r] of s["Issues to confirm"].entries()) {
    hb.set(a.collection("importIssues").doc(`${BATCH}-i${i}`), {
      source: [str(r.file), str(r.sheet), str(r.row)].filter(Boolean).join(" / "),
      unitCode: str(r.unit) || null, text: str(r.issue), status: "open", createdAt: now,
    });
    counts.issues++;
  }
  await hb.close();

  await a.collection("importBatches").doc(BATCH).set({ file: file.split("/").pop(), loadedAt: now, counts, mismatches });
  console.log(JSON.stringify({ agencyId, counts, mismatches }, null, 2));
  if (mismatches.length) { console.error(`${mismatches.length} unit balances differ from the sheet`); process.exitCode = 2; }
}

main().catch((e) => { console.error(e); process.exit(1); });
