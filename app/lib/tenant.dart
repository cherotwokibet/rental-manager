import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'call_error.dart';
import 'models.dart';
import 'ui/date_picker.dart' show formatMonth, formatDay, isoDay;
import 'ui/format.dart';
import 'ui/theme.dart';
import 'ui/resident_shell.dart';
import 'ui/widgets.dart';
import 'complaints.dart';
import 'repairs.dart';
import 'tenant_statement.dart' show MyStatementSheet;
import 'agreements.dart' show MyAgreementsCard;
import 'tenancy_notices.dart' show TenantNoticeCard;
import 'statements.dart' show functions;
import 'ui/live.dart';
import 'water.dart';

/// Phone screens for a tenant: what they owe and by when, how to pay, their
/// statement month by month with invoice PDFs, and repairs.
class TenantHome extends StatefulWidget {
  final String agencyId, unitId, leaseId;
  /// After switching to another unit the same person rents: read the new sign-in.
  final VoidCallback? onSwitched;
  const TenantHome({super.key, required this.agencyId, required this.unitId, required this.leaseId, this.onSwitched});
  @override
  State<TenantHome> createState() => _TenantHomeState();
}

class _TenantHomeState extends State<TenantHome> {
  int _tab = 0;
  late final agency = FirebaseFirestore.instance.collection('agencies').doc(widget.agencyId);
  late final Future<Map<String, dynamic>> _pay = functions
      .httpsCallable('tenantPaymentInfo')
      .call({'agencyId': widget.agencyId})
      .then((r) => (r.data as Map).cast<String, dynamic>());
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _lease = agency.collection('leases').doc(widget.leaseId).liveSnapshots();
  /// Every unit this person rents (one tenant record), found by the phone or email they signed in with.
  late final Future<List<Map<String, dynamic>>> _myUnits = functions
      .httpsCallable('linkMyTenancy')
      .call({'list': true})
      .then((r) => ((r.data['choices'] as List?) ?? []).map((c) => (c as Map).cast<String, dynamic>()).toList())
      .catchError((_) => <Map<String, dynamic>>[]);

  void go(int tab) => setState(() => _tab = tab);

  void reportRepair() => showAdaptiveSheet(
    context,
    builder: (_) => ReportRepairSheet(agency: agency, unitId: widget.unitId),
  );

  void makeComplaint() => showAdaptiveSheet(
    context,
    builder: (_) => ComplaintSheet(agency: agency, unitId: widget.unitId, onRepair: reportRepair),
  );

  void downloadStatement() => showAdaptiveSheet(
    context,
    builder: (_) => MyStatementSheet(agencyId: widget.agencyId, unitId: widget.unitId),
  );

  late final complaintsQuery =
      agency.collection('complaints').where('leaseId', isEqualTo: widget.leaseId).orderBy('createdAt', descending: true);
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _complaints = complaintsQuery.liveSnapshots();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<String, dynamic>>(
      future: _pay,
      builder: (context, s) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _complaints,
        builder: (context, cs) {
        final agencyName = s.data?['agencyName'] as String?;
        // Complaints the office has answered and that wait on the tenant.
        final answered = (cs.data?.docs ?? []).where((d) => d['waitingOn'] == 'tenant' && d['status'] != 'closed').length;
        return ResidentShell(
          title: 'My home · ${widget.unitId}',
          subtitle: Text(agencyName ?? ''),
          roleLabel: 'Tenant',
          footerName: 'Unit ${widget.unitId}',
          footerLine: agencyName,
          places: [
            ResidentPlace(icon: Icons.home_outlined, selectedIcon: Icons.home, label: 'Home'),
            ResidentPlace(icon: Icons.receipt_long_outlined, selectedIcon: Icons.receipt_long, label: 'Statement'),
            ResidentPlace(icon: Icons.handyman_outlined, selectedIcon: Icons.handyman, label: 'Repairs'),
            ResidentPlace(icon: Icons.forum_outlined, selectedIcon: Icons.forum, label: 'Complaints', badge: answered),
          ],
          selected: _tab,
          onSelect: go,
          onSignOut: FirebaseAuth.instance.signOut,
          body: switch (_tab) {
            0 => _Overview(home: this),
            1 => _Statement(home: this),
            2 => _Repairs(home: this),
            _ => _Complaints(home: this),
          },
        );
        },
      ),
    );
  }
}

