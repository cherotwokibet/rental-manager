import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart' show FirebaseFunctionsException;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'call_error.dart';
import 'caretaker_view.dart';
import 'models.dart';
import 'ui/building_picker.dart' show pickBuilding, BuildingChoice;
import 'tenant_statement.dart' show showStatementMaker;
import 'board.dart' show LiveUnit;
import 'ui/date_picker.dart' show formatMonth, formatDay;
import 'ui/format.dart';
import 'ui/theme.dart';
import 'ui/resident_shell.dart';
import 'ui/widgets.dart';
import 'complaints.dart';
import 'repairs.dart';
import 'agreements.dart' show MyAgreementsCard;
import 'tenancy_notices.dart' show CaretakerNoticesCard, NoticeBanner;
import 'vacancies.dart' show StatusActions;
import 'ui/live.dart';
import 'payments.dart' show callFunction, callSure, meterBefore;
import 'water.dart';

String thisPeriod() {
  final n = DateTime.now();
  return '${n.year}-${n.month.toString().padLeft(2, '0')}';
}

/// The period [months] before [period] (YYYY-MM).
String periodMonthsBack(String period, int months) {
  final y = int.parse(period.substring(0, 4)), m = int.parse(period.substring(5, 7));
  final d = DateTime(y, m - months);
  return '${d.year}-${d.month.toString().padLeft(2, '0')}';
}

/// The caretaker's app: their buildings, each building's units, meter
/// readings and repairs. Readings are written straight to Firestore so they
/// save offline and sync later.
///
/// With more than one building there is a Buildings page (what each needs,
/// a page at a time) and a "Change" bar to switch building from anywhere.
class CaretakerHome extends StatelessWidget {
  final String agencyId;

  /// From the sign-in token. ['*'] is every building in the agency, new ones included.
  final List<String> propertyIds;
  const CaretakerHome({super.key, required this.agencyId, required this.propertyIds});

  @override
  Widget build(BuildContext context) {
    if (!propertyIds.contains('*')) return _CaretakerApp(agencyId: agencyId, propertyIds: propertyIds);
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance.collection('agencies').doc(agencyId).collection('properties').snapshots(),
      builder: (context, s) {
        if (s.hasError) return Scaffold(body: Center(child: Text('${s.error}')));
        if (!s.hasData) return const Scaffold(body: Center(child: CircularProgressIndicator()));
        final docs = s.data!.docs.where((d) => d.data()['archived'] != true).toList()
          ..sort((a, b) => '${a.data()['name'] ?? a.id}'.toLowerCase().compareTo('${b.data()['name'] ?? b.id}'.toLowerCase()));
        if (docs.isEmpty) return const Scaffold(body: Center(child: Text('No buildings yet. The office adds them.')));
        return _CaretakerApp(
          agencyId: agencyId,
          propertyIds: [for (final d in docs) d.id],
          names: {for (final d in docs) d.id: '${d.data()['name'] ?? d.id}'},
        );
      },
    );
  }
}

class _CaretakerApp extends StatefulWidget {
  final String agencyId;
  final List<String> propertyIds;

  /// Building names when already loaded (All buildings), so no listener each.
  final Map<String, String>? names;
  const _CaretakerApp({required this.agencyId, required this.propertyIds, this.names});
  @override
  State<_CaretakerApp> createState() => _CaretakerHomeState();
}

/// The latest value of one Firestore listener, kept while the app is open so
/// going back to a building shows it at once.
class _Live<T> extends ValueNotifier<T?> {
  _Live(Stream<T> stream) : super(null) {
    _sub = stream.listen((v) => value = v, onError: (Object e) => error = e);
  }
  late final StreamSubscription<T> _sub;
  Object? error;
  @override
  void dispose() {
    _sub.cancel();
    super.dispose();
  }
}

class _CaretakerHomeState extends State<_CaretakerApp> {
  bool get _many => widget.propertyIds.length > 1;
  // Many buildings: 0 Buildings, 1 Units, 2 Meters, 3 Repairs, 4 Complaints. One building: no Buildings page.
  late int _tab = _many ? 0 : 1;
  late String _property = widget.propertyIds.first;
  late final agency = FirebaseFirestore.instance.collection('agencies').doc(widget.agencyId);
  final _live = <String, _Live<Object>>{};

  _Live<Object> _watch(String key, Stream<Object> Function() open) => _live.putIfAbsent(key, () {
    final l = _Live<Object>(open());
    l.addListener(_changed);
    return l;
  });

