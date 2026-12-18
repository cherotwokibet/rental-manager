import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/models.dart';
import 'package:rental_admin/ui/pager.dart';
import 'package:rental_admin/ui/theme.dart';
import 'package:rental_admin/units_board_view.dart';

/// One building with [n] units, all occupied.
List<Unit> building(int n, {String id = 'p0'}) => [
      for (var i = 1; i <= n; i++)
        Unit(code: 'A-$i', propertyId: id, propertyName: 'Block $id', status: 'occupied', tenantName: 'T$i', balance: Balance(0, 0, 0, null)),
    ];

Future<void> pumpBoard(WidgetTester t, List<Unit> u, {double width = 1400}) async {
  t.view.physicalSize = Size(width, 2400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
      theme: buildBrandTheme(),
      home: Scaffold(body: UnitsBoardView(units: u, onOpen: (_) {}, now: DateTime(2026, 12, 17)))));
}

void main() {
  group('page maths', () {
    test('slices and clamps past the end', () {
      final items = List.generate(60, (i) => i);
      final s = slicePage(items, page: 2, size: 25);
      expect((s.start, s.end, s.pages), (50, 60, 3));
      expect(slicePage(items, page: 9, size: 25).page, 2);
      expect(slicePage(<int>[], page: 0, size: 25).pages, 1);
    });
    test('cards round up to whole rows', () {
      expect(fitPageSize(25, 6), 30);
      expect(fitPageSize(50, 1), 50);
      expect(fitPageSize(25, 40), 40);
    });
    test('page numbers keep first, last and neighbours', () {
      expect(pageNumbers(0, 5), [0, 1, 2, 3, 4]);
      expect(pageNumbers(9, 20), [0, null, 8, 9, 10, null, 19]);
      expect(pageNumbers(0, 20), [0, 1, 2, 3, null, 19]);
      expect(pageNumbers(19, 20), [0, null, 16, 17, 18, 19]);
      // A one-page gap shows the page, not "…".
      expect(pageNumbers(3, 20), [0, 1, 2, 3, 4, null, 19]);
    });
    test('a new search or filter goes back to page 1', () {
      final p = Paging('t1')..watch('a');
      p.go('', 3);
      p.watch('a');
      expect(p.pageOf(''), 3);
      p.watch('b');
      expect(p.pageOf(''), 0);
    });
  });

  testWidgets('a big building shows one page of units, list view, and pages on', (t) async {
    await pumpBoard(t, building(120));
    await t.tap(find.byTooltip('List'));
    await t.pump();
    expect(find.text('1–25 of 120 units'), findsOneWidget);
    expect(find.text('A-1'), findsOneWidget);
    expect(find.text('A-26'), findsNothing);
    await t.tap(find.byKey(const Key('pager-page-2')));
    await t.pump();
    expect(find.text('26–50 of 120 units'), findsOneWidget);
    expect(find.text('A-26'), findsOneWidget);
  });

  testWidgets('rows per page can be changed', (t) async {
    await pumpBoard(t, building(120));
    await t.tap(find.byTooltip('List'));
    await t.pump();
    await t.tap(find.byKey(const Key('pager-size')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('pager-size-100')));
    await t.pumpAndSettle();
    expect(find.text('A-26'), findsOneWidget);
    await t.scrollUntilVisible(find.byKey(const Key('pager-range')), 600, scrollable: find.byType(Scrollable).first);
    expect(find.text('1–100 of 120 units'), findsOneWidget);
  });

  testWidgets('a small building has no pager', (t) async {
    await pumpBoard(t, building(12));
    expect(find.byKey(const Key('pager-range')), findsNothing);
  });

  testWidgets('phones get previous / next', (t) async {
    await pumpBoard(t, building(120), width: 400);
    await t.scrollUntilVisible(find.byKey(const Key('pager-next')), 400, scrollable: find.byType(Scrollable).first);
    expect(find.byKey(const Key('pager-position')), findsOneWidget);
  });
}
