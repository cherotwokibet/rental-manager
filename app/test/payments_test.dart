import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/ledger_view.dart';
import 'package:rental_admin/models.dart';
import 'package:rental_admin/payments.dart';
import 'package:rental_admin/ui/theme.dart';

const units = [
  Unit(code: 'KS-7', propertyId: 'ks', propertyName: 'Kilima Shops', status: 'occupied', tenantName: 'Asha Demo', leaseId: 'KS-7-L1', landlordId: 'baraka'),
  Unit(code: 'KS-8', propertyId: 'ks', propertyName: 'Kilima Shops', status: 'occupied', tenantName: 'Brian Demo', leaseId: 'KS-8-L1', landlordId: 'baraka'),
  Unit(code: 'JF-1', propertyId: 'jf', propertyName: 'Jacaranda', status: 'occupied', tenantName: 'Chep Demo', leaseId: 'JF-1-L1', landlordId: 'other'),
];

Map<String, dynamic> payment([Map<String, dynamic> over = const {}]) => {
      'unitId': 'KS-7', 'landlordId': 'baraka', 'amountCents': 1200000, 'method': 'mpesa', 'mpesaReceipts': ['TLA0000001'],
      'paidAt': '2026-11-03T09:00:00.000Z', 'period': '2026-11', 'source': 'daraja', ...over,
    };