  var _queued = false;
  // Many listeners can fire together (a building's units, readings, repairs): one rebuild a frame.
  void _changed() {
    if (_queued || !mounted) return;
    _queued = true;
    // Asks for a frame too: on a still screen a post-frame callback waits until the next touch.
    WidgetsBinding.instance.scheduleFrameCallback((_) {
      _queued = false;
      if (mounted) setState(() {});
    });
  }

  @override
  void initState() {
    super.initState();
    _load(_property);
  }

  @override
  void dispose() {
    for (final l in _live.values) {
      l.dispose();
    }
    super.dispose();
  }

  // Complaints the caretaker may see: their building, and not office-only (the rules check both).
  Query<Map<String, dynamic>> _complaintQuery(String p) => agency
      .collection('complaints')
      .where('propertyId', isEqualTo: p)
      .where('caretakerCanSee', isEqualTo: true)
      .orderBy('createdAt', descending: true);

  int _newComplaints(String p) {
    final q = _watch('complaints:$p', () => _complaintQuery(p).snapshots()).value as QuerySnapshot<Map<String, dynamic>>?;
    return (q?.docs ?? []).where((d) => d.data()['status'] == 'open').length;
  }

  Query<Map<String, dynamic>> _unitsQuery(String p) => agency.collection('units').where('propertyId', isEqualTo: p).orderBy('code');

  /// Starts the listeners for a building's figures (once).
  void _load(String p) {
    _watch('units:$p', () => _unitsQuery(p).snapshots());
    _watch(
      'read:$p',
      () => agency.collection('meterReadings').where('propertyId', isEqualTo: p).where('period', isEqualTo: thisPeriod()).snapshots(),
    );
    // The rules let a caretaker read repairs one building at a time.
    _watch(
      'repairs:$p',
      () => agency
          .collection('repairs')
          .where('propertyId', isEqualTo: p)
          .where('status', whereIn: const ['open', 'in_progress'])
          .snapshots(),
    );
  }

  String _name(String p) => widget.names?[p] ?? _nameDoc(p)?.data()?['name'] as String? ?? (_nameDoc(p) == null ? '…' : p);
  DocumentSnapshot<Map<String, dynamic>>? _nameDoc(String p) =>
      _watch('name:$p', () => agency.collection('properties').doc(p).snapshots()).value as DocumentSnapshot<Map<String, dynamic>>?;

  CaretakerBuilding _summary(String p) {
    final units = _live['units:$p']?.value as QuerySnapshot<Map<String, dynamic>>?;
    final read = _live['read:$p']?.value as QuerySnapshot<Map<String, dynamic>>?;
    final repairs = _live['repairs:$p']?.value as QuerySnapshot<Map<String, dynamic>>?;
    if (units == null || read == null || repairs == null) return CaretakerBuilding(id: p, name: _name(p));
    return CaretakerBuilding.of(
      id: p,
      name: _name(p),
      units: units.docs.map(Unit.fromDoc).toList(),
      readThisMonth: {for (final r in read.docs) r.data()['unitId'] as String},
      openRepairs: repairs.size,
    );
  }

  void _open(String p, {int? tab}) {
    _load(p);
    setState(() {
      _property = p;
      if (tab != null) _tab = tab;
    });
  }

  Future<void> _change() async {
    final picked = await pickBuilding(
      context,
      [
        for (final p in widget.propertyIds)
          () {
            final s = _summary(p);
            return BuildingChoice(
              id: p,
              name: s.name,
              detail: s.loaded ? '${nOf(s.units, 'unit')}${s.metersLeft > 0 ? ' · ${nOf(s.metersLeft, 'meter')} to read' : ''}' : '',
              trailing: s.loaded && s.openRepairs > 0 ? nOf(s.openRepairs, 'repair') : null,
              rank: s.loaded ? s.openRepairs * 1000 + s.metersLeft : null,
            );
          }(),
      ],
      _property,
      allDetail: 'All ${widget.propertyIds.length} on one page, with what each needs',
      rankLabel: 'Needs most work',
    );
    if (picked == null || !mounted) return;
    if (picked.isEmpty) {
      setState(() => _tab = 0);
    } else {
      _open(picked, tab: _tab == 0 ? 1 : null);
    }
  }

