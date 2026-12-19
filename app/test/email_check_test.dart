import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/email_check.dart';

void main() {
  test('suggests the provider for common mistypes', () {
    expect(suggestEmail('kibet@gmial.com'), 'kibet@gmail.com');
    expect(suggestEmail(' Jane@Yaho.com '), 'jane@yahoo.com');
    expect(suggestEmail('kibet@gmail.com'), isNull);
    expect(suggestEmail('kibet@agency.co.ke'), isNull);
    expect(suggestEmail('nonsense'), isNull);
  });

  test('checks the shape of an email', () {
    expect(looksLikeEmail('a@b.co'), isTrue);
    expect(looksLikeEmail('a@b'), isFalse);
    expect(looksLikeEmail('a b@c.com'), isFalse);
  });

  test('sign-in errors are in plain words', () {
    expect(signInErrorText('missing-password', tenantApp: true), 'Enter your password.');
    expect(signInErrorText('invalid-credential', tenantApp: true), contains('Set your password'));
    expect(signInErrorText('weird', tenantApp: false), contains('weird'));
  });
}
