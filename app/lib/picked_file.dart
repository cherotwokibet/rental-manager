// A file chosen from the computer or phone. Apart from web_files.dart so tests, which do not run
// in a browser, can use screens that let you choose one.
import 'dart:typed_data';

class PickedFile {
  PickedFile(this.name, this.bytes);
  final String name;
  final Uint8List bytes;
}

/// Stands in for the browser's chooser where there is no browser (see payments.dart's import).
Future<PickedFile?> pickFile({String accept = ''}) async => null;

/// Stands in for the browser's downloads (see statements.dart's import).
void downloadBytes(String fileName, Uint8List bytes, {String type = 'application/pdf'}) {}