  @override
  Widget build(BuildContext context) {
    // All buildings: one may be added or archived while the app is open.
    if (!widget.propertyIds.contains(_property)) _property = widget.propertyIds.first;
    if (!_many && _tab == 0) _tab = 1;
    final user = FirebaseAuth.instance.currentUser;
    final here = _summary(_property);
    final onBuildings = _many && _tab == 0;
    final bar = CaretakerBuildingBar(
      name: here.name,
      detail: here.loaded ? '${nOf(here.units, 'unit')} · ${nOf(widget.propertyIds.length, 'building')} in all' : '',
      onChange: _change,
      compact: isPhone(context),
    );
    final places = [
      if (_many) const ResidentPlace(icon: Icons.apartment_outlined, selectedIcon: Icons.apartment, label: 'Buildings'),
      const ResidentPlace(icon: Icons.door_front_door_outlined, selectedIcon: Icons.door_front_door, label: 'Units'),
      const ResidentPlace(icon: Icons.water_drop_outlined, selectedIcon: Icons.water_drop, label: 'Meters'),
      ResidentPlace(icon: Icons.handyman_outlined, selectedIcon: Icons.handyman, label: 'Repairs', badge: here.openRepairs),
      ResidentPlace(icon: Icons.forum_outlined, selectedIcon: Icons.forum, label: 'Complaints', badge: _newComplaints(_property)),
    ];
    final offset = _many ? 0 : 1;
    final units = _unitsQuery(_property);
    return ResidentShell(
      title: 'Caretaker',
      subtitle: Text(onBuildings ? '${widget.propertyIds.length} buildings' : here.name),
      roleLabel: 'Caretaker',
      footerName: user?.displayName ?? user?.email ?? user?.phoneNumber ?? 'Caretaker',
      footerLine: _many ? '${widget.propertyIds.length} buildings' : 'Caretaker',
      places: places,
      selected: _tab - offset,
      onSelect: (i) => setState(() => _tab = i + offset),
      onSignOut: FirebaseAuth.instance.signOut,
      phoneBottom: _many && !onBuildings ? PreferredSize(preferredSize: const Size.fromHeight(52), child: bar) : null,
      sideExtra: _many && !onBuildings
          ? Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SideMenuHeading('Working in'),
                  _SideBuilding(name: here.name, detail: here.loaded ? nOf(here.units, 'unit') : '', onChange: _change),
                ],
              ),
            )
          : null,
      body: switch (_tab) {
        0 => CaretakerBuildingsView(
          buildings: [for (final p in widget.propertyIds) _summary(p)],
          current: _property,
          period: thisPeriod(),
          onOpen: (p) => _open(p, tab: 1),
          onShown: _load,
          onNeedAll: () => widget.propertyIds.forEach(_load),
        ),
        1 => _Units(key: ValueKey('u$_property'), agency: agency, agencyId: widget.agencyId, propertyId: _property, query: units),
        2 => _Readings(key: ValueKey('r$_property'), agency: agency, propertyId: _property, units: units),
        3 => _Repairs(key: ValueKey('p$_property'), agency: agency, propertyId: _property),
        _ => ResidentPage(
            key: ValueKey('c$_property'),
            title: 'Complaints',
            subtitle: 'From tenants in this building: noise, security, rubbish, services. '
                'Complaints about bills or staff go to the office only.',
            maxWidth: 860,
            children: [
              ComplaintList(
                agency: agency,
                query: _complaintQuery(_property),
                viewer: ComplaintViewer.caretaker,
                filter: (c) => c['status'] != 'closed',
                emptyWidget: const Panel(
                  child: FriendlyEmpty(
                    icon: Icons.forum_outlined,
                    title: 'No open complaints',
                    line: 'When a tenant here complains about noise, security or rubbish, it shows here.',
                  ),
                ),
              ),
            ],
          ),
      },
    );
  }
}

/// The building being worked in, in the side menu, with a Change button.
class _SideBuilding extends StatelessWidget {
  const _SideBuilding({required this.name, required this.detail, required this.onChange});
  final String name, detail;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 6),
      decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusMd)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
          if (detail.isNotEmpty) Text(detail, style: t.bodySmall),
          TextButton.icon(
            key: const Key('side-change-building'),
            style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4)),
            onPressed: onChange,
            icon: const Icon(Icons.swap_horiz_rounded, size: 18),
            label: const Text('Change building'),
          ),
        ],
      ),
    );
  }
}

