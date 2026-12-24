import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'call_error.dart';
import 'email_check.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';

// Office screens come as their own download (see OfficeHome), so the tenant and caretaker app
// stays small and only fetches them when office staff sign in there.
import 'board.dart' deferred as office;
import 'demo_pass.dart';
import 'demo_sign_in.dart';
import 'caretaker.dart';
import 'tenant.dart';
import 'phone_sign_in.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// Local development runs against the Firebase emulators with a demo project.
/// Real projects pass their own options via --dart-define (see README).
const useEmulators = bool.fromEnvironment('USE_EMULATORS', defaultValue: true);
const agencyId = String.fromEnvironment('AGENCY_ID', defaultValue: 'demo');
/// Shows the Demo screen (mock M-Pesa, invoicing, reminders). Backend must also have DEMO_MODE=true.
const demoControls = bool.fromEnvironment('DEMO', defaultValue: useEmulators);

/// Which app this build is. The office and the tenant/caretaker app are built and hosted apart:
///   office: staff only (admin, accounts), on the agency's private office link; email sign-in only.
///   resident: tenants and caretakers together, on the public link; no office screens in the download.
///   tenant: tenants only, on their own link; caretaker: caretakers only, on theirs.
///   all: everything in one (local development, tests).
const appKind = String.fromEnvironment('APP_KIND', defaultValue: 'all');
const officeOnly = appKind == 'office';
const residentOnly = appKind == 'resident';
const tenantOnly = appKind == 'tenant';
const caretakerOnly = appKind == 'caretaker';
/// Any of the public apps: no office screens for office staff there.
const publicApp = residentOnly || tenantOnly || caretakerOnly;

/// The public apps' addresses, shown to anyone who opens the wrong one.
const residentSiteUrl = String.fromEnvironment('RESIDENT_SITE_URL');
const tenantSiteUrl = String.fromEnvironment('TENANT_SITE_URL', defaultValue: residentSiteUrl);
const caretakerSiteUrl = String.fromEnvironment('CARETAKER_SITE_URL', defaultValue: residentSiteUrl);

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
  } else if (demoControls) {
    // Mock-data demo: the test phone number signs in without Google's picture puzzle (real numbers get no SMS here anyway).
    await FirebaseAuth.instance.setSettings(appVerificationDisabledForTesting: true);
  }
  runApp(const RentalAdminApp());
}

class RentalAdminApp extends StatelessWidget {
  const RentalAdminApp({super.key});

  @override
  Widget build(BuildContext context) {
    // The Realtor Platform's design tokens and theme, ported in lib/ui/theme.dart.
    return MaterialApp(
      title: 'Rental manager',
      debugShowCheckedModeBanner: false,
      theme: buildBrandTheme(),
      home: const _Root(),
    );
  }
}

/// Signed out: the sign-in page (or, on the private demo site, only a pass's link opens).
/// A pass's link in the address opens it first.
class _Root extends StatefulWidget {
  const _Root();
  @override
  State<_Root> createState() => _RootState();
}

class _RootState extends State<_Root> {
  String? _passCode = passCodeInUrl();

