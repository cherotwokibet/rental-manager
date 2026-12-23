import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/statement_format.dart';
import 'package:rental_admin/ui/theme.dart';

void main() {
  Widget page(Widget w) => MaterialApp(theme: buildBrandTheme(), home: Scaffold(body: Center(child: w)));

  testWidgets('choosing Excel for a statement', (tester) async {
    var f = StatementFormat.pdf;
    await tester.pumpWidget(page(StatefulBuilder(builder: (c, set) => StatementFormatPicker(value: f, onChanged: (v) => set(() => f = v)))));
    await tester.tap(find.text('Excel'));
    await tester.pump();
    expect(f, StatementFormat.xlsx);
    expect(find.textContaining('Google Sheets'), findsOneWidget);
  });

  testWidgets('the Download menu offers three files, and waits while one is made', (tester) async {
    StatementFormat? got;
    await tester.pumpWidget(page(StatementDownloadMenu(onPick: (f) => got = f)));
    await tester.tap(find.byKey(const Key('statement-download')));
    await tester.pumpAndSettle();
    expect(find.text('PDF'), findsOneWidget);
    await tester.tap(find.byKey(const Key('download-csv')));
    await tester.pumpAndSettle();
    expect(got, StatementFormat.csv);
    await tester.pumpWidget(page(StatementDownloadMenu(onPick: (_) => got = null, busy: StatementFormat.xlsx)));
    expect(find.text('Making the Excel file…'), findsOneWidget);
    await tester.tap(find.byKey(const Key('statement-download')));
    expect(got, StatementFormat.csv);
  });

  test('the file in the answer, from this server and from the one before it', () {
    final data = base64Encode([1, 2]);
    expect(statementFile({'fileName': 'a.csv', 'fileBase64': data, 'contentType': 'text/csv'}).type, 'text/csv');
    expect(statementFile({'fileName': 'a.pdf', 'pdfBase64': data}).bytes, [1, 2]);
  });
}
