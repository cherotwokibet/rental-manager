// Reading a list of units from a spreadsheet (Excel .xlsx or .csv) and making
// codes from a range. Pure Dart, so it can be tested; the server checks again.
import 'dart:convert';
import 'dart:typed_data';

import 'package:excel/excel.dart';

/// Columns of the template, in order, with what each means.
const unitSheetColumns = <String, String>{
  'code': 'Unit code tenants type at M-Pesa, e.g. KIL-B4 (or just B4 if you tick "add the prefix")',
  'label': 'Name on the door, if different (optional)',
  'floor': 'Floor (optional)',
  'type': 'Bedsitter, 1 bedroom, shop… (optional)',
  'use': 'residential, commercial or staff (blank = residential)',
  'rent': 'Monthly rent in KES',
  'deposit': 'Deposit in KES (optional)',
  'status': 'vacant or not rented (blank = vacant)',
};

/// Header names people use, mapped to ours.
const _aliases = <String, String>{
  'code': 'code', 'unit': 'code', 'unitcode': 'code', 'unitno': 'code', 'unitnumber': 'code', 'account': 'code', 'house': 'code', 'houseno': 'code',
  'label': 'label', 'name': 'label', 'room': 'label', 'roomaswritten': 'label', 'door': 'label',
  'floor': 'floor', 'level': 'floor',
  'type': 'type', 'unittype': 'type', 'kind': 'type', 'size': 'type', 'bedrooms': 'type',
  'use': 'use', 'usage': 'use',
  'rent': 'rent', 'monthlyrent': 'rent', 'baserent': 'rent', 'rentkes': 'rent', 'amount': 'rent',
  'deposit': 'deposit', 'depositkes': 'deposit',
  'status': 'status', 'state': 'status',
};

/// The template as CSV, with two example rows.
String unitTemplateCsv(String? prefix) {
  final p = prefix == null || prefix.isEmpty ? 'KIL-' : '$prefix-';
  return [
    unitSheetColumns.keys.join(','),
    '${p}A1,A1,Ground,Bedsitter,residential,8500,8500,vacant',
    '${p}S1,Shop 1,Ground,Shop,commercial,25000,50000,vacant',
  ].join('\r\n');
}

class SheetRow {
  SheetRow(this.line, this.values);
  /// Row number in the sheet (1 = header).
  final int line;
  final Map<String, String> values;
}

class SheetResult {
  SheetResult(this.rows, this.problems, this.ignoredColumns);
  final List<SheetRow> rows;
  final List<String> problems;
  final List<String> ignoredColumns;
}

/// Reads .xlsx (first sheet with a "code"/"unit" column) or .csv bytes.
SheetResult readUnitSheet(String fileName, Uint8List bytes) {
  final lower = fileName.toLowerCase();
  if (lower.endsWith('.xlsx')) return _fromTable(_xlsx(bytes));
  if (lower.endsWith('.csv') || lower.endsWith('.txt')) return _fromTable(parseCsv(utf8.decode(bytes, allowMalformed: true)));
  if (lower.endsWith('.xls')) return SheetResult([], ['Old Excel (.xls) files cannot be read. In Excel, Save As "Excel Workbook (.xlsx)" or CSV.'], []);
  return SheetResult([], ['Choose an Excel (.xlsx) or CSV file.'], []);
}

List<List<String>> _xlsx(Uint8List bytes) {
  final book = Excel.decodeBytes(bytes);
  List<List<String>>? first;
  for (final sheet in book.tables.values) {
    final table = [
      for (final r in sheet.rows) [for (final c in r) _cell(c?.value)]
    ];
    first ??= table;
    if (_headerIndex(table) != null) return table;
  }
  return first ?? [];
}

String _cell(CellValue? v) => switch (v) {
      null => '',
      IntCellValue(:final value) => '$value',
      DoubleCellValue(:final value) => value == value.roundToDouble() ? value.toInt().toString() : '$value',
      TextCellValue() => v.value.toString(),
      _ => v.toString(),
    }.trim();

String _norm(String h) => h.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');