/// Copies [value] and says so.
Future<void> _copy(BuildContext context, String what, String value) async {
  await Clipboard.setData(ClipboardData(text: value));
  if (context.mounted) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('$what $value copied'), duration: const Duration(seconds: 2)));
  }
}

class _Overview extends StatelessWidget {
  final _TenantHomeState home;
  const _Overview({required this.home});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: home._lease,
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final lease = snap.data!.data() ?? {};
        final b = Balance.fromMap((lease['balance'] as Map?)?.cast<String, dynamic>());
        final now = DateTime.now();
        // Next month's rent, which a change may already have set.
        final rentCents = rentFor(lease, isoDay(DateTime.utc(now.year, now.month + 1)).substring(0, 7));
        final change = lease['nextRentFrom'] as String?;
        return FutureBuilder<Map<String, dynamic>>(
          future: home._pay,
          builder: (context, ps) {
            final p = ps.data;
            final dueDay = (p?['dueDay'] as num?)?.toInt() ?? 5;
            final balance = _BalanceCard(
              balance: b,
              dueDay: dueDay,
              rentCents: rentCents,
              onPay: p?['payInApp'] == true
                  ? () => showAdaptiveSheet(
                      context,
                      builder: (_) => _PaySheet(agency: home.agency, owedCents: b.totalCents > 0 ? b.totalCents : 0),
                    )
                  : null,
            );
            // Same height for every tile, even when one label wraps to three lines.
            final actions = IntrinsicHeight(
              child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _QuickAction(icon: Icons.receipt_long_outlined, label: 'Statement\n& invoices', onTap: () => home.go(1)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _QuickAction(icon: Icons.build_outlined, label: 'Report\na repair', onTap: home.reportRepair),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _QuickAction(icon: Icons.forum_outlined, label: 'Make a\ncomplaint', onTap: home.makeComplaint),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _QuickAction(
                    icon: Icons.copy_rounded,
                    label: 'Copy account\nnumber',
                    onTap: () => _copy(context, 'Account number', home.widget.unitId),
                  ),
                ),
              ],
            ),
            );
            final howToPay = p == null ? null : _HowToPay(info: p, owedCents: b.totalCents);
            final recent = _RecentPayments(home: home);
            final use = (lease['waterUse'] as Map?)?.cast<String, dynamic>();
            final water = use == null ? null : WaterUseCard(use: use);
            final phone = isPhone(context);
            return ResidentPage(
              title: phone ? null : 'Home',
              subtitle: 'What you owe, how to pay, and your latest payments.',
              children: [
                _MyUnits(home: home),
                TenantNoticeCard(agency: home.agency, leaseId: home.widget.leaseId),
                if (change != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Panel(
                      title: 'Your rent changes from ${formatMonth(change)}',
                      subtitle: '${kes((lease['rentCents'] as num).toInt())} a month until then, ${kes(rentFor(lease, change))} a month after.',
                      child: const SizedBox.shrink(),
                    ),
                  ),
                LayoutBuilder(
                  builder: (context, c) {
                    if (c.maxWidth < 820) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          balance,
                          const SizedBox(height: 12),
                          actions,
                          const SizedBox(height: 12),
                          if (water != null) ...[water, const SizedBox(height: 12)],
                          if (howToPay != null) ...[howToPay, const SizedBox(height: 12)],
                          recent,
                        ],
                      );
                    }
                    // Laptop: money on the left, how to pay and history on the right.
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 11,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [balance, const SizedBox(height: 16), actions, const SizedBox(height: 16), if (water != null) ...[water, const SizedBox(height: 16)], recent],
                          ),
                        ),
                        const SizedBox(width: 20),
                        Expanded(flex: 9, child: howToPay ?? const SizedBox()),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 12),
                MyAgreementsCard(agencyId: home.widget.agencyId),
              ],
            );
          },
        );
      },
    );
  }
}

