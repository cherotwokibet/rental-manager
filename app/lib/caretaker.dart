import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'models.dart';
import 'board.dart' show ageingColor;
import 'ui/theme.dart';
import 'ui/widgets.dart';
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

  @override
  Widget build(BuildContext context) {
    final picker = SizedBox(
      height: 48,
      child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
        for (final p in widget.propertyIds)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
              stream: agency.collection('properties').doc(p).snapshots(),
              builder: (context, s) => ChoiceChip(
                label: Text(s.data?.data()?['name'] ?? p),
                selected: p == _property,
                onSelected: (_) => setState(() => _property = p),
              ),
            ),
          ),
      ]),
    );
    final units = agency.collection('units').where('propertyId', isEqualTo: _property).orderBy('code');
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 12,
        title: const Row(children: [AppMark(size: 28), SizedBox(width: 10), Text('Caretaker')]),
        actions: [IconButton(tooltip: 'Sign out', icon: const Icon(Icons.logout), onPressed: FirebaseAuth.instance.signOut)],
        bottom: PreferredSize(preferredSize: const Size.fromHeight(48), child: picker),
      ),
      body: switch (_tab) {
        0 => _Units(agency: agency, query: units),
        1 => _Readings(agency: agency, propertyId: _property, units: units),
        _ => ListView(padding: const EdgeInsets.all(16), children: [
            RepairList(
              agency: agency,
              canUpdate: true,
              query: agency.collection('repairs').where('propertyId', isEqualTo: _property).orderBy('createdAt', descending: true),
              empty: 'No repairs reported in this building.',
            ),
          ]),
      },
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.door_front_door_outlined), selectedIcon: Icon(Icons.door_front_door), label: 'Units'),
          NavigationDestination(icon: Icon(Icons.water_drop_outlined), selectedIcon: Icon(Icons.water_drop), label: 'Meters'),
          NavigationDestination(icon: Icon(Icons.handyman_outlined), selectedIcon: Icon(Icons.handyman), label: 'Repairs'),
        ],
      ),
    );
  }
}

class _Units extends StatelessWidget {
  final DocumentReference agency;
  final Query<Map<String, dynamic>> query;
  const _Units({required this.agency, required this.query});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: query.snapshots(),
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final units = snap.data!.docs.map(Unit.fromDoc).where((u) => u.status != 'archived').toList();
        final empty = units.where((u) => !u.occupied && u.status != 'not_rented').length;
        final b = context.brand;
        final owing = units.where((u) => u.occupied && u.balance.totalCents > 0).length;
        return ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 24), children: [
          StatGrid(maxAcross: 3, children: [
            StatCard(icon: Icons.door_front_door_outlined, label: 'Units', value: '${units.length}'),
            StatCard(icon: Icons.meeting_room_outlined, label: 'Empty', value: '$empty', tone: empty > 0 ? StatTone.attention : StatTone.normal),
            StatCard(icon: Icons.account_balance_wallet_outlined, label: 'Owing rent', value: '$owing', tone: owing > 0 ? StatTone.bad : StatTone.normal),
          ]),
          const SizedBox(height: 14),
          for (final u in units)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Material(
              color: Theme.of(context).colorScheme.surface,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(b.radiusMd), side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                leading: CodeBadge(u.code),
                title: Text(u.tenantName ?? (u.occupied ? '' : 'No tenant')),
                subtitle: Text(u.status == 'notice' ? 'Notice: moves out ${u.moveOutDate}' : u.statusLabel),
                trailing: u.occupied && u.balance.totalCents > 0
                    ? Text(kes(u.balance.totalCents),
                        style: t.titleSmall?.copyWith(color: ageingColor(u.balance.ageing(DateTime.now())), fontWeight: FontWeight.w700))
                    : (u.occupied ? StatusPill(label: 'Paid up', color: b.success) : StatusPill(label: u.statusLabel, color: b.textMuted)),
                onTap: () => showModalBottomSheet(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(u.code, style: t.headlineSmall),
                      const SizedBox(height: 2),
                      Text([u.statusLabel, u.floor, u.tenantName].whereType<String>().join(' · '), style: t.bodyMedium),
                      const SizedBox(height: 16),
                      StatusActions(agency: agency, unitId: u.code, status: u.status),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        icon: const Icon(Icons.build_outlined),
                        label: const Text('Report a repair'),
                        onPressed: () {
                          Navigator.pop(context);
                          showModalBottomSheet(
                              context: context,
                              isScrollControlled: true,
                              builder: (_) => ReportRepairSheet(agency: agency, unitId: u.code));
                        },
                      ),
                    ]),
                  ),
                ),
              ),
            )),
        ]);
      },
    );
  }
}

