import 'dart:convert';
import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/unit_sheet.dart';

void main() {
  test('CSV with quotes, semicolons and header aliases', () {
    final csv = 'Unit No;Monthly rent;Deposit;Type;Notes\r\nB1;"8,500";8500;Bedsitter;x\r\n;;;;\r\nb 2;9000;;;\r\n';
    final r = readUnitSheet('units.csv', Uint8List.fromList(utf8.encode(csv)));
    expect(r.problems, isEmpty);
    expect(r.ignoredColumns, ['Notes']);
    expect(r.rows.map((x) => x.values['code']), ['B1', 'b 2']);
    expect(r.rows.first.values['rent'], '8,500');
    expect(r.rows.first.line, 2);
  });

  test('the template reads back', () {
    final r = readUnitSheet('t.csv', Uint8List.fromList(utf8.encode(unitTemplateCsv('KIL'))));
    expect(r.rows.map((x) => x.values['code']), ['KIL-A1', 'KIL-S1']);
    expect(r.rows.last.values['use'], 'commercial');
  });

  test('xlsx: finds the sheet and header row with a code column', () {
    final book = Excel.createExcel();
    final s = book['Sheet1'];
    s.appendRow([TextCellValue('Kilimani units')]);
    s.appendRow([TextCellValue('Code'), TextCellValue('Rent')]);
    s.appendRow([TextCellValue('A1'), IntCellValue(8500)]);
    s.appendRow([TextCellValue('A2'), DoubleCellValue(9000.0)]);
    final r = readUnitSheet('u.xlsx', Uint8List.fromList(book.encode()!));
    expect(r.rows.map((x) => [x.values['code'], x.values['rent']]), [['A1', '8500'], ['A2', '9000']]);
  });

  test('no code column, old xls', () {
    expect(readUnitSheet('a.csv', Uint8List.fromList(utf8.encode('name,rent\nx,1'))).problems.single, contains('No column'));
    expect(readUnitSheet('a.xls', Uint8List(0)).problems.single, contains('.xls'));
  });

  test('codes: prefix, ranges and clashes', () {
    expect(withPrefix('b4', 'KIL'), 'KIL-B4');
    expect(withPrefix('KIL-B4', 'KIL'), 'KIL-B4');
    expect(codeRange('B', 9, 11), ['B9', 'B10', 'B11']);
    expect(codeRange('B', 9, 10, pad: 2), ['B09', 'B10']);
    expect(checkCodes(['KIL-B1', 'KILB1', 'KIL-B2', 'KIL#3'], {'KILB2'}),
        ['KILB1 is in the list twice', 'KIL-B2 already exists', 'KIL#3: only letters, digits and dashes, at most 20']);
  });
}
