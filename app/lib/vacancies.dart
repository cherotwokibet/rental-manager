import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import 'models.dart';
import 'ui/date_picker.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'statements.dart' show functions;
import 'board.dart' show showUnitDetail;
import 'ui/format.dart' show friendlyDay, relativeDays, daysFromToday;
import 'vacancies_view.dart';
import 'ui/live.dart';

export 'vacancies_view.dart' show daysVacant, rentLostCents;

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

/// Moves a unit to another status, asking first where it matters: the move-out
/// date for a notice, a confirmation for a move-out. Returns whether it was saved.
Future<bool> changeUnitStatus(BuildContext context,
    {required DocumentReference agency, required String unitId, required String from, required String to, VoidCallback? onSaving}) async {
  String? moveOut;
  if (to == 'notice') {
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
    if (d == null) return false;
    moveOut = d.toIso8601String().substring(0, 10);
  }
  final movingOut = to == 'vacant' && (from == 'occupied' || from == 'notice');
  if (movingOut && context.mounted) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AppDialog(
        content: Text('Record that the tenant has moved out of $unitId? The lease ends and the unit becomes vacant. '
            'Anything they still owe stays on their lease.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Confirm')),
        ],
      ),
    );
    if (ok != true) return false;
  }
  if (!context.mounted) return false;
  final messenger = ScaffoldMessenger.of(context);
  onSaving?.call();
  final failed = await _call(context, 'updateUnitStatus', {
    'agencyId': agency.id,
    'unitId': unitId,
    'to': to,
    'moveOutDate': ?moveOut,
  });
  if (failed != null) return false;
  final done = switch (to) {
    'notice' => 'Notice recorded for $unitId: moves out ${friendlyDay(moveOut!)}.',
    'occupied' => 'Notice withdrawn. The tenant stays in $unitId.',
    'vacant' when movingOut => 'Moved out. $unitId is vacant; anything they owe stays on their past tenancy.',
    'vacant' => '$unitId is ready to let.',
    'repair' => '$unitId is marked under repair.',
    'not_rented' => '$unitId is marked not for rent.',
    _ => 'Saved.',
  };
  messenger.showSnackBar(SnackBar(content: Text(done)));
  return true;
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

  Future<void> _change(BuildContext context, String to) async {
    await changeUnitStatus(context, agency: agency, unitId: unitId, from: status, to: to, onSaving: () {
      if (mounted) setState(() => _busy = to);
    });
    if (mounted) setState(() => _busy = null);
  }

  /// Off while a change is being saved; a small spinner on the one being saved.
  VoidCallback? _tap(BuildContext context, String to) =>
      _busy != null ? null : () => _change(context, to);
  Widget _icon(String to, IconData icon) =>
      _busy == to ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)) : Icon(icon, size: 18);

  @override
  Widget build(BuildContext context) {
    final buttons = <Widget>[
      if (status == 'occupied')
        OutlinedButton.icon(
            icon: _icon('notice', Icons.event_busy_outlined),
            label: const Text('Notice given'),
            onPressed: _tap(context, 'notice')),
      if (status == 'notice')
        OutlinedButton.icon(
            icon: _icon('occupied', Icons.undo),
            label: const Text('Notice withdrawn'),
            onPressed: _tap(context, 'occupied')),
      if (status == 'occupied' || status == 'notice')
        OutlinedButton.icon(
            icon: _icon('vacant', Icons.logout),
            label: const Text('Moved out'),
            onPressed: _tap(context, 'vacant')),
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

class VacanciesScreen extends StatefulWidget {
  final DocumentReference agency;
  const VacanciesScreen({super.key, required this.agency});
  @override
  State<VacanciesScreen> createState() => _VacanciesScreenState();
}

class _VacanciesScreenState extends State<VacanciesScreen> {
  // Kept in state: a new stream on every build would resubscribe in a loop.
  late final _units = widget.agency.collection('units').where('status', whereIn: ['vacant', 'notice', 'repair']).liveSnapshots();

  DocumentReference get agency => widget.agency;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _units,
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('Could not load vacancies: ${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final list = snap.data!.docs.map(Vacancy.fromDoc).toList();
        return VacanciesView(
          vacancies: list,
          top: LeasesEnding(agency: agency),
          actions: VacancyActions(
            open: (v) => showUnitDetail(context, unit: v.unit, agency: agency),
            let: (v) => showDialog(
                context: context,
                builder: (_) => LetUnitDialog(agency: agency, unitId: v.code, baseRentCents: v.unit.baseRentCents, depositCents: v.unit.depositCents)),
            advertise: (v) async {
              if (await _call(context, 'publishUnitListing', {'agencyId': agency.id, 'unitId': v.code, 'description': ''}) == null &&
                  context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${v.code} is on the listing app.')));
              }
            },
            takeDown: (v) async {
              if (await _call(context, 'withdrawUnitListing', {'agencyId': agency.id, 'unitId': v.code}) == null && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${v.code} is off the listing app.')));
              }
            },
            setStatus: (v, to) => changeUnitStatus(context, agency: agency, unitId: v.code, from: v.status, to: to),
          ),
        );
      },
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
    return AppDialog(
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
/// Shows the five soonest; the rest open on request, so a big portfolio doesn't push the vacancies off the page.
class LeasesEnding extends StatefulWidget {
  final DocumentReference agency;
  const LeasesEnding({super.key, required this.agency});
  @override
  State<LeasesEnding> createState() => _LeasesEndingState();
}

class _LeasesEndingState extends State<LeasesEnding> {
  static const _first = 5;
  late final _leases = widget.agency
      .collection('leases')
      .where('status', isEqualTo: 'active')
      .where('endDate', isLessThanOrEqualTo: DateTime.now().add(const Duration(days: 60)).toIso8601String().substring(0, 10))
      .liveSnapshots();
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _leases,
      builder: (context, snap) {
        final docs = [...?snap.data?.docs]..sort((a, b) => (a['endDate'] as String).compareTo(b['endDate']));
        if (docs.isEmpty) return const SizedBox.shrink();
        final b = context.brand;
        final shown = _all ? docs : docs.take(_first).toList();
        return Panel(
          color: const Color(0xFFFFFAEE),
          title: 'Leases ending soon',
          subtitle: '${docs.length} in the next 60 days: renew, or plan the move-out',
          action: docs.length > _first
              ? TextButton(
                  onPressed: () => setState(() => _all = !_all), child: Text(_all ? 'Show fewer' : 'Show all ${docs.length}'))
              : Icon(Icons.event_note_outlined, color: b.accentText),
          child: Column(children: [
            for (final (i, d) in shown.indexed) ...[
              if (i > 0) const Divider(height: 1),
              () {
                final end = d['endDate'] as String;
                final left = daysFromToday(DateTime.parse(end));
                return ListRow(
                  leading: CodeBadge(d['unitId']),
                  title: 'Ends ${friendlyDay(end)}',
                  subtitle: [d.data()['tenantName'], d.data()['propertyName']].whereType<String>().join(' · '),
                  trailing: StatusPill(label: relativeDays(left), color: left < 14 ? b.danger : b.warning),
                );
              }(),
            ],
          ]),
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
  Widget build(BuildContext context) => AppDialog(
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
  Widget build(BuildContext context) => AppDialog(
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