  @override
  Widget build(BuildContext context) {
    if (_passCode case final code?) return PassOpenScreen(code: code, onOpened: () => setState(() => _passCode = null));
    return StreamBuilder<User?>(
      stream: FirebaseAuth.instance.idTokenChanges(),
      builder: (context, snap) {
        final user = snap.data;
        // Until the saved sign-in is restored, neither signed in nor out.
        if (snap.connectionState == ConnectionState.waiting) return const Scaffold(body: Center(child: CircularProgressIndicator()));
        if (user == null && onPassSite) {
          // Signed out on the demo site (the pass got more time, or ended): try this device's pass again.
          final code = PassDevice.code;
          return code == null ? const PrivateDemoPage() : PassOpenScreen(key: ValueKey('reopen-$code'), code: code, onOpened: () {});
        }
        if (user == null) return const SignInScreen();
        // A new key when a pass changes view or gets more time: read the new claims.
        return RoleHome(key: ValueKey('${user.uid}#${PassDevice.opens}'), user: user);
      },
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
        var home = _home(c, agency);
        // A tenant or caretaker app opened from the office's Demo controls: the way back.
        if (c['demoAsBy'] is String) home = DemoAsFrame(
            agencyId: agency,
            whose: c['role'] == 'caretaker'
                ? 'the caretaker app for ${c['demoAsName'] ?? 'their buildings'}'
                : '${c['demoAsName'] ?? 'this tenant'}\'s tenant app',
            child: home);
        return PassInfo.isPass(c) ? PassFrame(pass: PassInfo(c), child: home) : home;
      },
    );
  }

  Widget _home(Map<String, dynamic> c, String agency) {
    final staff = c['role'] == 'admin' || c['role'] == 'accounts';
    // Demo passes and "Sign in as" open tenant and caretaker screens inside the office, on purpose.
    final demo = c['demoAsBy'] is String || PassInfo.isPass(c);
    // Office staff (admin, accounts) may also use the office on the tenant and caretaker app's link,
    // as well as on the private office link. The tenant-only and caretaker-only apps still turn them away.
    final staffHere = residentOnly && staff && !PassInfo.isPass(c);
    if (publicApp && staff && !staffHere) return const WrongAppPage(WrongApp.staffOnPublicApp);
    if (officeOnly && !staff && !demo) return const WrongAppPage(WrongApp.residentOnOffice);
    if (tenantOnly && c['role'] == 'caretaker') return const WrongAppPage(WrongApp.caretakerOnTenantApp);
    if (caretakerOnly && c['role'] != 'caretaker') return const WrongAppPage(WrongApp.tenantOnCaretakerApp);
    return switch (c['role']) {
          // Never in the tenant-only or caretaker-only download (constants, so the office code is
          // left out there). On the tenant and caretaker app it is a separate part, fetched only
          // when office staff sign in.
          'admin' || 'accounts' when !publicApp || staffHere => OfficeHome(
              key: ValueKey('office-$agency'),
              agencyId: agency,
              passOwner: c['passOwner'] == true && !PassInfo.isPass(c),
              manageUsers: c['role'] == 'admin' && !PassInfo.isPass(c),
              isAdmin: c['role'] == 'admin'),
          'caretaker' when !tenantOnly && (c['propertyIds'] as List?)?.isNotEmpty == true =>
            CaretakerHome(agencyId: agency, propertyIds: (c['propertyIds'] as List).cast<String>()),
          'tenant' when !caretakerOnly && c['leaseId'] != null =>
            TenantHome(
                key: ValueKey(c['leaseId']),
                agencyId: agency,
                unitId: c['unitId'] as String,
                leaseId: c['leaseId'] as String,
                onSwitched: refresh),
          _ when widget.user.phoneNumber != null && !officeOnly && !caretakerOnly => LinkTenancy(onLinked: refresh),
          _ => Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: Panel(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        const Icon(Icons.lock_clock_outlined, size: 36),
                        const SizedBox(height: 12),
                        const Text('This account has no access yet. Ask the agency office to set it up.', textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        OutlinedButton(onPressed: FirebaseAuth.instance.signOut, child: const Text('Sign out')),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
        };
  }
}

/// The office (BoardScreen), loaded as a separate part of the download.
class OfficeHome extends StatefulWidget {
  final String agencyId;
  final bool passOwner, manageUsers, isAdmin;
  const OfficeHome({super.key, required this.agencyId, this.passOwner = false, this.manageUsers = false, this.isAdmin = false});
  @override
  State<OfficeHome> createState() => _OfficeHomeState();
}

class _OfficeHomeState extends State<OfficeHome> {
  late Future<void> _loaded = office.loadLibrary();

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
        future: _loaded,
        builder: (context, snap) {
          if (snap.hasError) {
            return Scaffold(
              body: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Text('The office screens did not load. Check your connection.'),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: () => setState(() => _loaded = office.loadLibrary()), child: const Text('Try again')),
                ]),
              ),
            );
          }
          if (snap.connectionState != ConnectionState.done) {
            return const Scaffold(body: Center(child: CircularProgressIndicator()));
          }
          return office.BoardScreen(
              agencyId: widget.agencyId,
              passOwner: widget.passOwner,
              manageUsers: widget.manageUsers,
              isAdmin: widget.isAdmin);
        },
      );
}

enum WrongApp { staffOnPublicApp, residentOnOffice, caretakerOnTenantApp, tenantOnCaretakerApp }

