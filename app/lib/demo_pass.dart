// Personal demo passes: a link per prospect (/demo/<code>), one device, an end
// time, and its own copy of the sample data. The server side is
// functions/src/demoPass.ts; this file is what the prospect and the owner see.
import 'dart:async';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:web/web.dart' as web;

import 'statements.dart' show functions;
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// The private demo site's host (set by scripts/deploy-demo.sh). There, only a
/// pass's link lets anyone in: no sign-in form.
const passSiteHost = String.fromEnvironment('PASS_SITE_HOST');

/// The pass code in the address, if it is a pass's link (/demo/<code>).
String? passCodeInUrl() {
  final s = Uri.base.pathSegments;
  if (s.length >= 2 &&
      s[0] == 'demo' &&
      RegExp(r'^[A-Za-z0-9]{8,32}$').hasMatch(s[1]))
    return s[1];
  return null;
}

bool get onPassSite => passSiteHost.isNotEmpty && Uri.base.host == passSiteHost;

/// This device and the pass it opened, kept in the browser.
class PassDevice {
  static const _deviceKey = 'rm_demo_device', _codeKey = 'rm_demo_code';

  static String get id {
    final s = web.window.localStorage;
    var d = s.getItem(_deviceKey);
    if (d == null || d.length < 16) {
      const abc =
          'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
      final r = Random.secure();
      d = List.generate(32, (_) => abc[r.nextInt(abc.length)]).join();
      s.setItem(_deviceKey, d);
    }
    return d;
  }

  /// Counts sign-ins made here with a pass, so the app re-reads the claims after each.
  static int opens = 0;

  static String? get code => web.window.localStorage.getItem(_codeKey);
  static set code(String? c) => c == null
      ? web.window.localStorage.removeItem(_codeKey)
      : web.window.localStorage.setItem(_codeKey, c);

  /// Opens the pass on this device in a view (office, tenant, caretaker) and signs in with it.
  static Future<void> open(String code, {String view = 'office'}) async {
    final r = await functions.httpsCallable('openDemoPass').call({
      'code': code,
      'device': id,
      'view': view,
    });
    PassDevice.code = code;
    opens++;
    await FirebaseAuth.instance.signInWithCustomToken(
      (r.data as Map)['token'] as String,
    );
  }

  /// The address bar back to the site's root, so a reload does not open the link again.
  static void tidyAddress() => web.window.history.replaceState(null, '', '/');
}

/// Who and until when, from a pass's sign-in.
class PassInfo {
  PassInfo(Map<String, dynamic> claims)
    : code = claims['demoPass'] as String,
      name = (claims['demoName'] as String?) ?? '',
      until = DateTime.fromMillisecondsSinceEpoch(
        (claims['demoUntil'] as num).toInt(),
      ),
      role = claims['role'] as String? ?? 'admin';
  final String code, name, role;
  final DateTime until;
  static bool isPass(Map<String, dynamic> claims) =>
      claims['demoUntil'] is num && claims['demoPass'] is String;
  bool get ended => DateTime.now().isAfter(until);
  String get view => role == 'admin' ? 'office' : role;
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];
String shortWhen(DateTime d) {
  final l = d.toLocal();
  return '${l.day} ${_months[l.month - 1]} ${l.year}, ${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
}

String _message(Object e) => switch (e) {
  // The plugin adds the HTTP status ("[400]") to the server's sentence; people need only the sentence.
  FirebaseFunctionsException(:final message?) => message.replaceFirst(RegExp(r'\s*\[\d+\]$'), ''),
  FirebaseAuthException(:final message?) => message,
  _ => 'Something went wrong. Check your connection and try again.',
};

/// A pass's link opened: sign this device in, then the app.
class PassOpenScreen extends StatefulWidget {
  const PassOpenScreen({super.key, required this.code, required this.onOpened});
  final String code;
  final VoidCallback onOpened;
  @override
  State<PassOpenScreen> createState() => _PassOpenScreenState();
}

