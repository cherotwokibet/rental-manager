// Former tenants. A move-out closes the tenancy but keeps everything: its ledger,
// what it still owes, the deposit settlement and the refund. The office can see
// every past tenancy, agency-wide or per unit, settle the deposit and chase arrears.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import 'call_error.dart';
import 'board.dart' show LeaseLedger;
import 'damage.dart' show DepositDialog;
import 'invoices.dart' show TenantContactDialog;
import 'models.dart';
import 'payments.dart' show RecordPaymentDialog;
import 'statements.dart' show functions;
import 'tenant_statement.dart' show StatementButton;
import 'ui/format.dart' show dayInLine, friendlyDay;
import 'ui/pager.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// Records are kept this many years after a tenancy ends (Kenya: Tax Procedures Act s.23;
/// same rule as functions/src/domain/formerTenants.ts KEEP_YEARS).
const keepYears = 5;

/// A tenancy that has ended, with its deposit settlement if there is one.
class PastTenancy {
  final String leaseId, unitId, tenantId;
  final String? tenantName, unitLabel, propertyName, startDate, endedAt, landlordId;
  final int balanceCents, rentCents, depositHeldCents;
  final Map<String, dynamic>? settlement;

  PastTenancy(DocumentSnapshot<Map<String, dynamic>> d, this.settlement)
      : leaseId = d.id,
        unitId = d.data()?['unitId'] ?? '',
        tenantId = d.data()?['tenantId'] ?? '',
        tenantName = d.data()?['tenantName'],
        unitLabel = d.data()?['unitLabel'],
        propertyName = d.data()?['propertyName'],
        startDate = d.data()?['startDate'],
        endedAt = d.data()?['endedAt'],
        landlordId = d.data()?['landlordId'],
        balanceCents = ((d.data()?['balance'] as Map?)?['totalCents'] as num?)?.toInt() ?? 0,
        rentCents = (d.data()?['rentCents'] as num?)?.toInt() ?? 0,
        depositHeldCents = (d.data()?['depositHeldCents'] as num?)?.toInt() ?? 0;

  bool get depositSettled => settlement?['status'] == 'settled';
  String? get refundStatus => settlement?['refundStatus'] as String?;
  int get refundCents => (settlement?['refundCents'] as num?)?.toInt() ?? 0;

  /// Same rule as functions/src/domain/formerTenants.ts `formerState`.
  String get state {
    if (balanceCents > 0) return 'owes';
    if (refundStatus == 'due') return 'refund_due';
    if (!depositSettled && depositHeldCents > 0) return 'deposit_open';
    return 'closed';
  }

  bool get refundDue => refundStatus == 'due';
  bool get depositOpen => !depositSettled && depositHeldCents > 0;

  /// Is it in this list? Someone who still owes can also have a deposit to settle or a refund to be
  /// paid, so they show in both; [state] names only the first.
  bool isIn(String filter) => switch (filter) {
    'open' => state != 'closed',
    'owes' => balanceCents > 0,
    'refund_due' => refundDue,
    'deposit_open' => depositOpen,
    _ => true,
  };

  String get keepUntil {
    if (endedAt == null || endedAt!.length < 10) return '—';
    final d = DateTime.parse(endedAt!.substring(0, 10));
    return friendlyDay(DateTime(d.year + keepYears, d.month, d.day).toIso8601String());
  }
}

(String, Color) stateLabel(BuildContext context, String s) {
  final b = context.brand;
  return switch (s) {
    'owes' => ('Still owes', b.danger),
    'refund_due' => ('Refund due', b.warning),
    'deposit_open' => ('Deposit not settled', b.warning),
    _ => ('Closed', b.success),
  };
}

/// Reads a tenant's name from the lease, or (older tenancies) from the tenant record.
class TenantName extends StatelessWidget {
  final DocumentReference agency;
  final PastTenancy p;
  final TextStyle? style;
  const TenantName({super.key, required this.agency, required this.p, this.style});
  @override
  Widget build(BuildContext context) {
    if (p.tenantName != null) return Text(p.tenantName!, style: style, overflow: TextOverflow.ellipsis);
    if (p.tenantId.isEmpty) return Text('—', style: style);
    return FutureBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      future: agency.collection('tenants').doc(p.tenantId).get(),
      builder: (context, s) => Text(s.data?.data()?['name'] ?? '…', style: style, overflow: TextOverflow.ellipsis),
    );
  }
}