/// Someone opened another app's link: staff on a public app, a tenant or caretaker on the office link,
/// or a caretaker on the tenant app and the other way round.
class WrongAppPage extends StatelessWidget {
  final WrongApp which;
  const WrongAppPage(this.which, {super.key});

  static String _goTo(String who, String app, String url) =>
      url.isEmpty ? '$who use the $app. Ask the agency office for its link.' : '$who use the $app:\n$url';

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final (title, body) = switch (which) {
      WrongApp.staffOnPublicApp => (
          tenantOnly ? 'This is the tenant app' : caretakerOnly ? 'This is the caretaker app' : 'This is the tenant and caretaker app',
          'Office staff sign in on the agency\'s private office link, from your invite. Sign out here and open that link.',
        ),
      WrongApp.residentOnOffice => ('This link is for office staff', _goTo('Tenants and caretakers', 'tenant app', residentSiteUrl)),
      WrongApp.caretakerOnTenantApp => ('This is the tenant app', _goTo('Caretakers', 'caretaker app', caretakerSiteUrl)),
      WrongApp.tenantOnCaretakerApp => ('This is the caretaker app', _goTo('Tenants', 'tenant app', tenantSiteUrl)),
    };
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Panel(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.swap_horiz_rounded, size: 36),
                  const SizedBox(height: 12),
                  Text(title, key: const Key('wrong-app'), style: t.titleLarge, textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  SelectableText(body, textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  FilledButton(onPressed: FirebaseAuth.instance.signOut, child: const Text('Sign out')),
                ],
              ),
            ),
          ),
        ),
      ),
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
    if (!looksLikeEmail(_email.text)) return setState(() => _error = 'Enter your email address.');
    if (_password.text.isEmpty) return setState(() => _error = 'Enter your password. First time here? Tap "Set your password".');
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await FirebaseAuth.instance
          .signInWithEmailAndPassword(email: _email.text.trim(), password: _password.text);
    } on FirebaseAuthException catch (e) {
      final hint = suggestEmail(_email.text);
      setState(() => _error = signInErrorText(e.code, tenantApp: tenantOnly || residentOnly) + (hint == null ? '' : ' Did you mean $hint?'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_phoneMode) return PhoneSignIn(onBack: () => setState(() => _phoneMode = false));
    final theme = Theme.of(context);
    final t = theme.textTheme;
    final b = context.brand;
    final form = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 400),
      child: AutofillGroup(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(officeOnly ? 'Office sign-in' : tenantOnly ? 'Tenant sign-in' : caretakerOnly ? 'Caretaker sign-in' : 'Welcome back', style: t.headlineMedium),
          const SizedBox(height: 4),
          Text(
              officeOnly
                  ? 'For agency staff: units, rent, statements and repairs.'
                  : residentOnly
                      ? 'Caretakers with an email sign in here. Tenants: use your phone below.'
                      : tenantOnly
                          ? 'Use the email your agency office has for you. First time? Tap "Set your password". Or use your phone below.'
                          : caretakerOnly
                              ? 'Sign in with the email from your invite, or with your phone below.'
                              : 'Sign in to manage units, rent and repairs.',
              style: t.bodyLarge?.copyWith(color: b.textMuted)),
          const SizedBox(height: 28),
          TextField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
            decoration: const InputDecoration(
                hintText: tenantOnly || caretakerOnly || residentOnly ? 'e.g. jane.wanjiku@gmail.com' : 'you@agency.co.ke',
                prefixIcon: Icon(Icons.mail_outline, size: 20),
                labelText: 'Email'),
          ),
          TextField(
            controller: _password,
            obscureText: true,
            autofillHints: const [AutofillHints.password],
            decoration: const InputDecoration(prefixIcon: Icon(Icons.lock_outline, size: 20), labelText: 'Password'),
            onSubmitted: (_) => _signIn(),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              key: const Key('set-password'),
              onPressed: () => showDialog(context: context, builder: (_) => SetPasswordDialog(email: _email.text.trim())),
              child: const Text('First time? Set your password'),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 14),
            DecoratedBox(
              decoration: BoxDecoration(color: theme.colorScheme.errorContainer, borderRadius: BorderRadius.circular(b.radiusSm)),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(Icons.error_outline, size: 20, color: theme.colorScheme.onErrorContainer),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_error!, style: TextStyle(color: theme.colorScheme.onErrorContainer))),
                ]),
              ),
            ),
          ],
          const SizedBox(height: 22),
          SizedBox(
            height: 48,
            child: FilledButton(
              onPressed: _busy ? null : _signIn,
              child: _busy
                  ? SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: theme.colorScheme.onPrimary))
                  : const Text('Sign in'),
            ),
          ),
          // The office link has no phone sign-in: staff use email and password.
          if (!officeOnly) ...[
          const SizedBox(height: 20),
          Row(children: [
            const Expanded(child: Divider()),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Text('or', style: t.bodySmall)),
            const Expanded(child: Divider()),
          ]),
          const SizedBox(height: 20),
          SizedBox(
            height: 48,
            child: OutlinedButton.icon(
              icon: const Icon(Icons.phone_iphone, size: 20),
              label: Text(publicApp && !residentOnly ? 'Sign in with your phone' : 'Tenant or caretaker? Sign in with your phone'),
              onPressed: () => setState(() => _phoneMode = true),
            ),
          ),
          ],
          const SizedBox(height: 18),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(Icons.verified_user_outlined, size: 16, color: b.textMuted),
            const SizedBox(width: 6),
            Flexible(
                child: Text(
                    officeOnly
                        ? 'Agency office staff only'
                        : residentOnly
                            ? 'Tenants and caretakers'
                            : tenantOnly
                                ? 'Tenants'
                                : caretakerOnly
                                    ? 'Caretakers'
                                    : 'Agency staff, caretakers and tenants',
                    style: t.bodySmall)),
          ]),
        ]),
      ),
    );
    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      body: LayoutBuilder(builder: (context, box) {
        if (box.maxWidth >= 900) {
          return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Expanded(flex: 5, child: BrandPanel()),
            Expanded(flex: 6, child: Center(child: SingleChildScrollView(padding: const EdgeInsets.all(40), child: form))),
          ]);
        }
        return SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Row(children: [AppMark(size: 44)]),
                const SizedBox(height: 28),
                form,
              ]),
            ),
          ),
        );
      }),
    );
  }
}

