import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/ui/format.dart' show friendlyDay;
import 'package:rental_admin/models.dart';
import 'package:rental_admin/ui/theme.dart';
import 'package:rental_admin/units_board_view.dart' show foldAbove;
import 'package:rental_admin/vacancies_view.dart';

final now = DateTime(2026, 12, 17);

/// Per building: one empty 90 days, one empty 10 days, one on notice.
List<Vacancy> vacancies(int buildings) => [
      for (var b = 0; b < buildings; b++) ...[
        Vacancy(
            unit: Unit(code: 'B$b-1', propertyId: 'p$b', propertyName: 'Building $b', baseRentCents: 1000000 + b * 100000),
            vacantSince: '2026-09-18'),
        Vacancy(
            unit: Unit(code: 'B$b-2', propertyId: 'p$b', propertyName: 'Building $b', baseRentCents: 3000000),
            vacantSince: '2026-12-07'),
        Vacancy(
            unit: Unit(
                code: 'B$b-3',
                propertyId: 'p$b',
                propertyName: 'Building $b',
                status: 'notice',
                tenantName: 'Tenant $b',
                moveOutDate: '2026-12-${20 + b}',
                baseRentCents: 900000)),
      ],
    ];

Future<void> pump(WidgetTester t, List<Vacancy> v, {Size size = const Size(1400, 2400)}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(theme: buildBrandTheme(), home: Scaffold(body: VacanciesView(vacancies: v, now: now))));
}

double top(WidgetTester t, String text) => t.getTopLeft(find.text(text)).dy;

void main() {
  test('rent lost counts the days empty at the monthly rent', () {
    expect(daysVacant('2026-09-18', now), 90);
    expect(rentLostCents(1000000, 90), 3000000);
  });

  testWidgets('most rent lost comes first, across buildings', (t) async {
    await pump(t, vacancies(2));
    // B1-1 (KES 11,000 x 3 months) lost more than B0-1 (KES 10,000 x 3 months).
    expect(top(t, 'B1-1'), lessThanOrEqualTo(top(t, 'B0-1')));
    expect(top(t, 'B0-1'), lessThan(top(t, 'B0-3')));
    expect(find.text('Empty 90 days'), findsNWidgets(2));
  });

  testWidgets('dates are friendly, not YYYY-MM-DD', (t) async {
    await pump(t, vacancies(1));
    expect(find.text('Empty since 18 Sep'), findsOneWidget);
    expect(find.textContaining('Moves out ${friendlyDay('2026-12-20')}'), findsOneWidget); // "Yesterday" once that day comes
    expect(find.textContaining('2026-'), findsNothing);
  });

  testWidgets('a stat card filters to its units', (t) async {
    await pump(t, vacancies(2));
    await t.tap(find.text('Notice given').first);
    await t.pump();
    expect(find.text('B0-3'), findsOneWidget);
    expect(find.text('B0-1'), findsNothing);
  });

  testWidgets('by building, many buildings start folded and open on tap', (t) async {
    await pump(t, vacancies(foldAbove + 2));
    await t.tap(find.text('Most rent lost'));
    await t.pumpAndSettle();
    await t.tap(find.text('By building').last);
    await t.pumpAndSettle();
    expect(find.text('B0-1'), findsNothing);
    expect(find.text('Open all'), findsOneWidget);
    await t.tap(find.text('Building 0'));
    await t.pump();
    expect(find.text('B0-1'), findsOneWidget);
  });

  testWidgets('list view and search', (t) async {
    await pump(t, vacancies(3));
    await t.tap(find.byTooltip('List'));
    await t.pump();
    expect(find.text('RENT LOST'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'Tenant 2');
    await t.pump();
    expect(find.text('B2-3'), findsOneWidget);
    expect(find.text('B1-3'), findsNothing);
  });

  testWidgets('phone layout shows the totals and cards', (t) async {
    await pump(t, vacancies(3), size: const Size(390, 844));
    expect(t.takeException(), isNull);
    expect(find.text('Empty now'), findsWidgets);
    expect(find.text('Let unit'), findsWidgets);
  });
}
