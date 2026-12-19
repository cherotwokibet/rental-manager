import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import 'models.dart';
import 'statements.dart' show functions;
import 'ui/date_picker.dart' show formatMonth;
import 'ui/theme.dart';
import 'ui/widgets.dart';

String _thisMonth() {
  final n = DateTime.now();
  return '${n.year}-${n.month.toString().padLeft(2, '0')}';
}

/// The agency's month at a glance: collection, arrears, vacancies, payouts due.
class DashboardScreen extends StatefulWidget {
  final DocumentReference agency;

  /// Opens another page of the office app by its index (Units = 1, Vacancies = 4, Statements = 6).
  final ValueChanged<int>? onOpen;
  const DashboardScreen({super.key, required this.agency, this.onOpen});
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

  static const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

  String get _periodLabel {
    final p = DateTime.parse('$_period-01');
    return '${_months[p.month - 1]} ${p.year}';
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final now = DateTime.now();
    final greeting = switch (now.hour) { < 12 => 'Good morning', < 17 => 'Good afternoon', _ => 'Good evening' };
    final phone = isPhone(context);
    void open(int i) => widget.onOpen?.call(i);
    return FutureBuilder<Map<String, dynamic>>(
      future: _data,
      builder: (context, snap) {
        final monthPicker = Container(
          height: 44,
          decoration: BoxDecoration(
            color: scheme.surface,
            borderRadius: BorderRadius.circular(b.radiusSm),
            border: Border.all(color: b.borderStrong),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(visualDensity: VisualDensity.compact, tooltip: 'Previous month', icon: const Icon(Icons.chevron_left), onPressed: () => _shift(-1)),
            Text(_periodLabel, style: t.labelLarge),
            IconButton(visualDensity: VisualDensity.compact, tooltip: 'Next month', icon: const Icon(Icons.chevron_right), onPressed: () => _shift(1)),
          ]),
        );
        final header = PageHeader(
          title: phone ? 'Overview' : greeting,
          subtitle: phone ? 'How $_periodLabel is going' : 'How $_periodLabel is going across every building',
          actions: [
            monthPicker,
            if (!phone)
              OutlinedButton.icon(
                onPressed: () => setState(() => _data = _load()),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Refresh'),
              ),
          ],
        );
        final pad = pagePadding(context);
        if (snap.hasError) {
          return ListView(padding: pad, children: [header, Panel(child: Text("Couldn't load the overview: ${snap.error}", style: TextStyle(color: scheme.error)))]);
        }
        if (!snap.hasData) {
          return ListView(padding: pad, children: [header, const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator()))]);
        }
        final d = snap.data!;
        int c(Object? v) => (v as num?)?.toInt() ?? 0;
        final rent = Map<String, dynamic>.from(d['rent']);
        final occ = Map<String, dynamic>.from(d['occupancy']);
        final arrears = Map<String, dynamic>.from(d['arrears']);
        final payouts = Map<String, dynamic>.from(d['payouts']);
        final vacant = (d['vacantOver30'] as List).map((e) => Map<String, dynamic>.from(e)).toList();
        final billed = c(rent['billedCents']), collected = c(rent['collectedCents']);
        final rate = billed == 0 ? null : (collected * 100 / billed).round();
        final owed = c(arrears['totalCents']);

        final stats = StatGrid(maxAcross: 5, children: [
          StatCard(
            icon: Icons.payments_outlined,
            label: 'Rent collected',
            value: kes(collected),
            caption: billed == 0 ? 'Nothing billed yet' : 'of ${kes(billed)} billed · $rate%',
            tone: StatTone.good,
            onTap: () => open(1),
          ),
          StatCard(
            icon: Icons.account_balance_wallet_outlined,
            label: 'Owed by tenants',
            value: kes(owed),
            caption: '${arrears['tenants']} tenants in arrears'
                '${c((d['formerArrears'] as Map?)?['totalCents']) > 0 ? ' · past tenants owe ${kes(c((d['formerArrears'] as Map)['totalCents']))}' : ''}',
            tone: owed > 0 ? StatTone.bad : StatTone.normal,
            onTap: () => open(1),
          ),
          StatCard(
            icon: Icons.home_work_outlined,
            label: 'Occupancy',
            value: '${occ['pct']}%',
            caption: '${occ['occupied']} of ${occ['rentable']} rentable units',
            onTap: () => open(1),
          ),
          StatCard(
            icon: Icons.meeting_room_outlined,
            label: 'Empty over 30 days',
            value: '${vacant.length}',
            caption: vacant.isEmpty ? 'No long vacancies' : 'units losing rent',
            tone: vacant.isEmpty ? StatTone.normal : StatTone.attention,
            onTap: () => open(4),
          ),
          StatCard(
            icon: Icons.request_quote_outlined,
            label: 'Due to landlords',
            value: kes(c(payouts['totalCents'])),
            caption: 'net for $_periodLabel so far',
            onTap: () => open(6),
          ),
        ]);

