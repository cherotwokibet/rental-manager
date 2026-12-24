import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/caretaker_view.dart';
import 'package:rental_admin/models.dart';
import 'package:rental_admin/ui/theme.dart';
import 'package:rental_admin/ui/widgets.dart';
import 'package:rental_admin/users_view.dart';

Unit unit(String code, {String status = 'occupied', String? floor, int owed = 0}) => Unit(
  code: code,
  propertyId: 'p',
  propertyName: 'P',
  status: status,
  floor: floor,
  tenantName: status == 'occupied' ? 'Tenant $code' : null,
  balance: Balance(owed, 0, 0, owed > 0 ? '2026-11' : null),
);

/// 4 floors of 30 units; every 10th empty, every 7th owing.
List<Unit> tower() => [
  for (var f = 1; f <= 4; f++)
    for (var k = 1; k <= 30; k++)
      unit('T$f${k.toString().padLeft(2, '0')}', floor: 'Floor $f', status: k % 10 == 0 ? 'vacant' : 'occupied', owed: k % 7 == 0 ? 500000 : 0),
];

Future<void> pump(WidgetTester t, Widget w, {Size size = const Size(1300, 2600)}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(theme: buildBrandTheme(), home: Scaffold(body: w)));
}

void main() {
  test('a building sums up what the caretaker has to do', () {
    final units = tower();
    final b = CaretakerBuilding.of(id: 'p', name: 'Tower', units: units, readThisMonth: {'T101', 'T102'}, openRepairs: 3);
    expect(b.units, 120);
    expect(b.empty, 12);
    expect(b.let, 108);
    expect(b.metersDue, 108);
    expect(b.metersLeft, 106);
    expect(b.toDo, 109);
    expect(b.owing, 16);
  });

  test('buildings list: search, filter, sort with unloaded ones last', () {
    final all = [
      const CaretakerBuilding(id: 'a', name: 'Acacia', loaded: true, metersDue: 10, metersRead: 10, openRepairs: 0),
      const CaretakerBuilding(id: 'b', name: 'Baobab', loaded: true, metersDue: 10, metersRead: 2, openRepairs: 1, owing: 2, owedCents: 900),
      const CaretakerBuilding(id: 'c', name: 'Cedar'),
    ];
    expect(caretakerBuildingsToShow(all, query: 'ced').map((b) => b.id), ['c']);
    expect(caretakerBuildingsToShow(all, filter: CaretakerBuildingFilter.meters).map((b) => b.id), ['b']);
    expect(caretakerBuildingsToShow(all, sort: CaretakerSort.toDo).map((b) => b.id), ['b', 'a', 'c']);
    expect(caretakerBuildingsToShow(all, sort: CaretakerSort.owing).first.id, 'b');
  });

  test('floors in order, no floor last', () {
    final us = [unit('B2', floor: '2'), unit('A1', floor: 'Ground floor'), unit('X')];
    expect(unitFloors(us), ['Ground floor', 'Floor 2', '']);
    expect(byFloorThenCode([unit('B10', floor: '1'), unit('B2', floor: '1')]).map((u) => u.code), ['B2', 'B10']);
  });

  testWidgets('120 units come a page at a time, grouped by floor, with floor chips', (t) async {
    await pump(t, CaretakerUnitsView(buildingId: 'p', units: tower(), onOpen: (_) {}));
    expect(find.text('All floors'), findsOneWidget);
    expect(find.text('Floor 1'), findsWidgets);
    expect(find.text('T101'), findsOneWidget);
    expect(find.text('T201'), findsNothing); // page 2
    expect(find.textContaining('of 120'), findsWidgets);
    await t.tap(find.widgetWithText(FilterChip, 'Floor 3'));
    await t.pump();
    expect(find.text('T301'), findsOneWidget);
    expect(find.text('T101'), findsNothing);
    await t.enterText(find.byKey(const Key('caretaker-unit-search')), 'T314');
    await t.pump();
    expect(find.widgetWithText(CodeBadge, 'T314'), findsOneWidget);
    expect(find.text('T301'), findsNothing);
  });

  testWidgets('meters: unread first, a floor at a time, Start walks the floor', (t) async {
    final rows = [
      for (final u in tower().where((u) => u.occupied)) MeterRow(unit: u, last: 10, now: u.code == 'T201' ? 12 : null, status: u.code == 'T201' ? 'ok' : null),
    ];
    List<MeterRow>? walked;
    await pump(t, CaretakerMetersView(buildingId: 'p', rows: rows, period: '2026-12', rateLine: '', onRead: (todo) => walked = todo));
    expect(find.text('1 / 108'), findsOneWidget);
    await t.tap(find.widgetWithText(FilterChip, 'Floor 2 · 26'));
    await t.pump();
    await t.tap(find.byKey(const Key('meters-start')));
    expect(walked!.first.unit.code, 'T202');
    expect(walked!.length, 26);
    expect(walked!.every((r) => r.unit.floor == 'Floor 2'), isTrue);
  });

  testWidgets('a change of tenant asks the caretaker for the meter, from its day on', (t) async {
    const units = [
      Unit(code: 'A1', propertyId: 'p', propertyName: 'P', meterDue: {'out': {'leaseId': 'A1-L1', 'day': '2026-12-10'}}),
      Unit(code: 'A2', propertyId: 'p', propertyName: 'P', status: 'occupied', tenantName: 'Jane', meterDue: {'in': {'leaseId': 'A2-L2', 'day': '2026-12-30'}}),
    ];
    expect(MeterDue.of(units, '2026-12-24').map((d) => d.leaseId), ['A1-L1']);
    final dues = MeterDue.of(units, '2026-12-30');
    expect(dues.length, 2);
    expect(CaretakerBuilding.of(id: 'p', name: 'P', units: [units.first], readThisMonth: {}, openRepairs: 0).metersLeft, DateTime.now().isBefore(DateTime(2026, 12, 10)) ? 0 : 1);
    MeterDue? read;
    await pump(t, CaretakerMetersView(buildingId: 'p', rows: const [], period: '2026-12', rateLine: '', onRead: (_) {}, dues: dues, onReadDue: (d) => read = d));
    await t.tap(find.byKey(const Key('due-A2-in')));
    expect(read!.kind, 'in');
  });

  testWidgets('searching a unit already read does not say every unit is read', (t) async {
    final rows = [
      for (final u in tower().where((u) => u.occupied)) MeterRow(unit: u, last: 10, now: u.code == 'T201' ? 12 : null, status: u.code == 'T201' ? 'ok' : null),
    ];
    await pump(t, CaretakerMetersView(buildingId: 'p', rows: rows, period: '2026-12', rateLine: '', onRead: (_) {}));
    await t.enterText(find.byType(TextField).first, 'T201');
    await t.pump();
    expect(find.text('All read'), findsNothing);
    expect(find.text('No units match'), findsOneWidget);
  });

  testWidgets('buildings page loads the rows on screen and pages them', (t) async {
    final shown = <String>{};
    final all = [for (var i = 0; i < 60; i++) CaretakerBuilding(id: 'b$i', name: 'Building ${i.toString().padLeft(2, '0')}')];
    await pump(t, CaretakerBuildingsView(buildings: all, onOpen: (_) {}, onShown: shown.add, onNeedAll: () {}));
    expect(find.text('Building 00'), findsOneWidget);
    expect(find.text('Building 59'), findsNothing);
    expect(shown.length, lessThan(60));
    expect(shown, contains('b0'));
  });

  test('picked buildings must fit in the sign-in token', () {
    expect(buildingIdsFit(['a', 'b']), isTrue);
    expect(buildingIdsFit([for (var i = 0; i < 20; i++) 'landlord-number-$i-court']), isTrue);
    expect(buildingIdsFit([for (var i = 0; i < 60; i++) 'landlord-number-$i-court']), isFalse);
    expect(buildingsLine(['A']), 'A');
    expect(buildingsLine(['A', 'B', 'C', 'D']), 'A, B, C and D');
    expect(buildingsLine(['A', 'B', 'C', 'D', 'E', 'F']), 'A, B, C and 3 more');
    expect(buildingsLine(['All buildings']), 'All buildings');
  });

  testWidgets('a caretaker field: chips for few buildings, a picker for many, All buildings', (t) async {
    var sel = <String>{};
    final many = [for (var i = 0; i < 40; i++) BuildingOption(id: 'b$i', name: 'Court $i', landlord: 'Owner ${i % 4}')];
    await pump(
      t,
      StatefulBuilder(
        builder: (context, set) => CaretakerBuildingsField(options: many, selected: sel, onChanged: (v) => set(() => sel = v)),
      ),
    );
    expect(find.byType(FilterChip), findsNothing);
    await t.tap(find.byKey(const Key('choose-buildings')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('buildings-search')), 'Owner 1');
    await t.pump();
    await t.tap(find.byKey(const Key('select-shown')));
    await t.pump();
    await t.tap(find.byKey(const Key('buildings-done')));
    await t.pumpAndSettle();
    expect(sel.length, 10);
    expect(find.text('10 of 40 chosen'), findsOneWidget);
    await t.tap(find.byKey(const Key('buildings-all')));
    await t.pump();
    expect(sel, {allBuildingsId});
  });
}
