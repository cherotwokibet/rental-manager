// The look shared by the landlord, tenant and unit statement PDFs: colours and fonts of the app
// (app/lib/ui/theme.dart), the maroon header, the figures at the top and the page footers.
import { join } from "node:path";
import PDFDocument from "pdfkit";
import { formatKes } from "./domain/ledger";

export const C = {
  maroon: "#5E0202", maroonSoft: "#F7F1F0", gold: "#D1992A", goldSoft: "#FCF6EA", goldText: "#8A6418",
  ink: "#1A1A1A", text: "#4D4D4D", muted: "#717171", faint: "#B5B0AE", line: "#E3E3E3", stripe: "#FBF9F8",
  red: "#B3261E", green: "#28622A", white: "#FFFFFF", onMaroon: "#E9D5D3",
};
const FONTS = join(__dirname, "../../assets/fonts"); // from lib/src
export const F = { body: "Inter-Regular", medium: "Inter-Medium", bold: "Inter-SemiBold", title: "Poppins-SemiBold", titleMedium: "Poppins-Medium" };
export const L = 40, R = 555, W = R - L, TOP = 48, BOTTOM = 786;

/** A real minus sign: as wide as a figure, so amounts line up. */
const minus = (t: string) => t.replace(/^-/, "\u2212");
export const kes = (c: number) => minus(formatKes(c));
/** Money inside tables: the currency is said once in the heading. */
export const amount = (c: number) => minus(formatKes(c).replace("KES ", ""));
export const cell = (c: number) => (c ? amount(c) : "-");
/** Owed is red, paid ahead green, nothing faint. */
export const tone = (c: number) => (c > 0 ? C.red : c < 0 ? C.green : C.faint);
export const day = (iso: string | null | undefined) => (iso && iso.length >= 10
  ? new Date(`${iso.slice(0, 10)}T00:00:00Z`).toLocaleDateString("en-GB", { day: "numeric", month: "short", year: "numeric", timeZone: "UTC" })
  : "");
/** The day in Kenya at an instant. */
export const dayInKenya = (at: string) =>
  new Date(at).toLocaleDateString("en-GB", { day: "numeric", month: "long", year: "numeric", timeZone: "Africa/Nairobi" });

export interface PutOptions { font?: string; size?: number; color?: string; w?: number; align?: "left" | "right" | "center" }
export interface Figure { label: string; value: string; color?: string }

/** One statement being drawn, top to bottom. `y` is where the next thing goes. */
export class Sheet {
  y = TOP;
  readonly doc: PDFKit.PDFDocument;
  readonly done: Promise<Buffer>;

  constructor(title: string, author: string) {
    this.doc = new PDFDocument({ size: "A4", margin: 0, bufferPages: true, info: { Title: title, Author: author } });
    this.done = new Promise((resolve, reject) => {
      const chunks: Buffer[] = [];
      this.doc.on("data", (c: Buffer) => chunks.push(c));
      this.doc.on("end", () => resolve(Buffer.concat(chunks)));
      this.doc.on("error", reject);
    });
    for (const f of Object.values(F)) this.doc.registerFont(f, join(FONTS, `${f}.ttf`));
  }

  /** One line of text, never wrapped: shrunk (then cut) to fit `w`, so long names and large sums stay inside. */
  put(text: string, x: number, y: number, o: PutOptions = {}): void {
    const { doc } = this;
    // Figures on the right are all one width, so columns line up.
    const features: PDFKit.Mixins.OpenTypeFeatures[] = o.align === "right" ? ["tnum", "kern"] : ["kern"];
    let t = text, size = o.size ?? 9;
    doc.font(o.font ?? F.body).fontSize(size);
    const width = () => doc.widthOfString(t, { features });
    while (o.w && size > 6 && width() > o.w) doc.fontSize(size -= 0.25);
    while (o.w && t.length > 2 && width() > o.w) t = `${t.slice(0, -2).trimEnd()}…`;
    const free = (o.w ?? 0) - width();
    const at = o.align === "right" ? x + free : o.align === "center" ? x + free / 2 : x;
    doc.fillColor(o.color ?? C.ink).text(t, at, y, { lineBreak: false, features });
  }

  rule(y: number, x1 = L, x2 = R, color = C.line, width = 0.6): void {
    this.doc.moveTo(x1, y).lineTo(x2, y).lineWidth(width).strokeColor(color).stroke();
  }

  /** Moves to a new page when `h` does not fit. */
  room(h: number, onNewPage?: () => void): void {
    if (this.y + h <= BOTTOM) return;
    this.doc.addPage();
    this.y = TOP;
    onNewPage?.();
  }

