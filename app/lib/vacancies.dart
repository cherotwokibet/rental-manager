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
          const SizedBox(height: 12),
          LeasesEnding(agency: agency),
          const SizedBox(height: 4),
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
            if (status == 'vacant')
              FilledButton.icon(
                icon: const Icon(Icons.key_outlined, size: 18),
                label: const Text('Let this unit'),
                onPressed: () => showDialog(
                    context: context,
                    builder: (_) => LetUnitDialog(agency: widget.agency, unitId: widget.doc.id, baseRentCents: rent)),
              ),
            StatusActions(agency: widget.agency, unitId: widget.doc.id, status: status),
          ]),
        ]),
      ),
    );
  }
}


/// Let a vacant unit to a new tenant: creates the lease and the move-in bill.
class LetUnitDialog extends StatefulWidget {
  final DocumentReference agency;
  final String unitId;
  final int baseRentCents;
  const LetUnitDialog({super.key, required this.agency, required this.unitId, required this.baseRentCents});
  @override
  State<LetUnitDialog> createState() => _LetUnitDialogState();
}

class _LetUnitDialogState extends State<LetUnitDialog> {
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _id = TextEditingController();
  late final _rent = TextEditingController(text: (widget.baseRentCents ~/ 100).toString());
  late final _deposit = TextEditingController(text: (widget.baseRentCents ~/ 100).toString());
  final _service = TextEditingController(text: '0');
  final _garbage = TextEditingController(text: '0');
  DateTime _start = DateTime.now();
  DateTime? _end;
  bool _busy = false;
  String? _error;

  String _d(DateTime d) => d.toIso8601String().substring(0, 10);

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await functions.httpsCallable('letUnit').call({
        'agencyId': widget.agency.id,
        'unitId': widget.unitId,
        'tenantName': _name.text.trim(),
        'phone': _phone.text.trim(),
        'idNumber': _id.text.trim(),
        'rentKes': num.tryParse(_rent.text.replaceAll(',', '')) ?? 0,
        'depositKes': num.tryParse(_deposit.text.replaceAll(',', '')) ?? 0,
        'serviceKes': num.tryParse(_service.text.replaceAll(',', '')) ?? 0,
        'garbageKes': num.tryParse(_garbage.text.replaceAll(',', '')) ?? 0,
        'startDate': _d(_start),
        'endDate': _end == null ? null : _d(_end!),
      });
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('${widget.unitId} let. Move-in bill ${kes((r.data['moveInCents'] as num).toInt())} (deposit and first month).')));
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    Future<DateTime?> pick(DateTime init) => showDatePicker(
        context: context, initialDate: init, firstDate: DateTime(2020), lastDate: DateTime.now().add(const Duration(days: 3650)));
    return AlertDialog(
      title: Text('Let ${widget.unitId}'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(controller: _name, decoration: const InputDecoration(labelText: 'Tenant name')),
            TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Phone (M-Pesa number)', hintText: '0712 345678')),
            TextField(controller: _id, decoration: const InputDecoration(labelText: 'ID number (optional)')),
            Row(children: [
              Expanded(
                  child: TextField(
                      controller: _rent,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Rent a month', prefixText: 'KES '))),
              const SizedBox(width: 12),
              Expanded(
                  child: TextField(
                      controller: _deposit,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Deposit', prefixText: 'KES '))),
            ]),
            Row(children: [
              Expanded(
                  child: TextField(
                      controller: _service,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Service charge a month', prefixText: 'KES '))),
              const SizedBox(width: 12),
              Expanded(
                  child: TextField(
                      controller: _garbage,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Garbage a month', prefixText: 'KES '))),
            ]),
            const SizedBox(height: 8),
            Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              OutlinedButton(
                  onPressed: () async {
                    final d = await pick(_start);
                    if (d != null) setState(() => _start = d);
                  },
                  child: Text('Moves in ${_d(_start)}')),
              OutlinedButton(
                  onPressed: () async {
                    final d = await pick(_end ?? _start.add(const Duration(days: 365)));
                    if (d != null) setState(() => _end = d);
                  },
                  child: Text(_end == null ? 'No end date' : 'Ends ${_d(_end!)}')),
            ]),
            const SizedBox(height: 8),
            Text('The move-in bill is the deposit plus rent for the rest of the first month. Monthly rent starts the month after.',
                style: t.bodySmall),
            if (_error != null)
              Text(_error!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('Let unit')),
      ],
    );
  }
}

/// Active leases whose end date is within 60 days (or past): renew, or plan the move-out.
class LeasesEnding extends StatelessWidget {
  final DocumentReference agency;
  const LeasesEnding({super.key, required this.agency});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final limit = DateTime.now().add(const Duration(days: 60)).toIso8601String().substring(0, 10);
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: agency.collection('leases').where('status', isEqualTo: 'active').where('endDate', isLessThanOrEqualTo: limit).snapshots(),
      builder: (context, snap) {
        final docs = [...?snap.data?.docs]..sort((a, b) => (a['endDate'] as String).compareTo(b['endDate']));
        if (docs.isEmpty) return const SizedBox.shrink();
        final now = DateTime.now();
        return Card(
          color: const Color(0xFFFFF8E6),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Leases ending in the next 60 days (${docs.length})', style: t.titleSmall),
              for (final d in docs)
                Text(() {
                  final left = DateTime.parse(d['endDate']).difference(now).inDays;
                  return '${d['unitId']} · ends ${d['endDate']} · ${left < 0 ? '${-left} days ago' : 'in $left days'}';
                }(), style: t.bodySmall),
            ]),
          ),
        );
      },
    );
  }
}


