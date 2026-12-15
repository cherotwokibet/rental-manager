// Demo only: open the tenant app as any current tenant, or the caretaker app for
// any building, then come back to the office. Demo phone numbers get no SMS
// code, so this is how the demo reaches every tenant's and caretaker's screens.
// The backend refuses unless it runs with DEMO_MODE=true (functions/src/demoSignIn.ts).
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'models.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'statements.dart' show functions;

/// Signs this browser in as a tenant ([leaseId]), a caretaker ([propertyIds], empty = all buildings)
/// or back to the office. Shows the reason in a snackbar when it is refused; true when signed in.
Future<bool> demoSignIn(BuildContext context,
    {required String agencyId, required String as, String? leaseId, List<String>? propertyIds}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    final r = await functions.httpsCallable('demoSignIn').call({
      'agencyId': agencyId,
      'as': as,
      'leaseId': ?leaseId,
      'propertyIds': ?propertyIds,
    });
    await FirebaseAuth.instance.signInWithCustomToken((r.data as Map)['token'] as String);
    return true;
  } on FirebaseFunctionsException catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text((e.message ?? e.code).replaceFirst(RegExp(r'\s*\[\d+\]$'), ''))));
  } on FirebaseAuthException catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text(e.message ?? e.code)));
  }
  return false;
}

/// Demo controls: every current tenant and every building's caretaker, one tap to open their app.
class DemoSignInPanel extends StatefulWidget {
  final DocumentReference agency;
  const DemoSignInPanel({super.key, required this.agency});
  @override
  State<DemoSignInPanel> createState() => _DemoSignInPanelState();
}

class _DemoSignInPanelState extends State<DemoSignInPanel> {
  String _filter = '';
  String? _busy;

  Future<void> _open(String key, {required String as, String? leaseId, List<String>? propertyIds}) async {
    setState(() => _busy = key);
    // On success this screen goes away (the app switches to the tenant or caretaker home).
    await demoSignIn(context, agencyId: widget.agency.id, as: as, leaseId: leaseId, propertyIds: propertyIds);
    if (mounted) setState(() => _busy = null);
  }

  Widget _openButton(String key, VoidCallback onPressed) => SizedBox(
        width: 88,
        child: _busy == key
            ? const Center(child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)))
            : OutlinedButton(key: Key('demo-as-$key'), onPressed: _busy != null ? null : onPressed, child: const Text('Open')),
      );

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return Panel(
      title: '5. Sign in as a tenant or caretaker',
      subtitle: 'Demo phone numbers get no SMS code. Open any tenant\'s or caretaker\'s app here; '
          'a band at the top takes you back to the office.',
      child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: widget.agency.collection('units').snapshots(),
        builder: (context, snap) {
          if (snap.hasError) return Text('${snap.error}');
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final units = snap.data!.docs.map(Unit.fromDoc).where((u) => u.leaseId != null).toList()
            ..sort((a, b) => '${a.propertyName}|${a.code}'.compareTo('${b.propertyName}|${b.code}'));
          final buildings = <String, String>{};
          for (final d in snap.data!.docs) {
            final p = d.data()['propertyId'] as String?;
            if (p != null && d.data()['status'] != 'archived') buildings[p] = (d.data()['propertyName'] as String?) ?? p;
          }
          final q = _filter.toLowerCase();
          final shown = q.isEmpty
              ? units
              : units.where((u) => '${u.code} ${u.tenantName ?? ''} ${u.propertyName}'.toLowerCase().contains(q)).toList();
          Widget row(String title, String sub, Widget action) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(title, style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                      Text(sub, style: t.bodySmall?.copyWith(color: b.textMuted)),
                    ]),
                  ),
                  action,
                ]),
              );
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Caretakers', style: t.titleSmall),
            row('Caretaker of every building', '${buildings.length} buildings',
                _openButton('caretaker-all', () => _open('caretaker-all', as: 'caretaker', propertyIds: const []))),
            for (final e in (buildings.entries.toList()..sort((a, b) => a.value.compareTo(b.value))))
              row('Caretaker of ${e.value}', 'one building',
                  _openButton('caretaker-${e.key}', () => _open('caretaker-${e.key}', as: 'caretaker', propertyIds: [e.key]))),
            const SizedBox(height: 12),
            Text('Tenants (${units.length})', style: t.titleSmall),
            const SizedBox(height: 6),
            TextField(
              decoration: const InputDecoration(labelText: 'Find a unit or tenant', prefixIcon: Icon(Icons.search), isDense: true),
              onChanged: (v) => setState(() => _filter = v.trim()),
            ),
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: ListView(shrinkWrap: true, children: [
                if (shown.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('No tenant matches.')),
                for (final u in shown)
                  row('${u.code} · ${u.tenantName ?? 'Tenant'}', '${u.propertyName} · ${u.statusLabel}',
                      _openButton('tenant-${u.leaseId}', () => _open('tenant-${u.leaseId}', as: 'tenant', leaseId: u.leaseId))),
              ]),
            ),
          ]);
        },
      ),
    );
  }
}

/// Over a tenant or caretaker app opened from the office: whose app this is, and the way back.
class DemoAsFrame extends StatefulWidget {
  final String agencyId;
  /// e.g. "Wanjiru Kamau's tenant app", "the caretaker app for Kilima Shops".
  final String whose;
  final Widget child;
  const DemoAsFrame({super.key, required this.agencyId, required this.whose, required this.child});
  @override
  State<DemoAsFrame> createState() => _DemoAsFrameState();
}

class _DemoAsFrameState extends State<DemoAsFrame> {
  bool _busy = false;

  Future<void> _back() async {
    setState(() => _busy = true);
    await demoSignIn(context, agencyId: widget.agencyId, as: 'office');
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final band = Material(
      key: const Key('demo-as-band'),
      color: scheme.primary,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          child: Row(children: [
            Expanded(
              child: Text('Demo: you are in ${widget.whose}',
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: t.bodySmall?.copyWith(color: scheme.onPrimary, fontWeight: FontWeight.w600)),
            ),
            TextButton.icon(
              key: const Key('demo-as-back'),
              style: TextButton.styleFrom(foregroundColor: scheme.onPrimary, visualDensity: VisualDensity.compact),
              onPressed: _busy ? null : _back,
              icon: _busy
                  ? SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2, color: scheme.onPrimary))
                  : const Icon(Icons.space_dashboard_outlined, size: 16),
              label: const Text('Back to the office'),
            ),
          ]),
        ),
      ),
    );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      band,
      Expanded(child: MediaQuery.removePadding(context: context, removeTop: true, child: widget.child)),
    ]);
  }
}
