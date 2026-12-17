import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/demo_people_view.dart';
import 'package:rental_admin/ledger_view.dart';
import 'package:rental_admin/models.dart';
import 'package:rental_admin/ui/theme.dart';

List<Unit> people(int buildings, int perBuilding) => [
      for (var b = 0; b < buildings; b++)
        for (var i = 1; i <= perBuilding; i++)
          Unit(
            code: 'B$b-$i',
            propertyId: 'p$b',
            propertyName: 'Building $b',
            status: i == perBuilding ? 'vacant' : 'occupied',
            tenantName: i == perBuilding ? null : 'Tenant $b-$i',
            leaseId: i == perBuilding ? null : 'L$b-$i',
            balance: Balance(i.isEven ? 120000 : (i == 3 ? -50000 : 0), 0, 0, i.isEven ? '2026-11' : null),
          ),
    ];

Future<void> pump(WidgetTester t, Widget w) async {
  t.view.physicalSize = const Size(1400, 2400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(theme: buildBrandTheme(), home: Scaffold(body: SingleChildScrollView(child: w))));
}

LedgerLine line(String period, String type, String account, int kes, {String day = '05'}) =>
    LedgerLine(type: type, account: account, period: period, effectiveAt: '$period-${day}T09:00:00Z', amountCents: kes * 100);

void main() {
  group('matchTenants', () {
    final u = [
      ...people(2, 12),
      const Unit(code: 'KS-60', propertyId: 'k', propertyName: 'Kilima', leaseId: 'x60', tenantName: 'Sixty'),
      const Unit(code: 'KS-6', propertyId: 'k', propertyName: 'Kilima', leaseId: 'x6', tenantName: 'Six'),
    ];
    test('skips units with no tenant', () => expect(matchTenants(u).length, 2 * 11 + 2));
    test('an exact unit code comes first', () => expect(matchTenants(u, query: 'ks-6').first.code, 'KS-6'));
    test('every word must match', () => expect(matchTenants(u, query: 'building 39 tenant').every((x) => x.propertyId == 'p39'), isTrue));
    test('one building, and owing only', () {
      final r = matchTenants(u, propertyId: 'p0', filter: DemoTenantFilter.arrears);
      expect(r, isNotEmpty);
      expect(r.every((x) => x.propertyId == 'p0' && x.balance.totalCents > 0), isTrue);
    });
    test('codes sort as numbers', () {
      final r = matchTenants(u, propertyId: 'p0').map((x) => x.code).toList();
      expect(r.indexOf('B0-2') < r.indexOf('B0-10'), isTrue);
    });
  });

  testWidgets('many tenants: only the first few rows, and no list inside the page', (t) async {
    await pump(t, DemoPeopleView(units: people(40, 30), onOpen: (_, {required as, leaseId, propertyIds}) {}));
    expect(find.byType(ListView), findsNothing);
    expect(find.text('1–$demoPeopleShown of 1,160 tenants'), findsOneWidget);
    // 40 buildings: one search field for the caretaker, not 40 rows.
    expect(find.textContaining('Caretaker of Building'), findsNothing);
    expect(find.byKey(const Key('demo-caretaker-building')), findsOneWidget);
  });

  testWidgets('searching narrows the tenants', (t) async {
    await pump(t, DemoPeopleView(units: people(40, 30), onOpen: (_, {required as, leaseId, propertyIds}) {}));
    await t.enterText(find.byKey(const Key('demo-tenant-search')), 'B7-12');
    await t.pump();
    expect(find.text('Tenant 7-12'), findsOneWidget);
    expect(find.byKey(const Key('demo-tenant-pager')), findsNothing);
  });

  testWidgets('tenants page through, and a new search starts at page 1', (t) async {
    await pump(t, DemoPeopleView(units: people(40, 30), onOpen: (_, {required as, leaseId, propertyIds}) {}));
    await t.tap(find.byKey(const Key('pager-next')));
    await t.pump();
    expect(find.text('11–20 of 1,160 tenants'), findsOneWidget);
    await t.enterText(find.byKey(const Key('demo-tenant-search')), 'Building 3');
    await t.pump();
    expect(find.textContaining('1–10 of'), findsOneWidget);
  });

  testWidgets('a few buildings: a caretaker row each, and Open opens that tenant', (t) async {
    String? opened;
    await pump(t, DemoPeopleView(units: people(3, 4), onOpen: (k, {required as, leaseId, propertyIds}) => opened = leaseId));
    expect(find.text('Caretaker of Building 1'), findsOneWidget);
    await t.tap(find.byKey(const Key('demo-as-tenant-L0-2')));
    expect(opened, 'L0-2');
  });

  group('ledger', () {
    final lines = [
      line('2026-11', 'invoice', 'rent', 12000, day: '01'),
      line('2026-11', 'payment', 'rent', -3000, day: '10'),
      line('2026-12', 'invoice', 'rent', 12000, day: '01'),
      line('2026-12', 'invoice', 'penalty', 1200, day: '06'),
    ];
    test('months newest first, each with its closing balance', () {
      final m = ledgerMonths(lines);
      expect(m.map((x) => x.period), ['2026-12', '2026-11']);
      expect(m.first.closingCents, 2220000);
      expect(m.last.closingCents, 900000);
      expect(m.last.paidCents, 300000);
    });
    test('lines read as words', () {
      expect(ledgerLineTitle(lines[3]), 'Late fee');
      expect(ledgerLineTitle(lines[0]), 'Rent invoice');
      expect(ledgerLineTitle(lines[1]), 'Payment · Rent');
    });
    testWidgets('a long tenancy shows the latest months and folds the rest', (t) async {
      final long = [
        for (var m = 1; m <= 24; m++) line('${2025 + (m - 1) ~/ 12}-${(((m - 1) % 12) + 1).toString().padLeft(2, '0')}', 'invoice', 'rent', 10000),
      ];
      await pump(t, LedgerView(lines: long));
      expect(find.text('December 2026'), findsOneWidget);
      expect(find.text('January 2025'), findsNothing);
      await t.tap(find.byKey(const Key('ledger-show-all')));
      await t.pump();
      expect(find.text('January 2025'), findsOneWidget);
    });
  });
}
