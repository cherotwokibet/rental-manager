import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'models.dart';
import 'tenant_statement.dart' show showStatementMaker;
import 'board.dart' show ageingColor, LiveUnit;
import 'ui/date_picker.dart' show formatMonth, formatDay;
import 'ui/format.dart';
import 'ui/theme.dart';
import 'ui/resident_shell.dart';
import 'ui/widgets.dart';
import 'complaints.dart';
import 'repairs.dart';
import 'vacancies.dart' show StatusActions;

String thisPeriod() {
  final n = DateTime.now();
  return '${n.year}-${n.month.toString().padLeft(2, '0')}';
}

/// Phone screens for a caretaker: their buildings' units, meter readings, repairs.
/// Readings are written straight to Firestore so they save offline and sync later.
class CaretakerHome extends StatefulWidget {
  final String agencyId;
  final List<String> propertyIds;
  const CaretakerHome({super.key, required this.agencyId, required this.propertyIds});
  @override
  State<CaretakerHome> createState() => _CaretakerHomeState();
}

class _CaretakerHomeState extends State<CaretakerHome> {
  int _tab = 0;
  late String _property = widget.propertyIds.first;
  late final agency = FirebaseFirestore.instance.collection('agencies').doc(widget.agencyId);
  late final _names = {for (final p in widget.propertyIds) p: agency.collection('properties').doc(p).snapshots()};
  // Per building: the rules let a caretaker read repairs one building at a time.
  final _repairStreams = <String, Stream<QuerySnapshot<Map<String, dynamic>>>>{};
  Stream<QuerySnapshot<Map<String, dynamic>>> _repairs(String p) =>
      _repairStreams[p] ??= agency.collection('repairs').where('propertyId', isEqualTo: p).snapshots();
  // Complaints the caretaker may see: their building, and not office-only (the rules check both).
  Query<Map<String, dynamic>> _complaintQuery(String p) => agency
      .collection('complaints')
      .where('propertyId', isEqualTo: p)
      .where('caretakerCanSee', isEqualTo: true)
      .orderBy('createdAt', descending: true);
  final _complaintStreams = <String, Stream<QuerySnapshot<Map<String, dynamic>>>>{};

  @override
  Widget build(BuildContext context) {
    final picker = SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          for (final p in widget.propertyIds)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                stream: _names[p],
                builder: (context, s) => ChoiceChip(
                  label: Text(s.data?.data()?['name'] ?? p),
                  selected: p == _property,
                  onSelected: (_) => setState(() => _property = p),
                ),
              ),
            ),
        ],
      ),
    );
    final units = agency.collection('units').where('propertyId', isEqualTo: _property).orderBy('code');
    final user = FirebaseAuth.instance.currentUser;
    // On wide screens the buildings sit in the side menu instead of chips.
    final buildings = widget.propertyIds.length < 2
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SideMenuHeading('Buildings'),
              for (final p in widget.propertyIds)
                StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                  stream: _names[p],
                  builder: (context, s) {
                    final on = p == _property;
                    final scheme = Theme.of(context).colorScheme;
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
                      child: ListTile(
                        dense: true,
                        selected: on,
                        selectedTileColor: context.brand.surfaceAlt,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(context.brand.radiusMd)),
                        leading: Icon(
                          on ? Icons.apartment : Icons.apartment_outlined,
                          size: 20,
                          color: on ? scheme.primary : context.brand.textMuted,
                        ),
                        title: Text(s.data?.data()?['name'] ?? p, maxLines: 1, overflow: TextOverflow.ellipsis),
                        onTap: () => setState(() => _property = p),
                      ),
                    );
                  },
                ),
            ],
          );
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _repairs(_property),
      builder: (context, rs) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _complaintStreams[_property] ??= _complaintQuery(_property).snapshots(),
        builder: (context, cs) {
        final open = (rs.data?.docs ?? []).where((d) => d.data()['status'] == 'open' || d.data()['status'] == 'in_progress').length;
        final newComplaints = (cs.data?.docs ?? []).where((d) => d.data()['status'] == 'open').length;
        return ResidentShell(
          title: 'Caretaker',
          subtitle: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: _names[_property],
            builder: (context, s) => Text(s.data?.data()?['name'] ?? ''),
          ),
          roleLabel: 'Caretaker',
          footerName: user?.displayName ?? user?.email ?? user?.phoneNumber ?? 'Caretaker',
          footerLine: widget.propertyIds.length > 1 ? '${widget.propertyIds.length} buildings' : 'Caretaker',
          places: [
            const ResidentPlace(icon: Icons.door_front_door_outlined, selectedIcon: Icons.door_front_door, label: 'Units'),
            const ResidentPlace(icon: Icons.water_drop_outlined, selectedIcon: Icons.water_drop, label: 'Meters'),
            ResidentPlace(icon: Icons.handyman_outlined, selectedIcon: Icons.handyman, label: 'Repairs', badge: open),
            ResidentPlace(icon: Icons.forum_outlined, selectedIcon: Icons.forum, label: 'Complaints', badge: newComplaints),
          ],
          selected: _tab,
          onSelect: (i) => setState(() => _tab = i),
          onSignOut: FirebaseAuth.instance.signOut,
          phoneBottom: widget.propertyIds.length > 1 ? PreferredSize(preferredSize: const Size.fromHeight(48), child: picker) : null,
          sideExtra: buildings,
          body: switch (_tab) {
            0 => _Units(key: ValueKey('u$_property'), agency: agency, query: units),
            1 => _Readings(key: ValueKey('r$_property'), agency: agency, propertyId: _property, units: units),
            2 => _Repairs(key: ValueKey('p$_property'), agency: agency, propertyId: _property),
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
        },
      ),
    );
  }
}

