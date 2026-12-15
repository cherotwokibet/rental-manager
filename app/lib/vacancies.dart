import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import 'models.dart';
import 'ui/date_picker.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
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
/// The page around them follows the unit live, so they change as soon as a change is saved.
class StatusActions extends StatefulWidget {
  final DocumentReference agency;
  final String unitId;
  final String status;
  const StatusActions({super.key, required this.agency, required this.unitId, required this.status});
  @override
  State<StatusActions> createState() => _StatusActionsState();
}

class _StatusActionsState extends State<StatusActions> {
  /// The change being saved: every button waits for it, so a second tap cannot send it twice.
  String? _busy;

  DocumentReference get agency => widget.agency;
  String get unitId => widget.unitId;
  String get status => widget.status;

  String _done(String to, String? moveOut) => switch (to) {
        'notice' => 'Notice recorded for $unitId: moves out ${moveOut ?? ''}.',
        'occupied' => 'Notice withdrawn. The tenant stays in $unitId.',
        'vacant' when status == 'occupied' || status == 'notice' =>
          'Moved out. $unitId is vacant; anything they owe stays on their past tenancy.',
        'vacant' => '$unitId is ready to let.',
        'repair' => '$unitId is marked under repair.',
        'not_rented' => '$unitId is marked not for rent.',
        _ => 'Saved.',
      };

  Future<void> _change(BuildContext context, String to, {bool askDate = false, String? confirm}) async {
    String? moveOut;
    if (askDate) {
      final d = await pickDate(
        context,
        title: 'Move-out date',
        initial: DateTime.now().add(const Duration(days: 30)),
        first: DateTime.now().subtract(const Duration(days: 7)),
        last: DateTime.now().add(const Duration(days: 365)),
        shortcuts: [
          DateShortcut.inDays(14, 'In 2 weeks'),
          DateShortcut.inDays(30),
          DateShortcut.endOfMonth(),
          DateShortcut.endOfMonth(1),
        ],
        confirmLabel: 'Set move-out',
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
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = to);
    final failed = await _call(context, 'updateUnitStatus', {
      'agencyId': agency.id,
      'unitId': unitId,
      'to': to,
      'moveOutDate': ?moveOut,
    });
    if (mounted) setState(() => _busy = null);
    if (failed == null) messenger.showSnackBar(SnackBar(content: Text(_done(to, moveOut))));
  }

  /// Off while a change is being saved; a small spinner on the one being saved.
  VoidCallback? _tap(BuildContext context, String to, {bool askDate = false, String? confirm}) =>
      _busy != null ? null : () => _change(context, to, askDate: askDate, confirm: confirm);
  Widget _icon(String to, IconData icon) =>
      _busy == to ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)) : Icon(icon, size: 18);

  @override
  Widget build(BuildContext context) {
    final buttons = <Widget>[
      if (status == 'occupied')
        OutlinedButton.icon(
            icon: _icon('notice', Icons.event_busy_outlined),
            label: const Text('Notice given'),
            onPressed: _tap(context, 'notice', askDate: true)),
      if (status == 'notice')
        OutlinedButton.icon(
            icon: _icon('occupied', Icons.undo),
            label: const Text('Notice withdrawn'),
            onPressed: _tap(context, 'occupied')),
      if (status == 'occupied' || status == 'notice')
        OutlinedButton.icon(
            icon: _icon('vacant', Icons.logout),
            label: const Text('Moved out'),
            onPressed: _tap(context, 'vacant',
                confirm: 'Record that the tenant has moved out of $unitId? The lease ends and the unit becomes vacant. '
                    'Anything they still owe stays on their lease.')),
      if (status == 'vacant' || status == 'not_rented')
        OutlinedButton.icon(
            icon: _icon('repair', Icons.handyman_outlined),
            label: const Text('Under repair'),
            onPressed: _tap(context, 'repair')),
      if (status == 'repair' || status == 'not_rented')
        OutlinedButton.icon(
            icon: _icon('vacant', Icons.check_circle_outline),
            label: const Text('Ready to let'),
            onPressed: _tap(context, 'vacant')),
      if (status == 'vacant' || status == 'repair')
        TextButton(onPressed: _tap(context, 'not_rented'), child: const Text('Not for rent')),
    ];
    return Wrap(spacing: 8, runSpacing: 8, children: buttons);
  }
}

