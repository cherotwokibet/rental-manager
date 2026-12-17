import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/inbox_view.dart';
import 'package:rental_admin/models.dart';
import 'package:rental_admin/ui/theme.dart';

const now = '2026-12-17T10:00:00Z';
final items = [
  const InboxItem(id: 'A', name: 'CHEBET JEPKOSGEI', accountTyped: 'SC 1O2', amountCents: 650000, receipts: ['TLQ4B7K2PA'],
      source: 'M-Pesa paybill 600100', landlordId: 'baraka', createdAt: '2026-12-16T08:00:00Z'),
  const InboxItem(id: 'B', name: 'KAMAU TRADERS', accountTyped: 'KS 3 4', amountCents: 2700000, receipts: ['TLS2F6N8RC'],
      source: 'M-Pesa paybill 600100', landlordId: 'baraka', createdAt: '2026-12-15T08:00:00Z'),
  const InboxItem(id: 'C', name: 'GRACE SAMPLE', receipts: ['TKD0000206'], source: 'Demo workbook / november 2026 row 89', createdAt: '2026-12-01T08:00:00Z'),
  const InboxItem(id: 'D', name: 'JOHN MWANGI', amountCents: 235000, receipts: ['TLT5H9P3SD'], status: 'ignored', ignoreReason: 'refunded',
      ignoreNote: 'Sent back', resolvedAt: '2026-12-16T09:00:00Z', resolvedBy: 'u1'),
];
final suggestions = {
  'A': [const MatchSuggestion(unitId: 'SC-102', leaseId: 'SC-102-L1', tenantName: 'Chebet Jepkosgei', propertyName: 'Sunrise Court',
      rentCents: 650000, level: 'strong', score: 90, reasons: ['Account typed "SC 1O2" is this unit\'s code'])],
  'B': [
    const MatchSuggestion(unitId: 'KS-3', leaseId: 'KS-3-L1', tenantName: 'Kamau Traders (demo)', rentCents: 1200000, level: 'likely', score: 50, reasons: ['Name matches'], splitWith: 'KS-4'),
    const MatchSuggestion(unitId: 'KS-4', leaseId: 'KS-4-L1', tenantName: 'Kamau Traders (demo)', rentCents: 1500000, level: 'likely', score: 50, reasons: ['Name matches']),
  ],
};

Future<List<(String, List<MatchPart>, int?)>> pump(WidgetTester t, {double width = 1400}) async {
  final calls = <(String, List<MatchPart>, int?)>[];
  t.view.physicalSize = Size(width, 2600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    theme: buildBrandTheme(),
    home: Scaffold(
      body: InboxView(
        items: items,
        suggestions: suggestions,
        units: const [
          Unit(code: 'SC-102', propertyId: 'sc', propertyName: 'Sunrise Court', status: 'occupied', tenantName: 'Chebet Jepkosgei', leaseId: 'SC-102-L1', landlordId: 'baraka'),
          Unit(code: 'KS-3', propertyId: 'ks', propertyName: 'Kilima Shops', status: 'occupied', tenantName: 'Kamau Traders (demo)', leaseId: 'KS-3-L1', landlordId: 'baraka'),
        ],
        now: DateTime.parse(now),
        onMatch: (i, parts, {int? totalCents, bool rememberAccount = false}) async {
          calls.add((i.id, parts, totalCents));
          return null;
        },
        onIgnore: (i, r, n) async => null,
        onReopen: (i) async => null,
      ),
    ),
  ));
  await t.pumpAndSettle();
  return calls;
}

void main() {
  testWidgets('open payments show their suggested unit and reasons; set-aside ones are on their own tab', (t) async {
    await pump(t);
    expect(find.text('To match (3)'), findsOneWidget);
    expect(find.text('Match to SC-102'), findsOneWidget);
    expect(find.textContaining('is this unit\'s code'), findsOneWidget);
    expect(find.text('Amount unknown'), findsOneWidget);
    expect(find.text('John Mwangi'), findsNothing);
    await t.tap(find.text('Set aside (1)'));
    await t.pumpAndSettle();
    expect(find.text('John Mwangi'), findsOneWidget);
    expect(find.textContaining('Sent back to the payer'), findsOneWidget);
    expect(find.text('Reopen'), findsOneWidget);
  });

  testWidgets('matching asks once, then posts the whole amount to the unit', (t) async {
    final calls = await pump(t);
    await t.tap(find.text('Match to SC-102'));
    await t.pumpAndSettle();
    expect(find.text('Match this payment?'), findsOneWidget);
    expect(find.textContaining('send it straight to SC-102'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'Match to SC-102').last);
    await t.pumpAndSettle();
    expect(calls.single.$1, 'A');
    expect(calls.single.$2.single.unitId, 'SC-102');
    expect(calls.single.$2.single.amountCents, 650000);
  });

  testWidgets('split starts from the two suggestions when their rents add up', (t) async {
    final calls = await pump(t);
    expect(find.textContaining('Looks like one payment for KS-3 and KS-4'), findsOneWidget);
    await t.tap(find.text('Split between KS-3 and KS-4'));
    await t.pumpAndSettle();
    expect(find.textContaining('All KES 27,000 placed'), findsOneWidget);
    await t.tap(find.text('Split and match'));
    await t.pumpAndSettle();
    expect(calls.single.$2.map((p) => (p.unitId, p.amountCents)).toList(), [('KS-3', 1200000), ('KS-4', 1500000)]);
  });

  testWidgets('works on a phone', (t) async {
    await pump(t, width: 390);
    expect(find.text('Match to SC-102'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