/// Ended tenancies (optionally of one unit) joined with their deposit settlements.
Stream<List<PastTenancy>> pastTenancies(DocumentReference agency, {String? unitId}) {
  final leasesQ = unitId == null
      ? agency.collection('leases').where('status', isEqualTo: 'ended')
      : agency.collection('leases').where('unitId', isEqualTo: unitId);
  final leases = leasesQ.snapshots();
  final sets = agency.collection('depositSettlements').snapshots();
  QuerySnapshot<Map<String, dynamic>>? l, s;
  late StreamController<List<PastTenancy>> out;
  final subs = <StreamSubscription>[];
  void emit() {
    if (l == null || s == null) return;
    final byLease = {for (final d in s!.docs) d.id: d.data()};
    out.add([
      for (final d in l!.docs)
        if (d.data()['status'] == 'ended') PastTenancy(d, byLease[d.id])
    ]..sort((a, b) => (b.endedAt ?? '').compareTo(a.endedAt ?? '')));
  }

  out = StreamController<List<PastTenancy>>(
    onListen: () {
      subs.add(leases.listen((v) {
        l = v;
        emit();
      }, onError: out.addError));
      subs.add(sets.listen((v) {
        s = v;
        emit();
      }, onError: out.addError));
    },
    onCancel: () async {
      for (final x in subs) {
        await x.cancel();
      }
    },
  );
  return out.stream;
}

// ---------------------------------------------------------------------------
// The agency-wide page
// ---------------------------------------------------------------------------
class PastTenantsScreen extends StatefulWidget {
  final DocumentReference agency;
  const PastTenantsScreen({super.key, required this.agency});
  @override
  State<PastTenantsScreen> createState() => _PastTenantsScreenState();
}

