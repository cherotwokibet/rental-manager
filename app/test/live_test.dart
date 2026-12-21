import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/ui/live.dart';

/// Acts like Firestore's web stream: the current value goes only to the first listener.
class _Source {
  var opened = 0;
  final _c = StreamController<int>.broadcast();
  int value = 1;
  Stream<int> open() {
    opened++;
    return Stream<int>.multi((m) {
      m.add(value);
      final s = _c.stream.listen(m.add);
      m.onCancel = s.cancel;
    });
  }
  void change(int v) {
    value = v;
    _c.add(v);
  }
}

void main() {
  test('a second listener gets the latest value at once', () async {
    final src = _Source();
    final live = sharedLive(src.open);
    final a = <int>[], b = <int>[];
    final sa = live.listen(a.add);
    await pumpEventQueue();
    final sb = live.listen(b.add); // the moved StreamBuilder, before the old one stops
    await sa.cancel();
    await pumpEventQueue();
    expect(a, [1]);
    expect(b, [1]);
    src.change(2);
    await pumpEventQueue();
    expect(b, [1, 2]);
    expect(src.opened, 1);
    await sb.cancel();
  });

  test('after everyone leaves, the next listener opens a fresh query', () async {
    final src = _Source();
    final live = sharedLive(src.open);
    final s1 = live.listen((_) {});
    await pumpEventQueue();
    await s1.cancel();
    src.value = 5;
    final c = <int>[];
    final s2 = live.listen(c.add);
    await pumpEventQueue();
    expect(c, [5]);
    expect(src.opened, 2);
    await s2.cancel();
  });
}
