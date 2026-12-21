import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/ui/date_picker.dart';
import 'package:rental_admin/ui/theme.dart';

void main() {
  final today = DateUtils.dateOnly(DateTime.now());

  Future<Future<Object?> Function()> open(
    WidgetTester tester,
    Future<Object?> Function(BuildContext) picker, {
    Size size = const Size(1206, 670),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Object? result = 'not closed';
    await tester.pumpWidget(
      MaterialApp(
        theme: buildBrandTheme(),
        home: Builder(
          builder: (c) => Scaffold(
            body: TextButton(onPressed: () async => result = await picker(c), child: const Text('open')),
          ),
        ),
      ),
    );
    return () async => result;
  }

  Future<void> tapOpen(WidgetTester tester) async {
    await tester.pump();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  for (final size in const [Size(1206, 670), Size(1206, 560), Size(360, 640)]) {
    testWidgets('the buttons stay in view on a ${size.width.toInt()}x${size.height.toInt()} screen', (tester) async {
      final result = await open(
        tester,
        (c) => pickDate(
          c,
          title: 'Move-out date',
          initial: today.add(const Duration(days: 30)),
          shortcuts: [
            DateShortcut.inDays(14, 'In 2 weeks'),
            DateShortcut.inDays(30),
            DateShortcut.endOfMonth(),
            DateShortcut.endOfMonth(1),
          ],
        ),
        size: size,
      );
      await tapOpen(tester);
      expect(tester.takeException(), isNull);
      final confirm = tester.getRect(find.byKey(const Key('picker-confirm')));
      expect(confirm.bottom, lessThanOrEqualTo(size.height));
      await tester.tap(find.byKey(const Key('picker-confirm')));
      await tester.pumpAndSettle();
      expect(await result(), today.add(const Duration(days: 30)));
    });
  }

  testWidgets('tapping a day, a shortcut and the arrow keys change the date', (tester) async {
    final result = await open(
      tester,
      (c) => pickDate(
        c,
        title: 'Date',
        initial: DateTime(2027, 1, 20),
        first: DateTime(2027, 1, 1),
        shortcuts: [DateShortcut('Fixed', DateTime(2027, 3, 5))],
      ),
    );
    await tapOpen(tester);
    await tester.tap(find.byKey(const ValueKey('day-2027-01-08')));
    await tester.pump();
    expect(find.textContaining('Fri 8 Jan 2027'), findsOneWidget);
    // A shortcut in another month brings that month into view.
    await tester.tap(find.text('Fixed'));
    await tester.pumpAndSettle();
    expect(find.text('March 2027'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(await result(), DateTime(2027, 3, 6));
  });

  testWidgets('days outside the range cannot be chosen and the arrows stop at its ends', (tester) async {
    final result = await open(
      tester,
      (c) => pickDate(
        c,
        title: 'Date',
        initial: DateTime(2027, 1, 20),
        first: DateTime(2027, 1, 10),
        last: DateTime(2027, 2, 15),
      ),
    );
    await tapOpen(tester);
    await tester.tap(find.byKey(const ValueKey('day-2027-01-05')));
    await tester.pump();
    expect(find.textContaining('Wed 20 Jan 2027'), findsOneWidget);
    expect(tester.widget<IconButton>(find.byKey(const Key('calendar-previous'))).onPressed, isNull);
    await tester.tap(find.byKey(const Key('calendar-next')));
    await tester.pumpAndSettle();
    expect(find.text('February 2027'), findsOneWidget);
    expect(tester.widget<IconButton>(find.byKey(const Key('calendar-next'))).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('day-2027-02-15')));
    await tester.tap(find.byKey(const Key('picker-confirm')));
    await tester.pumpAndSettle();
    expect(await result(), DateTime(2027, 2, 15));
  });

  testWidgets('tapping the month name jumps to another month and year', (tester) async {
    await open(tester, (c) => pickDate(c, title: 'Date', initial: DateTime(2027, 1, 20)));
    await tapOpen(tester);
    await tester.tap(find.byKey(const Key('calendar-month-label')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('calendar-next')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('month-2028-06')));
    await tester.pumpAndSettle();
    expect(find.text('June 2028'), findsOneWidget);
    expect(find.byKey(const ValueKey('day-2028-06-15')), findsOneWidget);
  });

  testWidgets('the month picker returns YYYY-MM', (tester) async {
    final result = await open(tester, (c) => pickMonth(c, title: 'Statement month', initial: '2026-11'));
    await tapOpen(tester);
    await tester.tap(find.byKey(const Key('calendar-next')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('month-2027-02')));
    await tester.tap(find.byKey(const Key('picker-confirm')));
    await tester.pumpAndSettle();
    expect(await result(), '2027-02');
  });
}
