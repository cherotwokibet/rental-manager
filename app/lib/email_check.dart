/// Helpers for typed emails on the sign-in screens. Pure, so they are tested without Firebase.
library;

final _emailRe = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$');

bool looksLikeEmail(String s) => _emailRe.hasMatch(s.trim());

/// Common mistypes of the email providers people in Kenya use most.
const _domainFixes = {
  'gmial.com': 'gmail.com', 'gmal.com': 'gmail.com', 'gmai.com': 'gmail.com', 'gamil.com': 'gmail.com',
  'gnail.com': 'gmail.com', 'gmail.co': 'gmail.com', 'gmail.cm': 'gmail.com', 'gmail.con': 'gmail.com',
  'gmaill.com': 'gmail.com', 'gmail.om': 'gmail.com', 'gmeil.com': 'gmail.com', 'gimail.com': 'gmail.com',
  'yaho.com': 'yahoo.com', 'yahooo.com': 'yahoo.com', 'yahoo.co': 'yahoo.com', 'yhoo.com': 'yahoo.com',
  'hotmial.com': 'hotmail.com', 'hotmal.com': 'hotmail.com', 'hotmail.co': 'hotmail.com', 'hotmai.com': 'hotmail.com',
  'outlok.com': 'outlook.com', 'outlook.co': 'outlook.com', 'outloo.com': 'outlook.com',
  'icloud.co': 'icloud.com', 'iclod.com': 'icloud.com',
};

/// "Did you mean ...?" for a mistyped provider (gmial.com -> gmail.com); null if none.
String? suggestEmail(String typed) {
  final e = typed.trim().toLowerCase();
  final at = e.lastIndexOf('@');
  if (at < 1) return null;
  final fix = _domainFixes[e.substring(at + 1)];
  return fix == null ? null : '${e.substring(0, at)}@$fix';
}

/// Plain words for a failed email sign-in (Firebase's own messages are technical).
String signInErrorText(String code, {required bool tenantApp}) => switch (code) {
      'missing-password' => 'Enter your password.',
      'invalid-email' => 'That does not look like an email address.',
      'invalid-credential' || 'wrong-password' || 'user-not-found' || 'INVALID_LOGIN_CREDENTIALS' =>
        tenantApp
            ? 'That email and password do not match. First time here? Tap "Set your password" to get a link by email.'
            : 'That email and password do not match. Forgot it? Tap "Set your password".',
      'user-disabled' => 'This account has been turned off. Ask the agency office.',
      'too-many-requests' => 'Too many tries. Wait a few minutes and try again.',
      'network-request-failed' => 'No connection. Check your internet and try again.',
      _ => 'Could not sign in ($code). Try again.',
    };
