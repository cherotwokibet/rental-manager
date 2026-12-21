// Demo only: open the tenant app as any current tenant, or the caretaker app for
// any building, then come back to the office. Demo phone numbers get no SMS
// code, so this is how the demo reaches every tenant's and caretaker's screens.
// The backend refuses unless it runs with DEMO_MODE=true (functions/src/demoSignIn.ts).
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'demo_people_view.dart';
import 'models.dart';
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
  } catch (e) {
    // Anything else (no network, a browser refusing the sign-in): say so rather than do nothing.
    messenger?.showSnackBar(SnackBar(content: Text('Could not switch: $e')));
  }
  return false;
}

/// Demo controls: open any tenant's app or any building's caretaker app in one tap.
class DemoSignInPanel extends StatefulWidget {
  final DocumentReference agency;
  final List<Unit> units;
  const DemoSignInPanel({super.key, required this.agency, required this.units});
  @override
  State<DemoSignInPanel> createState() => _DemoSignInPanelState();
}

class _DemoSignInPanelState extends State<DemoSignInPanel> {
  String? _busy;

  Future<void> _open(String key, {required String as, String? leaseId, List<String>? propertyIds}) async {
    setState(() => _busy = key);
    // On success this screen goes away (the app switches to the tenant or caretaker home).
    await demoSignIn(context, agencyId: widget.agency.id, as: as, leaseId: leaseId, propertyIds: propertyIds);
    if (mounted) setState(() => _busy = null);
  }

  @override
  Widget build(BuildContext context) => Panel(
        title: '5. Sign in as a tenant or caretaker',
        subtitle: 'Demo phone numbers get no SMS code. Open anyone\'s app here; a band at the top takes you back to the office.',
        child: DemoPeopleView(units: widget.units, busyKey: _busy, onOpen: _open),
      );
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