/// Someone renting two or more units: which one they are looking at, and a switch.
class _MyUnits extends StatefulWidget {
  final _TenantHomeState home;
  const _MyUnits({required this.home});
  @override
  State<_MyUnits> createState() => _MyUnitsState();
}

class _MyUnitsState extends State<_MyUnits> {
  String? _switching;

  Future<void> _switch(String leaseId) async {
    setState(() => _switching = leaseId);
    try {
      await functions.httpsCallable('linkMyTenancy').call({'leaseId': leaseId});
      widget.home.widget.onSwitched?.call();
    } on FirebaseFunctionsException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.plainOr('Could not switch unit'))));
        setState(() => _switching = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: widget.home._myUnits,
      builder: (context, s) {
        final units = (s.data ?? []).where((c) => c['agencyId'] == widget.home.widget.agencyId).toList();
        if (units.length < 2) return const SizedBox.shrink();
        final t = Theme.of(context).textTheme;
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Panel(
            key: const Key('my-units'),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('You rent ${units.length} units', style: t.titleSmall),
              const SizedBox(height: 2),
              Text('Each unit has its own balance and account number. Tap one to see it.', style: t.bodySmall),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final c in units)
                  ChoiceChip(
                    label: Text(c['unitId'] as String),
                    selected: c['leaseId'] == widget.home.widget.leaseId,
                    avatar: _switching == c['leaseId'] ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)) : null,
                    onSelected: _switching != null || c['leaseId'] == widget.home.widget.leaseId ? null : (_) => _switch(c['leaseId'] as String),
                  ),
              ]),
            ]),
          ),
        );
      },
    );
  }
}

class _BalanceCard extends StatelessWidget {
  final Balance balance;
  final int dueDay;
  final int? rentCents;
  final VoidCallback? onPay;
  const _BalanceCard({required this.balance, required this.dueDay, required this.rentCents, required this.onPay});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final brand = context.brand;
    final on = scheme.onPrimary;
    final b = balance;
    final owes = b.totalCents > 0;

    // When it is (or was) due.
    String? dueLine;
    var overdue = false;
    if (owes && b.oldestUnpaidPeriod != null) {
      // The bill's own date: a move-in bill is due on moving in, not on that month's usual day.
      final due = b.oldestUnpaidDue != null ? DateTime.parse(b.oldestUnpaidDue!) : dueDateOf(b.oldestUnpaidPeriod!, dueDay);
      final n = daysFromToday(due);
      overdue = n < 0;
      final day = due.year == DateTime.now().year ? weekdayDay(due) : formatDay(due);
      dueLine = overdue ? 'Overdue by ${-n} day${n == -1 ? '' : 's'} · was due $day' : 'Due $day · ${relativeDays(n)}';
    } else if (!owes) {
      final now = DateTime.now();
      var next = DateTime(now.year, now.month + 1, 1);
      next = dueDateOf('${next.year}-${next.month.toString().padLeft(2, '0')}', dueDay);
      dueLine = 'Next rent${rentCents != null && rentCents! > 0 ? ' of ${kes(rentCents!)}' : ''} is due ${formatDay(next)}';
    }

