import 'dart:typed_data';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/ledger_view.dart';
import 'package:rental_admin/models.dart';
import 'package:rental_admin/payments.dart';
import 'package:rental_admin/ui/date_picker.dart';
import 'package:rental_admin/ui/theme.dart';
import 'package:rental_admin/water.dart';
import 'package:rental_admin/picked_file.dart';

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

  test('an M-Pesa message is read whichever phone it came from', () {
    expect(readMpesaMessage('TLA1B2C3D4 Confirmed. You have received Ksh12,000.00 from JANE DEMO 0712345678 on 3/12/26 at 4:05 PM New M-PESA balance is Ksh90,000.00.'),
        (code: 'TLA1B2C3D4', amount: 12000.0, day: '2026-12-03'));
    expect(readMpesaMessage('TLA1B2C3D5 Confirmed. Ksh1,500.50 sent to JOHN DEMO 0712345678 on 13/2/2026 at 9:00 AM. Transaction cost, Ksh23.00.'),
        (code: 'TLA1B2C3D5', amount: 1500.5, day: '2026-02-13'));
    expect(readMpesaMessage('call 0712345678 on 31/2/26'), (code: null, amount: null, day: null));
  });

  testWidgets('a pasted M-Pesa message fills the form and is sent with it', (t) async {
    final d = DateTime.now().subtract(const Duration(days: 2));
    final text = 'TLA1B2C3D4 Confirmed. You have received Ksh12,000.00 from JANE DEMO on ${d.day}/${d.month}/${d.year % 100} at 4:05 PM';
    await show(t, RecordPaymentDialog(agencyId: 'a', unitId: 'KS-7', call: call), size: const Size(390, 800));
    await t.tap(find.text('M-Pesa'));
    await t.pump();
    await t.enterText(find.byKey(const Key('pay-message')), text);
    await t.pump();
    await t.tap(find.byKey(const Key('pay-save')));
    await t.pumpAndSettle();
    final data = calls.single.$2;
    expect((data['amountKes'], data['reference'], data['paidOn'], data['mpesaMessage']), (12000, 'TLA1B2C3D4', isoDay(d), text));
  });

  testWidgets('a bank slip is checked, sent once even when saving is tried again, and named', (t) async {
    final picks = [PickedFile('slip.docx', Uint8List(3)), PickedFile('slip.pdf', Uint8List(3))];
    var sent = 0;
    answers = [FirebaseFunctionsException(code: 'already-exists', message: 'Like one', details: {'possibleDuplicate': true})];
    await show(t, RecordPaymentDialog(
        agencyId: 'a', unitId: 'KS-7', call: call,
        pick: ({String accept = ''}) async => picks.removeAt(0),
        upload: (agency, id, f) async => 'paymentProofs/$agency/me/${++sent}.pdf'));
    await t.tap(find.text('Bank'));
    await t.enterText(find.byKey(const Key('pay-amount')), '500');
    await t.pump();
    expect(find.text('Attach bank slip or receipt'), findsOneWidget);
    await t.tap(find.byKey(const Key('pay-attach')));
    await t.pumpAndSettle();
    expect(find.textContaining('Attach a PDF or a photo'), findsOneWidget);
    await t.tap(find.byKey(const Key('pay-attach')));
    await t.pumpAndSettle();
    expect(find.text('slip.pdf'), findsOneWidget);
    for (var i = 0; i < 2; i++) {
      await t.tap(find.byKey(const Key('pay-save')));
      await t.pumpAndSettle();
    }
    expect(sent, 1);
    expect(calls[1].$2['proofFiles'], [{'path': 'paymentProofs/a/me/1.pdf', 'name': 'slip.pdf'}]);
  });

  testWidgets('the message and files show on the payment', (t) async {
    await show(t, PaymentDialog(
        agencyId: 'a', paymentId: 'x', payment: payment({'proofId': 'q'}), isAdmin: false, loadUnits: () async => units, call: call,
        loadProof: () async => {'message': 'TLA0000001 Confirmed.', 'files': [{'path': 'p', 'name': 'slip.pdf'}]}));
    expect(find.text('TLA0000001 Confirmed.'), findsOneWidget);
    expect(find.text('slip.pdf'), findsOneWidget);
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

  testWidgets('move-out shows the units and the amount before it is saved', (t) async {
    await show(t, const MoveOutDialog(unitId: 'KS-7', metered: true, meter: MeterBefore(rateCents: 15000, last: 100, day: '2026-09-28')));
    await t.enterText(find.byKey(const Key('moveout-water')), '112');
    await t.pump();
    expect(find.textContaining('12 units used since the last number (100'), findsOneWidget);
    expect(find.textContaining('KES 1,800'), findsOneWidget);
    expect(enabled(t, 'moveout-confirm'), isTrue);
    await t.enterText(find.byKey(const Key('moveout-water')), '95');
    await t.pump();
    expect(enabled(t, 'moveout-confirm'), isFalse, reason: 'lower than the last number');
  });

  test('a move-in number says what was used while the unit was empty, and whose it is', () {
    const b = MeterBefore(rateCents: 15000, last: 112, day: '2026-10-10');
    expect(handoverLine(b, 115, leaving: false).text, allOf(contains('3 units used'), contains("The landlord's")));
    expect(handoverLine(b, 112, leaving: false).text, contains('Nothing used'));
    expect(handoverLine(b, 11500, leaving: false).warn, isTrue);
    expect(handoverLine(const MeterBefore(last: 100, outDue: true), 115, leaving: false).text, contains('nobody typed it when the last tenant left'));
  });

  testWidgets('a meter number far too high is asked about, and saved only when they say it is right', (t) async {
    final sent = <Map<String, dynamic>>[];
    Future<Map<String, dynamic>> call(String name, Map<String, dynamic> data) async {
      sent.add(data);
      if (data['sure'] == true) return {'billedCents': 100};
      throw FirebaseFunctionsException(message: '3,311 units since 28 November 2026 is a lot', code: 'failed-precondition', details: {'askSure': true});
    }

    late BuildContext context;
    await show(t, Builder(builder: (c) {
      context = c;
      return const SizedBox();
    }));
    var answer = callSure(context, 'recordMeterHandover', {'readingM3': 3670}, 'sure', call: call);
    await t.pumpAndSettle();
    expect(find.textContaining('3,311 units'), findsOneWidget);
    await t.tap(find.text('Change the number'));
    await t.pumpAndSettle();
    expect(await answer, isNull);
    expect(sent.length, 1);
    answer = callSure(context, 'recordMeterHandover', {'readingM3': 3670}, 'sure', call: call);
    await t.pumpAndSettle();
    await t.tap(find.text('It is right, save it'));
    await t.pumpAndSettle();
    expect(await answer, {'billedCents': 100});
    expect(sent.last, {'readingM3': 3670, 'sure': true});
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
