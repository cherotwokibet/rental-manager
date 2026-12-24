import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/call_error.dart';

void main() {
  FirebaseFunctionsException e(String? m) => FirebaseFunctionsException(code: 'invalid-argument', message: m ?? '');

  test('people read the sentence, not the HTTP status the web plugin adds', () {
    expect(e('TLN1AB2CD3 is already recorded on SC-101 [400]').plain, 'TLN1AB2CD3 is already recorded on SC-101');
    expect(e('The meter was already at 50').plain, 'The meter was already at 50');
    expect(e('').plain, 'invalid-argument');
    expect(e('').plainOr('Could not save'), 'Could not save');
  });
}
