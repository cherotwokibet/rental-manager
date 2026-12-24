import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'call_error.dart';
import 'inbox_view.dart';
import 'models.dart';
import 'statements.dart' show functions;
import 'ui/live.dart';

/// Unmatched payments, live from Firestore, with suggestions from getInboxSuggestions.
class InboxScreen extends StatefulWidget {
  final DocumentReference agency;
  const InboxScreen({super.key, required this.agency});
  @override
  State<InboxScreen> createState() => _InboxScreenState();
}

class _InboxScreenState extends State<InboxScreen> {
  // Kept in state: a new stream on every build would resubscribe in a loop.
  late final _openStream = widget.agency.collection('reconciliationInbox').where('status', whereIn: ['open', 'matching']).liveSnapshots();
  // Matched and set-aside payments, newest first (only those have resolvedAt).
  late final _doneStream = widget.agency.collection('reconciliationInbox').orderBy('resolvedAt', descending: true).limit(200).liveSnapshots();
  late final _unitsStream = widget.agency.collection('units').liveSnapshots();

  final _subs = <StreamSubscription>[];
  List<InboxItem> _open = [], _done = [];
  List<Unit> _units = [];
  bool _loaded = false;
  Map<String, List<MatchSuggestion>> _suggestions = {};
  bool _suggLoading = false;
  String? _suggError;
  String _suggFor = '';
  Map<String, String> _names = {};

  @override
  void initState() {
    super.initState();
    _subs.add(_openStream.listen((s) {
      setState(() {
        _open = s.docs.map((d) => InboxItem.fromMap(d.id, d.data())).toList();
        _loaded = true;
      });
      _refreshSuggestions();
    }));
    _subs.add(_doneStream.listen((s) => setState(() {
          _done = s.docs.map((d) => InboxItem.fromMap(d.id, d.data())).where((i) => !i.isOpen).toList();
          _names = {for (final d in s.docs) if (d.data()['resolvedBy'] != null && d.data()['resolvedByName'] != null) d.data()['resolvedBy']: d.data()['resolvedByName']};
        })));
    // A matched payment changes balances: suggestions (who owes what) follow.
    _subs.add(_unitsStream.listen((s) => setState(() => _units = s.docs.map(Unit.fromDoc).toList())));
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  /// Ask for suggestions again when the set of open payments changes.
  Future<void> _refreshSuggestions({bool force = false}) async {
    final key = (_open.map((i) => i.id).toList()..sort()).join(',');
    if (!force && key == _suggFor) return;
    _suggFor = key;
    if (_open.isEmpty) return setState(() => _suggestions = {});
    setState(() => _suggLoading = true);
    try {
      final r = await functions.httpsCallable('getInboxSuggestions').call({'agencyId': widget.agency.id});
      final m = (r.data['suggestions'] as Map).map((k, v) => MapEntry('$k', [for (final s in v as List) MatchSuggestion.fromMap(s as Map)]));
      if (mounted) {
        setState(() {
          _suggestions = m;
          _suggError = null;
        });
      }
    } on FirebaseFunctionsException catch (e) {
      if (mounted) setState(() => _suggError = e.plain);
    } finally {
      if (mounted) setState(() => _suggLoading = false);
    }
  }

  Future<String?> _call(String fn, Map<String, dynamic> data) async {
    try {
      await functions.httpsCallable(fn).call({'agencyId': widget.agency.id, ...data});
      return null;
    } on FirebaseFunctionsException catch (e) {
      return e.plain;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const Center(child: CircularProgressIndicator());
    final me = FirebaseAuth.instance.currentUser?.uid;
    return InboxView(
      items: [..._open, ..._done],
      suggestions: _suggestions,
      units: _units,
      suggestionsLoading: _suggLoading,
      suggestionsError: _suggError,
      whoIs: (uid) => uid == me ? 'you' : (_names[uid] ?? 'a colleague'),
      onMatch: (i, parts, {int? totalCents, bool rememberAccount = false}) => _call('matchInboxPayment', {
        'inboxId': i.id,
        'parts': [for (final p in parts) p.toJson()],
        if (totalCents != null) 'amountKes': totalCents / 100,
        'rememberAccount': rememberAccount,
      }),
      onIgnore: (i, reason, note) => _call('ignoreInboxPayment', {'inboxId': i.id, 'reason': reason, 'note': note}),
      onReopen: (i) => _call('reopenInboxPayment', {'inboxId': i.id}),
    );
  }
}