class _Units extends StatefulWidget {
  final DocumentReference agency;
  final String propertyId, agencyId;
  final Query<Map<String, dynamic>> query;
  const _Units({super.key, required this.agency, required this.agencyId, required this.propertyId, required this.query});
  @override
  State<_Units> createState() => _UnitsState();
}

class _UnitsState extends State<_Units> {
  late final _stream = widget.query.liveSnapshots();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _stream,
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        return CaretakerUnitsView(
          buildingId: widget.propertyId,
          units: snap.data!.docs.map(Unit.fromDoc).toList(),
          onOpen: (u) => _unitSheet(context, u),
          header: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CaretakerNoticesCard(agency: widget.agency, propertyId: widget.propertyId),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const Key('caretaker-agreements'),
                  icon: const Icon(Icons.description_outlined, size: 18),
                  label: const Text('My agreement and house rules'),
                  onPressed: () => showAdaptiveSheet(
                    context,
                    builder: (_) => SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: MyAgreementsCard(agencyId: widget.agencyId, tenant: false),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  /// The unit's sheet follows the unit live, so after a status change its
  /// buttons and label update at once and the same change can't be sent twice.
  void _unitSheet(BuildContext context, Unit unit) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    showAdaptiveSheet(context, builder: (_) => LiveUnit(unit: unit, agency: widget.agency, builder: (u) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  CodeBadge(u.code, width: 72),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(u.tenantName ?? 'No tenant', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                        Text(
                          [
                            if (u.floor != null && u.floor!.trim().isNotEmpty) floorLabel(u.floor!),
                            u.propertyName,
                          ].where((s) => s.isNotEmpty).join(' · '),
                          style: t.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  StatusPill(label: u.statusLabel, color: u.occupied ? b.success : b.textMuted),
                ],
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusMd)),
                child: Column(
                  children: [
                    if (u.baseRentCents > 0) _kv(t, 'Rent', '${kes(u.baseRentCents)} a month'),
                    if (u.occupied)
                      _kv(
                        t,
                        'Balance',
                        u.balance.totalCents > 0
                            ? '${kes(u.balance.totalCents)} · ${u.balance.ageing(DateTime.now()).label.toLowerCase()}'
                            : (u.balance.totalCents < 0 ? '${kes(-u.balance.totalCents)} paid ahead' : 'Paid up'),
                      ),
                    if (u.balance.oldestUnpaidPeriod != null && u.balance.totalCents > 0)
                      _kv(t, 'Unpaid since', formatMonth(u.balance.oldestUnpaidPeriod!)),
                    if (u.moveOutDate != null && u.status == 'notice') _kv(t, 'Moves out', formatDay(DateTime.parse(u.moveOutDate!))),
                  ],
                ),
              ),
              if (u.legalNotice != null) ...[const SizedBox(height: 10), NoticeBanner(notice: u.legalNotice!)],
              const SizedBox(height: 16),
              StatusActions(agency: widget.agency, unitId: u.code, status: u.status),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.build_outlined),
                label: const Text('Report a repair'),
                onPressed: () {
                  Navigator.pop(context);
                  showAdaptiveSheet(
                    context,
                    builder: (_) => ReportRepairSheet(agency: widget.agency, unitId: u.code, byStaff: true),
                  );
                },
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const Key('caretaker-statement'),
                icon: const Icon(Icons.picture_as_pdf_outlined),
                label: const Text('Statement'),
                onPressed: () {
                  Navigator.pop(context);
                  showStatementMaker(context, agencyId: widget.agency.id, unitId: u.code, leaseId: u.leaseId ?? u.lastLeaseId);
                },
              ),
            ],
          ),
        ),
      )),
    );
  }

  Widget _kv(TextTheme t, String k, String v) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        Expanded(child: Text(k, style: t.bodyMedium)),
        Text(v, style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
      ],
    ),
  );
}

class _Readings extends StatefulWidget {
  final DocumentReference agency;
  final String propertyId;
  final Query<Map<String, dynamic>> units;
  const _Readings({super.key, required this.agency, required this.propertyId, required this.units});
  @override
  State<_Readings> createState() => _ReadingsState();
}

class _ReadingsState extends State<_Readings> {
  late final _units = widget.units.liveSnapshots();
  // Only the last few months: enough for each unit's previous reading, and
  // the download stays small however long the building has been on the system.
  late final _readings = widget.agency
      .collection('meterReadings')
      .where('propertyId', isEqualTo: widget.propertyId)
      .where('period', isGreaterThanOrEqualTo: periodMonthsBack(thisPeriod(), 6))
      .snapshots(includeMetadataChanges: true);
  late final _property = widget.agency.collection('properties').doc(widget.propertyId).liveSnapshots();