  heading(t: string, side = ""): void {
    this.put(t, L, this.y, { font: F.title, size: 12, w: side ? 340 : W });
    if (side) this.put(side, R - 170, this.y + 3, { size: 8.5, color: C.muted, w: 170, align: "right" });
    this.y += 24;
  }

  private textHeight(t: string, w: number, size: number): number {
    return this.doc.font(F.body).fontSize(size).heightOfString(t, { width: w, lineGap: 1.5 });
  }

  /** Wrapped small print. */
  para(t: string, color = C.muted, x = L + 5, w = W - 10, size = 8): void {
    const h = this.textHeight(t, w, size);
    this.room(h);
    this.doc.font(F.body).fontSize(size).fillColor(color).text(t, x, this.y, { width: w, lineGap: 1.5 });
    this.y += h;
  }

  /** Something the reader should not miss. */
  callout(t: string): void {
    const h = this.textHeight(t, W - 36, 8.5) + 16;
    this.room(h);
    this.doc.roundedRect(L, this.y, W, h, 6).fill(C.goldSoft);
    this.doc.rect(L, this.y + 6, 3, h - 12).fill(C.gold);
    const end = this.y + h;
    this.y += 8;
    this.para(t, C.goldText, L + 14, W - 36, 8.5);
    this.y = end;
  }

  header(h: { agency: string; name: string; under?: string; kind: string; when: string }): void {
    const { doc } = this;
    doc.rect(0, 0, 595.28, 112).fill(C.maroon);
    doc.rect(0, 112, 595.28, 3).fill(C.gold);
    this.put(h.agency, L, 27, { font: F.titleMedium, size: 11, color: C.white, w: 320 });
    // A long name takes two smaller lines rather than one tiny one.
    const wide = 335, big = doc.font(F.title).fontSize(21).widthOfString(h.name) <= wide * 1.25;
    if (big) this.put(h.name, L, 48, { font: F.title, size: 21, color: C.white, w: wide });
    else {
      let size = 13;
      const o = { width: wide, lineGap: -2 };
      doc.font(F.title).fontSize(size);
      while (size > 7 && doc.heightOfString(h.name, o) > 40) doc.fontSize(size -= 0.5);
      doc.fillColor(C.white).text(h.name, L, h.under ? 44 : 50, o);
    }
    if (h.under) this.put(h.under, L, 84, { size: 9, color: C.onMaroon, w: wide });
    this.put(h.kind, R - 180, 28, { size: 9.5, color: C.onMaroon, w: 180, align: "right" });
    this.put(h.when, R - 180, 52, { font: F.titleMedium, size: 15, color: C.white, w: 180, align: "right" });
    this.y = 135;
  }

  /** The answer first: one large figure, with up to four others behind it. */
  figures(main: Figure & { note: string }, others: Figure[]): void {
    const { doc, y } = this, h = 96, big = 226, gap = 10;
    doc.roundedRect(L, y, big, h, 10).fill(C.maroonSoft);
    this.put(main.label, L + 16, y + 17, { font: F.medium, size: 10, color: C.maroon, w: big - 32 });
    this.put(main.value, L + 16, y + 36, { font: F.title, size: 25, color: main.color ?? C.maroon, w: big - 32 });
    this.put(main.note, L + 16, y + 74, { size: 8, color: C.text, w: big - 32 });
    const w = (W - big - 2 * gap) / 2, bh = (h - gap) / 2;
    others.forEach((f, n) => {
      const x = L + big + gap + (n % 2) * (w + gap), by = y + Math.floor(n / 2) * (bh + gap);
      doc.roundedRect(x, by, w, bh, 8).lineWidth(0.8).strokeColor(C.line).stroke();
      this.put(f.label, x + 11, by + 8, { size: 8, color: C.muted, w: w - 22 });
      this.put(f.value, x + 11, by + 21, { font: F.bold, size: 12, color: f.color ?? C.ink, w: w - 22 });
    });
    this.y += h + 24;
  }

  /** Footers on every page, then the finished file. */
  finish(left: string, right: string): Promise<Buffer> {
    const { count } = this.doc.bufferedPageRange();
    for (let n = 0; n < count; n++) {
      this.doc.switchToPage(n);
      this.rule(804);
      const page = `Page ${n + 1} of ${count}`;
      this.put(left, L, 811, { size: 7.5, color: C.muted, w: 290 });
      this.put(page, R - 60, 811, { size: 7.5, color: C.muted, w: 60, align: "right" });
      this.put(right, R - 215, 811, { size: 7.5, color: C.muted, w: 150, align: "right" });
    }
    this.doc.end();
    return this.done;
  }
}