    final parts = [
      ('Rent', b.rentCents),
      ('Water', b.waterCents),
      ('Other', b.totalCents - b.rentCents - b.waterCents),
    ].where((e) => e.$2 != 0).toList();

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(brand.radiusCard + 4),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: owes
              ? [scheme.primary, Color.lerp(scheme.primary, Colors.black, 0.4)!]
              : [brand.success, Color.lerp(brand.success, Colors.black, 0.35)!],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                owes ? 'Balance to pay' : (b.totalCents < 0 ? 'Paid ahead' : 'All paid up'),
                style: t.titleSmall?.copyWith(color: on.withValues(alpha: 0.85)),
              ),
              const Spacer(),
              Icon(owes ? Icons.account_balance_wallet_outlined : Icons.verified_outlined, color: brand.accent),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            b.totalCents == 0 ? 'KES 0' : kes(b.totalCents.abs()),
            style: t.displaySmall?.copyWith(color: on, fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()]),
          ),
          if (b.totalCents < 0) Text('This goes towards your next rent.', style: t.bodySmall?.copyWith(color: on.withValues(alpha: 0.85))),
          if (dueLine != null) ...[
            const SizedBox(height: 10),
            DecoratedBox(
              decoration: BoxDecoration(
                color: overdue ? brand.accent : on.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(overdue ? Icons.error_outline : Icons.event_outlined, size: 16, color: overdue ? brand.onAccent : on),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        dueLine,
                        style: t.labelMedium?.copyWith(color: overdue ? brand.onAccent : on, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (owes && parts.length > 1) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(color: on.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(brand.radiusMd)),
              child: Column(
                children: [
                  for (final (k, v) in parts)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          Text(k, style: t.bodyMedium?.copyWith(color: on.withValues(alpha: 0.85))),
                          const Spacer(),
                          Text(
                            kes(v),
                            style: t.bodyMedium?.copyWith(color: on, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (owes && b.oldestUnpaidPeriod != null) ...[
            const SizedBox(height: 8),
            Text('Unpaid since ${formatMonth(b.oldestUnpaidPeriod!)}', style: t.bodySmall?.copyWith(color: on.withValues(alpha: 0.8))),
          ],
          if (owes && onPay != null) ...[
            const SizedBox(height: 16),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: brand.accent,
                foregroundColor: brand.onAccent,
                minimumSize: const Size.fromHeight(50),
                textStyle: t.titleSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
              icon: const Icon(Icons.phone_iphone),
              label: Text('Pay ${kes(b.totalCents)} with M-Pesa'),
              onPressed: onPay,
            ),
          ],
        ],
      ),
    );
  }
}

class _QuickAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _QuickAction({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(context.brand.radiusMd),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
          child: Column(
            children: [
              Icon(icon, color: scheme.primary),
              const SizedBox(height: 6),
              Text(
                label,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurface, fontWeight: FontWeight.w600, height: 1.3),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HowToPay extends StatelessWidget {
  final Map<String, dynamic> info;
  final int owedCents;
  const _HowToPay({required this.info, required this.owedCents});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final paybill = info['paybill'] as String?;
    final account = '${info['account']}';
    final dueDay = (info['dueDay'] as num?)?.toInt() ?? 5;
    Widget step(int n, Widget child) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          CircleAvatar(
            radius: 12,
            backgroundColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.1),
            child: Text(
              '$n',
              style: t.labelSmall?.copyWith(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: child),
        ],
      ),
    );
    Widget copyRow(String k, String v) => Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(k, style: t.bodySmall),
              SelectableText(v, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700, letterSpacing: 1)),
            ],
          ),
        ),
        IconButton.filledTonal(tooltip: 'Copy $k', icon: const Icon(Icons.copy_rounded, size: 18), onPressed: () => _copy(context, k, v)),
      ],
    );
    return Panel(
      title: info['payInApp'] == true && owedCents > 0 ? 'Or pay from your M-Pesa menu' : 'How to pay with M-Pesa',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          step(1, Text('Open M-Pesa › Lipa na M-Pesa › Pay Bill', style: t.bodyMedium)),
          step(2, paybill == null ? Text('Business number: ask the office', style: t.bodyMedium) : copyRow('Business number', paybill)),
          step(3, copyRow('Account number', account)),
          step(
            4,
            Text(owedCents > 0 ? 'Amount: ${kes(owedCents)}, then enter your PIN' : 'Enter the amount, then your PIN', style: t.bodyMedium),
          ),
          const SizedBox(height: 6),
          Text(
            'Rent is due on the ${ordinal(dueDay)} of each month. Your payment shows here within a minute and you get an SMS receipt.',
            style: t.bodySmall,
          ),
        ],
      ),
    );
  }
}

