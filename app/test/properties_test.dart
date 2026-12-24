import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/models.dart';
import 'package:rental_admin/properties_view.dart';
import 'package:rental_admin/ui/theme.dart';

PropertyUnit unit(String code, String pid, {String status = 'occupied', String? floor, String? tenant}) => PropertyUnit(Unit(
      code: code,
      propertyId: pid,
      propertyName: pid,
      status: status,
      floor: floor,
      tenantName: tenant,
      baseRentCents: 650000,
    ));

/// [n] buildings; building i has 4 floors of 10 units, 2 vacant and 1 out of use.
(List<PropertyBuilding>, Map<String, List<PropertyUnit>>) estate(int n) {
  final bs = [for (var i = 0; i < n; i++) PropertyBuilding(id: 'p$i', name: 'Court ${String.fromCharCode(65 + i % 26)}$i', landlordName: 'Owner $i')];
  final us = {
    for (var i = 0; i < n; i++)
      'p$i': [
        for (var f = 1; f <= 4; f++)
          for (var k = 1; k <= 10; k++)
            unit('C$i-$f${k.toString().padLeft(2, '0')}', 'p$i',
                floor: 'Floor $f',
                tenant: 'Tenant $i-$f$k',
                status: k == 9 ? 'vacant' : (f == 4 && k == 10 ? 'archived' : 'occupied')),
      ],
  };
  return (bs, us);
}

Future<void> pump(WidgetTester t, Widget w, {Size size = const Size(1300, 2600)}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(theme: buildBrandTheme(), home: Scaffold(body: w)));
}

void main() {
  testWidgets('who pays the water bill: each choice says what it does to the payout', (t) async {
    var by = 'landlord';
    await t.pumpWidget(MaterialApp(home: Scaffold(body: StatefulBuilder(
        builder: (_, set) => WaterBillChoice(paidBy: by, onChanged: (v) => set(() => by = v))))));
    expect(find.textContaining('nothing is taken off'), findsOneWidget);
    await t.tap(find.text('Agency'));
    await t.pump();
    expect(by, 'agency');
    expect(find.textContaining("taken off the landlord's payout"), findsOneWidget);
  });

  test('unit codes sort naturally and floors read as people say them', () {
    final codes = ['B10', 'B2', 'A1', 'B1']..sort(compareCodes);
    expect(codes, ['A1', 'B1', 'B2', 'B10']);
    expect(floorLabel('3'), 'Floor 3');
    expect(floorLabel('ground floor'), 'Ground floor');
    expect(floorLabel(null), '');
  });

  test('counts and filters leave units out of use aside', () {
    final (_, us) = estate(1);
    final c = BuildingCounts(us['p0']!);
    expect((c.live, c.let, c.vacant, c.outOfUse), (39, 35, 4, 1));
    expect(unitsToShow(us['p0']!).length, 39);
    expect(unitsToShow(us['p0']!, filter: UnitFilter.vacant).map((u) => u.code), ['C0-109', 'C0-209', 'C0-309', 'C0-409']);
    expect(unitsToShow(us['p0']!, filter: UnitFilter.outOfUse).single.code, 'C0-410');
    expect(unitsToShow(us['p0']!, floor: 'Floor 2').length, 10);
    // Search ignores dashes, and finds tenants.
    expect(unitsToShow(us['p0']!, query: 'c0105').single.code, 'C0-105');
    expect(unitsToShow(us['p0']!, query: 'tenant 0-37').single.code, 'C0-307');
  });

  test('buildings: search finds a unit code, sort by most vacant', () {
    final (bs, us) = estate(3);
    us['p2']!.add(unit('C2-999', 'p2', status: 'vacant'));
    expect(buildingsToShow(bs, us, query: 'C1-2').map((b) => b.id), ['p1']);
    expect(unitCodeHits(us['p1']!, 'c1-201'), ['C1-201']);
    expect(buildingsToShow(bs, us, sort: BuildingSort.vacant).first.id, 'p2');
  });

  testWidgets('the list shows one line per building and pages at 25', (t) async {
    final (bs, us) = estate(30);
    await pump(t, PropertiesView(buildings: bs, units: us));
    expect(find.byType(BuildingRow), findsNWidgets(25));
    expect(find.text('1–25 of 30 buildings'), findsOneWidget);
    // No unit rows on the list.
    expect(find.byType(PropertyUnitRow), findsNothing);
    expect(find.textContaining('35 of 39 let', findRichText: true), findsWidgets);
  });

  testWidgets('opening a building shows its units by floor, a page at a time, and back returns', (t) async {
    final (bs, us) = estate(3);
    await pump(t, PropertiesView(buildings: bs, units: us));
    await t.tap(find.byKey(const Key('open-building-p1')));
    await t.pumpAndSettle();
    expect(find.byType(BuildingRow), findsNothing);
    expect(find.byType(PropertyUnitRow), findsNWidgets(25));
    expect(find.text('1–25 of 39 units'), findsOneWidget);
    expect(find.text('Floor 1'), findsWidgets);
    expect(find.text('10 units'), findsWidgets);

    // Page 2 starts mid floor 3: its heading says continued.
    await t.tap(find.byKey(const Key('pager-page-2')));
    await t.pumpAndSettle();
    expect(find.text('26–39 of 39 units'), findsOneWidget);
    expect(find.text('10 units · continued'), findsOneWidget);

    // Filter on vacant: four rows, back to page 1.
    await t.tap(find.text('Vacant 4'));
    await t.pumpAndSettle();
    expect(find.byType(PropertyUnitRow), findsNWidgets(4));

    await t.tap(find.byKey(const Key('back-to-buildings')));
    await t.pumpAndSettle();
    expect(find.byType(BuildingRow), findsNWidgets(3));
  });

  testWidgets('a unit code in the list search opens the building on that unit', (t) async {
    final (bs, us) = estate(3);
    await pump(t, PropertiesView(buildings: bs, units: us));
    await t.enterText(find.byKey(const Key('properties-search')), 'C2-305');
    await t.pumpAndSettle();
    expect(find.text('Unit C2-305 is here'), findsOneWidget);
    await t.tap(find.byKey(const Key('open-building-p2')));
    await t.pumpAndSettle();
    expect(find.byType(PropertyUnitRow), findsOneWidget);
    expect(find.byKey(const Key('unit-row-C2-305')), findsOneWidget);
  });

  testWidgets('fits a phone', (t) async {
    final (bs, us) = estate(3);
    await pump(t, PropertiesView(buildings: bs, units: us, initialBuilding: 'p0'), size: const Size(390, 1600));
    expect(t.takeException(), isNull);
    expect(find.byType(PropertyUnitRow), findsWidgets);
  });
}
