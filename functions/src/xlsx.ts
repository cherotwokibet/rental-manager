// Writes statement tables as an Excel file. An .xlsx is a zip of small XML files; ours need few
// features (styles, widths, frozen headings, totals), so they are written here without a library.
import { crc32, deflateRawSync } from "node:zlib";
import type { ColumnKind, Table, Value } from "./domain/statementExport";

const esc = (s: string) => s.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/g, "")
  .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
const colName = (n: number): string => (n >= 26 ? colName(Math.floor(n / 26) - 1) : "") + String.fromCharCode(65 + (n % 26));

// Cell styles, in the order of <cellXfs> below.
const STYLE = { plain: 0, agency: 1, title: 2, sub: 3, head: 4, headRight: 5, note: 6 };
const KINDS: ColumnKind[] = ["text", "money", "number", "date", "month"];
/** Body cells come plain and bold; totals follow. */
const bodyStyle = (k: ColumnKind, bold: boolean) => 7 + KINDS.indexOf(k) * 2 + (bold ? 1 : 0);
const totalStyle = (k: ColumnKind) => 17 + KINDS.indexOf(k);

const FMT: Record<ColumnKind, number> = { text: 0, money: 164, number: 3, date: 165, month: 166 };
function stylesXml(): string {
  const xf = (o: { fmt?: number; font?: number; fill?: number; border?: number; align?: string }) =>
    `<xf numFmtId="${o.fmt ?? 0}" fontId="${o.font ?? 0}" fillId="${o.fill ?? 0}" borderId="${o.border ?? 0}" xfId="0" applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1">${o.align ? `<alignment ${o.align}/>` : ""}</xf>`;
  const side = (k: ColumnKind) => (k === "text" ? 'vertical="center"' : k === "date" || k === "month" ? 'horizontal="left" vertical="center"' : 'horizontal="right" vertical="center"');
  const xfs = [
    xf({}), xf({ font: 2 }), xf({ font: 3 }), xf({ font: 4 }),
    xf({ font: 5, fill: 2, align: 'vertical="center" wrapText="1"' }), xf({ font: 5, fill: 2, align: 'horizontal="right" vertical="center" wrapText="1"' }),
    xf({ font: 4 }),
    ...KINDS.flatMap((k) => [xf({ fmt: FMT[k], border: 1, align: side(k) }), xf({ fmt: FMT[k], font: 1, border: 1, align: side(k) })]),
    ...KINDS.map((k) => xf({ fmt: FMT[k], font: 6, fill: 3, border: 2, align: side(k) })),
  ];
  const font = (size: number, color: string, bold = false) => `<font>${bold ? "<b/>" : ""}<sz val="${size}"/><color rgb="FF${color}"/><name val="Calibri"/><family val="2"/></font>`;
  const fill = (c: string) => `<fill><patternFill patternType="solid"><fgColor rgb="FF${c}"/><bgColor indexed="64"/></patternFill></fill>`;
  const fonts = [font(11, "1A1A1A"), font(11, "1A1A1A", true), font(11, "717171"), font(16, "5E0202", true), font(10, "717171"), font(11, "FFFFFF", true), font(11, "5E0202", true)];
  const borders = [
    "<border><left/><right/><top/><bottom/><diagonal/></border>",
    '<border><left/><right/><top/><bottom style="thin"><color rgb="FFEDEAE9"/></bottom><diagonal/></border>',
    '<border><left/><right/><top style="medium"><color rgb="FFD1992A"/></top><bottom/><diagonal/></border>',
  ];
  return `<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">`
    + `<numFmts count="3"><numFmt numFmtId="164" formatCode="#,##0.00;\\-#,##0.00;\\-"/><numFmt numFmtId="165" formatCode="d mmm yyyy"/><numFmt numFmtId="166" formatCode="mmm yyyy"/></numFmts>`
    + `<fonts count="${fonts.length}">${fonts.join("")}</fonts>`
    + `<fills count="4"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>${fill("5E0202")}${fill("F7F1F0")}</fills>`
    + `<borders count="${borders.length}">${borders.join("")}</borders>`
    + `<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>`
    + `<cellXfs count="${xfs.length}">${xfs.join("")}</cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>`;
}

/** Days since 30 Dec 1899, which is how Excel keeps a date. */
const serial = (iso: string) => Math.round(Date.parse(`${iso.length === 7 ? `${iso}-01` : iso.slice(0, 10)}T00:00:00Z`) / 86_400_000) + 25_569;

function cellXml(ref: string, v: Value, kind: ColumnKind, style: number): string {
  if (v == null) return `<c r="${ref}" s="${style}"/>`;
  if (typeof v === "number") return `<c r="${ref}" s="${style}"><v>${kind === "money" ? v / 100 : v}</v></c>`;
  if (kind === "date" || kind === "month") return `<c r="${ref}" s="${style}"><v>${serial(v)}</v></c>`;
  return `<c r="${ref}" s="${style}" t="inlineStr"><is><t xml:space="preserve">${esc(v)}</t></is></c>`;
}

