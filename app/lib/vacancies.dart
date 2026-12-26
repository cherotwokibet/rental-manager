import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'call_error.dart';
import 'advertise.dart';
import 'charges_editor.dart';
import 'main.dart' show demoControls;
import 'models.dart';
import 'payments.dart' show billsWaterByMeter, callSure, meterBefore, MoveOutDialog, parseAmount;
import 'tenancy_terms.dart';
import 'ui/date_picker.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'statements.dart' show functions;
import 'board.dart' show showUnitDetail;
import 'ui/format.dart' show friendlyDay, relativeDays, daysFromToday;
import 'vacancies_view.dart';
import 'ui/live.dart';
import 'tenant_identity.dart';
import 'water.dart' show handoverLine, MeterBefore, meterHelp;

export 'vacancies_view.dart' show daysVacant, rentLostCents;

Future<String?> _call(BuildContext context, String name, Map<String, dynamic> data) async {
  try {
    await functions.httpsCallable(name).call(data);
    return null;
  } on FirebaseFunctionsException catch (e) {
    final msg = e.plain;
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    return msg;
  }
}

/// Moves a unit to another status, asking first where it matters: the move-out
/// date for a notice, a confirmation for a move-out. Returns whether it was saved.
Future<bool> changeUnitStatus(BuildContext context,
    {required DocumentReference agency, required String unitId, required String from, required String to}) async {
  String? moveOut;
  num? waterM3;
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
    final metered = await billsWaterByMeter(agency, unitId).catchError((_) => false);
    if (!context.mounted) return false;
    final meter = metered ? await meterBefore(agency.id, unitId) : null;
    if (!context.mounted) return false;
    final r = await showDialog<({num? waterM3})>(context: context, builder: (_) => MoveOutDialog(unitId: unitId, metered: metered, meter: meter));
    if (r == null) return false;
    waterM3 = r.waterM3;
  }
  if (!context.mounted) return false;
  final messenger = ScaffoldMessenger.of(context);
  try {
    final saved = await callSure(context, 'updateUnitStatus', {
      'agencyId': agency.id,
      'unitId': unitId,
      'to': to,
      'moveOutDate': ?moveOut,
      'waterM3': ?waterM3,
    }, 'waterSure');
    // The meter number was wrong: ask for it again.
    if (saved == null) return context.mounted && await changeUnitStatus(context, agency: agency, unitId: unitId, from: from, to: to);
  } on FirebaseFunctionsException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.plain)));
    return false;
  }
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
  /// The change being made, from the tap on: every button waits for it, so a second tap cannot send it twice.
  String? _busy;

  DocumentReference get agency => widget.agency;
  String get unitId => widget.unitId;
  String get status => widget.status;

  Future<void> _change(BuildContext context, String to) async {
    setState(() => _busy = to);
    await changeUnitStatus(context, agency: agency, unitId: unitId, from: status, to: to);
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

  /// Only office admins advertise, or connect Realtor Platform.
  final bool isAdmin;
  const VacanciesScreen({super.key, required this.agency, required this.isAdmin});
  @override
  State<VacanciesScreen> createState() => _VacanciesScreenState();
}

class _VacanciesScreenState extends State<VacanciesScreen> {
  // Kept in state: a new stream on every build would resubscribe in a loop.
  late final _units = widget.agency.collection('units').where('status', whereIn: ['vacant', 'notice', 'repair']).liveSnapshots();

  late final _agency = widget.agency.withConverter<Map<String, dynamic>>(fromFirestore: (d, _) => d.data() ?? {}, toFirestore: (m, _) => m).liveSnapshots();

  DocumentReference get agency => widget.agency;