String _method(Object? m) => switch (m) {
  'mpesa' || 'import' => 'M-Pesa',
  'bank' => 'Bank',
  'cash' => 'Cash',
  'deposit' => 'From deposit',
  _ => '$m',
};

class _RecentPayments extends StatelessWidget {
  final _TenantHomeState home;
  const _RecentPayments({required this.home});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: home.agency
          .collection('payments')
          .where('leaseId', isEqualTo: home.widget.leaseId)
          .orderBy('paidAt', descending: true)
          .limit(8) // a few more than shown: reversed payments are left out
          .snapshots(),
      builder: (context, s) {
        final docs = (s.data?.docs ?? [])
            .where((d) => d.data()['reversed'] != true && d.data()['source'] != 'refund')
            .take(3)
            .toList();
        return Panel(
          title: 'Recent payments',
          action: TextButton(onPressed: () => home.go(1), child: const Text('See all')),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (s.hasError) Text('${s.error}', style: t.bodySmall),
              if (!s.hasData && !s.hasError)
                const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: LinearProgressIndicator(minHeight: 2)),
              if (s.hasData && docs.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text('No payments yet. When you pay, it shows here with its M-Pesa code.', style: t.bodySmall),
                ),
              for (final d in docs)
                ListRow(
                  leading: CircleAvatar(
                    radius: 16,
                    backgroundColor: context.brand.success.withValues(alpha: 0.12),
                    child: Icon(Icons.check, size: 18, color: context.brand.success),
                  ),
                  title: kes((d['amountCents'] as num).toInt()),
                  subtitle: [
                    friendlyDay(d['paidAt'] as String),
                    _method(d['method']),
                    if ((d.data()['mpesaReceipts'] as List?)?.isNotEmpty == true) (d['mpesaReceipts'] as List).first as String,
                  ].join(' · '),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// The tenant's account month by month, newest first, with the invoice PDF for each month.
class _Statement extends StatefulWidget {
  final _TenantHomeState home;
  const _Statement({required this.home});
  @override
  State<_Statement> createState() => _StatementState();
}

class _StatementState extends State<_Statement> {
  late final _entries = widget.home.agency.collection('leases').doc(widget.home.widget.leaseId).collection('ledgerEntries').liveSnapshots();
  late final _invoices = widget.home.agency.collection('invoices').where('leaseId', isEqualTo: widget.home.widget.leaseId).liveSnapshots();
  String _show = 'all';

  Future<void> _openInvoice(String invoiceId, String period) async {
    final h = widget.home;
    try {
      final url = await FirebaseStorage.instance.ref('invoices/${h.agency.id}/${h.widget.leaseId}/$invoiceId.pdf').getDownloadURL();
      await launchUrl(Uri.parse(url));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('The invoice PDF for ${formatMonth(period)} is not ready yet. It is sent by SMS on the invoice day.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final brand = context.brand;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _invoices,
      builder: (context, inv) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _entries,
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text('${snap.error}'));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          // Monthly invoices (not damage or move-out bills) by period.
          final invoiceByPeriod = <String, String>{
            for (final d in inv.data?.docs ?? <QueryDocumentSnapshot<Map<String, dynamic>>>[])
              if (d.id == '${widget.home.widget.leaseId}-${d.data()['period']}') d.data()['period'] as String: d.id,
          };
          final lines = snap.data!.docs.map(LedgerLine.fromDoc).toList()
            ..sort((a, b) => '${a.period}${a.effectiveAt}'.compareTo('${b.period}${b.effectiveAt}'));
          final reversed = reversedIds(lines);
          var running = 0;
          final rows = [for (final l in lines) (l, running += l.amountCents)];
          final byMonth = <String, List<(LedgerLine, int)>>{};
          for (final r in rows.reversed) {
            (byMonth[r.$1.period] ??= []).add(r);
          }
          final paidTotal = lines.where((l) => l.type == 'payment' && !reversed.contains(l.id)).fold<int>(0, (s, l) => s - l.amountCents);
          bool shown(LedgerLine l) => switch (_show) {
            'bills' => l.amountCents > 0,
            'payments' => l.amountCents < 0,
            _ => true,
          };

          final phone = isPhone(context);
          final download = FilledButton.tonalIcon(
            key: const Key('my-statement-open'),
            style: FilledButton.styleFrom(minimumSize: Size(phone ? double.infinity : 0, 46)),
            icon: const Icon(Icons.download_rounded),
            label: const Text('Download statement'),
            onPressed: widget.home.downloadStatement,
          );
          return ResidentPage(
            title: 'Statement',
            subtitle: 'Your bills and payments month by month, with each month\'s invoice.',
            maxWidth: 860,
            actions: [if (!phone) download],
            children: [
              if (phone) ...[download, const SizedBox(height: 12)],
              StatGrid(
                maxAcross: 2,
                children: [
                  StatCard(
                    icon: Icons.account_balance_wallet_outlined,
                    label: running > 0 ? 'Balance to pay' : (running < 0 ? 'Paid ahead' : 'Balance'),
                    value: kes(running.abs()),
                    tone: running > 0 ? StatTone.bad : StatTone.good,
                  ),
                  StatCard(icon: Icons.payments_outlined, label: 'Paid so far', value: kes(paidTotal)),
                ],
              ),
              const SizedBox(height: 12),
              ChipRow<String>(
                options: const {'all': 'Everything', 'bills': 'Bills', 'payments': 'Payments'},
                selected: _show,
                onSelected: (v) => setState(() => _show = v),
              ),
              const SizedBox(height: 4),
              if (rows.isEmpty)
                Panel(
                  child: FriendlyEmpty(
                    icon: Icons.receipt_long_outlined,
                    title: 'Nothing here yet',
                    line: 'Your first bill shows here when the month\'s rent is invoiced.',
                  ),
                ),
              for (final e in byMonth.entries)
                if (e.value.any((r) => shown(r.$1)))
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Panel(
                      title: formatMonth(e.key),
                      subtitle: _monthSummary(e.value, reversed),
                      action: invoiceByPeriod[e.key] == null
                          ? null
                          : TextButton.icon(
                              icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                              label: const Text('Invoice'),
                              onPressed: () => _openInvoice(invoiceByPeriod[e.key]!, e.key),
                            ),
                      child: Column(
                        children: [
                          for (final (l, bal) in e.value.where((r) => shown(r.$1)))
                            ListRow(
                              leading: _lineIcon(context, l),
                              title: _lineTitle(l),
                              subtitle: _lineDetail(l),
                              subtitleLines: 2,
                              trailing: Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    l.amountCents < 0 ? '−${kes(-l.amountCents)}' : kes(l.amountCents),
                                    style: t.titleSmall?.copyWith(
                                      color: l.amountCents < 0 ? brand.success : null,
                                      fontWeight: FontWeight.w700,
                                      fontFeatures: const [FontFeature.tabularFigures()],
                                    ),
                                  ),
                                  Text(
                                    bal < 0 ? '${kes(-bal)} ahead' : 'Balance ${kes(bal)}',
                                    style: t.labelSmall?.copyWith(color: brand.textMuted),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
            ],
          );
        },
      ),
    );
  }

  String _monthSummary(List<(LedgerLine, int)> all, Set<String> reversed) {
    final rows = all.where((r) => r.$1.type != 'reversal' && !reversed.contains(r.$1.id));
    final billed = rows.where((r) => r.$1.amountCents > 0 && r.$1.type != 'opening_balance').fold<int>(0, (s, r) => s + r.$1.amountCents);
    final paid = rows.where((r) => r.$1.type == 'payment').fold<int>(0, (s, r) => s - r.$1.amountCents);
    return [if (billed > 0) 'Billed ${kes(billed)}', if (paid > 0) 'Paid ${kes(paid)}'].join(' · ');
  }
}

String _accountName(String a) => switch (a) {
  'rent' => 'Rent',
  'water' => 'Water',
  'service' => 'Service charge',
  'deposit' => 'Deposit',
  'penalty' => 'Late fee',
  'damage' => 'Damage charge',
  _ => a,
};

String _lineTitle(LedgerLine l) => switch (l.type) {
  'opening_balance' => 'Balance brought forward',
  'payment' => l.account == 'rent' ? 'Payment received' : 'Payment received · ${_accountName(l.account).toLowerCase()}',
  // The month is the group heading, so the line just says what the bill is for.
  'invoice' when l.account == 'rent' || l.account == 'water' || l.account == 'service' => '${_accountName(l.account)} bill',
  'invoice' => l.description != null ? friendlyPeriods(l.description!) : _accountName(l.account),
  _ => friendlyPeriods(l.description ?? '${l.typeLabel} · ${_accountName(l.account).toLowerCase()}'),
};

/// The day, and for water the units, price and meter numbers.
String _lineDetail(LedgerLine l) => [
  if (l.type == 'invoice' && l.account == 'water') waterDetail(l.description ?? ''),
  friendlyDay(l.effectiveAt),
].where((s) => s.isNotEmpty).join(' · ');

Widget _lineIcon(BuildContext context, LedgerLine l) {
  final brand = context.brand;
  final scheme = Theme.of(context).colorScheme;
  final (IconData icon, Color color) = switch (l.type) {
    'payment' => (Icons.south_west_rounded, brand.success),
    'opening_balance' => (Icons.history_rounded, brand.textMuted),
    'invoice' => (l.account == 'water' ? Icons.water_drop_outlined : Icons.receipt_outlined, scheme.primary),
    _ => (Icons.swap_horiz_rounded, brand.info),
  };
  return CircleAvatar(
    radius: 16,
    backgroundColor: color.withValues(alpha: 0.1),
    child: Icon(icon, size: 17, color: color),
  );
}

class _Repairs extends StatelessWidget {
  final _TenantHomeState home;
  const _Repairs({required this.home});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final phone = isPhone(context);
    final report = FilledButton.icon(
      style: FilledButton.styleFrom(minimumSize: Size(phone ? double.infinity : 0, 50)),
      icon: const Icon(Icons.add_a_photo_outlined),
      label: const Text('Report a repair'),
      onPressed: home.reportRepair,
    );
    return ResidentPage(
      title: 'Repairs',
      subtitle: 'Report anything broken in ${home.widget.unitId}. The caretaker sees it straight away.',
      maxWidth: 860,
      actions: [if (!phone) report],
      children: [
        if (phone) report,
        const SizedBox(height: 18),
        Text('Your requests', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        RepairList(
          agency: home.agency,
          query: home.agency.collection('repairs').where('leaseId', isEqualTo: home.widget.leaseId).orderBy('createdAt', descending: true),
          emptyWidget: const Panel(
            child: FriendlyEmpty(
              icon: Icons.handyman_outlined,
              title: 'No repairs reported',
              line: 'A leaking tap, a broken lock, no water? Report it with a photo and follow it here from reported to fixed.',
            ),
          ),
        ),
      ],
    );
  }
}

class _Complaints extends StatelessWidget {
  final _TenantHomeState home;
  const _Complaints({required this.home});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final phone = isPhone(context);
    final make = FilledButton.icon(
      key: const Key('make-complaint'),
      style: FilledButton.styleFrom(minimumSize: Size(phone ? double.infinity : 0, 50)),
      icon: const Icon(Icons.forum_outlined),
      label: const Text('Make a complaint'),
      onPressed: home.makeComplaint,
    );
    return ResidentPage(
      title: 'Complaints',
      subtitle: 'Noise, neighbours, security, rubbish, water or power, your bills, or how staff treated you. '
          'The office answers here. For something broken, use Repairs.',
      maxWidth: 860,
      actions: [if (!phone) make],
      children: [
        if (phone) make,
        const SizedBox(height: 18),
        Text('Your complaints', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        ComplaintList(
          agency: home.agency,
          query: home.complaintsQuery,
          viewer: ComplaintViewer.tenant,
          emptyWidget: const Panel(
            child: FriendlyEmpty(
              icon: Icons.forum_outlined,
              title: 'No complaints sent',
              line: 'Loud music at night, the gate left open, rubbish not collected, a charge you do not understand? '
                  'Tell the office here and follow their answer.',
            ),
          ),
        ),
      ],
    );
  }
}

/// Asks M-Pesa to send a PIN prompt to the tenant's phone, then follows the result.
class _PaySheet extends StatefulWidget {
  final DocumentReference agency;
  final int owedCents;
  const _PaySheet({required this.agency, required this.owedCents});
  @override
  State<_PaySheet> createState() => _PaySheetState();
}

class _PaySheetState extends State<_PaySheet> {
  late final _amount = TextEditingController(text: widget.owedCents > 0 ? '${(widget.owedCents + 99) ~/ 100}' : '');
  final _phone = TextEditingController();
  bool _busy = false;
  String? _error, _requestId, _sentTo;

  Future<void> _pay() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await functions.httpsCallable('payWithMpesa').call({
        'agencyId': widget.agency.id,
        'amountKes': int.tryParse(_amount.text.trim().replaceAll(',', '')) ?? 0,
        if (_phone.text.trim().isNotEmpty) 'phone': _phone.text.trim(),
      });
      setState(() {
        _requestId = r.data['checkoutRequestId'];
        _sentTo = r.data['phone'];
      });
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Pay with M-Pesa', style: t.titleLarge),
          const SizedBox(height: 12),
          if (_requestId == null) ...[
            TextField(
              controller: _amount,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Amount', prefixText: 'KES '),
            ),
            TextField(
              controller: _phone,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                labelText: 'M-Pesa number (optional)',
                helperText: 'Leave empty to use the number the office has for you',
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            const SizedBox(height: 16),
            FilledButton(onPressed: _busy ? null : _pay, child: Text(_busy ? 'Sending…' : 'Send the prompt to my phone')),
          ] else
            StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
              stream: widget.agency.collection('stkRequests').doc(_requestId).snapshots(),
              builder: (context, s) {
                final d = s.data?.data();
                final status = d?['status'] ?? 'pending';
                final (IconData icon, Color color, String text) = switch (status) {
                  'paid' => (
                    Icons.check_circle,
                    context.brand.success,
                    'Paid ${kes((d!['paidCents'] as num).toInt())}. Receipt ${d['receipt']}. Your balance is updated.',
                  ),
                  'pending' => (Icons.phone_android, context.brand.info, 'Check your phone ($_sentTo) and enter your M-Pesa PIN.'),
                  _ => (
                    Icons.error_outline,
                    context.brand.warning,
                    '${d?['resultText'] ?? 'Not paid'}. Nothing was taken from your M-Pesa.',
                  ),
                };
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(icon, color: color, size: 32),
                        const SizedBox(width: 12),
                        Expanded(child: Text(text, style: t.bodyLarge)),
                      ],
                    ),
                    if (status == 'pending') const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
                    const SizedBox(height: 16),
                    if (status != 'pending' && status != 'paid')
                      OutlinedButton(onPressed: () => setState(() => _requestId = null), child: const Text('Try again')),
                    TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }
}