class _PastTenantsScreenState extends State<PastTenantsScreen> {
  late final Stream<List<PastTenancy>> _stream = pastTenancies(widget.agency);
  String _filter = 'open';
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return StreamBuilder<List<PastTenancy>>(
      stream: _stream,
      builder: (context, snap) {
        final header = PageHeader(
          title: 'Past tenants',
          subtitle: 'Tenants who have moved out. Their statements, deposits and anything still owed are kept here.',
        );
        if (snap.hasError) return ListView(padding: pagePadding(context), children: [header, Text('${snap.error}')]);
        if (!snap.hasData) return ListView(padding: pagePadding(context), children: [header, const LinearProgressIndicator()]);
        final all = snap.data!;
        final owing = all.where((p) => p.isIn('owes')).toList();
        final refunds = all.where((p) => p.isIn('refund_due')).toList();
        final deposits = all.where((p) => p.isIn('deposit_open')).toList();
        final q = _search.trim().toLowerCase();
        final shown = all.where((p) {
          if (!p.isIn(_filter)) return false;
          if (q.isNotEmpty && !'${p.unitId} ${p.tenantName ?? ''} ${p.propertyName ?? ''}'.toLowerCase().contains(q)) return false;
          return true;
        }).toList();

        return ListView(padding: pagePadding(context), children: [
          header,
          StatGrid(maxAcross: 3, children: [
            StatCard(
              icon: Icons.account_balance_wallet_outlined,
              label: 'Still owed by past tenants',
              value: kes(owing.fold(0, (s, p) => s + p.balanceCents)),
              caption: '${owing.length} past tenant${owing.length == 1 ? '' : 's'}',
              tone: owing.isEmpty ? StatTone.normal : StatTone.bad,
              onTap: () => setState(() => _filter = 'owes'),
            ),
            StatCard(
              icon: Icons.undo_outlined,
              label: 'Deposit refunds to pay',
              value: kes(refunds.fold(0, (s, p) => s + p.refundCents)),
              caption: '${refunds.length} refund${refunds.length == 1 ? '' : 's'} due',
              tone: refunds.isEmpty ? StatTone.normal : StatTone.attention,
              onTap: () => setState(() => _filter = 'refund_due'),
            ),
            StatCard(
              icon: Icons.savings_outlined,
              label: 'Deposits not settled',
              value: '${deposits.length}',
              caption: 'moved out, deposit not yet worked out',
              tone: deposits.isEmpty ? StatTone.normal : StatTone.attention,
              onTap: () => setState(() => _filter = 'deposit_open'),
            ),
          ]),
          const SizedBox(height: 16),
          Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SizedBox(
              width: 300,
              child: TextField(
                key: const Key('past-search'),
                decoration: toolbarInput(context, hint: 'Search name, unit or building', icon: Icons.search),
                onChanged: (v) => setState(() => _search = v),
              ),
            ),
            if (owing.isNotEmpty)
              OutlinedButton.icon(
                key: const Key('sms-all-owing'),
                icon: const Icon(Icons.sms_outlined, size: 18),
                label: Text('SMS all ${owing.length} who owe'),
                onPressed: () => showDialog(context: context, builder: (_) => FormerTenantSmsDialog(agency: widget.agency, tenancies: owing)),
              ),
          ]),
          const SizedBox(height: 10),
          ChipRow<String>(
            options: const {
              'open': 'Needs action',
              'owes': 'Still owes',
              'refund_due': 'Refund due',
              'deposit_open': 'Deposit not settled',
              'all': 'All past tenants',
            },
            selected: _filter,
            onSelected: (v) => setState(() => _filter = v),
          ),
          const SizedBox(height: 10),
          if (shown.isEmpty)
            Panel(
                child: EmptyState(
                    icon: Icons.done_all,
                    line: all.isEmpty ? 'No one has moved out yet.' : 'Nothing here. Pick "All past tenants" to see everyone.'))
          else
            PagedColumn(
              id: 'past-tenants',
              items: shown,
              noun: 'past tenants',
              signature: (_filter, _search),
              itemBuilder: (context, p, i) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Card(child: _tile(context, t, p)),
              ),
            ),
          const SizedBox(height: 12),
          Text(
            'Records of past tenants are kept for $keepYears years after they move out, as Kenyan tax law asks; '
            'the Data Protection Act allows keeping them that long.',
            style: t.bodySmall,
          ),
        ]);
      },
    );
  }

  Widget _tile(BuildContext context, TextTheme t, PastTenancy p) {
    final b = context.brand;
    final (label, color) = stateLabel(context, p.state);
    final money = switch (p.state) {
      'owes' => Text(kes(p.balanceCents), style: t.titleSmall?.copyWith(color: b.danger, fontWeight: FontWeight.w700)),
      'refund_due' => Text('Refund ${kes(p.refundCents)}', style: t.titleSmall?.copyWith(color: b.warning, fontWeight: FontWeight.w700)),
      _ => Text(p.balanceCents < 0 ? 'Credit ${kes(-p.balanceCents)}' : 'Nothing owed', style: t.bodySmall),
    };
    return ListTile(
      key: Key('past-${p.leaseId}'),
      onTap: () => showPastTenancy(context, widget.agency, p.leaseId),
      leading: CodeBadge(p.unitId, width: 76),
      title: TenantName(agency: widget.agency, p: p, style: t.titleSmall),
      subtitle: Text(
          [
            p.propertyName,
            if (p.endedAt != null) 'moved out ${dayInLine(p.endedAt!)}',
            if (p.state == 'owes' && p.refundDue) 'refund of ${kes(p.refundCents)} to pay',
            if (p.state == 'owes' && p.depositOpen) 'deposit of ${kes(p.depositHeldCents)} not settled',
          ].whereType<String>().join(' · '),
          style: t.bodySmall),
      trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
        money,
        const SizedBox(height: 4),
        StatusPill(label: label, color: color),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// One past tenancy
// ---------------------------------------------------------------------------
Future<void> showPastTenancy(BuildContext context, DocumentReference agency, String leaseId) =>
    showDialog(context: context, builder: (_) => PastTenancyDialog(agency: agency, leaseId: leaseId));

class PastTenancyDialog extends StatelessWidget {
  final DocumentReference agency;
  final String leaseId;
  const PastTenancyDialog({super.key, required this.agency, required this.leaseId});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final lease = agency.collection('leases').doc(leaseId);
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760, maxHeight: 720),
        child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
          stream: lease.snapshots(),
          builder: (context, ls) => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: agency.collection('depositSettlements').doc(leaseId).snapshots(),
            builder: (context, ss) {
              if (!ls.hasData) return const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()));
              final p = PastTenancy(ls.data!, ss.data?.data());
              final ended = ls.data!.data()?['status'] == 'ended';
              final (label, color) = ended ? stateLabel(context, p.state) : ('Current tenant', b.success);
              Widget kv(String k, String v, {Color? c}) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(k, style: t.labelSmall),
                    Text(v, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c)),
                  ]);
              return Padding(
                padding: const EdgeInsets.all(20),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: TenantName(agency: agency, p: p, style: t.headlineSmall)),
                    const PopupCloseButton(),
                  ]),
                  Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    StatusPill(label: label, color: color),
                    Text(
                        [
                          '${p.unitId}${p.propertyName != null ? ' · ${p.propertyName}' : ''}',
                          if (p.startDate != null) 'moved in ${friendlyDay(p.startDate!)}',
                          if (p.endedAt != null) 'moved out ${dayInLine(p.endedAt!)}',
                        ].join(' · '),
                        style: t.bodySmall),
                  ]),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusMd)),
                    child: Wrap(spacing: 28, runSpacing: 10, children: [
                      kv(p.balanceCents < 0 ? 'In credit' : 'Still owes', kes(p.balanceCents.abs()),
                          c: p.balanceCents > 0 ? b.danger : (p.balanceCents < 0 ? b.info : b.success)),
                      kv('Rent was', kes(p.rentCents)),
                      kv('Deposit held', kes(p.depositHeldCents)),
                      kv('Deposit', switch (p.refundStatus) {
                        'due' => 'Refund ${kes(p.refundCents)} due',
                        'paid' => 'Refund paid',
                        'none' => 'Settled, no refund',
                        _ => p.depositSettled ? 'Settled' : 'Not settled',
                      }),
                      if (ended) kv('Records kept until', p.keepUntil),
                    ]),
                  ),
                  if (ended && p.balanceCents > 0) ...[
                    const SizedBox(height: 8),
                    Text(
                      'To pay, they use the same paybill with account ${p.leaseId}: the money goes to this old tenancy, '
                      'not to whoever lives in ${p.unitId} now.',
                      style: t.bodySmall,
                    ),
                  ],
                  const SizedBox(height: 10),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    if (ended && p.balanceCents > 0)
                      FilledButton.icon(
                        key: const Key('past-sms'),
                        icon: const Icon(Icons.sms_outlined, size: 18),
                        label: const Text('Ask them to pay'),
                        onPressed: () => showDialog(context: context, builder: (_) => FormerTenantSmsDialog(agency: agency, tenancies: [p])),
                      ),
                    OutlinedButton(
                      key: const Key('past-record-payment'),
                      onPressed: () => showDialog(
                          context: context,
                          builder: (_) => RecordPaymentDialog(
                              agencyId: agency.id, unitId: p.unitId, leaseId: leaseId, tenantName: p.tenantName, owedCents: p.balanceCents)),
                      child: const Text('Record payment'),
                    ),
                    OutlinedButton(
                      key: const Key('past-deposit'),
                      onPressed: () => showDialog(context: context, builder: (_) => DepositDialog(agency: agency, leaseId: leaseId, unitId: p.unitId)),
                      child: Text(p.depositSettled ? 'Deposit settlement' : 'Settle the deposit'),
                    ),
                    OutlinedButton(
                      onPressed: () =>
                          showDialog(context: context, builder: (_) => TenantContactDialog(agency: agency, leaseId: leaseId, unitId: p.unitId)),
                      child: const Text('Phone and email'),
                    ),
                    StatementButton(agencyId: agency.id, unitId: p.unitId, leaseId: leaseId, outlined: true),
                  ]),
                  const SizedBox(height: 16),
                  Text('Statement', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Expanded(child: PopupBody(child: LeaseLedger(agency: agency, leaseId: leaseId))),
                ]),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// A unit's tenants before the current one, newest first (on the unit's page).