class VacanciesScreen extends StatelessWidget {
  final DocumentReference agency;
  const VacanciesScreen({super.key, required this.agency});

  @override
  Widget build(BuildContext context) {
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
        final underRepair = empty.where((d) => d['status'] == 'repair').length;
        return ListView(padding: pagePadding(context), children: [
          const PageHeader(
            title: 'Vacancies',
            subtitle: 'Empty units, repairs and tenants on notice. Advertised units go on the agency listing app.',
          ),
          StatGrid(maxAcross: 5, children: [
            StatCard(icon: Icons.meeting_room_outlined, label: 'Empty now', value: '${empty.length}', caption: '$underRepair under repair'),
            StatCard(
                icon: Icons.logout,
                label: 'Notice given',
                value: '${docs.length - empty.length}',
                caption: 'moving out soon',
                tone: docs.length > empty.length ? StatTone.attention : StatTone.normal),
            StatCard(
                icon: Icons.hourglass_bottom,
                label: 'Empty over 30 days',
                value: '$over30',
                caption: 'units',
                tone: over30 > 0 ? StatTone.attention : StatTone.normal),
            StatCard(
                icon: Icons.trending_down,
                label: 'Rent lost so far',
                value: kes(lost),
                caption: 'while these units sat empty',
                tone: lost > 0 ? StatTone.bad : StatTone.normal),
            StatCard(icon: Icons.campaign_outlined, label: 'Advertised', value: '$live', caption: 'on the listing app', tone: StatTone.good),
          ]),
          const SizedBox(height: 16),
          LeasesEnding(agency: agency),
          if (docs.isEmpty)
            const Panel(child: EmptyState(icon: Icons.check_circle_outline, line: 'No vacancies. Every unit is let.')),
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
    final b = context.brand;
    final long = (widget.days ?? 0) > 30;
    final (pillText, pillColor) = switch (status) {
      'notice' => ('On notice', b.warning),
      'repair' => ('Under repair', b.info),
      _ => (widget.days != null ? 'Empty ${widget.days} days' : 'Empty', long ? b.danger : b.textMuted),
    };
    final phone = isPhone(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Panel(
        padding: EdgeInsets.all(phone ? 14 : 18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CodeBadge(widget.doc.id, width: 72),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text([d['propertyName'], d['floor']].whereType<String>().join(' · '),
                    style: t.titleSmall, overflow: TextOverflow.ellipsis),
                Text([d['use'], statusText].whereType<String>().join(' · '), style: t.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
              ]),
            ),
            const SizedBox(width: 8),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text('${kes(rent)}', style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              Text('per month', style: t.bodySmall),
            ]),
          ]),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 6, children: [
            StatusPill(label: pillText, color: pillColor),
            if (status != 'notice' && widget.days != null && rentLostCents(rent, widget.days) > 0)
              StatusPill(label: '${kes(rentLostCents(rent, widget.days))} lost', color: b.danger, icon: Icons.trending_down),
            if (live)
              StatusPill(
                  label: 'Advertised since ${(listing!['publishedAt'] as String).substring(0, 10)}',
                  color: b.success,
                  icon: Icons.campaign_outlined),
          ]),
          if (status == 'notice' && d['tenantName'] != null) ...[
            const SizedBox(height: 6),
            Text('Current tenant: ${d['tenantName']}', style: t.bodySmall),
          ],
          const SizedBox(height: 12),
          const Divider(),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            if (status == 'vacant')
              FilledButton.icon(
                icon: const Icon(Icons.key_outlined, size: 18),
                label: const Text('Let this unit'),
                onPressed: () => showDialog(
                    context: context,
                    builder: (_) => LetUnitDialog(
                        agency: widget.agency, unitId: widget.doc.id, baseRentCents: rent, depositCents: (d['depositCents'] as num?)?.toInt())),
              ),
            if (live)
              OutlinedButton.icon(
                icon: const Icon(Icons.unpublished_outlined, size: 18),
                onPressed: _busy ? null : () => _run('withdrawUnitListing'),
                label: const Text('Take down'),
              )
            else if (status != 'repair')
              OutlinedButton.icon(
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


/// Let a vacant unit to a new tenant: creates the lease and the move-in bill.
class LetUnitDialog extends StatefulWidget {
  final DocumentReference agency;
  final String unitId;
  final int baseRentCents;
  /// The unit's usual deposit (set on Properties and units); one month's rent when not set.
  final int? depositCents;
  const LetUnitDialog({super.key, required this.agency, required this.unitId, required this.baseRentCents, this.depositCents});
  @override
  State<LetUnitDialog> createState() => _LetUnitDialogState();
}

class _LetUnitDialogState extends State<LetUnitDialog> {
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _id = TextEditingController();
  final _email = TextEditingController();
  late final _rent = TextEditingController(text: (widget.baseRentCents ~/ 100).toString());
  late final _deposit = TextEditingController(text: ((widget.depositCents ?? widget.baseRentCents) ~/ 100).toString());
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
        'email': _email.text.trim(),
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
            TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email (optional, for invoice PDFs)')),
            TextField(controller: _id, decoration: const InputDecoration(labelText: 'ID number (optional)')),
            FieldRow(children: [
              TextField(
                controller: _rent,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Rent a month', prefixText: 'KES ')),
              TextField(
                controller: _deposit,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Deposit', prefixText: 'KES ')),
            ]),
            FieldRow(children: [
              TextField(
                controller: _service,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Service charge a month', prefixText: 'KES ')),
              TextField(
                controller: _garbage,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Garbage a month', prefixText: 'KES ')),
            ]),
            const SizedBox(height: 4),
            FieldRow(children: [
              DateField(
                  label: 'Moves in',
                  pickerTitle: 'Move-in date',
                  value: _d(_start),
                  shortcuts: [DateShortcut.today(), DateShortcut.firstOfNextMonth()],
                  onChanged: (v) => setState(() => _start = DateTime.parse(v)),
                ),
              DateField(
                  label: 'Lease ends',
                  pickerTitle: 'Lease end date',
                  value: _end == null ? null : _d(_end!),
                  emptyText: 'No end date',
                  first: _start,
                  shortcuts: [
                    DateShortcut.monthsFrom(_start, 6, '6 months'),
                    DateShortcut.monthsFrom(_start, 12, '1 year'),
                    DateShortcut.monthsFrom(_start, 24, '2 years'),
                  ],
                  onClear: () => setState(() => _end = null),
                  onChanged: (v) => setState(() => _end = DateTime.parse(v)),
                ),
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
    final limit = DateTime.now().add(const Duration(days: 60)).toIso8601String().substring(0, 10);
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: agency.collection('leases').where('status', isEqualTo: 'active').where('endDate', isLessThanOrEqualTo: limit).snapshots(),
      builder: (context, snap) {
        final docs = [...?snap.data?.docs]..sort((a, b) => (a['endDate'] as String).compareTo(b['endDate']));
        if (docs.isEmpty) return const SizedBox.shrink();
        final now = DateTime.now();
        final b = context.brand;
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Panel(
            color: const Color(0xFFFFFAEE),
            title: 'Leases ending soon',
            subtitle: '${docs.length} in the next 60 days: renew, or plan the move-out',
            action: Icon(Icons.event_note_outlined, color: b.accentText),
            child: Column(children: [
              for (final (i, d) in docs.indexed) ...[
                if (i > 0) const Divider(height: 1),
                () {
                  final left = DateTime.parse(d['endDate']).difference(now).inDays;
                  return ListRow(
                    leading: CodeBadge(d['unitId']),
                    title: 'Ends ${d['endDate']}',
                    trailing: StatusPill(
                        label: left < 0 ? '${-left} days ago' : 'in $left days', color: left < 14 ? b.danger : b.warning),
                  );
                }(),
              ],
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
                ', if rent is still unpaid ${(rule['graceDays'] as num? ?? 0) + 1} days after the last day to pay.';
        return Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: ListTile(
            leading: Icon(Icons.gavel_outlined, color: on ? const Color(0xFFB45309) : null),
            title: const Text('Late fee: agency default'),
            subtitle: Text('$desc Landlords can have their own (Payment terms on each landlord). Only use a late fee that is written in the tenancy agreements.', style: t.bodySmall),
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
              decoration: const InputDecoration(labelText: 'Grace days after the last day to pay')),
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _save, child: const Text('Save')),
        ],
      );
}