class _PassOpenScreenState extends State<PassOpenScreen> {
  String? _error;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    try {
      if (FirebaseAuth.instance.currentUser != null) await FirebaseAuth.instance.signOut();
      await PassDevice.open(widget.code);
      PassDevice.tidyAddress();
      widget.onOpened();
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    }
  }

  @override
  Widget build(BuildContext context) => _Centered(
    child: _error == null
        ? const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text('Opening your demo…'),
            ],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'This demo did not open',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              Text(
                _error!,
                key: const Key('demo-link-error'),
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ],
          ),
  );
}

/// The private demo site without a pass on this device.
class PrivateDemoPage extends StatelessWidget {
  const PrivateDemoPage({super.key});
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return _Centered(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AppMark(size: 48),
          const SizedBox(height: 24),
          Text('This is a private demo', style: t.headlineSmall),
          const SizedBox(height: 8),
          Text(
            'It opens with your personal demo link, on one device. Ask the person who sent you here for yours.',
            style: t.bodyLarge,
          ),
        ],
      ),
    );
  }
}

/// A pass that has ended (or was ended early).
class PassEndedPage extends StatelessWidget {
  const PassEndedPage({super.key, required this.message});
  final String message;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return _Centered(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.hourglass_bottom, size: 40),
          const SizedBox(height: 16),
          Text('Your demo has ended', style: t.headlineSmall),
          const SizedBox(height: 8),
          Text(message, style: t.bodyLarge),
          const SizedBox(height: 20),
          if (!onPassSite)
            OutlinedButton(
              onPressed: FirebaseAuth.instance.signOut,
              child: const Text('Back to sign-in'),
            ),
        ],
      ),
    );
  }
}

class _Centered extends StatelessWidget {
  const _Centered({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: child,
        ),
      ),
    ),
  );
}

/// A pass's home: the band (whose demo, when it ends, which app) over the
/// role's own screens. When the pass's time is up it tries the link once
/// more on this device (it may have been given more time), else says it ended.
class PassFrame extends StatefulWidget {
  const PassFrame({super.key, required this.pass, required this.child});
  final PassInfo pass;
  final Widget child;
  @override
  State<PassFrame> createState() => _PassFrameState();
}

class _PassFrameState extends State<PassFrame> {
  Timer? _timer;
  String? _ended, _busy;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _doc;

  @override
  void initState() {
    super.initState();
    _watch();
    // The pass itself: ended or moved by the owner shows at once; more time is picked up at once.
    _doc = FirebaseFirestore.instance.doc('demoPasses/${widget.pass.code}').snapshots().listen((d) {
      final p = d.data();
      if (p == null || !mounted) return;
      final until = (p['until'] as Timestamp?)?.toDate();
      if (p['endedAt'] != null) {
        setState(() => _ended = 'This demo was ended. Ask for a new link if you would like more time.');
      } else if (p['device'] != null && p['device'] != PassDevice.id) {
        setState(() => _ended = 'This demo link was moved to another phone or computer.');
      } else if (until != null && until.isAfter(widget.pass.until.add(const Duration(minutes: 1))) && _busy == null) {
        _reopen();
      }
    }, onError: (_) {});
  }

  @override
  void didUpdateWidget(PassFrame old) {
    super.didUpdateWidget(old);
    if (old.pass.until != widget.pass.until) _watch();
  }

  void _watch() {
    _timer?.cancel();
    final left = widget.pass.until.difference(DateTime.now());
    if (left.isNegative) {
      _reopen();
    } else {
      _timer = Timer(left + const Duration(seconds: 1), _reopen);
    }
  }

