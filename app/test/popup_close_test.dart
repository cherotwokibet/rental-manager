import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/ui/widgets.dart';

void main() {
  Future<void> openAndClose(WidgetTester tester, Future<void> Function(BuildContext) open) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (c) => Scaffold(body: TextButton(onPressed: () => open(c), child: const Text('open')))),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Inside'), findsOneWidget);
    expect(find.byKey(const Key('popup-close')), findsOneWidget);
    await tester.tap(find.byKey(const Key('popup-close')));
    await tester.pumpAndSettle();
    expect(find.text('Inside'), findsNothing);
  }

  testWidgets('a dialog closes from its X', (tester) async {
    await openAndClose(tester, (c) => showDialog(context: c, builder: (_) => const AppDialog(title: Text('Title'), content: Text('Inside'))));
  });

  testWidgets('a dialog without a title still has an X', (tester) async {
    await openAndClose(tester, (c) => showDialog(context: c, builder: (_) => const AppDialog(content: Text('Inside'))));
  });

  testWidgets('a bottom sheet closes from its X', (tester) async {
    await openAndClose(tester, (c) => showAppSheet(c, builder: (_) => const Text('Inside')));
  });

  test('every pop-up goes through AppDialog or showAppSheet, so each has an X', () {
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      if (f.path.endsWith('ui/widgets.dart')) continue;
      final src = f.readAsStringSync();
      if (RegExp(r'\bAlertDialog\(').hasMatch(src)) offenders.add('${f.path}: AlertDialog (use AppDialog)');
      if (RegExp(r'\bshowModalBottomSheet\b').hasMatch(src)) offenders.add('${f.path}: showModalBottomSheet (use showAppSheet)');
    }
    expect(offenders, isEmpty);
  });
}