/// The maroon panel beside the sign-in form on wide screens, as in the Realtor admin.
class BrandPanel extends StatelessWidget {
  const BrandPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final on = scheme.onPrimary;
    Widget point(IconData icon, String text) => Padding(
          padding: const EdgeInsets.only(top: 18),
          child: Row(children: [
            DecoratedBox(
              decoration: BoxDecoration(color: on.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(b.radiusSm)),
              child: Padding(padding: const EdgeInsets.all(8), child: Icon(icon, color: on, size: 22)),
            ),
            const SizedBox(width: 14),
            Expanded(child: Text(text, style: t.titleMedium?.copyWith(color: on))),
          ]),
        );
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [scheme.primary, Color.lerp(scheme.primary, Colors.black, 0.45)!],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(56, 48, 56, 40),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const AppMark(size: 48, onDark: true),
            const SizedBox(width: 14),
            Text('Rental manager', style: t.titleLarge?.copyWith(color: on)),
          ]),
          const Spacer(),
          Text('Every unit. Every balance.', style: t.displaySmall?.copyWith(color: on)),
          const SizedBox(height: 10),
          Text(
              residentOnly
                  ? 'Your rent, payments and repairs, or the buildings you look after.'
                  : tenantOnly
                      ? 'Your rent, payments and repairs in one place.'
                      : caretakerOnly
                          ? 'The units, repairs and water meters in the buildings you look after.'
                          : 'Rent, arrears, vacancies and landlord payouts for the buildings you manage.',
              style: t.titleMedium?.copyWith(color: on.withValues(alpha: 0.85), fontWeight: FontWeight.w400)),
          const SizedBox(height: 16),
          if (caretakerOnly) ...[
            point(Icons.apartment_outlined, 'Every unit in your buildings, who lives there and who owes'),
            point(Icons.build_outlined, 'Repairs to log, follow up and close'),
            point(Icons.water_drop_outlined, 'Water meter readings, even with weak signal'),
          ] else if (residentOnly || tenantOnly) ...[
            point(Icons.receipt_long_outlined, 'See what you owe and every payment'),
            point(Icons.phone_iphone, 'Pay rent by M-Pesa to your unit number'),
            point(Icons.build_outlined, 'Report repairs and follow them up'),
          ] else ...[
            point(Icons.grid_view_rounded, 'See who has paid and who owes, at a glance'),
            point(Icons.phone_iphone, 'M-Pesa payments matched to units automatically'),
            point(Icons.request_quote_outlined, 'Landlord statements ready at month end'),
          ],
          const Spacer(),
          Text('© ${DateTime.now().year} Rental manager', style: t.bodySmall?.copyWith(color: on.withValues(alpha: 0.7))),
        ]),
      ),
    );
  }
}