class _Units extends StatefulWidget {
  final DocumentReference agency;
  final Query<Map<String, dynamic>> query;
  const _Units({super.key, required this.agency, required this.query});
  @override
  State<_Units> createState() => _UnitsState();
}

class _UnitsState extends State<_Units> {
  late final _stream = widget.query.snapshots();
  String _filter = 'all';
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _stream,
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final units = snap.data!.docs.map(Unit.fromDoc).where((u) => u.status != 'archived').toList();
        bool isEmpty(Unit u) => !u.occupied && u.status != 'not_rented';
        bool owing(Unit u) => u.occupied && u.balance.totalCents > 0;
        final counts = {
          'all': units.length,
          'owing': units.where(owing).length,
          'empty': units.where(isEmpty).length,
          'notice': units.where((u) => u.status == 'notice').length,
        };
        final q = _search.trim().toLowerCase();
        final shown = units.where((u) {
          final f = switch (_filter) {
            'owing' => owing(u),
            'empty' => isEmpty(u),
            'notice' => u.status == 'notice',
            _ => true,
          };
          return f && (q.isEmpty || u.code.toLowerCase().contains(q) || (u.tenantName ?? '').toLowerCase().contains(q));
        }).toList();
        final b = context.brand;
        final phone = isPhone(context);
        final search = TextField(
          decoration: toolbarInput(context, hint: 'Find a unit or tenant', icon: Icons.search),
          onChanged: (v) => setState(() => _search = v),
        );
        final chips = ChipRow<String>(
          options: {
            'all': 'All ${counts['all']}',
            'owing': 'Owing ${counts['owing']}',
            'empty': 'Empty ${counts['empty']}',
            'notice': 'Moving out ${counts['notice']}',
          },
          selected: _filter,
          onSelected: (v) => setState(() => _filter = v),
        );
        return ResidentPage(
          title: phone ? null : 'Units',
          subtitle:
              '${counts['all']} units · ${counts['owing']} owing · ${counts['empty']} empty. Open a unit to record a notice, a move-out or a repair.',
          children: [
            if (phone) ...[
              search,
              const SizedBox(height: 10),
              chips,
            ] else
              Row(
                children: [
                  SizedBox(width: 320, child: search),
                  const SizedBox(width: 16),
                  Expanded(child: chips),
                ],
              ),
            SizedBox(height: phone ? 10 : 16),
            if (shown.isEmpty)
              Panel(
                child: FriendlyEmpty(
                  icon: Icons.search_off_rounded,
                  title: 'No units match',
                  line: _filter == 'owing' ? 'Nobody in this building owes rent.' : 'Try another filter or search.',
                ),
              ),
            ResponsiveTiles(
              minTileWidth: 360,
              gap: 8,
              children: [
                for (final u in shown)
                  Material(
                    color: Theme.of(context).colorScheme.surface,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(b.radiusMd),
                      side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                      leading: CodeBadge(u.code),
                      title: Text(u.tenantName ?? (u.occupied ? 'Tenant' : 'No tenant'), maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                        u.status == 'notice' && u.moveOutDate != null
                            ? 'Moving out ${friendlyDay(u.moveOutDate!)}'
                            : owing(u)
                            ? 'Owing · ${u.balance.ageing(DateTime.now()).label.toLowerCase()} late'
                            : u.statusLabel,
                        maxLines: 1,
                      ),
                      trailing: owing(u)
                          ? Text(
                              kes(u.balance.totalCents),
                              style: t.titleSmall?.copyWith(
                                color: ageingColor(u.balance.ageing(DateTime.now())),
                                fontWeight: FontWeight.w700,
                              ),
                            )
                          : (u.occupied
                                ? StatusPill(label: 'Paid up', color: b.success)
                                : StatusPill(label: u.statusLabel, color: b.textMuted)),
                      onTap: () => _unitSheet(context, u),
                    ),
                  ),
              ],
            ),
          ],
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
  late final _units = widget.units.snapshots();
  late final _readings = widget.agency
      .collection('meterReadings')
      .where('propertyId', isEqualTo: widget.propertyId)
      .snapshots(includeMetadataChanges: true);
  late final _property = widget.agency.collection('properties').doc(widget.propertyId).snapshots();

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

