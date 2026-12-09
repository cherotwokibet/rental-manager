import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';

import 'board.dart';
import 'caretaker.dart';
import 'tenant.dart';
import 'phone_sign_in.dart';

/// Local development runs against the Firebase emulators with a demo project.
/// Real projects pass their own options via --dart-define (see README).
const useEmulators = bool.fromEnvironment('USE_EMULATORS', defaultValue: true);
const agencyId = String.fromEnvironment('AGENCY_ID', defaultValue: 'demo');
/// Shows the Demo screen (mock M-Pesa, invoicing, reminders). Backend must also have DEMO_MODE=true.
const demoControls = bool.fromEnvironment('DEMO', defaultValue: useEmulators);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(
    options: const FirebaseOptions(
      apiKey: String.fromEnvironment('FIREBASE_API_KEY', defaultValue: 'demo-key'),
      appId: String.fromEnvironment('FIREBASE_APP_ID', defaultValue: '1:000000000000:web:0000000000'),
      messagingSenderId: String.fromEnvironment('FIREBASE_SENDER_ID', defaultValue: '000000000000'),
      projectId: String.fromEnvironment('FIREBASE_PROJECT_ID', defaultValue: 'demo-rental-manager'),
      storageBucket: String.fromEnvironment('FIREBASE_STORAGE_BUCKET', defaultValue: 'demo-rental-manager.appspot.com'),
    ),
  );
  // Cache data on the device so caretakers can work with weak signal (readings queue offline).
  FirebaseFirestore.instance.settings = const Settings(persistenceEnabled: true);
  if (useEmulators) {
    const host = String.fromEnvironment('EMULATOR_HOST', defaultValue: 'localhost');
    FirebaseFirestore.instance.useFirestoreEmulator(host, 8080);
    await FirebaseAuth.instance.useAuthEmulator(host, 9099);
    // The Auth emulator prints SMS codes in its log instead of sending them; no reCAPTCHA needed.
    await FirebaseAuth.instance.setSettings(appVerificationDisabledForTesting: true);
    FirebaseFunctions.instanceFor(region: 'africa-south1').useFunctionsEmulator(host, 5001);
    await FirebaseStorage.instance.useStorageEmulator(host, 9199);
  }
  runApp(const RentalAdminApp());
}

class RentalAdminApp extends StatelessWidget {
  const RentalAdminApp({super.key});

  @override
  Widget build(BuildContext context) {
    // GUESS: neutral theme until the Realtor Platform's packages/ui tokens are wired in.
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF1F5C4A));
    return MaterialApp(
      title: 'Rental manager',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorScheme: scheme, useMaterial3: true, visualDensity: VisualDensity.compact),
      home: StreamBuilder<User?>(
        stream: FirebaseAuth.instance.idTokenChanges(),
        builder: (context, snap) => snap.data == null ? const SignInScreen() : RoleHome(user: snap.data!),
      ),
    );
  }
}

/// One app, three homes: office staff get the board, caretakers and tenants their phone screens.
class RoleHome extends StatefulWidget {
  final User user;
  const RoleHome({super.key, required this.user});
  @override
  State<RoleHome> createState() => _RoleHomeState();
}

class _RoleHomeState extends State<RoleHome> {
  late Future<IdTokenResult> _token = widget.user.getIdTokenResult();

  /// After the account gets new claims (tenant linked), read a fresh token.
  void refresh() => setState(() => _token = widget.user.getIdTokenResult(true));

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<IdTokenResult>(
      future: _token,
      builder: (context, snap) {
        if (!snap.hasData) return const Scaffold(body: Center(child: CircularProgressIndicator()));
        final c = snap.data!.claims ?? {};
        final agency = (c['agencyId'] as String?) ?? agencyId;
        return switch (c['role']) {
          'admin' || 'accounts' => BoardScreen(agencyId: agency),
          'caretaker' when (c['propertyIds'] as List?)?.isNotEmpty == true =>
            CaretakerHome(agencyId: agency, propertyIds: (c['propertyIds'] as List).cast<String>()),
          'tenant' when c['leaseId'] != null =>
            TenantHome(agencyId: agency, unitId: c['unitId'] as String, leaseId: c['leaseId'] as String),
          _ when widget.user.phoneNumber != null => LinkTenancy(onLinked: refresh),
          _ => Scaffold(
              body: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Text('This account has no access yet. Ask the agency office to set it up.'),
                  TextButton(onPressed: FirebaseAuth.instance.signOut, child: const Text('Sign out')),
                ]),
              ),
            ),
        };
      },
    );
  }
}

class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key});
  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  final _email = TextEditingController(text: useEmulators ? 'admin@$agencyId.test' : '');
  final _password = TextEditingController(text: useEmulators ? 'pilot-dev-only' : '');
  String? _error;
  bool _busy = false;
  bool _phoneMode = false;

  Future<void> _signIn() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await FirebaseAuth.instance
          .signInWithEmailAndPassword(email: _email.text.trim(), password: _password.text);
    } on FirebaseAuthException catch (e) {
      setState(() => _error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_phoneMode) return PhoneSignIn(onBack: () => setState(() => _phoneMode = false));
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('Rental manager', style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 4),
                Text('Sign in: agency staff, caretakers and tenants', style: Theme.of(context).textTheme.bodyMedium),
                const SizedBox(height: 20),
                TextField(controller: _email, decoration: const InputDecoration(labelText: 'Email')),
                TextField(
                    controller: _password,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: 'Password'),
                    onSubmitted: (_) => _signIn()),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
                const SizedBox(height: 20),
                FilledButton(onPressed: _busy ? null : _signIn, child: const Text('Sign in')),
                const SizedBox(height: 8),
                TextButton.icon(
                  icon: const Icon(Icons.phone_android),
                  label: const Text('Tenant? Sign in with your phone number'),
                  onPressed: () => setState(() => _phoneMode = true),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