/// New users (added on the Users page) and anyone who forgot: Firebase emails a link to choose a password.
class SetPasswordDialog extends StatefulWidget {
  const SetPasswordDialog({super.key, this.email = ''});
  final String email;
  @override
  State<SetPasswordDialog> createState() => _SetPasswordDialogState();
}

class _SetPasswordDialogState extends State<SetPasswordDialog> {
  late final _email = TextEditingController(text: widget.email);
  bool _busy = false, _sent = false, _confirmed = false;
  String? _error, _suggestion;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final email = _email.text.trim().toLowerCase();
    if (!looksLikeEmail(email)) return setState(() => _error = 'Enter the email address the office has for you.');
    setState(() {
      _busy = true;
      _error = null;
      _suggestion = null;
    });
    try {
      // First ask whether the email is on file (a staff account, or the contact email on a
      // current tenancy; a tenant's email gets its account here), so a typo is caught
      // instead of a link going nowhere. The server limits how often one caller may ask.
      bool? found;
      try {
        final r = await FirebaseFunctions.instanceFor(region: 'africa-south1').httpsCallable('prepareTenantPassword').call({'email': email});
        found = (r.data as Map?)?['found'] as bool?;
      } on FirebaseFunctionsException catch (e) {
        if (e.code == 'resource-exhausted' || e.code == 'invalid-argument') return setState(() => _error = e.plain);
        // Any other failure: still try the reset email below.
      }
      if (found == false) {
        return setState(() {
          _error = 'We could not find $email. Check the spelling, or ask your agency office which email they have for you.'
              '${officeOnly ? '' : ' You can also sign in with your phone.'}';
          _suggestion = suggestEmail(email);
        });
      }
      await FirebaseAuth.instance.sendPasswordResetEmail(email: email);
      setState(() {
        _sent = true;
        _confirmed = found == true;
      });
    } on FirebaseAuthException catch (e) {
      setState(() => _error = e.code == 'too-many-requests' ? 'Too many tries. Wait a few minutes and try again.' : (e.message ?? e.code));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    if (_sent) {
      return AppDialog(
        title: const Text('Check your email'),
        content: SizedBox(
          width: 420,
          child: Text(
            _confirmed
                ? 'We have emailed a link to ${_email.text.trim().toLowerCase()} to choose your password. '
                    'It can take a minute; look in Spam too. Then come back here and sign in.'
                : 'If ${_email.text.trim()} has an account, we have emailed it a link to choose your password. '
                    'It can take a minute; look in Spam too. Then come back here and sign in.',
            style: t.bodyMedium,
          ),
        ),
        actions: [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
      );
    }
    return AppDialog(
      title: const Text('Set your password'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
              tenantOnly
                  ? 'Use the email your agency office has on your tenancy. We email you a link to choose a password; the same if you forgot it.'
                  : officeOnly || caretakerOnly
                      ? 'For people the office has added, and if you forgot your password. We email you a link to choose one.'
                      : 'Tenants: use the email the office has on your tenancy. Staff: the email you were added with. We email you a link to choose a password.',
              style: t.bodyMedium),
          TextField(
            key: const Key('set-password-email'),
            controller: _email,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(labelText: 'Email', prefixIcon: Icon(Icons.mail_outline, size: 20)),
            onChanged: (_) {
              if (_error != null) setState(() => _error = _suggestion = null);
            },
            onSubmitted: (_) => _send(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, key: const Key('set-password-error'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          if (_suggestion != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() {
                  _email.text = _suggestion!;
                  _error = _suggestion = null;
                }),
                child: Text('Did you mean $_suggestion?'),
              ),
            ),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const Key('set-password-send'), onPressed: _busy ? null : _send, child: const Text('Email me a link')),
      ],
    );
  }
}
