import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'damage.dart';
import 'models.dart';
import 'demo.dart';
import 'main.dart' show demoControls;
import 'landlords.dart';
import 'statements.dart';
import 'vacancies.dart';
import 'repairs.dart';
import 'dashboard.dart';

enum Filter { all, arrears, credit, notOccupied }


Color ageingColor(Ageing a) => switch (a) {
      Ageing.credit => const Color(0xFF2B6CB0),
      Ageing.clear => const Color(0xFF2F855A),
      Ageing.current => const Color(0xFF718096),
      Ageing.d1to30 => const Color(0xFFD69E2E),
      Ageing.d31to60 => const Color(0xFFDD6B20),
      Ageing.d60plus => const Color(0xFFC53030),
    };

class BoardScreen extends StatefulWidget {
  final String agencyId;
  const BoardScreen({super.key, required this.agencyId});
  @override
  State<BoardScreen> createState() => _BoardScreenState();
}

class _BoardScreenState extends State<BoardScreen> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final agency = FirebaseFirestore.instance.collection('agencies').doc(widget.agencyId);
    return Scaffold(
      body: Row(children: [
        NavigationRail(
          selectedIndex: _tab,
          onDestinationSelected: (i) => setState(() => _tab = i),
          labelType: NavigationRailLabelType.all,
          leading: const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Icon(Icons.apartment, size: 32),
          ),
          trailing: Padding(
            padding: const EdgeInsets.only(top: 24),
            child: IconButton(
                tooltip: 'Sign out', icon: const Icon(Icons.logout), onPressed: () => FirebaseAuth.instance.signOut()),
          ),
          destinations: const [
            NavigationRailDestination(icon: Icon(Icons.insights_outlined), label: Text('Overview')),
            NavigationRailDestination(icon: Icon(Icons.grid_view), label: Text('Units')),
            NavigationRailDestination(icon: Icon(Icons.move_to_inbox), label: Text('Unmatched')),
            NavigationRailDestination(icon: Icon(Icons.rule), label: Text('To confirm')),
            NavigationRailDestination(icon: Icon(Icons.meeting_room_outlined), label: Text('Vacancies')),
            NavigationRailDestination(icon: Icon(Icons.build_outlined), label: Text('Repairs')),
            NavigationRailDestination(icon: Icon(Icons.description_outlined), label: Text('Statements')),
            NavigationRailDestination(icon: Icon(Icons.sms_outlined), label: Text('Messages')),
            NavigationRailDestination(icon: Icon(Icons.person_outline), label: Text('Landlords')),
            if (demoControls) NavigationRailDestination(icon: Icon(Icons.play_circle_outline), label: Text('Demo')),
          ],
        ),
        const VerticalDivider(width: 1),
        Expanded(
          child: switch (_tab) {
            0 => DashboardScreen(agency: agency),
            1 => UnitsBoard(agency: agency),
            2 => InboxList(agency: agency),
            3 => IssuesList(agency: agency),
            4 => VacanciesScreen(agency: agency),
            5 => ListView(padding: const EdgeInsets.all(24), children: [
                Text('Repairs', style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 12),
                RepairList(
                  agency: agency,
                  canUpdate: true,
                  canCost: true,
                  query: agency.collection('repairs').orderBy('createdAt', descending: true).limit(200),
                ),
              ]),
            6 => StatementsScreen(agency: agency),
            7 => MessagesScreen(agency: agency),
            8 => LandlordsScreen(agency: agency),
            _ => DemoScreen(agency: agency),
          },
        ),
      ]),
    );
  }
}

class UnitsBoard extends StatefulWidget {
  final DocumentReference agency;
  const UnitsBoard({super.key, required this.agency});
  @override
  State<UnitsBoard> createState() => _UnitsBoardState();
}

class _UnitsBoardState extends State<UnitsBoard> {
  Filter _filter = Filter.all;
  String _query = '';
  String? _property;

