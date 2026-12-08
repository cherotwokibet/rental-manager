/**
 * Write a synthetic workbook in the same format as "Pilot Import Test.xlsx",
 * so the demo runs without any real tenant data. Names and buildings are
 * invented; phone numbers use the 254700000xxx range.
 *
 *   node lib/tools/import-pilot/src/mock-data.js /tmp/mock-pilot.xlsx
 */
import ExcelJS from "exceljs";

// Small deterministic PRNG so every run produces the same demo.
let seed = 20261208;
const rnd = () => ((seed = (seed * 1664525 + 1013904223) % 2 ** 32) / 2 ** 32);
const pick = <T>(a: T[]) => a[Math.floor(rnd() * a.length)];

const FIRST = ["Amani", "Wanjiru", "Otieno", "Achieng", "Kiprono", "Chebet", "Mutua", "Nyambura", "Barasa", "Atieno",
  "Kamau", "Jepkosgei", "Omondi", "Wairimu", "Kibet", "Nekesa", "Mwende", "Ochieng", "Cherono", "Njoroge"];
const LAST = ["Demo", "Sample", "Testa", "Mfano", "Kielelezo"]; // obviously fictional surnames

interface Building { landlord: string; name: string; prefix: string; floors: number; perFloor: number; rent: number[]; use: "residential" | "commercial" }
const BUILDINGS: Building[] = [
  { landlord: "Baraka Estates (demo)", name: "Sunrise Court", prefix: "SC", floors: 4, perFloor: 10, rent: [6500, 7000, 8000], use: "residential" },
  { landlord: "Baraka Estates (demo)", name: "Kilima Shops", prefix: "KS", floors: 1, perFloor: 8, rent: [12000, 15000, 20000], use: "commercial" },
  { landlord: "Mwangaza Properties (demo)", name: "Jacaranda Flats", prefix: "JF", floors: 3, perFloor: 8, rent: [5500, 6000], use: "residential" },
];

async function main() {
  const out = process.argv[2];
  if (!out) throw new Error("usage: mock-data <out.xlsx>");
  const wb = new ExcelJS.Workbook();
  const sheet = (name: string, header: string[]) => { const ws = wb.addWorksheet(name); ws.addRow(header); return ws; };
  const issues = sheet("Issues to confirm", ["file", "sheet", "row", "unit", "issue"]);
  const props = sheet("Properties", ["portfolio", "property", "units", "occupied", "vacant", "not rented", "paybill", "water_rate"]);
  const units = sheet("Units", ["portfolio", "property", "unit", "room_as_written", "floor", "use", "base_rent", "status", "vacant_since"]);
  const tenants = sheet("Tenants", ["unit", "tenant_names", "multiple_names", "phone_1", "phone_2", "agreement", "agreement_date", "deposit_held", "notes"]);
  const opening = sheet("Opening balances", ["unit", "month", "balance_bf", "rent", "paid", "closing_balance", "water_billed", "water_paid"]);
  const payments = sheet("Payments 2026", ["portfolio", "month", "unit", "amount", "mpesa_codes", "codes_valid"]);
  const unmatched = sheet("Unmatched payments", ["file", "sheet", "row", "name_as_written", "amount", "codes_found"]);

  let phone = 1;
  let code = 1;
  const receipt = () => `TKD${String(code++).padStart(7, "0")}`;
  for (const b of BUILDINGS) {
    let occ = 0, vac = 0;
    for (let f = 0; f < b.floors; f++) {
      for (let n = 1; n <= b.perFloor; n++) {
        const room = b.floors > 1 ? `${f + 1}${String(n).padStart(2, "0")}` : String(n);
        const unit = `${b.prefix}-${room}`;
        const rent = pick(b.rent);
        const vacant = rnd() < 0.07;
        // Vacant for 5 to 95 days before the demo month, so the vacancy board has ages to show.
        const since = vacant ? new Date(Date.UTC(2026, 10, 30) - Math.floor(5 + rnd() * 90) * 86_400_000).toISOString().slice(0, 10) : null;
        units.addRow([b.landlord, b.name, unit, room, b.floors > 1 ? `Floor ${f + 1}` : null, b.use, rent, vacant ? "vacant" : "occupied", since]);
        if (vacant) { vac++; opening.addRow([unit, "2026-11", 0, null, null, 0, null, null]); continue; }
        occ++;
        const name = b.use === "commercial" ? `${pick(FIRST)} ${pick(["Traders", "Enterprises", "Stores"])} (demo)` : `${pick(FIRST)} ${pick(LAST)}`;
        tenants.addRow([unit, name, null, `254700000${String(phone++).padStart(3, "0")}`, null, rnd() < 0.7 ? "signed" : "unsigned", null, rent, null]);
        // Profile: 55% pay in full, 15% pay ahead, 20% part-pay, 10% pay nothing; some carry arrears in.
        const r = rnd();
        const bf = r < 0.2 ? pick([rent / 2, rent, 1500, 3000]) : r < 0.27 ? -pick([500, rent]) : 0;
        const p = rnd();
        const paid = p < 0.55 ? rent + Math.max(bf, 0) : p < 0.7 ? rent * 2 : p < 0.9 ? Math.round(rent * pick([0.3, 0.5, 0.8]) / 100) * 100 : 0;
        const water = b.use === "residential" && rnd() < 0.4 ? pick([200, 350, 500]) : null;
        const waterPaid = water && rnd() < 0.6 ? water : null;
        opening.addRow([unit, "2026-11", bf, rent, paid || null, bf + rent - paid, water, waterPaid]);
        if (paid > 0) {
          // Sometimes two M-Pesa payments make up the month.
          if (paid > 2000 && rnd() < 0.25) {
            const a = Math.round(paid / 200) * 100;
            payments.addRow([b.landlord, "2026-11", unit, a, receipt(), "yes"]);
            payments.addRow([b.landlord, "2026-11", unit, paid - a, receipt(), "yes"]);
          } else payments.addRow([b.landlord, "2026-11", unit, paid, receipt(), "yes"]);
        }
        for (const m of ["2026-09", "2026-10"]) payments.addRow([b.landlord, m, unit, rent, receipt(), "yes"]);
      }
    }
    // Test paybills: one per landlord, as decided (each landlord's own paybill).
    props.addRow([b.landlord, b.name, b.floors * b.perFloor, occ, vac, 0, b.landlord.startsWith("Baraka") ? "600100" : "600200",
      // Placeholder KES per m³ for metered residential buildings; shops pay water some other way.
      b.use === "residential" ? 150 : null]);
  }
  unmatched.addRow(["Demo workbook", "november 2026", 88, "PETER DEMO", 6500, receipt()]);
  unmatched.addRow(["Demo workbook", "november 2026", 89, "GRACE SAMPLE", 3000, receipt()]);
  issues.addRow(["Demo workbook", null, null, null, "Demo data: every name, building and number here is invented"]);
  issues.addRow(["Demo workbook", "november 2026", 88, null, "Two payments have no room number; match them from the Unmatched screen"]);
  await wb.xlsx.writeFile(out);
  console.log(`mock workbook written: ${out}`);
}
main().catch((e) => { console.error(e); process.exit(1); });