function sheetXml(t: Table, first: boolean): string {
  const rows: string[] = [];
  let n = 0;
  const row = (cells: string, height?: number) => rows.push(`<row r="${n}"${height ? ` ht="${height}" customHeight="1"` : ""}>${cells}</row>`);
  const line = (text: string, style: number, height?: number) => { n++; row(cellXml(`A${n}`, text, "text", style), height); };
  t.title.forEach((x, i) => line(x, [STYLE.agency, STYLE.title, STYLE.sub][Math.min(i, 2)], i === 1 ? 24 : undefined));
  n++; // an empty row
  n++;
  const head = n, right = (k: ColumnKind) => k === "money" || k === "number";
  row(t.columns.map((c, i) => cellXml(`${colName(i)}${n}`, c.head, "text", right(c.kind) ? STYLE.headRight : STYLE.head)).join(""), 32);
  const from = n + 1;
  t.rows.forEach((r, i) => {
    n++;
    row(r.map((v, c) => cellXml(`${colName(c)}${n}`, v, t.columns[c].kind, bodyStyle(t.columns[c].kind, t.bold?.includes(i) === true))).join(""), 18);
  });
  const to = n;
  if (t.rows.length && t.columns.some((c) => c.sum)) {
    n++;
    // Totals are formulas that follow a filter or an edit. The value is stored as well, for viewers that do not calculate.
    row(t.columns.map((c, i) => {
      const ref = `${colName(i)}${n}`, s = totalStyle(c.kind);
      if (!c.sum) return cellXml(ref, i === 0 ? "Total" : null, "text", totalStyle("text"));
      const v = t.rows.reduce((x, r) => x + ((r[i] as number | null) ?? 0), 0);
      return `<c r="${ref}" s="${s}"><f>SUBTOTAL(9,${colName(i)}${from}:${colName(i)}${to})</f><v>${c.kind === "money" ? v / 100 : v}</v></c>`;
    }).join(""), 22);
  }
  if (t.notes?.length) { n++; for (const x of t.notes) line(x, STYLE.note); }
  const lastCol = colName(t.columns.length - 1);
  const filter = t.rows.length > 1 && t.columns.some((c) => c.sum) ? `<autoFilter ref="A${head}:${lastCol}${to}"/>` : "";
  return `<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetPr><tabColor rgb="FF${first ? "5E0202" : "D1992A"}"/><pageSetUpPr fitToPage="1"/></sheetPr>`
    + `<sheetViews><sheetView showGridLines="0" workbookViewId="0"${first ? ' tabSelected="1"' : ""}><pane ySplit="${head}" topLeftCell="A${head + 1}" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>`
    + `<cols>${t.columns.map((c, i) => `<col min="${i + 1}" max="${i + 1}" width="${c.width ?? 14}" customWidth="1"/>`).join("")}</cols>`
    + `<sheetData>${rows.join("")}</sheetData>${filter}`
    + `<pageMargins left="0.4" right="0.4" top="0.5" bottom="0.5" header="0.3" footer="0.3"/><pageSetup paperSize="9" orientation="landscape" fitToWidth="1" fitToHeight="0"/></worksheet>`;
}

/** A zip archive of small files, all present in memory. */
function zip(files: [string, string][]): Buffer {
  const parts: Buffer[] = [], index: Buffer[] = [];
  let at = 0;
  for (const [name, text] of files) {
    const raw = Buffer.from(text, "utf8"), data = deflateRawSync(raw), path = Buffer.from(name, "utf8");
    const h = Buffer.alloc(26);
    h.writeUInt16LE(20, 0); h.writeUInt16LE(0x0800, 2); h.writeUInt16LE(8, 4);
    h.writeUInt16LE(0, 6); h.writeUInt16LE(0x21, 8); // 1 Jan 1980: the same table gives the same file
    h.writeUInt32LE(crc32(raw), 10); h.writeUInt32LE(data.length, 14); h.writeUInt32LE(raw.length, 18); h.writeUInt16LE(path.length, 22);
    parts.push(Buffer.from("PK\x03\x04", "latin1"), h, path, data);
    const tail = Buffer.alloc(14);
    tail.writeUInt32LE(at, 10);
    index.push(Buffer.from("PK\x01\x02\x14\x00", "latin1"), h, tail.subarray(0, 14), path);
    at += 4 + h.length + path.length + data.length;
  }
  const dir = Buffer.concat(index), end = Buffer.alloc(22);
  end.write("PK\x05\x06", 0, "latin1");
  end.writeUInt16LE(files.length, 8); end.writeUInt16LE(files.length, 10); end.writeUInt32LE(dir.length, 12); end.writeUInt32LE(at, 16);
  return Buffer.concat([...parts, dir, end]);
}

export function toXlsx(tables: Table[]): Buffer {
  const X = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n';
  const R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships", P = "http://schemas.openxmlformats.org/package/2006";
  const M = "application/vnd.openxmlformats-officedocument.spreadsheetml";
  const files: [string, string][] = [
    ["[Content_Types].xml", `<Types xmlns="${P}/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="${M}.sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="${M}.styles+xml"/>${tables.map((_, i) => `<Override PartName="/xl/worksheets/sheet${i + 1}.xml" ContentType="${M}.worksheet+xml"/>`).join("")}</Types>`],
    ["_rels/.rels", `<Relationships xmlns="${P}/relationships"><Relationship Id="rId1" Type="${R}/officeDocument" Target="xl/workbook.xml"/></Relationships>`],
    ["xl/workbook.xml", `<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="${R}"><sheets>${tables.map((t, i) => `<sheet name="${esc(t.name)}" sheetId="${i + 1}" r:id="rId${i + 1}"/>`).join("")}</sheets></workbook>`],
    ["xl/_rels/workbook.xml.rels", `<Relationships xmlns="${P}/relationships">${tables.map((_, i) => `<Relationship Id="rId${i + 1}" Type="${R}/worksheet" Target="worksheets/sheet${i + 1}.xml"/>`).join("")}<Relationship Id="rId${tables.length + 1}" Type="${R}/styles" Target="styles.xml"/></Relationships>`],
    ["xl/styles.xml", stylesXml()],
    ...tables.map((t, i): [string, string] => [`xl/worksheets/sheet${i + 1}.xml`, sheetXml(t, i === 0)]),
  ];
  return zip(files.map(([n, x]) => [n, X + x]));
}
