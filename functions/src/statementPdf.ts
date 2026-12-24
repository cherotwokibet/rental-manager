// The landlord statement as a PDF: what the landlord gets first, how it was worked out, then
// every unit on a line of its own. Tenant names are left out (data minimisation).
import type { Statement } from "./domain/statement";
import { monthName } from "./domain/statementEmail";
import { emptyWaterNote, OTHER_NOTE, paidParts, workings } from "./domain/statementExport";
import { amount, C, cell, dayInKenya, F, kes, L, R, Sheet, tone, W } from "./pdfKit";

export interface StatementPdfInfo {
  version: number;
  /** ISO time the statement was made. */
  generatedAt: string;
  agencyName: string;
  agencyPhone?: string | null;
}

export function renderStatementPdf(s: Statement, info: StatementPdfInfo): Promise<Buffer> {
  const month = monthName(s.period), t = s.totals;
  const p = new Sheet(`Landlord statement, ${s.landlordName}, ${month}`, info.agencyName);
  p.header({ agency: info.agencyName, name: s.landlordName, kind: "Landlord statement", when: month });
  const netLabel = t.netPayoutCents < 0 ? "You owe the agency" : "Net due to you";
  p.figures(
    { label: netLabel, value: kes(Math.abs(t.netPayoutCents)), note: `Money collected for ${month}, less costs` },
    [
      { label: "To be paid by tenants", value: kes(t.dueCents ?? 0) },
      { label: "Paid by tenants", value: kes(t.paidCents ?? 0), color: C.green },
      { label: "Tenants still owe", value: kes(t.arrearsCents), color: t.arrearsCents ? C.red : C.ink },
      { label: "Tenants paid ahead", value: kes(-t.creditCents) },
    ],
  );
  drawWorkings(p, s, netLabel);
  drawNotes(p, s);
  drawUnits(p, s, month);
  return p.finish(
    [`Made ${dayInKenya(info.generatedAt)}`, info.version > 1 ? `version ${info.version}, replaces earlier versions` : "",
      info.agencyPhone ? `questions: ${info.agencyPhone}` : ""].filter(Boolean).join("  ·  "),
    `${s.landlordName}, ${month}`,
  );
}

/** Collected, less costs, in one column that adds up to the net. */
function drawWorkings(p: Sheet, s: Statement, netLabel: string): void {
  p.room(90);
  p.heading("How this was worked out", "All amounts in KES");
  p.rule(p.y - 4, L, R, C.maroon, 1);
  for (const w of workings(s)) {
    if (w.kind === "net") continue;
    if (w.kind === "item") {
      p.room(15);
      p.put(w.label, L + 26, p.y + 2, { size: 8.5, color: C.muted, w: W - 236 });
      p.put(amount(w.cents), R - 200, p.y + 2, { size: 8.5, color: C.muted, w: 100, align: "right" });
      p.y += 15;
      continue;
    }
    const font = w.kind === "total" ? F.bold : F.body;
    p.room(21);
    if (w.kind === "total") { p.rule(p.y + 2); p.y += 3; }
    p.put(w.label, L + 12, p.y + 4, { font, size: 9.5, w: 220 });
    if (w.sub) {
      const x = L + 20 + p.doc.widthOfString(w.label);
      p.put(w.sub, x, p.y + 5, { size: 8.5, color: C.muted, w: R - 118 - x });
    }
    p.put(amount(w.cents), R - 112, p.y + 4, { font, size: 9.5, w: 100, align: "right" });
    p.y += 18;
  }
  p.room(30);
  p.y += 4;
  p.doc.roundedRect(L, p.y, W, 26, 6).fill(C.maroon);
  p.put(netLabel, L + 12, p.y + 7.5, { font: F.bold, size: 10.5, color: C.white });
  p.put(kes(Math.abs(s.totals.netPayoutCents)), R - 212, p.y + 7.5, { font: F.bold, size: 10.5, color: C.white, w: 200, align: "right" });
  p.y += 36;
}

function drawNotes(p: Sheet, s: Statement): void {
  const held = s.totals.depositsReceivedCents;
  p.para([
    ...(held ? [`Deposits received: ${kes(held)}. Held for the tenants, so not part of what is due to you.`] : []), `${s.tax.note}.`,
  ].join("\n"), C.muted, L + 12, W - 24, 8.5);
  if (s.warnings.length) {
    p.y += 8;
    p.callout(s.warnings.map((w) => `${w}.`).join("\n"));
  }
  p.y += 24;
}

type Line = Statement["lines"][number];
interface Column {
  head: string; w: number; of: (l: Line) => string; total: string;
  left?: boolean; group?: boolean; strong?: boolean; color?: (l: Line) => string;
}