/// The first row (of the first 10) that names a code column.
int? _headerIndex(List<List<String>> t) {
  for (var i = 0; i < t.length && i < 10; i++) {
    if (t[i].any((h) => _aliases[_norm(h)] == 'code')) return i;
  }
  return null;
}

SheetResult _fromTable(List<List<String>> t) {
  final h = _headerIndex(t);
  if (h == null) return SheetResult([], ['No column called "code" or "unit" was found. Use the template\'s headings in the first row.'], []);
  final cols = <int, String>{};
  final ignored = <String>[];
  for (var c = 0; c < t[h].length; c++) {
    final key = _aliases[_norm(t[h][c])];
    if (key != null && !cols.containsValue(key)) {
      cols[c] = key;
    } else if (t[h][c].trim().isNotEmpty) {
      ignored.add(t[h][c].trim());
    }
  }
  final rows = <SheetRow>[];
  for (var r = h + 1; r < t.length; r++) {
    final v = <String, String>{
      for (final e in cols.entries) e.value: e.key < t[r].length ? t[r][e.key].trim() : '',
    };
    if (v.values.every((x) => x.isEmpty)) continue;
    rows.add(SheetRow(r + 1, v));
  }
  return SheetResult(rows, rows.isEmpty ? ['The sheet has headings but no units under them.'] : [], ignored);
}

/// CSV with quotes ("a, b"), doubled quotes and CRLF; also semicolon-separated (some Excel locales).
List<List<String>> parseCsv(String s) {
  if (s.startsWith('﻿')) s = s.substring(1);
  final firstLine = s.split('\n').first;
  final sep = ';'.allMatches(firstLine).length > ','.allMatches(firstLine).length ? ';' : ',';
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < s.length; i++) {
    final ch = s[i];
    if (quoted) {
      if (ch == '"' && i + 1 < s.length && s[i + 1] == '"') {
        cell.write('"');
        i++;
      } else if (ch == '"') {
        quoted = false;
      } else {
        cell.write(ch);
      }
    } else if (ch == '"') {
      quoted = true;
    } else if (ch == sep) {
      row.add(cell.toString());
      cell.clear();
    } else if (ch == '\n' || ch == '\r') {
      if (ch == '\r' && i + 1 < s.length && s[i + 1] == '\n') i++;
      row.add(cell.toString());
      cell.clear();
      rows.add(row);
      row = <String>[];
    } else {
      cell.write(ch);
    }
  }
  if (cell.isNotEmpty || row.isNotEmpty) {
    row.add(cell.toString());
    rows.add(row);
  }
  return rows;
}

/// Same tidying as the server: KIL b4 -> KIL-B4.
String tidyCode(String s) => s
    .trim()
    .toUpperCase()
    .replaceAll(RegExp(r'[\s_/]+'), '-')
    .replaceAll(RegExp(r'-+'), '-')
    .replaceAll(RegExp(r'^-|-$'), '');

/// Puts the building's prefix in front of a code that does not already start with it.
String withPrefix(String code, String? prefix) {
  final c = tidyCode(code);
  if (prefix == null || prefix.isEmpty || c.isEmpty) return c;
  return c.startsWith('$prefix-') || c == prefix ? c : '$prefix-$c';
}

/// What M-Pesa matches on: letters and digits only.
String accountKey(String code) => code.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

/// "B" 1..10 -> B1 … B10 (pad 2 -> B01 … B10).
List<String> codeRange(String stem, int from, int to, {int pad = 0}) =>
    [for (var n = from; n <= to; n++) tidyCode('$stem${n.toString().padLeft(pad, '0')}')];

/// Problems the server would refuse, shown before sending.
List<String> checkCodes(List<String> codes, Set<String> existingKeys) {
  final out = <String>[];
  final seen = <String>{};
  for (final c in codes) {
    if (c.isEmpty) {
      out.add('A unit has no code');
    } else if (!RegExp(r'^[A-Z0-9-]{1,20}$').hasMatch(c)) {
      out.add('$c: only letters, digits and dashes, at most 20');
    } else if (existingKeys.contains(accountKey(c))) {
      out.add('$c already exists');
    } else if (!seen.add(accountKey(c))) {
      out.add('$c is in the list twice');
    }
  }
  return out;
}