  @override
  Widget build(BuildContext context) => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: _agency,
        builder: (context, snap) => _page(context, ListingApp.from(snap.data?.data())),
      );

  Widget _page(BuildContext context, ListingApp? app) {
    Future<void> advert(Vacancy v) => showDialog(context: context, builder: (_) => AdvertiseDialog(agency: agency, vacancy: v, app: app!));
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _units,
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('Could not load vacancies: ${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final list = snap.data!.docs.map(Vacancy.fromDoc).toList();
        return VacanciesView(
          vacancies: list,
          subtitle: app == null
              ? (demoControls ? null : 'Empty units, repairs and tenants on notice.')
              : 'Empty units, repairs and tenants on notice. Advertised units show on Realtor Platform for ${app.agencyName}.',
          headerActions: [if (widget.isAdmin) ListingAppButton(agency: agency, app: app)],
          top: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (app?.problem != null) ListingAppProblem(agency: agency, app: app!, isAdmin: widget.isAdmin),
            LeasesEnding(agency: agency),
          ]),
          actions: VacancyActions(
            // The demo has a pretend listing app until a real one is connected.
            canAdvertise: widget.isAdmin && (app != null || demoControls),
            open: (v) => showUnitDetail(context, unit: v.unit, agency: agency),
            let: (v) => showDialog(
                context: context,
                builder: (_) => LetUnitDialog(agency: agency, unitId: v.code, baseRentCents: v.unit.baseRentCents, depositCents: v.unit.depositCents)),
            editAdvert: app == null ? null : advert,
            openListing: app == null ? null : (v) => launchUrl(Uri.parse(v.advert!.url!), mode: LaunchMode.externalApplication),
            advertise: app != null ? advert : (v) async {
              if (await _call(context, 'publishUnitListing', {'agencyId': agency.id, 'unitId': v.code, 'description': ''}) == null &&
                  context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${v.code} is on the listing app.')));
              }
            },
            takeDown: (v) async {
              final messenger = ScaffoldMessenger.of(context);
              try {
                final r = await functions.httpsCallable('withdrawUnitListing').call({'agencyId': agency.id, 'unitId': v.code});
                messenger.showSnackBar(SnackBar(
                    content: Text((r.data as Map)['withdrawn'] == true
                        ? '${v.code} is off the listing app.'
                        : 'Realtor Platform did not answer. ${v.code} comes down as soon as it does.')));
              } on FirebaseFunctionsException catch (e) {
                messenger.showSnackBar(SnackBar(content: Text(e.plain)));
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
  /// The unit's usual charges, loaded below; staff can change them for this tenant.
  final _charges = ChargesController();
  /// Asked for only where water is billed by meter.
  final _water = TextEditingController();
  bool _metered = false;
  MeterBefore? _meter;
  /// Let ahead of time: the meter is read on the day they move in.
  bool get _later => _d(_start).compareTo(_d(DateTime.now())) > 0;
  DateTime _start = DateTime.now();
  DateTime? _end;
  bool _busy = false;
  String? _error;
  /// "Same person": the unit is let to someone who rents (or rented) with the agency, on their one record.
  TenantMatch? _same;
  bool _searching = false;
  /// The details typed are another tenant's (from the server).
  ClashInfo? _clash;

  String _d(DateTime d) => d.toIso8601String().substring(0, 10);

  void _useSame(TenantMatch m) => setState(() {
        _same = m;
        _searching = false;
        _clash = null;
        _error = null;
        _name.text = m.name;
        _phone.text = m.localPhone;
        _email.text = m.email ?? '';
        _id.text = m.idNumber ?? '';
      });

  void _notSame() => setState(() {
        _same = null;
        for (final c in [_name, _phone, _email, _id]) {
          c.clear();
        }
      });

  /// "Yes, same person" on a clash (offered only when the names match): let the unit to
  /// their record with the details as typed; the server checks they are the record's own.
  Future<void> _sameFromClash(Clash c) async {
    final m = TenantMatch({'tenantId': c.tenantId, 'name': c.name, 'units': c.units, 'formerUnits': c.formerUnits});
    setState(() => _same = m);
    final ok = await _save();
    if (!ok && mounted) setState(() => _same = null);
  }

  String _typed() => [_name, _phone, _email, _id].map((c) => c.text.trim().toLowerCase()).join('|');
  String? _clashedWith;
  /// Changing the name or details that clashed turns "Let unit" back on.
  void _detailsChanged() {
    if (_clash != null && _typed() != _clashedWith) setState(() => _clash = null);
  }

  @override
  void initState() {
    super.initState();
    for (final c in [_name, _phone, _email, _id]) {
      c.addListener(_detailsChanged);
    }
    widget.agency.collection('units').doc(widget.unitId).get().then((u) {
      if (mounted && _charges.lines.isEmpty) _charges.load(u.data()?['charges']);
    });
    billsWaterByMeter(widget.agency, widget.unitId).then((m) async {
      if (!mounted || !m) return;
      setState(() => _metered = true);
      final before = await meterBefore(widget.agency.id, widget.unitId);
      if (mounted) setState(() => _meter = before);
    }, onError: (_) {});
  }

  @override
  void dispose() {
    _charges.dispose();
    _water.dispose();
    super.dispose();
  }

  Future<bool> _save({bool takeFromFormer = false}) async {
    setState(() {
      _busy = true;
      _error = null;
      _clash = null;
    });
    try {
      final r = await callSure(context, 'letUnit', {
        if (_same != null) 'tenantId': _same!.tenantId,
        if (takeFromFormer) 'takeFromFormer': true,
        'agencyId': widget.agency.id,
        'unitId': widget.unitId,
        'tenantName': _name.text.trim(),
        'phone': _phone.text.trim(),
        'idNumber': _id.text.trim(),
        'email': _email.text.trim(),
        'rentKes': num.tryParse(_rent.text.replaceAll(',', '')) ?? 0,
        'depositKes': num.tryParse(_deposit.text.replaceAll(',', '')) ?? 0,
        'charges': _charges.toPayload(),
        if (_metered && !_later) 'waterM3': ?parseAmount(_water.text),
        'startDate': _d(_start),
        'endDate': _end == null ? null : _d(_end!),
      }, 'waterSure');
      if (r == null) return false;
      if (!mounted) return true;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('${widget.unitId} let${_same != null ? ' to ${_same!.name}' : ''}. Move-in bill ${kes((r['moveInCents'] as num).toInt())} (deposit and first month).')));
      return true;
    } on FirebaseFunctionsException catch (e) {
      final clash = ClashInfo.from(e);
      _clashedWith = _typed();
      setState(() => clash != null ? _clash = clash : _error = e.plain);
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final askMeter = _metered && !_later;
    final meterTyped = _water.text.trim().isNotEmpty;
    final m3 = parseAmount(_water.text);
    final meterLine = _meter == null ? null : handoverLine(_meter!, m3, leaving: false);
    final meterWrong = askMeter && meterTyped && (m3 == null || m3 < 0 || meterLine?.wrong == true);
    return AppDialog(
      title: Text('Let ${widget.unitId}'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (_same != null)
              _SamePersonCard(match: _same!, onChange: _busy ? null : _notSame)
            else if (_searching) ...[
              SamePersonSearch(agencyId: widget.agency.id, onPick: _useSame),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(onPressed: () => setState(() => _searching = false), child: const Text('A new tenant instead')),
              ),
            ] else
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const Key('find-same-person'),
                  onPressed: _busy ? null : () => setState(() => _searching = true),
                  icon: const Icon(Icons.person_search_outlined, size: 18),
                  label: const Text('Rents another unit with us, or rented before? Find them'),
                ),
              ),
            if (!_searching) ...[
              TextField(controller: _name, enabled: _same == null, decoration: const InputDecoration(labelText: 'Tenant name')),
              TextField(
                  controller: _phone,
                  enabled: _same == null,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: 'Phone (M-Pesa number)', hintText: '0712 345678')),
              TextField(
                  controller: _email,
                  enabled: _same == null,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(labelText: 'Email (optional, for invoice PDFs)')),
              TextField(controller: _id, enabled: _same == null, decoration: const InputDecoration(labelText: 'ID number (optional)')),
              if (_same == null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Each tenant\'s phone, email and ID number must be their own.', style: t.bodySmall),
                ),
              // Right under the details it is about, so it is seen without scrolling.
              if (_clash != null)
                ClashPanel(
                  info: _clash!,
                  busy: _busy,
                  onSamePerson: _sameFromClash,
                  onDifferentPerson: () => _save(takeFromFormer: true),
                  actionLabel: 'Let unit',
                ),
            ],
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
            ChargesEditor(
              agency: widget.agency,
              controller: _charges,
              note: 'From the unit\'s usual charges; change them for this tenant if agreed. Billed with rent every month.',
            ),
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
            if (_metered && _later)
              Text('Read the water meter on the day they move in. Until then it waits on the caretaker\'s Meters page.', style: t.bodySmall),
            if (askMeter) ...[
              TextField(
                key: const Key('let-water'),
                controller: _water,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                    labelText: 'Number on the water meter at move-in', helperText: 'They pay for water from here on. $meterHelp', helperMaxLines: 2),
                onChanged: (_) => setState(() {}),
              ),
              if (meterLine != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(meterLine.text,
                      key: const Key('let-water-line'),
                      style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: meterLine.warn ? context.brand.warning : null)),
                ),
            ],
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
        // Off while the details are another tenant's: "Same person" (when the names match) or new details.
        FilledButton(
            key: const Key('let-unit-save'),
            onPressed: _busy || _searching || _clash != null || meterWrong ? null : () => _save(),
            child: Text(askMeter && !meterTyped ? 'Let unit, read meter later' : 'Let unit')),
      ],
    );
  }
}