void main() {
  late List<(String, Map<String, dynamic>)> calls;
  late List<Object> answers;
  Future<Map<String, dynamic>> call(String name, Map<String, dynamic> data) async {
    calls.add((name, data));
    final a = answers.isEmpty ? <String, dynamic>{} : answers.removeAt(0);
    if (a is Exception) throw a;
    return a as Map<String, dynamic>;
  }

  Future<void> show(WidgetTester t, Widget dialog, {Size size = const Size(1200, 900)}) async {
    calls = [];
    await t.pumpWidget(const SizedBox()); // closes a pop-up left from an earlier show
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      theme: buildBrandTheme(),
      home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => showDialog(context: c, builder: (_) => dialog), child: const Text('go')))),
    ));
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
  }

  setUp(() => answers = []);

  bool enabled(WidgetTester t, String key) => t.widget<ButtonStyleButton>(find.byKey(Key(key))).enabled;
  PaymentDialog dialog(Map<String, dynamic> p, {bool admin = true}) =>
      PaymentDialog(agencyId: 'a', paymentId: 'TLA0000001', payment: p, isAdmin: admin, loadUnits: () async => units, call: call);

  testWidgets('a bank payment is sent with its reference, and says when it lands on a later statement', (t) async {
    answers = [{'paymentId': 'x', 'statementPeriod': '2099-01'}];
    await show(t, RecordPaymentDialog(agencyId: 'a', unitId: 'KS-7', tenantName: 'Asha Demo', owedCents: 1200000, call: call));
    expect(find.text('Asha Demo · owes KES 12,000'), findsOneWidget);
    expect(enabled(t, 'pay-save'), isFalse);
    await t.tap(find.text('Bank'));
    await t.enterText(find.byKey(const Key('pay-amount')), '12,000');
    await t.enterText(find.byKey(const Key('pay-reference')), 'FT-99');
    await t.pump();
    await t.tap(find.byKey(const Key('pay-save')));
    await t.pumpAndSettle();
    final (name, data) = calls.single;
    expect(name, 'recordManualPayment');
    expect((data['amountKes'], data['method'], data['reference'], data.containsKey('leaseId')), (12000, 'bank', 'FT-99', false));
    expect((data['requestId'] as String).length, 24);
    expect(find.textContaining('goes on the January 2099 statement'), findsOneWidget);
  });

  testWidgets('a likely repeat is asked about, and recorded only on a second yes', (t) async {
    answers = [FirebaseFunctionsException(code: 'already-exists', message: 'KES 500 for KS-7 on that day is already recorded', details: {'possibleDuplicate': true})];
    await show(t, RecordPaymentDialog(agencyId: 'a', unitId: 'KS-7', call: call), size: const Size(390, 800));
    await t.enterText(find.byKey(const Key('pay-amount')), '500');
    await t.pump();
    await t.tap(find.byKey(const Key('pay-save')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('pay-duplicate')), findsOneWidget);
    await t.tap(find.text('Record it anyway'));
    await t.pumpAndSettle();
    expect(calls.length, 2);
    expect(calls[1].$2['sureNotDuplicate'], true);
    expect(calls[1].$2['requestId'], calls[0].$2['requestId']);
  });

  testWidgets('an admin moves a payment: only units on the same paybill, and a reason', (t) async {
    await show(t, dialog(payment()));
    await t.tap(find.byKey(const Key('payment-move')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('payment-pick')));
    await t.pumpAndSettle();
    expect(find.text('Chep Demo'), findsNothing);
    await t.tap(find.text('Brian Demo'));
    await t.pumpAndSettle();
    expect(enabled(t, 'payment-save'), isFalse);
    await t.enterText(find.byKey(const Key('payment-reason')), 'typed KS-7 for KS-8');
    await t.pump();
    await t.tap(find.byKey(const Key('payment-save')));
    await t.pumpAndSettle();
    expect(calls.single.$1, 'moveTenantPayment');
    expect(calls.single.$2, {'agencyId': 'a', 'paymentId': 'TLA0000001', 'reason': 'typed KS-7 for KS-8', 'unitId': 'KS-8'});
    expect(find.textContaining('KES 12,000 moved from KS-7 to KS-8'), findsOneWidget);
  });

  testWidgets('who can change what', (t) async {
    await show(t, dialog(payment(), admin: false));
    expect(find.byKey(const Key('payment-move')), findsNothing);
    expect(find.textContaining('An office admin can move or reverse it'), findsOneWidget);
    await show(t, dialog(payment({'reversed': true, 'reversedAt': '2026-11-09T09:00:00Z', 'reversedReason': 'bounced'})));
    expect(find.byKey(const Key('payment-reverse')), findsNothing);
    expect(find.textContaining('bounced'), findsOneWidget);
    await show(t, dialog(payment({'source': 'deposit', 'method': 'deposit'})));
    expect(find.byKey(const Key('payment-reverse')), findsNothing);
  });

  testWidgets('move-out asks for the meter only where water is metered', (t) async {
    await show(t, const MoveOutDialog(unitId: 'KS-7', metered: false));
    expect(find.byKey(const Key('moveout-water')), findsNothing);
    await show(t, const MoveOutDialog(unitId: 'KS-7', metered: true));
    expect(find.text('Moved out, no reading'), findsOneWidget);
    await t.enterText(find.byKey(const Key('moveout-water')), '12x');
    await t.pump();
    expect(enabled(t, 'moveout-confirm'), isFalse);
  });

  testWidgets('payments on a statement open; a reversed one is struck out, its reversal is a plain line', (t) async {
    final opened = <String>[];
    LedgerLine l(String id, String type, int cents, {String? ref, String? reverses}) => LedgerLine(
        id: id, type: type, account: 'rent', period: '2026-11', effectiveAt: '2026-11-0${id}T09:00:00Z', amountCents: cents, ref: ref, reversesEntryId: reverses);
    final lines = [
      l('1', 'invoice', 1200000, ref: 'invoices/i'),
      l('2', 'payment', -1200000, ref: 'payments/OLD'),
      l('3', 'reversal', 1200000, reverses: '2'),
      l('4', 'payment', -1200000, ref: 'payments/NEW'),
    ];
    await t.pumpWidget(MaterialApp(theme: buildBrandTheme(), home: Scaffold(body: LedgerView(lines: lines, onPayment: opened.add))));
    expect(find.textContaining('Reversed'), findsOneWidget);
    await t.tap(find.byKey(const Key('payment-line-4')));
    expect(opened, ['NEW']);
    expect(find.byKey(const Key('payment-line-3')), findsNothing);
    await t.pumpWidget(MaterialApp(theme: buildBrandTheme(), home: Scaffold(body: LedgerView(lines: lines))));
    expect(find.byKey(const Key('payment-line-4')), findsNothing);
  });
}
