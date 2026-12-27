import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/caretaker_view.dart';
import 'package:rental_admin/ledger_view.dart';
import 'package:rental_admin/models.dart';
import 'package:rental_admin/ui/theme.dart';
import 'package:rental_admin/water.dart';

void main() {
  const unit = Unit(code: 'KIL-B4', propertyId: 'p', propertyName: 'P', status: 'occupied', tenantName: 'Jane');
  Future<void> show(WidgetTester t, Widget w) => t.pumpWidget(MaterialApp(theme: buildBrandTheme(), home: Scaffold(body: SingleChildScrollView(child: w))));

  test('units in words, and old m³ lines', () {
    expect([unitsText(1), unitsText(8), unitsText(0), unitsText(8.7), unitsText(3544)], ['1 unit', '8 units', '0 units', '8 units', '3,544 units']);
    expect(waterDetail('Water November 2026: 8 units at KES 150 each (meter 120 to 128)'), '8 units at KES 150 each (meter 120 to 128)');
    expect(waterDetail('Water 2026-10: 12 m³ at KES 150/m³'), '12 units at KES 150 each');
    expect(waterDetail('Water 2026-11'), '');
  });

  testWidgets('the caretaker types the meter number and sees the units', (t) async {
    await show(t, const ReadingSheet(row: MeterRow(unit: unit, last: 120.5, recent: [7, 9]), period: '2026-12', hasNext: true));
    expect(find.text('Last reading: 120'), findsOneWidget);
    expect(find.text(meterHelp), findsOneWidget);
    Future<void> type(String s) async {
      await t.enterText(find.byKey(const Key('meter-number')), s);
      await t.pump();
    }

    await type('00128');
    expect(find.text('8 units used'), findsOneWidget);
    await type('121.9');
    expect(find.text('1 unit used'), findsOneWidget);
    await type('128456');
    expect(find.textContaining('much more than usual'), findsOneWidget);
    await type('12');
    expect(find.textContaining('Lower than the last reading'), findsOneWidget);
    expect(find.textContaining('m³'), findsNothing);
  });

  testWidgets('reading again: the same number confirms', (t) async {
    const row = MeterRow(unit: unit, last: 10, now: 160, used: 150, status: 'check', reason: '150 units used is a lot');
    await show(t, const ReadingSheet(row: row, period: '2026-12', hasNext: false));
    expect(find.textContaining('Typed before: 160'), findsOneWidget);
    await t.enterText(find.byKey(const Key('meter-number')), '160');
    await t.pump();
    expect(find.textContaining('saving confirms it'), findsOneWidget);
  });

  testWidgets('correcting an accepted number: it says what was typed, and the same number is not saved again', (t) async {
    bool saves() => t.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed != null;
    await show(t, const ReadingSheet(row: MeterRow(unit: unit, last: 110, now: 131, used: 21, status: 'ok'), period: '2026-12', hasNext: false));
    expect(find.textContaining('Typed before: 131'), findsOneWidget);
    await t.enterText(find.byKey(const Key('meter-number')), '131');
    await t.pump();
    expect(saves(), isFalse);
    await t.enterText(find.byKey(const Key('meter-number')), '113');
    await t.pump();
    expect(saves(), isTrue);
  });

  testWidgets('at a change of tenant the caretaker sees the last number, and a lower one is not saved', (t) async {
    bool saves() => t.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed != null;
    await show(t, const ReadingSheet(row: MeterRow(unit: unit, last: 359, recent: [7, 9]), period: '2026-12', hasNext: false, about: 'Moved out · Today'));
    expect(find.text('Last reading: 359'), findsOneWidget);
    await t.enterText(find.byKey(const Key('meter-number')), '3670');
    await t.pump();
    expect(find.textContaining('much more than usual'), findsOneWidget);
    await t.enterText(find.byKey(const Key('meter-number')), '35');
    await t.pump();
    expect(saves(), isFalse);
  });

  testWidgets('after the meter is replaced the caretaker reads from the new one, and the old units count', (t) async {
    await show(t, const ReadingSheet(row: MeterRow(unit: unit, last: 0, newMeter: true, carried: 6), period: '2026-12', hasNext: false));
    expect(find.text('New meter, started from 0. 6 units on the old one count too.'), findsOneWidget);
    await t.enterText(find.byKey(const Key('meter-number')), '3');
    await t.pump();
    expect(find.text('9 units used'), findsOneWidget);
    await show(t, const ReadingSheet(key: Key('b'), row: MeterRow(unit: unit, last: 40, newMeter: true, carried: 6), period: '2026-12', hasNext: false));
    await t.enterText(find.byKey(const Key('meter-number')), '38');
    await t.pump();
    expect(find.textContaining('Lower than the new meter started from'), findsOneWidget);
  });

  testWidgets('the tenant sees the numbers of both meters when theirs was replaced', (t) async {
    await show(t, const WaterUseCard(use: {
      'period': '2026-10', 'from': 120, 'to': 3, 'units': 8, 'amountCents': 120000, 'rateCents': 15000, 'billed': true,
      'parts': [{'from': 120, 'to': 125}, {'from': 0, 'to': 3}],
    }));
    expect(find.textContaining('Your meter was replaced: old meter 120 to 125, new meter 0 to 3'), findsOneWidget);
    expect(find.text('8 units used'), findsOneWidget);
  });

  test('units count from the meter at a change of tenant, when it is newer than the last reading', () {
    const at = {'m3': 383, 'day': '2026-12-10', 'at': '2026-12-10T09:00:00.000Z'};
    expect(meterFrom(null, after: '2026-11-28T08:00:00Z'), isNull);
    expect(meterFrom(at, after: '2026-11-28T08:00:00Z'), 383);
    expect(meterFrom(at), 383);
    expect(meterFrom(at, after: '2026-12-10T08:00:00.000Z'), 383, reason: 'typed later the same day');
    expect(meterFrom(at, after: '2026-12-28T08:00:00Z'), isNull);
    expect(meterFrom(at, after: '2026-11-28T08:00:00Z', before: '2026-12-28T08:00:00Z'), 383);
    expect(meterFrom(at, after: '2026-11-28T08:00:00Z', before: '2026-12-09T08:00:00Z'), isNull, reason: 'read before they moved in');
  });

  testWidgets('the tenant sees units, amount and the meter numbers', (t) async {
    final use = {'period': '2026-12', 'from': 120, 'to': 128, 'units': 8, 'rateCents': 15000, 'amountCents': 120000, 'readAt': '2026-12-20T08:00:00Z', 'billed': false};
    await show(t, WaterUseCard(use: use));
    expect(find.text('8 units used'), findsOneWidget);
    expect(find.text('KES 1,200'), findsOneWidget);
    expect(find.textContaining('Meter was 120, now 128'), findsOneWidget);
    expect(find.textContaining('the bill comes on 1 January 2027'), findsOneWidget);
    await show(t, WaterUseCard(use: {...use, 'units': null, 'from': null, 'amountCents': null}));
    expect(find.textContaining('Nothing to pay for it'), findsOneWidget);
  });

  testWidgets('the statement line says the units', (t) async {
    await show(
      t,
      const LedgerView(lines: [
        LedgerLine(type: 'invoice', account: 'water', period: '2026-11', effectiveAt: '2026-12-01T03:00:00Z', amountCents: 120000, description: 'Water November 2026: 8 units at KES 150 each (meter 120 to 128)'),
      ]),
    );
    expect(find.textContaining('8 units at KES 150 each (meter 120 to 128)'), findsOneWidget);
  });
}