  bool _matches(Unit u) {
    final q = _query.toLowerCase();
    if (q.isNotEmpty && !u.code.toLowerCase().contains(q) && !(u.tenantName ?? '').toLowerCase().contains(q)) {
      return false;
    }
    if (_property != null && u.propertyId != _property) return false;
    return switch (_filter) {
      Filter.all => true,
      Filter.arrears => u.balance.totalCents > 0,
      Filter.credit => u.balance.totalCents < 0,
      Filter.notOccupied => !u.occupied,
    };
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: widget.agency.collection('units').orderBy('propertyId').snapshots(),
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('Could not load units: ${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final all = snap.data!.docs.map(Unit.fromDoc).toList()..sort(_byCode);
        final shown = all.where(_matches).toList();
        final properties = <String, String>{
          for (final u in all) u.propertyId: '${u.propertyName} · ${u.landlordName ?? u.landlordId}'
        };
        final groups = <String, List<Unit>>{};
        for (final u in shown) {
          groups.putIfAbsent(u.propertyId, () => []).add(u);
        }
        return CustomScrollView(slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Units and balances', style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 2),
                Text('Balances computed from the ledger',
                    style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 16),
                _Summary(units: all, now: now),
                const SizedBox(height: 16),
                Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  SizedBox(
                    width: 240,
                    child: TextField(
                      decoration: const InputDecoration(
                          isDense: true, prefixIcon: Icon(Icons.search), hintText: 'Unit or tenant', border: OutlineInputBorder()),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                  ),
                  DropdownButton<String?>(
                    value: _property,
                    hint: const Text('All properties'),
                    items: [
                      const DropdownMenuItem(value: null, child: Text('All properties')),
                      for (final e in properties.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
                    ],
                    onChanged: (v) => setState(() => _property = v),
                  ),
                  SegmentedButton<Filter>(
                    segments: const [
                      ButtonSegment(value: Filter.all, label: Text('All')),
                      ButtonSegment(value: Filter.arrears, label: Text('In arrears')),
                      ButtonSegment(value: Filter.credit, label: Text('In credit')),
                      ButtonSegment(value: Filter.notOccupied, label: Text('Vacant / not rented')),
                    ],
                    selected: {_filter},
                    onSelectionChanged: (s) => setState(() => _filter = s.first),
                  ),
                  Text('${shown.length} of ${all.length} units'),
                ]),
                const SizedBox(height: 8),
                const _Legend(),
              ]),
            ),
          ),
          for (final g in groups.entries) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                child: Text('${properties[g.key]}  ·  ${g.value.length} units',
                    style: Theme.of(context).textTheme.titleMedium),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 210, mainAxisExtent: 92, mainAxisSpacing: 8, crossAxisSpacing: 8),
                delegate: SliverChildListDelegate(
                    [for (final u in g.value) _UnitTile(unit: u, now: now, agency: widget.agency)]),
              ),
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 32)),
        ]);
      },
    );
  }

  static int _byCode(Unit a, Unit b) {
    final c = a.propertyId.compareTo(b.propertyId);
    if (c != 0) return c;
    final na = int.tryParse(a.code.replaceAll(RegExp(r'\D'), ''));
    final nb = int.tryParse(b.code.replaceAll(RegExp(r'\D'), ''));
    final la = a.code.replaceAll(RegExp(r'\d'), ''), lb = b.code.replaceAll(RegExp(r'\d'), '');
    if (la != lb) return la.compareTo(lb);
    return (na ?? 0).compareTo(nb ?? 0);
  }
}

class _Summary extends StatelessWidget {
  final List<Unit> units;
  final DateTime now;
  const _Summary({required this.units, required this.now});

  @override
  Widget build(BuildContext context) {
    final occupied = units.where((u) => u.occupied).length;
    final rentable = units.where((u) => u.status != 'not_rented').length;
    final debtors = units.where((u) => u.balance.totalCents > 0).toList();
    final arrears = debtors.fold<int>(0, (s, u) => s + u.balance.totalCents);
    final credit = units.where((u) => u.balance.totalCents < 0).fold<int>(0, (s, u) => s + u.balance.totalCents);
    final over60 = debtors.where((u) => u.balance.ageing(now) == Ageing.d60plus).fold<int>(0, (s, u) => s + u.balance.totalCents);
    Widget tile(String label, String value, [String? sub]) => Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(label, style: Theme.of(context).textTheme.labelMedium),
              const SizedBox(height: 4),
              Text(value, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
              if (sub != null) Text(sub, style: Theme.of(context).textTheme.bodySmall),
            ]),
          ),
        );
    return Wrap(spacing: 12, runSpacing: 12, children: [
      tile('Occupancy', '${(occupied * 100 / (rentable == 0 ? 1 : rentable)).round()}%', '$occupied of $rentable rentable units'),
      tile('Owed by tenants', kes(arrears), '${debtors.length} tenants in arrears'),
      tile('Of which 60+ days', kes(over60)),
      tile('Tenants in credit', kes(-credit), 'paid ahead'),
      tile('Vacant / not rented', '${units.length - occupied}', 'of ${units.length} units'),
    ]);
  }
}

