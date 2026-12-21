import 'dart:io';

import 'package:flutter/foundation.dart';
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

  testWidgets('a long dialog keeps its X; the scrollbar runs straight under it, beside the content', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    tester.view.physicalSize = const Size(1200, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => Scaffold(
          body: TextButton(
            onPressed: () => showDialog(
              context: c,
              builder: (_) => AppDialog(
                title: const Text('Long'),
                scrollable: true,
                content: Column(children: [for (var i = 0; i < 40; i++) SizedBox(height: 40, child: Text('Row $i'))]),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final x = tester.getRect(find.byKey(const Key('popup-close')));
    final dialog = tester.getRect(find.descendant(of: find.byType(Dialog), matching: find.byType(Material)).first);
    final lane = tester.getRect(find.byType(Scrollbar).first);
    final view = tester.getRect(find.byType(Column).last);
    expect(x.center.dx, dialog.right - 28, reason: 'X 28px in from the edge');
    expect(lane.right - PopupGeometry.thumbCentre, x.center.dx, reason: 'scrollbar thumb centred under the X');
    expect(view.right, lane.right - PopupGeometry.lane, reason: 'content stops before the scrollbar');
    await tester.drag(find.text('Row 3'), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('popup-close')), findsOneWidget, reason: 'the X does not scroll away');
    expect(tester.getRect(find.byKey(const Key('popup-close'))), x);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a short dialog keeps 24px on the right, like the left', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => Scaffold(
          body: TextButton(
            onPressed: () => showDialog(
              context: c,
              builder: (_) => const AppDialog(title: Text('Short'), scrollable: true, content: SizedBox(width: 300, child: Text('Inside'))),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final dialog = tester.getRect(find.descendant(of: find.byType(Dialog), matching: find.byType(Material)).first);
    final content = tester.getRect(find.byWidgetPredicate((w) => w is SizedBox && w.width == 300));
    expect(dialog.right - content.right, 24);
    expect(content.left - dialog.left, 24);
    debugDefaultTargetPlatformOverride = null;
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
