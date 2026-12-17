import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/models.dart';
import 'package:rental_admin/ui/theme.dart';
import 'package:rental_admin/units_board_view.dart';

List<Unit> units(int buildings) => [
      for (var b = 0; b < buildings; b++)
        for (var i = 1; i <= 3; i++)
          Unit(
            code: 'B$b-$i',
            propertyId: 'p$b',
            propertyName: 'Building $b',
            status: 'occupied',
            tenantName: 'Tenant $b$i',
            balance: Balance(i == 3 ? 500000 + b * 100 : 0, 0, 0, i == 3 ? '2026-09' : null),
          ),
    ];

Future<void> pump(WidgetTester t, List<Unit> u) async {
  t.view.physicalSize = const Size(1400, 2400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
      theme: buildBrandTheme(),
      home: Scaffold(body: UnitsBoardView(units: u, onOpen: (_) {}, now: DateTime(2026, 12, 17)))));
}

void main() {
  testWidgets('a few buildings open with their units showing', (t) async {
    await pump(t, units(2));
    expect(find.text('B0-1'), findsOneWidget);
    expect(find.text('Fold all'), findsOneWidget);
  });

  testWidgets('many buildings start folded and open on tap', (t) async {
    await pump(t, units(foldAbove + 2));
    expect(find.text('B0-1'), findsNothing);
    expect(find.text('Open all'), findsOneWidget);
    await t.tap(find.text('Building 0'));
    await t.pump();
    expect(find.text('B0-1'), findsOneWidget);
  });

  testWidgets('a search shows matching units even when folded', (t) async {
    await pump(t, units(foldAbove + 2));
    await t.enterText(find.byType(TextField), 'Tenant 72');
    await t.pump();
    expect(find.text('B7-2'), findsOneWidget);
    expect(find.text('B0-1'), findsNothing);
  });
}