/// The person picked with "Same person": their units now, and a way back to a new tenant.
class _SamePersonCard extends StatelessWidget {
  final TenantMatch match;
  final VoidCallback? onChange;
  const _SamePersonCard({required this.match, required this.onChange});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return Container(
      key: const Key('same-person-card'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(color: b.primarySoft, borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        Icon(Icons.how_to_reg_outlined, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Same person: ${match.name}', style: t.titleSmall),
            Text('${match.where}. This unit joins their record: one phone, email and statement contact for all their units.',
                style: t.bodySmall),
          ]),
        ),
        TextButton(onPressed: onChange, child: const Text('Change')),
      ]),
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
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    StatusPill(label: relativeDays(left), color: left < 14 ? b.danger : b.warning),
                    TextButton(
                      key: Key('renew-${d.id}'),
                      onPressed: () => openTenancyTerms(context, widget.agency, leaseId: d.id, unitId: d['unitId'], renew: true),
                      child: const Text('Renew'),
                    ),
                  ]),
                );
              }(),
            ],
          ]),
        );
      },
    );
  }
}


/// A tenant's monthly charges besides rent (service charge, garbage, security…), from the next bill.
class ChargesDialog extends StatefulWidget {
  final DocumentReference agency;
  final String leaseId, unitId;
  const ChargesDialog({super.key, required this.agency, required this.leaseId, required this.unitId});
  @override
  State<ChargesDialog> createState() => _ChargesDialogState();
}

class _ChargesDialogState extends State<ChargesDialog> {
  final _charges = ChargesController();
  bool _loaded = false, _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.agency.collection('leases').doc(widget.leaseId).get().then((l) {
      if (!mounted) return;
      _charges.load(l.data()?['charges']);
      setState(() => _loaded = true);
    });
  }

  @override
  void dispose() {
    _charges.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await functions.httpsCallable('updateLeaseCharges').call({
        'agencyId': widget.agency.id,
        'leaseId': widget.leaseId,
        'charges': _charges.toPayload(),
      });
      if (mounted) Navigator.pop(context);
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AppDialog(
        title: Text('Monthly charges · ${widget.unitId}'),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: !_loaded
              ? const LinearProgressIndicator()
              : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  ChargesEditor(
                    agency: widget.agency,
                    controller: _charges,
                    title: 'Besides rent',
                    note: 'Added to the monthly bill with rent, starting with the next one. Remove a charge to stop it.',
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ),
                ]),
        ),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const Key('charges-save'), onPressed: _busy || !_loaded ? null : _save, child: const Text('Save')),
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
      setState(() => _error = e.plain);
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
