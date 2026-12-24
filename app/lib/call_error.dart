import 'package:firebase_core/firebase_core.dart';

/// The sentence a function answered with, for people to read. On the web the Firebase plugin adds
/// the HTTP status to it ("... is already recorded on SC-101 [400]"); this takes it off.
String withoutStatus(String message) => message.replaceFirst(RegExp(r'\s*\[\d{3}\]\s*$'), '');

extension PlainMessage on FirebaseException {
  /// The server's sentence, or the error code when it gave none.
  String get plain => plainOr(code);
  String plainOr(String other) => message == null || message!.trim().isEmpty ? other : withoutStatus(message!);
}