class UnitPastTenants extends StatelessWidget {
  final DocumentReference agency;
  final String unitId;
  const UnitPastTenants({super.key, required this.agency, required this.unitId});
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return StreamBuilder<List<PastTenancy>>(
      stream: pastTenancies(agency, unitId: unitId),
      builder: (context, snap) {
        final list = snap.data ?? const [];
        if (list.isEmpty) return const SizedBox.shrink();
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SizedBox(height: 12),
          Text('Past tenants of this unit', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          for (final p in list)
            ListTile(
              key: Key('unit-past-${p.leaseId}'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              onTap: () => showPastTenancy(context, agency, p.leaseId),
              leading: const Icon(Icons.history, size: 20),
              title: TenantName(agency: agency, p: p, style: t.bodyMedium),
              subtitle: Text(
                  [if (p.startDate != null) friendlyDay(p.startDate!), if (p.endedAt != null) friendlyDay(p.endedAt!)].join(' to '),
                  style: t.bodySmall),
              trailing: Builder(builder: (context) {
                final (label, color) = stateLabel(context, p.state);
                return Row(mainAxisSize: MainAxisSize.min, children: [
                  if (p.balanceCents > 0) Text(kes(p.balanceCents), style: t.bodySmall?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(width: 8),
                  StatusPill(label: label, color: color),
                ]);
              }),
            ),
        ]);
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Chasing what former tenants owe
// ---------------------------------------------------------------------------
class FormerTenantSmsDialog extends StatefulWidget {
  final DocumentReference agency;
  final List<PastTenancy> tenancies;
  const FormerTenantSmsDialog({super.key, required this.agency, required this.tenancies});
  @override
  State<FormerTenantSmsDialog> createState() => _FormerTenantSmsDialogState();
}

class _FormerTenantSmsDialogState extends State<FormerTenantSmsDialog> {
  final _text = TextEditingController(
      text: 'Hello {name}, our records show {balance} still unpaid for {unit} after you moved out. '
          'Please pay by M-Pesa to paybill {paybill}, account {account}. Call the office if you think this is wrong. Thank you.');
  bool _busy = false;
  String? _error;

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await functions.httpsCallable('sendSmsToTenants').call({
        'agencyId': widget.agency.id,
        'leaseIds': [for (final p in widget.tenancies) p.leaseId],
        'text': _text.text,
      });
      final d = r.data as Map;
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('SMS sent to ${d['sent']} of ${d['queued']}'
              '${(d['noPhone'] as num) > 0 ? '; ${d['noPhone']} have no phone number' : ''}'
              '${(d['queued'] as num) > (d['sent'] as num) ? '; the rest wait for the SMS provider' : ''}.')));
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final n = widget.tenancies.length;
    final ex = widget.tenancies.first;
    final first = (ex.tenantName ?? 'Tenant').split(' ').first;
    return AppDialog(
      title: Text(n == 1 ? 'Ask ${ex.tenantName ?? 'them'} to pay' : 'SMS $n past tenants who owe'),
      content: SizedBox(
        width: 480,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('{account} is filled in with each tenancy\'s own number, so what they pay reaches their old balance.', style: t.bodySmall),
          TextField(
            key: const Key('former-sms-text'),
            controller: _text,
            maxLines: 5,
            maxLength: 459,
            onChanged: (_) => setState(() {}),
          ),
          Text('Preview for ${ex.unitId}', style: t.labelSmall),
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusMd)),
            child: Text(
                _text.text
                    .replaceAll('{name}', first)
                    .replaceAll('{unit}', ex.unitId)
                    .replaceAll('{balance}', kes(ex.balanceCents < 0 ? 0 : ex.balanceCents))
                    .replaceAll('{paybill}', '(their paybill)')
                    .replaceAll('{account}', ex.leaseId),
                style: t.bodyMedium),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton.icon(
          key: const Key('former-sms-send'),
          icon: const Icon(Icons.send, size: 18),
          label: Text(_busy ? 'Sending…' : 'Send'),
          onPressed: _busy || _text.text.trim().length < 3 ? null : _send,
        ),
      ],
    );
  }
}