/** One line per unit that adds up from left to right: brought forward + charges = to be paid, less paid = balance. */
function drawUnits(p: Sheet, s: Statement, month: string): void {
  const t = s.totals, PAD = 5, H = 16;
  const plain = (c: number) => (c ? C.ink : C.faint);
  const money = (head: string, w: number, of: (l: Line) => number, total: number, o: Partial<Column> = {}): Column =>
    ({ head, w, of: (l) => cell(of(l)), total: cell(total), color: (l) => plain(of(l)), ...o });
  const cols: Column[] = [
    { head: "Unit", w: 60, left: true, strong: true, of: (l) => `${l.unitId}${l.pastTenantsCents ? " *" : ""}`, total: "Total" },
    { head: "Use", w: 58, left: true, of: (l) => (l.use === "unknown" ? "-" : l.use[0].toUpperCase() + l.use.slice(1)), total: "", color: () => C.muted },
    money("Brought\nforward", 60, (l) => l.broughtForwardCents ?? 0, t.broughtForwardCents ?? 0),
    money("Rent", 57, (l) => l.rentBilledCents, t.rentBilledCents, { group: true }),
    { head: "Water\nunits", w: 38, group: true, of: (l) => (l.waterUnits ? String(l.waterUnits) : "-"), total: t.waterUnits ? t.waterUnits.toLocaleString("en-KE") : "-", color: (l) => plain(l.waterUnits ?? 0) },
    money("Water", 48, (l) => l.waterBilledCents ?? 0, t.waterBilledCents ?? 0, { group: true }),
    money("Other", 48, (l) => l.otherBilledCents ?? 0, t.otherBilledCents ?? 0, { group: true }),
    money("To be\npaid", 60, (l) => l.dueCents ?? 0, t.dueCents ?? 0, { strong: true }),
    money("Paid", 57, (l) => l.paidCents ?? 0, t.paidCents ?? 0),
    money("Balance", 60, (l) => l.balanceCents, t.balanceCents ?? 0, { strong: true, color: (l) => tone(l.balanceCents) }),
  ];
  const scale = W / cols.reduce((w, c) => w + c.w, 0);
  let x = L;
  const at = cols.map((c) => { const a = { x: x + PAD, w: c.w * scale - 2 * PAD }; x += c.w * scale; return a; });
  const first = cols.findIndex((c) => c.group), last = first + cols.filter((c) => c.group).length - 1;
  const put = (n: number, text: string, y: number, font: string, color: string, size = 8.25) =>
    p.put(text, at[n].x, y, { font, size, color, w: at[n].w, align: cols[n].left ? "left" : "right" });

  const head = () => {
    const from = at[first].x, to = at[last].x + at[last].w;
    p.doc.roundedRect(L, p.y, W, 46, 6).fill(C.maroon);
    p.put(`Charges for ${month}`, from, p.y + 6, { font: F.medium, size: 8, color: C.white, w: to - from, align: "center" });
    p.rule(p.y + 18, from, to, C.gold, 0.8);
    cols.forEach((c, n) => c.head.split("\n").forEach((h, i, all) => put(n, h, p.y + 33 - (all.length - 1 - i) * 10, F.bold, C.white, 8)));
    p.y += 48;
  };
  p.room(24 + 48 + 3 * H); // the heading is never left alone at the foot of a page
  p.heading("Unit by unit", "All amounts in KES");
  head();
  s.lines.forEach((l, i) => {
    p.room(H, head);
    if (i % 2) p.doc.rect(L, p.y, W, H).fill(C.stripe);
    cols.forEach((c, n) => put(n, c.of(l), p.y + 3.5, c.strong ? F.bold : F.body, c.color?.(l) ?? C.ink));
    p.y += H;
  });
  p.room(24, head);
  p.y += 2;
  p.doc.roundedRect(L, p.y, W, 22, 6).fill(C.maroonSoft);
  cols.forEach((c, n) => put(n, c.total, p.y + 6.5, F.bold, C.maroon));
  p.y += 32;
  p.para([
    "Brought forward + charges = to be paid. To be paid less paid = balance. A minus means the tenant has paid ahead.",
    `Paid is made up of ${paidParts(s).map(([n, c]) => `${n} ${amount(c)}`).join(", ") || "nothing this month"}.`,
    ...(s.lines.some((l) => l.otherBilledCents) ? [OTHER_NOTE] : []),
    ...emptyWaterNote(s),
    ...(s.lines.some((l) => l.pastTenantsCents) ? ["* Part of this balance belongs to a tenant who has moved out."] : []),
  ].join("\n"));
}
