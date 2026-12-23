import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/models.dart';
import 'package:rental_admin/tenancy_terms.dart';
import 'package:rental_admin/ui/date_picker.dart';
import 'package:rental_admin/ui/theme.dart';

void main() {
  late List<(String, Map<String, dynamic>)> calls;
  late List<Object> answers;
  Future<Map<String, dynamic>> call(String name, Map<String, dynamic> data) async {
    calls.add((name, data));
    final a = answers.isEmpty ? <String, dynamic>{'told': true} : answers.removeAt(0);
    if (a is Exception) throw a;
    return a as Map<String, dynamic>;
  }

  Future<void> show(WidgetTester t, Map<String, dynamic> lease, {bool renew = false, Size size = const Size(1200, 900)}) async {
    calls = [];
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      theme: buildBrandTheme(),
      home: Scaffold(
        body: Builder(
          builder: (c) => TextButton(
            onPressed: () => showDialog(
              context: c,
              builder: (_) => TenancyTermsDialog(
                  agencyId: 'a', leaseId: 'KS-7-L1', unitId: 'KS-7', use: 'residential', renew: renew, call: call,
                  lease: {'tenantName': 'Asha Demo', 'rentCents': 1200000, 'startDate': '2026-01-01', ...lease}),
            ),
            child: const Text('go'),
          ),
        ),
      ),
    ));
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
  }

  setUp(() => answers = []);

  test('the first month offered gives enough notice, and waits for the lease to end', () {
    final d = DateTime(2026, 12, 23);
    expect(suggestedRentMonth(d, 'land_act'), '2027-02');
    expect(suggestedRentMonth(d, 'business_premises'), '2027-03');
    expect(suggestedRentMonth(d, 'land_act', leaseEnd: '2027-05-31'), '2027-06');
    expect(suggestedRentMonth(d, 'land_act', leaseEnd: '2026-10-31'), '2027-02');
  });

  test('a month shows its own rent', () {
    final lease = {'rentCents': 1200000, 'rentSteps': [{'from': '2027-03', 'rentCents': 1300000, 'wasCents': 1200000}]};
    expect([rentFor(lease, '2027-02'), rentFor(lease, '2027-03'), rentFor({'rentCents': 5}, '2027-03')], [1200000, 1300000, 5]);
  });

  testWidgets('short notice is asked about, and saved only once settled', (t) async {
    answers = [FirebaseFunctionsException(code: 'failed-precondition', message: 'January gives less than 30 days.', details: {'needsAgreement': true})];
    await show(t, {}, size: const Size(390, 800));
    expect(find.text('Asha Demo · KES 12,000 a month · month to month'), findsOneWidget);
    await t.enterText(find.byKey(const Key('terms-rent')), '13,000');
    await t.pump();
    await t.tap(find.byKey(const Key('terms-save')));
    await t.pumpAndSettle();
    expect(find.textContaining('less than 30 days'), findsOneWidget);
    await t.tap(find.text('It is settled: save'));
    await t.pumpAndSettle();
    expect(calls.map((c) => c.$2['agreed']), [null, true]);
    expect((calls[1].$1, calls[1].$2['rentKes'], calls[1].$2.containsKey('renew')), ('changeTenancyTerms', 13000, false));
  });

  testWidgets('a renewal goes a year on from the end, without touching the rent', (t) async {
    await show(t, {'endDate': '2027-02-28'}, renew: true);
    await t.tap(find.byKey(const Key('terms-save')));
    await t.pumpAndSettle();
    final d = calls.single.$2;
    expect((d['renew'], d['endDate'], d.containsKey('rentKes')), (true, '2028-02-29', false));
    expect(find.textContaining('KS-7 renewed to ${formatDay(DateTime(2028, 2, 29))}'), findsOneWidget);
  });

  testWidgets('a change that is waiting shows, and can be cancelled', (t) async {
    await show(t, {'nextRentFrom': '2099-03', 'rentSteps': [{'from': '2099-03', 'rentCents': 1300000, 'wasCents': 1200000}]});
    expect(find.text('KES 13,000 from March 2099 is waiting to start.'), findsOneWidget);
    await t.tap(find.byKey(const Key('terms-cancel-change')));
    await t.pumpAndSettle();
    expect(calls.single.$1, 'cancelTenantRentChange');
  });
}