class _Legend extends StatelessWidget {
  const _Legend();
  @override
  Widget build(BuildContext context) => Wrap(spacing: 14, children: [
        for (final a in Ageing.values)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 10, height: 10, decoration: BoxDecoration(color: ageingColor(a), shape: BoxShape.circle)),
            const SizedBox(width: 4),
            Text(a.label, style: Theme.of(context).textTheme.bodySmall),
          ]),
      ]);
}

class _UnitTile extends StatelessWidget {
  final Unit unit;
  final DateTime now;
  final DocumentReference agency;
  const _UnitTile({required this.unit, required this.now, required this.agency});

  @override
  Widget build(BuildContext context) {
    final a = unit.balance.ageing(now);
    final color = unit.occupied ? ageingColor(a) : Colors.grey.shade400;
    final t = Theme.of(context).textTheme;
    return Material(
      color: unit.occupied ? color.withValues(alpha: 0.07) : Colors.grey.shade100,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8), side: BorderSide(color: color.withValues(alpha: 0.5))),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => showDialog(context: context, builder: (_) => UnitDetail(unit: unit, agency: agency)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text(unit.code, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              const Spacer(),
              Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
            ]),
            Text(unit.status == 'notice' ? 'Notice · ${unit.tenantName ?? ''}' : unit.tenantName ?? unit.statusLabel,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
            const Spacer(),
            if (unit.occupied)
              Row(children: [
                Text(unit.balance.totalCents == 0 ? 'Paid up' : kes(unit.balance.totalCents),
                    style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: color)),
                const Spacer(),
                if (unit.balance.totalCents != 0) Text(a.label, style: t.labelSmall?.copyWith(color: color)),
              ])
            else
              Text(unit.statusLabel, style: t.labelMedium?.copyWith(color: Colors.grey.shade700)),
          ]),
        ),
      ),
    );
  }
}