  /// Opens the pass again in [view]: a fresh sign-in with the pass's current end time.
  Future<void> _reopen([String? view]) async {
    setState(() => _busy = view ?? 'refresh');
    try {
      await PassDevice.open(widget.pass.code, view: view ?? widget.pass.view);
    } catch (e) {
      if (mounted && view == null) setState(() => _ended = _message(e));
      if (mounted && view != null)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(_message(e))));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  void dispose() {
    _doc?.cancel();
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_ended != null) return PassEndedPage(message: _ended!);
    if (widget.pass.ended)
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final scheme = Theme.of(context).colorScheme;
    final b = context.brand;
    final t = Theme.of(context).textTheme;
    final phone = MediaQuery.sizeOf(context).width < 600;
    Widget viewButton(String view, String label, IconData icon) {
      final current = widget.pass.view == view;
      return Padding(
        padding: const EdgeInsets.only(left: 6),
        child: current
            ? DecoratedBox(
                key: Key('pass-view-$view'),
                decoration: BoxDecoration(color: b.accent, borderRadius: BorderRadius.circular(999)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(icon, size: 16, color: b.onAccent),
                    const SizedBox(width: 6),
                    Text(label, style: t.labelLarge?.copyWith(color: b.onAccent, fontWeight: FontWeight.w700)),
                  ]),
                ),
              )
            : TextButton.icon(
                key: Key('pass-view-$view'),
                style: TextButton.styleFrom(
                  foregroundColor: scheme.onPrimary,
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: _busy != null ? null : () => _reopen(view),
                icon: _busy == view
                    ? SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: scheme.onPrimary,
                        ),
                      )
                    : Icon(icon, size: 16),
                label: Text(label),
              ),
      );
    }

    final who = widget.pass.name.isEmpty
        ? 'Your demo'
        : 'Demo for ${widget.pass.name}';
    final band = Material(
      key: const Key('demo-band'),
      color: scheme.primary,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: phone ? 8 : 16,
            vertical: 4,
          ),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: 2,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                child: Text(
                  '$who · sample data · ends ${shortWhen(widget.pass.until)}',
                  style: t.bodySmall?.copyWith(
                    color: scheme.onPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  viewButton(
                    'office',
                    phone ? 'Office' : 'Agency office',
                    Icons.space_dashboard_outlined,
                  ),
                  viewButton(
                    'tenant',
                    phone ? 'Tenant' : 'Tenant app',
                    Icons.phone_iphone,
                  ),
                  viewButton(
                    'caretaker',
                    phone ? 'Caretaker' : 'Caretaker app',
                    Icons.handyman_outlined,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        band,
        // The role's screens keep their own app bars; the band already took the top inset.
        Expanded(
          child: MediaQuery.removePadding(
            context: context,
            removeTop: true,
            child: widget.child,
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Owner: the Demo passes screen.
// ---------------------------------------------------------------------------

const passHours = <int, String>{
  1: '1 hour',
  5: '5 hours',
  10: '10 hours',
  24: '1 day',
  48: '2 days',
  72: '3 days',
  168: '1 week',
};

class DemoPassesScreen extends StatefulWidget {
  const DemoPassesScreen({super.key});
  @override
  State<DemoPassesScreen> createState() => _DemoPassesScreenState();
}

class _DemoPassesScreenState extends State<DemoPassesScreen> {
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _passes =
      FirebaseFirestore.instance
          .collection('demoPasses')
          .orderBy('createdAt', descending: true)
          .limit(100)
          .snapshots();

  Future<void> _change(String code, String action, {int? hours}) async {
    try {
      await functions.httpsCallable('changeDemoPass').call({
        'code': code,
        'action': action,
        'hours': ?hours,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(switch (action) {
              'end' => 'Ended. The link no longer opens.',
              'newDevice' => 'The next device to open the link gets it; the old one is signed out.',
              _ => 'More time given.',
            }),
          ),
        );
      }
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(_message(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return ListView(
      padding: pagePadding(context),
      children: [
        PageHeader(
          title: 'Demo passes',
          subtitle: 'A personal link for each prospect: it opens on one device, ends when you say, and runs on its own copy of the sample data.',
          actions: [
            FilledButton.icon(
              key: const Key('new-pass'),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('New demo pass'),
              onPressed: () => showDialog(
                context: context,
                builder: (_) => const NewPassDialog(),
              ),
            ),
          ],
        ),
        StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _passes,
          builder: (context, snap) {
            if (snap.hasError) return Text('${snap.error}');
            if (!snap.hasData)
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator(),
                ),
              );
            final docs = snap.data!.docs;
            if (docs.isEmpty)
              return const Panel(
                child: EmptyState(
                  icon: Icons.confirmation_number_outlined,
                  line: 'No demo passes yet. Make one for each prospect.',
                ),
              );
            return Column(
              children: [
                for (final d in docs)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _PassCard(doc: d, onChange: _change),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 8),
        Text(
          'A pass sees only its own copy of the sample data, never this agency or another prospect\'s. '
          'Its copy is deleted a week after it ends.',
          style: t.bodySmall?.copyWith(color: b.textMuted),
        ),
      ],
    );
  }
}

class _PassCard extends StatelessWidget {
  const _PassCard({required this.doc, required this.onChange});
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  final Future<void> Function(String code, String action, {int? hours})
  onChange;

  @override
  Widget build(BuildContext context) {
    final d = doc.data();
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final until = (d['until'] as Timestamp).toDate();
    final ended = d['endedAt'] != null || until.isBefore(DateTime.now());
    final visits = (d['visits'] as num?)?.toInt() ?? 0;
    final last = (d['lastVisit'] as Timestamp?)?.toDate();
    final views = (d['views'] as Map?)?.cast<String, dynamic>() ?? {};
    final used = visits == 0
        ? 'Not opened yet'
        : 'Opened $visits time${visits == 1 ? '' : 's'}, last ${shortWhen(last!)}'
              '${views.isEmpty ? '' : ' · ${[for (final e in views.entries) '${e.key} ${e.value}'].join(', ')}'}';
    final status = ended
        ? StatusPill(label: 'Ended', color: b.textMuted)
        : visits == 0
        ? StatusPill(label: 'Not opened', color: b.warning)
        : StatusPill(label: 'In use', color: b.success);
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                d['name'] as String? ?? '',
                style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
              if (d['agency'] != null)
                Text(
                  d['agency'] as String,
                  style: t.bodyMedium?.copyWith(color: b.textMuted),
                ),
              status,
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${ended ? 'Ended' : 'Ends'} ${shortWhen(until)} · ${d['device'] == null ? 'no device yet' : 'on one device'}',
            style: t.bodyMedium,
          ),
          Text(used, style: t.bodySmall?.copyWith(color: b.textMuted)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('Copy invite'),
                onPressed: () {
                  Clipboard.setData(
                    ClipboardData(
                      text: passInvite(
                        name: d['name'] as String,
                        product:
                            d['product'] as String? ?? 'our rental manager',
                        link: d['link'] as String,
                        until: until,
                      ),
                    ),
                  );
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Invite copied')),
                  );
                },
              ),
              PopupMenuButton<int>(
                tooltip: 'More time',
                onSelected: (h) => onChange(doc.id, 'extend', hours: h),
                itemBuilder: (_) => [
                  for (final e in passHours.entries)
                    PopupMenuItem(value: e.key, child: Text('+ ${e.value}')),
                ],
                child: const _MenuLabel(
                  icon: Icons.more_time,
                  label: 'More time',
                ),
              ),
              if (!ended && d['device'] != null)
                TextButton(
                  onPressed: () => onChange(doc.id, 'newDevice'),
                  child: const Text('Allow a new device'),
                ),
              if (!ended)
                TextButton(
                  onPressed: () => onChange(doc.id, 'end'),
                  child: const Text('End now'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MenuLabel extends StatelessWidget {
  const _MenuLabel({required this.icon, required this.label});
  final IconData icon;
  final String label;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            color: Theme.of(context).colorScheme.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );
}

/// The words to send a prospect with their link (same wording as the server's).
String passInvite({
  required String name,
  required String product,
  required String link,
  required DateTime until,
}) {
  final first = name.trim().split(RegExp(r'\s+')).first;
  // Nairobi time, as the prospect reads it.
  final n = until.toUtc().add(const Duration(hours: 3));
  final when =
      '${n.day} ${_months[n.month - 1]} ${n.year}, ${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';
  return 'Hello $first, here is your personal demo of $product.\n\n$link\n\n'
      'Open it on the phone or computer you will use: it works on that one device, ends on $when '
      'and uses sample data. Inside, "Tenant app" and "Caretaker app" show what tenants and caretakers see too. '
      'Please keep the link to yourself.';
}

class NewPassDialog extends StatefulWidget {
  const NewPassDialog({super.key});
  @override
  State<NewPassDialog> createState() => _NewPassDialogState();
}

class _NewPassDialogState extends State<NewPassDialog> {
  final _name = TextEditingController(),
      _agency = TextEditingController(),
      _phone = TextEditingController();
  final _product = TextEditingController(
    text: 'Realtime Estates Rental Manager',
  );
  int _hours = 48;
  bool _busy = false;
  String? _error, _invite;

  @override
  void initState() {
    super.initState();
    // The product name used last time.
    FirebaseFirestore.instance
        .doc('config/demo')
        .get()
        .then((d) {
          final p = d.data()?['product'] as String?;
          if (p != null && mounted) _product.text = p;
        })
        .catchError((_) {});
  }

  @override
  void dispose() {
    for (final c in [_name, _agency, _phone, _product]) {
      c.dispose();
    }
    super.dispose();
  }

  /// A Kenyan mobile as 2547XXXXXXXX, for a WhatsApp link; null if not one.
  String? get _wa {
    final digits = _phone.text.replaceAll(RegExp(r'\D'), '');
    final m = RegExp(r'^(?:254|0)?([17]\d{8})$').firstMatch(digits);
    return m == null ? null : '254${m.group(1)}';
  }

  Future<void> _make() async {
    if (_name.text.trim().length < 2)
      return setState(() => _error = 'Their name, please.');
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await functions
          .httpsCallable(
            'createDemoPass',
            options: HttpsCallableOptions(timeout: const Duration(minutes: 5)),
          )
          .call({
            'name': _name.text.trim(),
            'agency': _agency.text.trim(),
            'hours': _hours,
            'product': _product.text.trim(),
          });
      setState(() => _invite = (r.data as Map)['invite'] as String);
    } catch (e) {
      setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final invite = _invite;
    if (invite != null) {
      final wa = _wa;
      return AlertDialog(
        title: const Text('Send them this'),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Send it yourself, by WhatsApp or SMS. The link opens their demo on the first device that uses it.',
                style: t.bodyMedium,
              ),
              const SizedBox(height: 12),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: context.brand.surfaceAlt,
                  borderRadius: BorderRadius.circular(context.brand.radiusSm),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(
                    invite,
                    key: const Key('pass-invite'),
                    style: t.bodyMedium,
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton.icon(
            key: const Key('pass-copy'),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: invite));
              ScaffoldMessenger.of(context)
                  .showSnackBar(const SnackBar(content: Text('Invite copied')));
            },
            icon: const Icon(Icons.copy, size: 18),
            label: const Text('Copy'),
          ),
          TextButton.icon(
            key: const Key('pass-whatsapp'),
            onPressed: () => launchUrl(
              Uri.https('wa.me', wa == null ? '/' : '/$wa', {'text': invite}),
              mode: LaunchMode.externalApplication,
            ),
            icon: const Icon(Icons.chat_outlined, size: 18),
            label: const Text('WhatsApp'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      );
    }
    return AlertDialog(
      title: const Text('New demo pass'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('pass-name'),
                controller: _name,
                decoration: const InputDecoration(
                  labelText: 'Their name',
                  hintText: 'Collins Otieno',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _agency,
                decoration: const InputDecoration(
                  labelText: 'Their agency (optional)',
                  helperText: 'Shown as the sample agency\'s name',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                  labelText: 'Their mobile (optional, for WhatsApp)',
                  hintText: '0712 345 678',
                ),
              ),
              const SizedBox(height: 16),
              Text('How long', style: t.labelLarge),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final e in passHours.entries)
                    ChoiceChip(
                      label: Text(e.value),
                      selected: _hours == e.key,
                      onSelected: (_) => setState(() => _hours = e.key),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _product,
                decoration: const InputDecoration(
                  labelText: 'In the invite: "your personal demo of …"',
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              if (_busy) ...[
                const SizedBox(height: 12),
                const Text(
                  'Copying the sample data for them… (about half a minute)',
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('pass-make'),
          onPressed: _busy ? null : _make,
          child: _busy
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Make the pass'),
        ),
      ],
    );
  }
}
