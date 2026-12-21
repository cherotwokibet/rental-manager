import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/ui/building_picker.dart';
import 'package:rental_admin/ui/theme.dart';

/// [n] buildings over [landlords] landlords, each with two unit codes.
List<BuildingChoice> many(int n, {int landlords = 12}) => [
  for (var i = 0; i < n; i++)
    BuildingChoice(
      id: 'p$i',
      name: 'Block ${(i + 1).toString().padLeft(3, '0')}',
      landlord: 'Landlord ${i % landlords}',
      detail: '${10 + i % 30} units',
      rank: (i * 37) % 101,
      unitCodes: ['B$i-1', 'B$i-2'],
    ),
];

Future<String?> openPicker(WidgetTester t, List<BuildingChoice> buildings, {String? current, double width = 1200}) async {
  t.view.physicalSize = Size(width, 900);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  String? result = 'not closed';
  await t.pumpWidget(
    MaterialApp(
      theme: buildBrandTheme(),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => result = await pickBuilding(context, buildings, current, allDetail: 'all', rankLabel: 'Most owed'),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
  return result;
}

void main() {
  setUp(RecentBuildings.clear);

  group('search and order', () {
    final list = [
      const BuildingChoice(id: 'a', name: 'Sunrise Court', landlord: 'Baraka', detail: '', unitCodes: ['SC-307']),
      const BuildingChoice(id: 'b', name: 'Court View', landlord: 'Mwangaza', detail: ''),
      const BuildingChoice(id: 'c', name: 'Kilima Shops', landlord: 'Baraka', detail: '', rank: 9),
    ];

    test('every word must match, name starts rank first', () {
      expect(searchBuildings(list, 'court').map((b) => b.id), ['b', 'a']);
      expect(searchBuildings(list, 'baraka court').map((b) => b.id), ['a']);
      expect(searchBuildings(list, 'zzz'), isEmpty);
    });

    test('unit codes find their building', () {
      expect(searchBuildings(list, 'sc-307').map((b) => b.id), ['a']);
      expect(matchedUnit(list[0], ['sc-307']), 'SC-307');
      expect(matchedUnit(list[0], ['sunrise']), isNull);
    });

    test('orders', () {
      expect(orderBuildings(list, BuildingOrder.name).map((b) => b.id), ['b', 'c', 'a']);
      expect(orderBuildings(list, BuildingOrder.landlord).map((b) => b.id), ['c', 'a', 'b']);
      expect(orderBuildings(list, BuildingOrder.rank).first.id, 'c');
    });

    test('recent keeps five, newest first, no repeats', () {
      for (final id in ['1', '2', '3', '4', '5', '6', '3']) {
        RecentBuildings.note(id);
      }
      expect(RecentBuildings.ids, ['3', '6', '5', '4', '2']);
    });
  });

  group('picker with 340 buildings', () {
    testWidgets('pages of 25 with a pager', (t) async {
      await openPicker(t, many(340));
      expect(find.text('1–25 of 340'), findsOneWidget);
      expect(find.text('340 buildings · 12 landlords'), findsOneWidget);
      await t.tap(find.byKey(const Key('picker-next')));
      await t.pumpAndSettle();
      expect(find.text('26–50 of 340'), findsOneWidget);
      expect(find.text('Block 026'), findsOneWidget);
    });

    testWidgets('opens on the page of the building already picked', (t) async {
      await openPicker(t, many(340), current: 'p200');
      expect(find.text('201–225 of 340'), findsOneWidget);
    });

    testWidgets('typing then Enter picks the top match', (t) async {
      String? got;
      t.view.physicalSize = const Size(1200, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: buildBrandTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async => got = await pickBuilding(context, many(340), null, allDetail: 'all'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('building-search')), 'B77-2');
      await t.pumpAndSettle();
      expect(find.text('Has unit B77-2 · Landlord 5 · 27 units'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(got, 'p77');
      expect(RecentBuildings.ids, ['p77']);
    });

    testWidgets('arrow keys move, recent shows at the top', (t) async {
      RecentBuildings.note('p300');
      String? got;
      t.view.physicalSize = const Size(1200, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: buildBrandTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async => got = await pickBuilding(context, many(340), null, allDetail: 'all'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.text('RECENT'), findsOneWidget);
      // All buildings, then the recent building.
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(got, 'p300');
    });

    testWidgets('by landlord shows headings with counts', (t) async {
      await openPicker(t, many(340));
      await t.tap(find.byKey(const Key('picker-order')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('order-landlord')).last);
      await t.pumpAndSettle();
      expect(find.text('LANDLORD 0 · 29'), findsOneWidget);
      await t.tap(find.byKey(const Key('picker-next')));
      await t.pumpAndSettle();
      expect(find.text('LANDLORD 0 · 29 (CONTINUED)'), findsOneWidget);
    });

    testWidgets('a few buildings stay a plain list', (t) async {
      await openPicker(t, many(3));
      expect(find.byKey(const Key('picker-order')), findsNothing);
      expect(find.byKey(const Key('picker-range')), findsNothing);
    });
  });
}
