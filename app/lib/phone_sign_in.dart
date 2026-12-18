import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'main.dart' show caretakerOnly, demoControls, residentOnly, tenantOnly, useEmulators;
import 'ui/widgets.dart';

import 'statements.dart' show functions;

/// 0712 345 678 / 712345678 / +254 712… -> +254712345678; null if not a Kenyan mobile.
String? toE164(String input) {
  final d = input.replaceAll(RegExp(r'\D'), '');
  if (d.length == 12 && RegExp(r'^254[17]').hasMatch(d)) return '+$d';
  if (d.length == 10 && RegExp(r'^0[17]').hasMatch(d)) return '+254${d.substring(1)}';
  if (d.length == 9 && RegExp(r'^[17]').hasMatch(d)) return '+254$d';
  return null;
}

/// Tenants (and caretakers added by phone) sign in with the phone number the agency has for them: an SMS code, no password.
class PhoneSignIn extends StatefulWidget {
  /// Back to the email form; null where there is none (the tenant app outside the demo).
  final VoidCallback? onBack;
  const PhoneSignIn({super.key, this.onBack});
  @override
  State<PhoneSignIn> createState() => _PhoneSignInState();
}

/// The hosted demo (mock data): its sample numbers get no SMS code.
const _demoSite = demoControls && !useEmulators;
const _demoHint = 'This is the demo: sample numbers get no SMS code. Sign in to the office by email, '
    'then open Demo controls and pick "Sign in as" any tenant or caretaker.'
    '${residentOnly ? ' Or sign in here with tenant@demo.test or caretaker@demo.test.' : tenantOnly ? ' Or sign in here with tenant@demo.test.' : caretakerOnly ? ' Or sign in here with caretaker@demo.test.' : ''}';

class _PhoneSignInState extends State<PhoneSignIn> {
  final _phone = TextEditingController();
  final _code = TextEditingController();
  ConfirmationResult? _pending;
  bool _busy = false;
  String? _error;

  Future<void> _run(Future<void> Function() f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f();
    } on FirebaseAuthException catch (e) {
      setState(() => _error = switch (e.code) {
            'invalid-verification-code' => 'That code is not right. Check the SMS and try again.',
            'too-many-requests' => 'Too many tries. Wait a few minutes and try again.',
            // Demo builds skip Google's picture check, which only Firebase test numbers pass: demo numbers get no SMS.
            _ when _demoSite => _demoHint,
            _ => e.message ?? e.code,
          });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _send() => _run(() async {
        final e164 = toE164(_phone.text);
        if (e164 == null) {
          setState(() => _error = 'Enter a Safaricom or Airtel number like 0712 345 678');
          return;
        }
        final r = await FirebaseAuth.instance.signInWithPhoneNumber(e164);
        setState(() => _pending = r);
      });

  Future<void> _confirm() => _run(() async {
        await _pending!.confirm(_code.text.trim());
        // Signed in: the app moves on to linking the tenancy (LinkTenancy).
      });

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Align(alignment: Alignment.centerLeft, child: AppMark(size: 40)),
                const SizedBox(height: 20),
                Text('Sign in with your phone', style: t.headlineSmall),
                const SizedBox(height: 4),
                Text(
                    tenantOnly
                        ? 'Use the phone number on your lease. We send you a code by SMS; no password needed.'
                        : 'Tenants and caretakers: use the number the agency has for you. We send you a code by SMS.',
                    style: t.bodyMedium),
                if (_demoSite) ...[
                  const SizedBox(height: 8),
                  Text('Demo: to see any tenant\'s or caretaker\'s app, sign in to the office and use Demo controls, "Sign in as".',
                      style: t.bodySmall),
                ],
                const SizedBox(height: 20),
                if (_pending == null)
                  TextField(
                    controller: _phone,
                    keyboardType: TextInputType.phone,
                    autofocus: true,
                    decoration: const InputDecoration(labelText: 'Phone number', hintText: '0712 345 678'),
                    onSubmitted: (_) => _send(),
                  )
                else
                  TextField(
                    controller: _code,
                    keyboardType: TextInputType.number,
                    autofocus: true,
                    decoration: InputDecoration(labelText: 'Code from the SMS', helperText: 'Sent to ${_phone.text.trim()}'),
                    onSubmitted: (_) => _confirm(),
                  ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
                const SizedBox(height: 20),
                FilledButton(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  onPressed: _busy ? null : (_pending == null ? _send : _confirm),
                  child: Text(_pending == null ? 'Send code' : 'Sign in'),
                ),
                if (_pending != null || widget.onBack != null)
                  TextButton(
                    onPressed: _busy ? null : (_pending == null ? widget.onBack : () => setState(() => _pending = null)),
                    child: Text(_pending == null ? (tenantOnly ? 'Demo: sign in with email' : 'Back to email sign-in') : 'Use a different number'),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// A phone-verified account with no access yet: find the tenant's current lease.
class LinkTenancy extends StatefulWidget {
  final VoidCallback onLinked;
  const LinkTenancy({super.key, required this.onLinked});
  @override
  State<LinkTenancy> createState() => _LinkTenancyState();
}

class _LinkTenancyState extends State<LinkTenancy> {
  String? _error;
  List<Map<String, dynamic>>? _choices;

  @override
  void initState() {
    super.initState();
    _link();
  }

  Future<void> _link([String? leaseId]) async {
    setState(() => _error = null);
    try {
      final r = await functions.httpsCallable('linkMyTenancy').call({if (leaseId != null) 'leaseId': leaseId});
      if (r.data['status'] == 'linked') {
        widget.onLinked();
      } else {
        setState(() => _choices = (r.data['choices'] as List).map((c) => (c as Map).cast<String, dynamic>()).toList());
      }
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.message ?? e.code);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (_error != null) ...[
                Text(_error!, style: t.bodyLarge),
                const SizedBox(height: 16),
                TextButton(onPressed: FirebaseAuth.instance.signOut, child: const Text('Sign out')),
              ] else if (_choices != null) ...[
                Text('Which home?', style: t.headlineSmall),
                const SizedBox(height: 12),
                for (final c in _choices!)
                  Card(
                    child: ListTile(
                      title: Text(c['unitId']),
                      subtitle: Text(c['agencyName'] ?? ''),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _link(c['leaseId']),
                    ),
                  ),
              ] else ...[
                const Center(child: CircularProgressIndicator()),
                const SizedBox(height: 16),
                Text('Finding your home…', textAlign: TextAlign.center, style: t.bodyMedium),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}