  /// Enters readings one unit after another, starting at [start].
  Future<void> _enterFrom(List<(Unit, num?)> todo, int start, String period) async {
    for (var i = start; i < todo.length; i++) {
      final (u, last) = todo[i];
      final r = await showAdaptiveSheet<(double, bool)>(
        context,
        builder: (_) => _ReadingSheet(unit: u, last: last, period: period, hasNext: i + 1 < todo.length),
      );
      if (r == null) return;
      _save(u, period, r.$1);
      if (!r.$2) return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final period = thisPeriod();
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _units,
      builder: (context, us) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _readings,
        builder: (context, rs) {
          if (us.hasError || rs.hasError) return Center(child: Text('${us.error ?? rs.error}'));
          if (!us.hasData || !rs.hasData) return const Center(child: CircularProgressIndicator());
          final list = us.data!.docs.map(Unit.fromDoc).where((u) => u.occupied).toList();
          final byUnit = <String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
          for (final r in rs.data!.docs) {
            (byUnit[r['unitId'] as String] ??= []).add(r);
          }
          QueryDocumentSnapshot<Map<String, dynamic>>? nowOf(Unit u) =>
              (byUnit[u.code] ?? []).where((r) => r['period'] == period).firstOrNull;
          num? lastOf(Unit u) {
            final rows = [...(byUnit[u.code] ?? [])]..sort((a, b) => (b['period'] as String).compareTo(a['period']));
            return rows.where((r) => (r['period'] as String).compareTo(period) < 0).firstOrNull?['readingM3'] as num?;
          }

          final todo = [for (final u in list.where((u) => nowOf(u) == null)) (u, lastOf(u))];
          final done = list.length - todo.length;
          // Unread first, then the rest in unit order.
          final ordered = [...todo.map((e) => e.$1), ...list.where((u) => nowOf(u) != null)];
          return ResidentPage(
            title: isPhone(context) ? null : 'Water meters',
            subtitle: 'Read every occupied unit once a month. Enter moves to the next unit.',
            children: [
              Panel(
                title: 'Water readings · ${formatMonth(period)}',
                action: Text('$done / ${list.length}', style: t.titleMedium?.copyWith(color: Theme.of(context).colorScheme.primary)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                      stream: _property,
                      builder: (context, p) => p.data?.data()?['waterRateCents'] == null
                          ? Text('This building is not billed by meter; readings are kept for reference.', style: t.bodySmall)
                          : Text('Billed at ${kes((p.data!['waterRateCents'] as num).toInt())} per m³.', style: t.bodySmall),
                    ),
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(minHeight: 8, value: list.isEmpty ? 0 : done / list.length),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      todo.isEmpty
                          ? 'All ${list.length} occupied units read for ${formatMonth(period)}. Well done.'
                          : '${todo.length} left to read. Readings save on the phone and send when there is signal.',
                      style: t.bodySmall,
                    ),
                    if (todo.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: Text(done == 0 ? 'Start reading from ${todo.first.$1.code}' : 'Continue from ${todo.first.$1.code}'),
                        onPressed: () => _enterFrom(todo, 0, period),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              ResponsiveTiles(
                minTileWidth: 380,
                gap: 8,
                children: [
                  for (final u in ordered)
                    Builder(
                      builder: (context) {
                        final now = nowOf(u);
                        final last = lastOf(u);
                        final status = now?.data()['status'] as String?;
                        final pending = now?.metadata.hasPendingWrites == true;
                        return Card(
                          margin: EdgeInsets.zero,
                          child: ListTile(
                            leading: CodeBadge(u.code),
                            title: Text(u.tenantName ?? u.code, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                              now == null
                                  ? (last == null ? 'No reading yet' : 'Last month: $last m³')
                                  : pending
                                  ? '${now['readingM3']} m³ · saved on phone, waiting for signal'
                                  : switch (status) {
                                      'ok' => '${now['readingM3']} m³ · used ${now['consumptionM3']} m³',
                                      'baseline' => '${now['readingM3']} m³ · first reading',
                                      'check' => '${now['readingM3']} m³ · office will check: ${now['reason']}',
                                      _ => '${now['readingM3']} m³ · checking…',
                                    },
                            ),
                            trailing: now == null
                                ? FilledButton.tonal(
                                    onPressed: () => _enterFrom(todo, todo.indexWhere((e) => e.$1.code == u.code), period),
                                    child: const Text('Read'),
                                  )
                                : Icon(
                                    status == 'check' ? Icons.error_outline : (pending ? Icons.cloud_upload_outlined : Icons.check_circle),
                                    color: status == 'check' ? context.brand.warning : context.brand.success,
                                  ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

/// One meter reading: last month's figure, a big number field, and what it means.
class _ReadingSheet extends StatefulWidget {
  final Unit unit;
  final num? last;
  final String period;
  final bool hasNext;
  const _ReadingSheet({required this.unit, required this.last, required this.period, required this.hasNext});
  @override
  State<_ReadingSheet> createState() => _ReadingSheetState();
}

class _ReadingSheetState extends State<_ReadingSheet> {
  final _c = TextEditingController();

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final v = double.tryParse(_c.text.trim());
    final used = v != null && widget.last != null ? v - widget.last! : null;
    final low = used != null && used < 0;
    final high = used != null && widget.last != null && used > 60;
    void done(bool next) {
      if (v != null) Navigator.pop(context, (v, next));
    }

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CodeBadge(widget.unit.code),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Water meter', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                      Text('${widget.unit.tenantName ?? ''} · ${formatMonth(widget.period)}', style: t.bodySmall),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (widget.last != null) Text('Last month: ${widget.last} m³', style: t.bodyMedium),
            const SizedBox(height: 8),
            TextField(
              controller: _c,
              autofocus: true,
              style: t.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Reading now', suffixText: 'm³'),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => done(widget.hasNext),
            ),
            const SizedBox(height: 8),
            if (used != null)
              Text(
                low
                    ? 'Lower than last month. Check the number; the office will review it.'
                    : high
                    ? 'Used ${used.toStringAsFixed(1)} m³: much more than usual. Check for a leak.'
                    : 'Used ${used.toStringAsFixed(1)} m³ this month.',
                style: t.bodySmall?.copyWith(color: low || high ? context.brand.warning : context.brand.success),
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(onPressed: v == null ? null : () => done(false), child: const Text('Save')),
                ),
                if (widget.hasNext) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: v == null ? null : () => done(true),
                      icon: const Icon(Icons.arrow_forward_rounded),
                      label: const Text('Save and next'),
                    ),
                  ),
                ],
              ],
            ),
          ],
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
      subtitle: 'Start a job when you begin, mark it fixed when done. The tenant sees each step.',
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