class UnitDetail extends StatelessWidget {
  final Unit unit;
  final DocumentReference agency;
  const UnitDetail({super.key, required this.unit, required this.agency});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 640),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text(unit.code, style: t.headlineSmall),
              const SizedBox(width: 12),
              Chip(label: Text(unit.statusLabel)),
              const Spacer(),
              IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
            ]),
            Text([unit.propertyName, unit.floor, 'use: ${unit.use}', 'rent ${kes(unit.baseRentCents)}'].whereType<String>().where((s) => s.isNotEmpty).join(' · '),
                style: t.bodySmall),
            if (unit.tenantName != null) Text('Tenant: ${unit.tenantName}', style: t.bodyMedium),
            if (unit.moveOutDate != null) Text('Notice given: moves out ${unit.moveOutDate}', style: t.bodyMedium),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (unit.status == 'vacant')
                FilledButton.icon(
                  icon: const Icon(Icons.key_outlined, size: 18),
                  label: const Text('Let this unit'),
                  onPressed: () {
                    Navigator.pop(context);
                    showDialog(
                        context: context,
                        builder: (_) => LetUnitDialog(agency: agency, unitId: unit.code, baseRentCents: unit.baseRentCents));
                  },
                ),
              if (unit.leaseId != null)
                OutlinedButton(
                  onPressed: () => showDialog(
                      context: context, builder: (_) => ChargesDialog(agency: agency, leaseId: unit.leaseId!, unitId: unit.code)),
                  child: const Text('Monthly charges'),
                ),
              if (unit.leaseId != null && unit.status == 'occupied')
                OutlinedButton(
                  onPressed: () => showDialog(
                      context: context, builder: (_) => DamageDialog(agency: agency, leaseId: unit.leaseId!, unitId: unit.code)),
                  child: const Text('Charge for damage'),
                ),
              if ((unit.status == 'notice' ? unit.leaseId : (unit.leaseId == null ? unit.lastLeaseId : null)) case final l?)
                OutlinedButton(
                  onPressed: () => showDialog(
                      context: context, builder: (_) => DepositDialog(agency: agency, leaseId: l, unitId: unit.code)),
                  child: const Text('Deposit at move-out'),
                ),
              StatusActions(agency: agency, unitId: unit.code, status: unit.status),
            ]),
            const SizedBox(height: 12),
            Wrap(spacing: 24, children: [
              _kv(context, 'Balance', kes(unit.balance.totalCents)),
              _kv(context, 'Rent', kes(unit.balance.rentCents)),
              _kv(context, 'Water', kes(unit.balance.waterCents)),
              _kv(context, 'Oldest unpaid', unit.balance.oldestUnpaidPeriod ?? '—'),
            ]),
            const Divider(height: 28),
            Text('Ledger (append-only)', style: t.titleSmall),
            const SizedBox(height: 6),
            Expanded(
              child: unit.leaseId == null
                  ? const Text('No active lease.')
                  : StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: agency
                          .collection('leases')
                          .doc(unit.leaseId)
                          .collection('ledgerEntries')
                          .orderBy('effectiveAt')
                          .snapshots(),
                      builder: (context, snap) {
                        if (snap.hasError) return Text('${snap.error}');
                        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
                        final lines = snap.data!.docs.map(LedgerLine.fromDoc).toList()
                          ..sort((a, b) => '${a.period}${a.effectiveAt}'.compareTo('${b.period}${b.effectiveAt}'));
                        var running = 0;
                        return SingleChildScrollView(
                          child: DataTable(
                            headingRowHeight: 32,
                            columnSpacing: 28,
                            dataRowMinHeight: 30,
                            dataRowMaxHeight: 36,
                            columns: const [
                              DataColumn(label: Text('Period')),
                              DataColumn(label: Text('Entry')),
                              DataColumn(label: Text('Account')),
                              DataColumn(label: Text('Amount'), numeric: true),
                              DataColumn(label: Text('Balance'), numeric: true),
                            ],
                            rows: [
                              for (final l in lines)
                                DataRow(cells: [
                                  DataCell(Text(l.period)),
                                  DataCell(Text(l.typeLabel)),
                                  DataCell(Text(l.account)),
                                  DataCell(Text(kes(l.amountCents))),
                                  DataCell(Text(kes(running += l.amountCents))),
                                ]),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _kv(BuildContext context, String k, String v) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(k, style: Theme.of(context).textTheme.labelSmall),
        Text(v, style: Theme.of(context).textTheme.titleMedium),
      ]);
}

class InboxList extends StatelessWidget {
  final DocumentReference agency;
  const InboxList({super.key, required this.agency});
  @override
  Widget build(BuildContext context) => _SimpleList(
        title: 'Unmatched payments',
        subtitle: 'Payments with no unit. Match each one to a unit, or mark it ignored.',
        stream: agency.collection('reconciliationInbox').where('status', isEqualTo: 'open').snapshots(),
        tile: (d) {
          final amt = d['amountCents'] as num?;
          final flags = (d.data()['flags'] as List?)?.cast<String>() ?? [];
          return ListTile(
            leading: const Icon(Icons.payments_outlined),
            title: Text(d['nameAsWritten'] ?? '(no name)'),
            subtitle: Text('${d['source']}  ·  receipts: ${(d['receipts'] as List).join(', ')}'
                '${flags.contains('amount_looks_like_phone') ? '\nAmount column held ${d['amountAsRead']}, which looks like a phone number: check the original sheet' : ''}'),
            trailing: Text(amt == null ? 'Amount unknown' : kes(amt.toInt())),
            isThreeLine: flags.isNotEmpty,
          );
        },
      );
}

class IssuesList extends StatelessWidget {
  final DocumentReference agency;
  const IssuesList({super.key, required this.agency});
  @override
  Widget build(BuildContext context) => _SimpleList(
        title: 'To confirm with the agency',
        subtitle: 'Found while importing the pilot workbooks.',
        stream: agency.collection('importIssues').where('status', isEqualTo: 'open').snapshots(),
        tile: (d) => ListTile(
          leading: const Icon(Icons.help_outline),
          title: Text(d['text']),
          subtitle: Text([d.data()['unitCode'], d['source']].where((x) => x != null && x != '').join(' · ')),
        ),
      );
}

class _SimpleList extends StatelessWidget {
  final String title, subtitle;
  final Stream<QuerySnapshot<Map<String, dynamic>>> stream;
  final Widget Function(QueryDocumentSnapshot<Map<String, dynamic>>) tile;
  const _SimpleList({required this.title, required this.subtitle, required this.stream, required this.tile});

  @override
  Widget build(BuildContext context) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: stream,
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text('${snap.error}'));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final docs = snap.data!.docs;
          return ListView(padding: const EdgeInsets.all(24), children: [
            Text('$title (${docs.length})', style: Theme.of(context).textTheme.headlineSmall),
            Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 12),
            for (final d in docs) Card(margin: const EdgeInsets.only(bottom: 6), child: tile(d)),
          ]);
        },
      );
}