  void _save(Unit u, String period, double v) {
    // No await on the write: with no signal it is saved on the phone and sent when back online.
    widget.agency
        .collection('meterReadings')
        .doc('${u.code}_$period')
        .set({
          'unitId': u.code,
          'propertyId': widget.propertyId,
          'period': period,
          'readingM3': v,
          'readAt': DateTime.now().toUtc().toIso8601String(),
          'by': FirebaseAuth.instance.currentUser!.uid,
        })
        .catchError((Object e) {
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Not saved: $e')));
        });
  }

  /// Enters readings one unit after another (Save and next), in [todo]'s order.
  Future<void> _enter(List<MeterRow> todo, String period) async {
    for (var i = 0; i < todo.length; i++) {
      final r = todo[i];
      final got = await showAdaptiveSheet<(double, bool)>(
        context,
        builder: (_) => ReadingSheet(row: r, period: period, hasNext: i + 1 < todo.length),
      );
      if (got == null || !mounted) return;
      _save(r.unit, period, got.$1);
      if (!got.$2) return;
    }
  }

  /// The number looked wrong: a new one replaces it, the same one confirms it. Needs signal.
  Future<void> _readAgain(MeterRow r, String period) async {
    final got = await showAdaptiveSheet<(double, bool)>(context, builder: (_) => ReadingSheet(row: r, period: period, hasNext: false));
    if (got == null || !mounted) return;
    final m = ScaffoldMessenger.of(context);
    try {
      final a = await callFunction('readMeterAgain', {'agencyId': widget.agency.id, 'unitId': r.unit.code, 'period': period, 'readingM3': got.$1});
      final units = a['units'] as num?;
      m.showSnackBar(SnackBar(
          content: Text(a['status'] == 'check' ? '${a['reason']}' : '${r.unit.code} saved${units == null ? '' : ': ${unitsText(units)} used'}.')));
    } on FirebaseFunctionsException catch (e) {
      m.showSnackBar(SnackBar(content: Text(e.code == 'unavailable' || e.code == 'internal' ? 'No signal. Try again when you are online.' : e.plain)));
    }
  }

  /// The tenant change whose meter is being loaded or saved, so a second tap does nothing.
  MeterDue? _dueBusy;

  /// The number at a move-out or move-in. Needs signal: water waiting for it is billed at once.
  Future<void> _readDue(MeterDue d) async {
    setState(() => _dueBusy = d);
    var again = true;
    while (again && mounted) {
      again = await _askDue(d);
    }
    if (mounted) setState(() => _dueBusy = null);
  }