class _Readings extends StatelessWidget {
  final DocumentReference agency;
  final String propertyId;
  final Query<Map<String, dynamic>> units;
  const _Readings({required this.agency, required this.propertyId, required this.units});

  Future<void> _enter(BuildContext context, Unit u, String period, num? last) async {
    final c = TextEditingController();
    final v = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${u.code} water meter'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (last != null) Text('Last reading: $last m³'),
          const SizedBox(height: 12),
          TextField(
            controller: c,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Reading now', suffixText: 'm³'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, double.tryParse(c.text.trim())), child: const Text('Save')),
        ],
      ),
    );
    if (v == null) return;
    // No await on the write: with no signal it is saved on the phone and sent when back online.
    agency.collection('meterReadings').doc('${u.code}_$period').set({
      'unitId': u.code,
      'propertyId': propertyId,
      'period': period,
      'readingM3': v,
      'readAt': DateTime.now().toUtc().toIso8601String(),
      'by': FirebaseAuth.instance.currentUser!.uid,
    }).catchError((Object e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Not saved: $e')));
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final period = thisPeriod();
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: units.snapshots(),
      builder: (context, us) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: agency.collection('meterReadings').where('propertyId', isEqualTo: propertyId).snapshots(includeMetadataChanges: true),
        builder: (context, rs) {
          if (us.hasError || rs.hasError) return Center(child: Text('${us.error ?? rs.error}'));
          if (!us.hasData || !rs.hasData) return const Center(child: CircularProgressIndicator());
          final list = us.data!.docs.map(Unit.fromDoc).where((u) => u.occupied).toList();
          final byUnit = <String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
          for (final r in rs.data!.docs) {
            (byUnit[r['unitId'] as String] ??= []).add(r);
          }
          final done = list.where((u) => (byUnit[u.code] ?? []).any((r) => r['period'] == period)).length;
          return ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 24), children: [
            Panel(
              title: 'Water readings for $period',
              action: Text('$done / ${list.length}', style: t.titleMedium?.copyWith(color: Theme.of(context).colorScheme.primary)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
              stream: agency.collection('properties').doc(propertyId).snapshots(),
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
            Text('$done of ${list.length} occupied units read. Readings save on the phone and send when there is signal.',
                style: t.bodySmall),
              ]),
            ),
            const SizedBox(height: 8),
            for (final u in list)
              Builder(builder: (context) {
                final rows = [...(byUnit[u.code] ?? [])]..sort((a, b) => (b['period'] as String).compareTo(a['period']));
                final now = rows.where((r) => r['period'] == period).firstOrNull;
                final last = rows.where((r) => (r['period'] as String).compareTo(period) < 0).firstOrNull;
                final status = now?.data()['status'] as String?;
                final pending = now?.metadata.hasPendingWrites == true;
                return Card(
                  margin: const EdgeInsets.only(top: 8),
                  child: ListTile(
                    leading: CodeBadge(u.code),
                    title: Text(u.tenantName ?? u.code),
                    subtitle: Text(now == null
                        ? (last == null ? 'No reading yet' : 'Last: ${last['readingM3']} m³ (${last['period']})')
                        : pending
                            ? '${now['readingM3']} m³ · saved on phone, waiting for signal'
                            : switch (status) {
                                'ok' => '${now['readingM3']} m³ · used ${now['consumptionM3']} m³',
                                'baseline' => '${now['readingM3']} m³ · first reading',
                                'check' => '${now['readingM3']} m³ · office will check: ${now['reason']}',
                                _ => '${now['readingM3']} m³ · checking…',
                              }),
                    trailing: now == null
                        ? FilledButton.tonal(
                            onPressed: () => _enter(context, u, period, last?['readingM3'] as num?), child: const Text('Read'))
                        : Icon(status == 'check' ? Icons.error_outline : (pending ? Icons.cloud_upload_outlined : Icons.check_circle),
                            color: status == 'check' ? context.brand.warning : context.brand.success),
                  ),
                );
              }),
          ]);
        },
      ),
    );
  }
}
