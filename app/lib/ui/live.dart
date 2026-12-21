import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

/// A live stream that widgets can listen to again and again, and from several places at once.
///
/// A screen keeps one Firestore stream in a field and hands it to StreamBuilders below.
/// When the layout changes (phone <-> laptop width, a rotated tablet) those StreamBuilders
/// move in the tree: the new one listens before the old one stops. Firestore's own stream
/// then sends nothing new to the second listener, and the screen shows its spinner for ever.
///
/// This stream gives every new listener the latest value at once, keeps one Firestore
/// listener while anyone listens, and opens a fresh one ([open]) after everyone has left.
Stream<T> sharedLive<T>(Stream<T> Function() open) {
  StreamSubscription<T>? upstream;
  final listeners = <MultiStreamController<T>>{};
  T? last;
  var hasLast = false;
  Object? lastError;
  StackTrace? lastStack;

  void start() {
    upstream = open().listen(
      (v) {
        last = v;
        hasLast = true;
        lastError = null;
        for (final l in [...listeners]) {
          l.addSync(v);
        }
      },
      onError: (Object e, StackTrace s) {
        lastError = e;
        lastStack = s;
        for (final l in [...listeners]) {
          l.addErrorSync(e, s);
        }
      },
    );
  }

  return Stream<T>.multi((c) {
    listeners.add(c);
    if (hasLast) {
      c.add(last as T);
    } else if (lastError != null) {
      c.addError(lastError!, lastStack);
    }
    if (upstream == null) start();
    c.onCancel = () {
      listeners.remove(c);
      if (listeners.isEmpty) {
        upstream?.cancel();
        upstream = null;
        hasLast = false;
        lastError = null;
      }
    };
  }, isBroadcast: true);
}

extension LiveQuery<T> on Query<T> {
  /// [snapshots] that survive a StreamBuilder moving in the tree; see [sharedLive].
  Stream<QuerySnapshot<T>> liveSnapshots() => sharedLive(snapshots);
}

extension LiveDoc<T> on DocumentReference<T> {
  /// [snapshots] that survive a StreamBuilder moving in the tree; see [sharedLive].
  Stream<DocumentSnapshot<T>> liveSnapshots() => sharedLive(snapshots);
}
