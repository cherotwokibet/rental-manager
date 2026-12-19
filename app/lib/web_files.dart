// Choosing a file from the computer or phone, and saving a text file, in the browser.
import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

class PickedFile {
  PickedFile(this.name, this.bytes);
  final String name;
  final Uint8List bytes;
}

/// Opens the browser's file chooser; null if nothing was chosen.
Future<PickedFile?> pickFile({String accept = '.xlsx,.csv'}) async {
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..accept = accept;
  final done = Completer<PickedFile?>();
  input.onchange = ((web.Event _) async {
    final f = input.files?.item(0);
    if (f == null) return done.complete(null);
    final buf = await f.arrayBuffer().toDart;
    done.complete(PickedFile(f.name, buf.toDart.asUint8List()));
  }).toJS;
  // Closing the chooser without a file: some browsers fire "cancel".
  input.oncancel = ((web.Event _) => done.isCompleted ? null : done.complete(null)).toJS;
  input.click();
  return done.future;
}

/// Saves text as a file in the browser's downloads.
void downloadText(String fileName, String text, {String type = 'text/csv'}) {
  final bytes = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(text)]); // BOM: Excel reads UTF-8
  final blob = web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: '$type;charset=utf-8'));
  final url = web.URL.createObjectURL(blob);
  web.HTMLAnchorElement()
    ..href = url
    ..download = fileName
    ..click();
  Timer(const Duration(seconds: 5), () => web.URL.revokeObjectURL(url));
}

/// Saves bytes (a PDF) as a file in the browser's downloads. On phones the
/// browser offers to open it.
void downloadBytes(String fileName, Uint8List bytes, {String type = 'application/pdf'}) {
  final blob = web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: type));
  final url = web.URL.createObjectURL(blob);
  web.HTMLAnchorElement()
    ..href = url
    ..download = fileName
    ..click();
  Timer(const Duration(seconds: 30), () => web.URL.revokeObjectURL(url));
}
