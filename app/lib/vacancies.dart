import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import 'models.dart';
import 'statements.dart' show functions;

/// Same rules as functions/src/domain/vacancy.ts.
int? daysVacant(String? since, DateTime asOf) {
  if (since == null) return null;
  final d = asOf.difference(DateTime.parse(since)).inDays;
  return d < 0 ? 0 : d;
}

/// Whole shillings.
int rentLostCents(int baseRentCents, int? days) => days == null ? 0 : (baseRentCents * days / 3000).round() * 100;


Future<String?> _call(BuildContext context, String name, Map<String, dynamic> data) async {
  try {
    await functions.httpsCallable(name).call(data);
    return null;
  } on FirebaseFunctionsException catch (e) {
    final msg = e.message ?? e.code;
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    return msg;
  }
}

/// Buttons for the status changes allowed from the unit's current status.
class StatusActions extends StatelessWidget {
  final DocumentReference agency;
  final String unitId;
  final String status;
  const StatusActions({super.key, required this.agency, required this.unitId, required this.status});

  Future<void> _change(BuildContext context, String to, {bool askDate = false, String? confirm}) async {
    String? moveOut;
    if (askDate) {
      final d = await showDatePicker(
        context: context,
        helpText: 'Move-out date',
        initialDate: DateTime.now().add(const Duration(days: 30)),
        firstDate: DateTime.now().subtract(const Duration(days: 7)),
        lastDate: DateTime.now().add(const Duration(days: 365)),
      );
      if (d == null) return;
      moveOut = d.toIso8601String().substring(0, 10);
    }
    if (confirm != null && context.mounted) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          content: Text(confirm),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Confirm')),
          ],
        ),
      );
      if (ok != true) return;
    }
    if (!context.mounted) return;
    await _call(context, 'updateUnitStatus', {
      'agencyId': agency.id,
      'unitId': unitId,
      'to': to,
      'moveOutDate': ?moveOut,
    });
  }

  @override
  Widget build(BuildContext context) {
    final buttons = <Widget>[
      if (status == 'occupied')
        OutlinedButton.icon(
            icon: const Icon(Icons.event_busy_outlined, size: 18),
            label: const Text('Notice given'),
            onPressed: () => _change(context, 'notice', askDate: true)),
      if (status == 'notice')
        OutlinedButton(onPressed: () => _change(context, 'occupied'), child: const Text('Notice withdrawn')),
      if (status == 'occupied' || status == 'notice')
        OutlinedButton.icon(
            icon: const Icon(Icons.logout, size: 18),
            label: const Text('Moved out'),
            onPressed: () => _change(context, 'vacant',
                confirm: 'Record that the tenant has moved out of $unitId? The lease ends and the unit becomes vacant. '
                    'Anything they still owe stays on their lease.')),
      if (status == 'vacant' || status == 'not_rented')
        OutlinedButton.icon(
            icon: const Icon(Icons.handyman_outlined, size: 18),
            label: const Text('Under repair'),
            onPressed: () => _change(context, 'repair')),
      if (status == 'repair' || status == 'not_rented')
        OutlinedButton(onPressed: () => _change(context, 'vacant'), child: const Text('Ready to let')),
      if (status == 'vacant' || status == 'repair')
        TextButton(onPressed: () => _change(context, 'not_rented'), child: const Text('Not for rent')),
    ];
    return Wrap(spacing: 8, runSpacing: 8, children: buttons);
  }
}

