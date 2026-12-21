import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/charges_editor.dart';
import 'package:rental_admin/ui/theme.dart';

void main() {
  Future<ChargesController> pump(WidgetTester tester, {Object? stored, ChargeType? made}) async {
    final c = ChargesController.from(stored);
    await tester.pumpWidget(MaterialApp(
      theme: buildBrandTheme(),
      home: Scaffold(
        body: SingleChildScrollView(
          child: ChargesList(
            types: [...builtInChargeTypes, const ChargeType('security', 'Security')],
            controller: c,
            onNewType: () async => made,
          ),
        ),
      ),
    ));
    return c;
  }

  testWidgets('add charges from the agency types, type amounts, remove one', (tester) async {
    final c = await pump(tester);
    expect(find.byKey(const Key('charge-add-service')), findsOneWidget);
    await tester.tap(find.byKey(const Key('charge-add-security')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('charge-security')), '1,500');
    await tester.tap(find.byKey(const Key('charge-add-garbage')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('charge-garbage')), '300');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('charge-add-security')), findsNothing, reason: 'a type is offered once');
    expect(find.text('KES 1,800 a month'), findsOneWidget);
    expect(c.toPayload(), [
      {'kind': 'security', 'name': 'Security', 'amountKes': 1500},
      {'kind': 'garbage', 'name': 'Garbage collection', 'amountKes': 300},
    ]);
    await tester.tap(find.byKey(const Key('charge-remove-security')));
    await tester.pumpAndSettle();
    expect(c.toPayload().map((e) => e['kind']), ['garbage']);
    expect(find.byKey(const Key('charge-add-security')), findsOneWidget);
  });

  testWidgets('a new charge type is added to the list', (tester) async {
    final c = await pump(tester, made: const ChargeType('parking', 'Parking'));
    await tester.tap(find.byKey(const Key('charge-new-type')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('charge-parking')), findsOneWidget);
    expect(c.lines.single.name, 'Parking');
  });

  testWidgets('stored charges load with their amounts', (tester) async {
    await pump(tester, stored: [
      {'kind': 'service', 'amountCents': 150000},
      {'kind': 'internet', 'name': 'Internet', 'amountCents': 200050},
    ]);
    expect(find.text('Service charge a month'), findsOneWidget);
    expect(find.text('2000.50'), findsOneWidget);
    expect(find.text('Internet a month'), findsOneWidget);
  });
}
