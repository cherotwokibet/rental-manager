import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/meter_replaced.dart';
import 'package:rental_admin/ui/theme.dart';
import 'package:rental_admin/water.dart';

void main() {
  const before = MeterBefore(rateCents: 15000, last: 120, day: '2026-09-28', recent: [8, 9]);
  final sent = <Map<String, dynamic>>[];
  setUp(sent.clear);

  Future<void> show(WidgetTester t, {bool held = false, List<Map<String, dynamic>> swaps = const [], Map<String, dynamic> answer = const {}, Object? fails}) async {
    await t.pumpWidget(MaterialApp(
      theme: buildBrandTheme(),
      home: Scaffold(
        body: MeterReplacedDialog(
          agencyId: 'demo',
          unitId: 'KIL-B4',
          swaps: swaps,
          loadHeld: () async => [if (held) (period: '2026-10', number: 3, readAt: '2026-10-28T08:00:00Z')],
          loadBefore: (_, _) async => before,
          call: (name, data) async {
            expect(name, 'recordMeterReplacement');
            sent.add(data);
            if (fails != null) throw fails;
            return answer;
          },
        ),
      ),
    ));
    await t.pumpAndSettle();
  }

  bool canSave(WidgetTester t) => t.widget<FilledButton>(find.byKey(const Key('swap-save'))).onPressed != null;

  testWidgets('the old meter\'s units are shown before saving; a lower number cannot be saved', (t) async {
    await show(t, answer: {'oldUnits': 5, 'billedCents': 120000, 'cancelledCents': 0, 'stillHeld': []});
    expect(canSave(t), isFalse);
    await t.enterText(find.byKey(const Key('swap-old')), '110');
    await t.pump();
    expect(find.textContaining('Lower than the old meter'), findsOneWidget);
    expect(canSave(t), isFalse);
    await t.enterText(find.byKey(const Key('swap-old')), '125');
    await t.pump();
    expect(find.textContaining('5 units on the old meter since its last known number, 120'), findsOneWidget);
    expect(find.textContaining('KES 750'), findsOneWidget);
    await t.tap(find.byKey(const Key('swap-save')));
    await t.pumpAndSettle();
    expect([sent.single['oldM3'], sent.single['newM3'], sent.single.containsKey('replaces')], [125, 0, false]);
    expect(find.textContaining('Water that was waiting is now billed: KES 1,200'), findsOneWidget);
  });

  testWidgets('numbers that wait: the day has to be chosen, today is not taken for it', (t) async {
    await show(t, held: true);
    expect(find.textContaining('October 2026, meter 3'), findsOneWidget);
    await t.enterText(find.byKey(const Key('swap-old')), '125');
    await t.pump();
    expect(canSave(t), isFalse);
    expect(find.text('Choose a date'), findsOneWidget);
  });

  testWidgets('an old meter nobody could read is saved without its number', (t) async {
    await show(t);
    await t.tap(find.byKey(const Key('swap-unread')));
    await t.pump();
    expect(find.textContaining('Nothing is billed for the old meter'), findsOneWidget);
    await t.tap(find.byKey(const Key('swap-save')));
    await t.pumpAndSettle();
    expect(sent.single['oldM3'], isNull);
    expect(sent.single.containsKey('oldM3'), isTrue);
  });

  testWidgets('the last replacement is corrected from its own numbers, or taken off after asking', (t) async {
    const swaps = [
      {'id': 'a', 'day': '2026-03-02', 'oldM3': 900, 'newM3': 0, 'oldRead': true},
      {'id': 'b', 'day': '2026-10-15', 'oldM3': 1250, 'newM3': 0, 'oldRead': true},
    ];
    await show(t, swaps: swaps, fails: FirebaseFunctionsException(message: 'Water after this day is already billed', code: 'failed-precondition'));
    expect(find.byKey(const Key('swap-fix')), findsOneWidget, reason: 'only the last one');
    await t.tap(find.byKey(const Key('swap-fix')));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(find.byKey(const Key('swap-old'))).controller!.text, '1250');
    await t.enterText(find.byKey(const Key('swap-old')), '125');
    await t.pump();
    await t.tap(find.byKey(const Key('swap-save')));
    await t.pumpAndSettle();
    expect([sent.single['replaces'], sent.single['day'], sent.single['oldM3']], ['b', '2026-10-15', 125]);
    expect(find.text('Water after this day is already billed'), findsOneWidget, reason: 'the server says why, and the numbers stay');

    sent.clear();
    await t.pumpWidget(const SizedBox());
    await show(t, swaps: swaps);
    await t.tap(find.byKey(const Key('swap-remove')));
    await t.pumpAndSettle();
    expect(sent, isEmpty);
    await t.tap(find.byKey(const Key('swap-remove-yes')));
    await t.pumpAndSettle();
    expect([sent.single['remove'], sent.single['replaces']], [true, 'b']);
  });

  test('a day after a waiting number was read is asked about', () {
    const held = [(period: '2026-10', number: 3, readAt: '2026-10-28T08:00:00Z')];
    expect(readTooEarly(held, '2026-11-02'), contains('The number 3 was read on 28 Oct, before this day'));
    expect(readTooEarly(held, '2026-10-28'), isNull);
    expect(readTooEarly(held, null), isNull);
  });

  test('a reading that still looks wrong is said', () {
    final s = replacedSummary({'billedCents': 0, 'stillHeld': [{'period': '2026-10', 'readingM3': 3, 'reason': 'Lower than the last reading'}]});
    expect(s.last, contains('The October 2026 number, 3, is not billed: lower than the last reading.'));
  });
}