        final collection = Panel(
          title: 'Rent collection',
          subtitle: _periodLabel,
          action: rate == null
              ? StatusPill(label: 'No bills yet', color: b.textMuted)
              : Text('$rate%', style: t.headlineSmall?.copyWith(color: scheme.primary)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(minHeight: 12, value: billed == 0 ? 0 : (collected / billed).clamp(0, 1).toDouble()),
            ),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: Text('${kes(collected)} collected', style: t.bodySmall?.copyWith(fontWeight: FontWeight.w600))),
              Text('${kes((billed - collected).clamp(0, billed))} still to collect', style: t.bodySmall),
            ]),
          ]),
        );

        final top = (arrears['top10'] as List).map((e) => Map<String, dynamic>.from(e)).toList();
        final debtors = Panel(
          title: 'Top debtors',
          subtitle: 'Who owes the most, and since when',
          action: TextButton(onPressed: () => open(1), child: const Text('All units')),
          child: top.isEmpty
              ? const EmptyState(icon: Icons.verified_outlined, line: 'Nobody owes rent. Well done.')
              : Column(children: [
                  for (final (i, l) in top.indexed) ...[
                    if (i > 0) const Divider(height: 1),
                    ListRow(
                      leading: CodeBadge(l['unitId']),
                      title: l['tenantName'] ?? '',
                      subtitle: l['oldestUnpaidPeriod'] is String ? 'since ${formatMonth(l['oldestUnpaidPeriod'] as String)}' : '—',
                      trailing: Text(kes(c(l['balanceCents'])),
                          style: t.titleSmall?.copyWith(color: b.danger, fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()])),
                    ),
                  ],
                ]),
        );

        final landlords = (payouts['byLandlord'] as List).map((e) => Map<String, dynamic>.from(e)).toList();
        final payoutPanel = Panel(
          title: 'Due to landlords',
          subtitle: _periodLabel,
          action: TextButton(onPressed: () => open(6), child: const Text('Statements')),
          child: landlords.isEmpty
              ? const EmptyState(icon: Icons.request_quote_outlined, line: 'No payouts yet this month.')
              : Column(children: [
                  for (final (i, p) in landlords.indexed) ...[
                    if (i > 0) const Divider(height: 1),
                    ListRow(
                      leading: CircleAvatar(
                        radius: 16,
                        backgroundColor: b.primarySoft,
                        child: Icon(Icons.person_outline, size: 18, color: scheme.primary),
                      ),
                      title: p['landlordName'],
                      subtitle: p['placeholderCommission'] == true ? 'Placeholder commission: set the real rate' : null,
                      trailing: Text(kes(c(p['netPayoutCents'])), style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                    ),
                  ],
                ]),
        );

        final vacantPanel = Panel(
          title: 'Empty over 30 days',
          subtitle: 'Advertise or let these first',
          action: TextButton(onPressed: () => open(4), child: const Text('Vacancies')),
          child: vacant.isEmpty
              ? const EmptyState(icon: Icons.check_circle_outline, line: 'No unit has been empty for a month.')
              : Column(children: [
                  for (final (i, v) in vacant.indexed) ...[
                    if (i > 0) const Divider(height: 1),
                    ListRow(
                      leading: CodeBadge(v['unitId']),
                      title: v['propertyName'] ?? '',
                      subtitle: v['status'] == 'repair' ? 'Under repair' : 'Vacant',
                      trailing: StatusPill(label: '${v['days']} days', color: (v['days'] as num) > 60 ? b.danger : b.warning),
                    ),
                  ],
                ]),
        );

        return RefreshIndicator(
          onRefresh: () async {
            setState(() => _data = _load());
            await _data;
          },
          child: ListView(padding: pad, children: [
            header,
            stats,
            const SizedBox(height: 16),
            TwoUp(
              flexLeft: 3,
              flexRight: 2,
              left: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [collection, const SizedBox(height: 16), debtors]),
              right: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [payoutPanel, const SizedBox(height: 16), vacantPanel]),
            ),
          ]),
        );
      },
    );
  }
}