  /// One go at it. True when the number was wrong and should be typed again.
  Future<bool> _askDue(MeterDue d) async {
    final before = await meterBefore(widget.agency.id, d.unit.code, day: d.day);
    if (!mounted) return false;
    final got = await showAdaptiveSheet<(double, bool)>(
      context,
      builder: (_) => ReadingSheet(
          row: MeterRow(
              unit: d.unit, last: before?.last, recent: before?.recent ?? const [], newMeter: before?.swap != null, carried: before?.swap?.units ?? 0), period: thisPeriod(), hasNext: false, about: 'Moved ${d.kind} · ${friendlyDay(d.day)}'),
    );
    if (got == null || !mounted) return false;
    final m = ScaffoldMessenger.of(context);
    try {
      final a = await callSure(context, 'recordMeterHandover', {'agencyId': widget.agency.id, 'leaseId': d.leaseId, 'kind': d.kind, 'readingM3': got.$1}, 'sure');
      if (a == null) return true;
      m.showSnackBar(SnackBar(content: Text('${d.unit.code} saved: meter ${wholeUnits(got.$1)} at move-${d.kind}.')));
    } on FirebaseFunctionsException catch (e) {
      m.showSnackBar(SnackBar(content: Text(e.code == 'unavailable' || e.code == 'internal' ? 'No signal. Try again when you are online.' : e.plain)));
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final period = thisPeriod();
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _units,
      builder: (context, us) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _readings,
        builder: (context, rs) => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
          stream: _property,
          builder: (context, ps) {
            if (us.hasError || rs.hasError) return Center(child: Text('${us.error ?? rs.error}'));
            if (!us.hasData || !rs.hasData) return const Center(child: CircularProgressIndicator());
            final byUnit = <String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
            for (final r in rs.data!.docs) {
              (byUnit[r['unitId'] as String] ??= []).add(r);
            }
            final rows = <MeterRow>[];
            for (final u in us.data!.docs.map(Unit.fromDoc).where((u) => u.occupied)) {
              final mine = [...(byUnit[u.code] ?? <QueryDocumentSnapshot<Map<String, dynamic>>>[])]
                ..sort((a, b) => (b['period'] as String).compareTo(a['period']));
              final now = mine.where((r) => r['period'] == period).firstOrNull;
              // A reading that looked wrong is passed over, as the functions do.
              final before = mine.where((r) => (r['period'] as String).compareTo(period) < 0 && r.data()['status'] != 'check').take(4).toList();
              final last = before.firstOrNull;
              final d = now?.data();
              // The tenant or the meter changed since the last reading: this one counts from the number that day.
              final from = meterFrom(u.meterAt, after: last?['readAt'] as String?, before: d?['readAt'] as String?);
              final newMeter = from != null && u.meterAt?['swap'] == true;
              final carried = newMeter ? (u.meterAt?['carried'] as num? ?? 0).toInt() : 0;
              rows.add(
                MeterRow(
                  unit: u,
                  last: from ?? last?['readingM3'] as num?,
                  now: d?['readingM3'] as num?,
                  used: d?['status'] == 'ok' && from != null ? wholeUnits(d!['readingM3'] as num) - wholeUnits(from) + carried : d?['consumptionM3'] as num?,
                  status: d?['status'] as String?,
                  reason: d?['reason'] as String?,
                  newMeter: newMeter,
                  carried: carried,
                  recent: [for (final b in before) ?b.data()['consumptionM3'] as num?],
                  pending: now?.metadata.hasPendingWrites == true,
                  billed: d?['billedInvoiceId'] != null || d?['emptyWater'] != null,
                ),
              );
            }
            final rate = ps.data?.data()?['waterRateCents'] as num?;
            return CaretakerMetersView(
              buildingId: widget.propertyId,
              rows: rows,
              period: period,
              rateLine: rate == null
                  ? 'This building is not billed by meter; readings are kept for reference.'
                  : 'Just type the number on each meter. The units used and the amount (${kes(rate.toInt())} a unit) are worked out for you.',
              onRead: (todo) => _enter(todo, period),
              onReadAgain: (r) => _readAgain(r, period),
              dues: MeterDue.of(us.data!.docs.map(Unit.fromDoc), DateTime.now().toIso8601String().substring(0, 10)),
              onReadDue: _dueBusy == null ? _readDue : null,
              dueBusy: _dueBusy,
            );
          },
        ),
      ),
    );
  }
}

class _Repairs extends StatefulWidget {
  final DocumentReference agency;
  final String propertyId;
  const _Repairs({super.key, required this.agency, required this.propertyId});
  @override
  State<_Repairs> createState() => _RepairsState();
}

class _RepairsState extends State<_Repairs> {
  String _show = 'open';

  @override
  Widget build(BuildContext context) {
    return ResidentPage(
      title: 'Repairs',
      subtitle: 'Start a job when you begin, mark it fixed when done. The tenant sees each step. Add a charge for parts or labour, or when the tenant must pay.',
      maxWidth: 860,
      children: [
        ChipRow<String>(
          options: const {'open': 'To do', 'done': 'Fixed', 'all': 'All'},
          selected: _show,
          onSelected: (v) => setState(() => _show = v),
        ),
        const SizedBox(height: 10),
        RepairList(
          agency: widget.agency,
          canUpdate: true,
          canCost: true,
          caretaker: true,
          statuses: switch (_show) {
            'open' => {'open', 'in_progress'},
            'done' => {'done'},
            _ => null,
          },
          query: widget.agency
              .collection('repairs')
              .where('propertyId', isEqualTo: widget.propertyId)
              .orderBy('createdAt', descending: true),
          emptyWidget: Panel(
            child: FriendlyEmpty(
              icon: _show == 'open' ? Icons.task_alt_rounded : Icons.handyman_outlined,
              title: _show == 'open' ? 'Nothing to fix right now' : 'No repairs here',
              line: _show == 'open'
                  ? 'New repairs from tenants show here. To report one yourself, open a unit on the Units tab.'
                  : 'Repairs reported in this building show here.',
            ),
          ),
        ),
      ],
    );
  }
}