class VacanciesScreen extends StatelessWidget {
  final DocumentReference agency;
  const VacanciesScreen({super.key, required this.agency});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final now = DateTime.now();
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: agency.collection('units').where('status', whereIn: ['vacant', 'notice', 'repair']).snapshots(),
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final docs = [...snap.data!.docs];
        int? days(QueryDocumentSnapshot<Map<String, dynamic>> d) =>
            d['status'] == 'notice' ? null : daysVacant(d.data()['vacantSince'], now);
        docs.sort((a, b) {
          // Notices first (act before the unit empties), then the longest empty.
          if ((a['status'] == 'notice') != (b['status'] == 'notice')) return a['status'] == 'notice' ? -1 : 1;
          return (days(b) ?? -1).compareTo(days(a) ?? -1);
        });
        final empty = docs.where((d) => d['status'] != 'notice').toList();
        final lost = empty.fold<int>(
            0, (s, d) => s + rentLostCents(((d.data()['baseRentCents'] ?? 0) as num).toInt(), days(d)));
        final over30 = empty.where((d) => (days(d) ?? 0) > 30).length;
        final live = docs.where((d) => (d.data()['listing'] as Map?)?['live'] == true).length;
        Widget stat(String k, String v, String sub) => Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(k, style: t.labelMedium),
                  Text(v, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
                  Text(sub, style: t.bodySmall),
                ]),
              ),
            );
        return ListView(padding: const EdgeInsets.all(24), children: [
          Text('Vacancies', style: t.headlineSmall),
          Text('Empty units, units under repair, and tenants who have given notice. '
              'Advertise a unit to put it on the agency\'s listing app; it comes down when the unit is let or goes under repair.',
              style: t.bodySmall),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            stat('Empty now', '${empty.length}', '${empty.where((d) => d['status'] == 'repair').length} under repair'),
            stat('Notice given', '${docs.length - empty.length}', 'moving out soon'),
            stat('Empty over 30 days', '$over30', 'units'),
            stat('Rent lost so far', kes(lost), 'while these units sat empty'),
            stat('Advertised', '$live', 'on the listing app'),
          ]),
          const SizedBox(height: 16),
          if (docs.isEmpty) const Text('No vacancies.'),
          for (final d in docs) _VacancyCard(agency: agency, doc: d, days: days(d)),
        ]);
      },
    );
  }
}

class _VacancyCard extends StatefulWidget {
  final DocumentReference agency;
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  final int? days;
  const _VacancyCard({required this.agency, required this.doc, required this.days});
  @override
  State<_VacancyCard> createState() => _VacancyCardState();
}

class _VacancyCardState extends State<_VacancyCard> {
  bool _busy = false;

  Future<void> _run(String fn, [Map<String, dynamic> extra = const {}]) async {
    setState(() => _busy = true);
    await _call(context, fn, {'agencyId': widget.agency.id, 'unitId': widget.doc.id, ...extra});
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.doc.data();
    final t = Theme.of(context).textTheme;
    final status = d['status'] as String;
    final listing = (d['listing'] as Map?)?.cast<String, dynamic>();
    final live = listing?['live'] == true;
    final rent = ((d['baseRentCents'] ?? 0) as num).toInt();
    final statusText = switch (status) {
      'notice' => 'Notice given · moves out ${d['moveOutDate'] ?? '?'}',
      'repair' => 'Under repair${widget.days != null ? ' · empty ${widget.days} days' : ''}',
      _ => widget.days != null ? 'Empty ${widget.days} days (since ${d['vacantSince']})' : 'Empty · date not recorded',
    };
    final warn = (widget.days ?? 0) > 30 ? const Color(0xFFC53030) : null;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(widget.doc.id, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(width: 10),
            Expanded(
              child: Text([d['propertyName'], d['floor'], d['use']].whereType<String>().join(' · '),
                  style: t.bodySmall, overflow: TextOverflow.ellipsis),
            ),
            Text('${kes(rent)} / month', style: t.titleSmall),
          ]),
          const SizedBox(height: 4),
          Row(children: [
            Expanded(child: Text(statusText, style: t.bodyMedium?.copyWith(color: warn))),
            if (status != 'notice' && widget.days != null)
              Text('${kes(rentLostCents(rent, widget.days))} lost', style: t.bodySmall?.copyWith(color: warn)),
          ]),
          if (status == 'notice' && d['tenantName'] != null) Text('Current tenant: ${d['tenantName']}', style: t.bodySmall),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            if (live) ...[
              Chip(
                avatar: const Icon(Icons.campaign_outlined, size: 18),
                label: Text('Advertised since ${(listing!['publishedAt'] as String).substring(0, 10)}'),
              ),
              TextButton(onPressed: _busy ? null : () => _run('withdrawUnitListing'), child: const Text('Take down')),
            ] else if (status != 'repair')
              FilledButton.tonalIcon(
                icon: const Icon(Icons.campaign_outlined, size: 18),
                label: const Text('Advertise'),
                onPressed: _busy ? null : () => _run('publishUnitListing', {'description': ''}),
              ),
            StatusActions(agency: widget.agency, unitId: widget.doc.id, status: status),
          ]),
        ]),
      ),
    );
  }
}
