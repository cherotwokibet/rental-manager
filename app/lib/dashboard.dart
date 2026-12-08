import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import 'models.dart';
import 'statements.dart' show functions;

String _thisMonth() {
  final n = DateTime.now();
  return '${n.year}-${n.month.toString().padLeft(2, '0')}';
}

/// The agency's month at a glance: collection, arrears, vacancies, payouts due.
class DashboardScreen extends StatefulWidget {
  final DocumentReference agency;
  const DashboardScreen({super.key, required this.agency});
  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  String _period = _thisMonth();
  late Future<Map<String, dynamic>> _data = _load();

  Future<Map<String, dynamic>> _load() => functions
      .httpsCallable('getDashboard')
      .call({'agencyId': widget.agency.id, 'period': _period}).then((r) => Map<String, dynamic>.from(r.data as Map));

  void _shift(int months) {
    final p = DateTime.parse('$_period-01');
    final d = DateTime(p.year, p.month + months, 1);
    setState(() {
      _period = '${d.year}-${d.month.toString().padLeft(2, '0')}';
      _data = _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return FutureBuilder<Map<String, dynamic>>(
      future: _data,
      builder: (context, snap) {
        final header = Row(children: [
          Text('Overview', style: t.headlineSmall),
          const SizedBox(width: 16),
          IconButton(icon: const Icon(Icons.chevron_left), onPressed: () => _shift(-1)),
          Text(_period, style: t.titleMedium),
          IconButton(icon: const Icon(Icons.chevron_right), onPressed: () => _shift(1)),
          const Spacer(),
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: () => setState(() => _data = _load())),
        ]);
        if (snap.hasError) return ListView(padding: const EdgeInsets.all(24), children: [header, Text('${snap.error}')]);
        if (!snap.hasData) return ListView(padding: const EdgeInsets.all(24), children: [header, const LinearProgressIndicator()]);
        final d = snap.data!;
        int c(Object? v) => (v as num?)?.toInt() ?? 0;
        final rent = Map<String, dynamic>.from(d['rent']);
        final occ = Map<String, dynamic>.from(d['occupancy']);
        final arrears = Map<String, dynamic>.from(d['arrears']);
        final payouts = Map<String, dynamic>.from(d['payouts']);
        final vacant = (d['vacantOver30'] as List).map((e) => Map<String, dynamic>.from(e)).toList();
        final billed = c(rent['billedCents']), collected = c(rent['collectedCents']);
        Widget tile(String k, String v, String sub, {Color? color}) => Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: SizedBox(
                  width: 190,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(k, style: t.labelMedium),
                    Text(v, style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700, color: color)),
                    Text(sub, style: t.bodySmall),
                  ]),
                ),
              ),
            );
        Widget section(String title, List<Widget> children) => Card(
              margin: const EdgeInsets.only(top: 12),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: t.titleMedium),
                  const SizedBox(height: 6),
                  ...children,
                ]),
              ),
            );
        return ListView(padding: const EdgeInsets.all(24), children: [
          header,
          Wrap(spacing: 8, runSpacing: 8, children: [
            tile('Rent collected', kes(collected), 'of ${kes(billed)} billed'
                '${rent['collectionRatePct'] != null ? ' (${rent['collectionRatePct']}%)' : ''}'),
            tile('Owed by tenants', kes(c(arrears['totalCents'])), '${arrears['tenants']} tenants in arrears',
                color: const Color(0xFFC05621)),
            tile('Occupancy', '${occ['pct']}%', '${occ['occupied']} of ${occ['rentable']} rentable units'),
            tile('Empty over 30 days', '${vacant.length}', 'units'),
            tile('Due to landlords', kes(c(payouts['totalCents'])), 'net for $_period so far'),
          ]),
          if (billed > 0)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(minHeight: 10, value: (collected / billed).clamp(0, 1).toDouble()),
              ),
            ),
          LayoutBuilder(builder: (context, box) {
            final debtors = section('Top 10 debtors', [
              for (final l in (arrears['top10'] as List).map((e) => Map<String, dynamic>.from(e)))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(children: [
                    SizedBox(width: 70, child: Text(l['unitId'], style: t.titleSmall)),
                    Expanded(child: Text(l['tenantName'] ?? '', overflow: TextOverflow.ellipsis)),
                    Text('since ${l['oldestUnpaidPeriod'] ?? '—'}  ', style: t.bodySmall),
                    Text(kes(c(l['balanceCents'])), style: t.titleSmall?.copyWith(color: const Color(0xFFC05621))),
                  ]),
                ),
            ]);
            final right = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              section('Due to landlords ($_period)', [
                for (final p in (payouts['byLandlord'] as List).map((e) => Map<String, dynamic>.from(e)))
                  Row(children: [
                    Expanded(child: Text(p['landlordName'])),
                    if (p['placeholderCommission'] == true)
                      Text('placeholder commission  ', style: t.labelSmall?.copyWith(color: const Color(0xFFB45309))),
                    Text(kes(c(p['netPayoutCents'])), style: t.titleSmall),
                  ]),
              ]),
              section('Empty over 30 days', [
                if (vacant.isEmpty) Text('None.', style: t.bodySmall),
                for (final v in vacant)
                  Text('${v['unitId']} · ${v['propertyName'] ?? ''} · ${v['days']} days${v['status'] == 'repair' ? ' (repair)' : ''}'),
              ]),
            ]);
            if (box.maxWidth < 800) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [debtors, right]);
            return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: debtors),
              const SizedBox(width: 12),
              Expanded(child: right),
            ]);
          }),
        ]);
      },
    );
  }
}