/// Monthly service charge and garbage for a lease, from the next bill.
class ChargesDialog extends StatefulWidget {
  final DocumentReference agency;
  final String leaseId, unitId;
  const ChargesDialog({super.key, required this.agency, required this.leaseId, required this.unitId});
  @override
  State<ChargesDialog> createState() => _ChargesDialogState();
}

class _ChargesDialogState extends State<ChargesDialog> {
  final _service = TextEditingController();
  final _garbage = TextEditingController();
  bool _loaded = false, _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.agency.collection('leases').doc(widget.leaseId).get().then((l) {
      final charges = ((l.data()?['charges'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e));
      int of(String k) => charges.where((c) => c['kind'] == k).fold(0, (s, c) => s + (c['amountCents'] as num).toInt());
      setState(() {
        _service.text = '${of('service') ~/ 100}';
        _garbage.text = '${of('garbage') ~/ 100}';
        _loaded = true;
      });
    });
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      await functions.httpsCallable('updateLeaseCharges').call({
        'agencyId': widget.agency.id,
        'leaseId': widget.leaseId,
        'serviceKes': num.tryParse(_service.text) ?? 0,
        'garbageKes': num.tryParse(_garbage.text) ?? 0,
      });
      if (mounted) Navigator.pop(context);
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text('Monthly charges · ${widget.unitId}'),
        content: !_loaded
            ? const LinearProgressIndicator()
            : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                TextField(
                    controller: _service,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Service charge', prefixText: 'KES ')),
                TextField(
                    controller: _garbage,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Garbage collection', prefixText: 'KES ')),
                const SizedBox(height: 8),
                const Text('Added to the monthly bill with rent, starting with the next one.'),
                if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ]),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _busy || !_loaded ? null : _save, child: const Text('Save')),
        ],
      );
}

/// Agency-wide late penalty rule. Off until set; must match the tenancy agreements.
class PenaltyRuleCard extends StatelessWidget {
  final DocumentReference agency;
  const PenaltyRuleCard({super.key, required this.agency});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return StreamBuilder<DocumentSnapshot>(
      stream: agency.snapshots(),
      builder: (context, snap) {
        final data = (snap.data?.data() as Map<String, dynamic>?) ?? {};
        final rule = Map<String, dynamic>.from((data['settings'] as Map?)?['penalty'] ?? {});
        final on = rule['enabled'] == true;
        final desc = !on
            ? 'Off. No penalties are charged.'
            : '${rule['type'] == 'flat' ? kes((rule['value'] as num).toInt()) : '${(rule['value'] as num) / 100}% of the month\'s unpaid rent'}'
                ', charged ${rule['graceDays']} days after the due day.';
        return Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: ListTile(
            leading: Icon(Icons.gavel_outlined, color: on ? const Color(0xFFB45309) : null),
            title: const Text('Late payment penalty'),
            subtitle: Text('$desc Only use a penalty that is written in the tenancy agreements.', style: t.bodySmall),
            trailing: TextButton(
              child: const Text('Change'),
              onPressed: () => showDialog(context: context, builder: (_) => _PenaltyDialog(agency: agency, rule: rule)),
            ),
          ),
        );
      },
    );
  }
}

class _PenaltyDialog extends StatefulWidget {
  final DocumentReference agency;
  final Map<String, dynamic> rule;
  const _PenaltyDialog({required this.agency, required this.rule});
  @override
  State<_PenaltyDialog> createState() => _PenaltyDialogState();
}

class _PenaltyDialogState extends State<_PenaltyDialog> {
  late bool _on = widget.rule['enabled'] == true;
  late String _type = widget.rule['type'] ?? 'percent';
  late final _value = TextEditingController(
      text: widget.rule['value'] == null
          ? '10'
          : _type == 'flat'
              ? '${(widget.rule['value'] as num) ~/ 100}'
              : '${(widget.rule['value'] as num) / 100}');
  late final _grace = TextEditingController(text: '${widget.rule['graceDays'] ?? 2}');
  String? _error;

  Future<void> _save() async {
    final v = num.tryParse(_value.text) ?? 0;
    try {
      await functions.httpsCallable('setPenaltyRule').call({
        'agencyId': widget.agency.id,
        'enabled': _on,
        'type': _type,
        'value': (v * 100).round(),
        'graceDays': int.tryParse(_grace.text) ?? 0,
      });
      if (mounted) Navigator.pop(context);
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.message ?? e.code);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Late payment penalty'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Charge penalties'), value: _on, onChanged: (v) => setState(() => _on = v)),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'percent', label: Text('% of unpaid rent')),
              ButtonSegment(value: 'flat', label: Text('Fixed amount')),
            ],
            selected: {_type},
            onSelectionChanged: (s) => setState(() => _type = s.first),
          ),
          TextField(
              controller: _value,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: _type == 'flat' ? 'Amount' : 'Percent', prefixText: _type == 'flat' ? 'KES ' : null, suffixText: _type == 'flat' ? null : '%')),
          TextField(
              controller: _grace,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Days after the due day')),
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _save, child: const Text('Save')),
        ],
      );
}
