import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'models.dart';
import 'repairs.dart';
import 'statements.dart' show functions;

/// Phone screens for a tenant: what they owe, how to pay, their statement, repairs.
class TenantHome extends StatefulWidget {
  final String agencyId, unitId, leaseId;
  const TenantHome({super.key, required this.agencyId, required this.unitId, required this.leaseId});
  @override
  State<TenantHome> createState() => _TenantHomeState();
}

class _TenantHomeState extends State<TenantHome> {
  int _tab = 0;
  late final agency = FirebaseFirestore.instance.collection('agencies').doc(widget.agencyId);
  late final Future<Map<String, dynamic>> _pay = functions
      .httpsCallable('tenantPaymentInfo')
      .call({'agencyId': widget.agencyId}).then((r) => (r.data as Map).cast<String, dynamic>());

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('My home · ${widget.unitId}'),
        actions: [IconButton(tooltip: 'Sign out', icon: const Icon(Icons.logout), onPressed: FirebaseAuth.instance.signOut)],
      ),
      body: switch (_tab) {
        0 => _Overview(home: this),
        1 => _Statement(agency: agency, leaseId: widget.leaseId),
        _ => ListView(padding: const EdgeInsets.all(16), children: [
            RepairList(
              agency: agency,
              query: agency.collection('repairs').where('leaseId', isEqualTo: widget.leaseId).orderBy('createdAt', descending: true),
              empty: 'Nothing reported yet.',
            ),
          ]),
      },
      floatingActionButton: _tab == 2
          ? FloatingActionButton.extended(
              icon: const Icon(Icons.build_outlined),
              label: const Text('Report a repair'),
              onPressed: () => showModalBottomSheet(
                  context: context, isScrollControlled: true, builder: (_) => ReportRepairSheet(agency: agency, unitId: widget.unitId)),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.account_balance_wallet_outlined), label: 'Balance'),
          NavigationDestination(icon: Icon(Icons.receipt_long_outlined), label: 'Statement'),
          NavigationDestination(icon: Icon(Icons.build_outlined), label: 'Repairs'),
        ],
      ),
    );
  }
}

class _Overview extends StatelessWidget {
  final _TenantHomeState home;
  const _Overview({required this.home});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: home.agency.collection('leases').doc(home.widget.leaseId).snapshots(),
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final b = Balance.fromMap((snap.data!.data()?['balance'] as Map?)?.cast<String, dynamic>());
        final owes = b.totalCents > 0;
        return ListView(padding: const EdgeInsets.all(16), children: [
          Card(
            color: owes ? const Color(0xFFFFF4E5) : const Color(0xFFE8F5EE),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(owes ? 'You owe' : (b.totalCents < 0 ? 'You are paid ahead by' : 'All paid up'), style: t.titleMedium),
                if (b.totalCents != 0)
                  Text(kes(b.totalCents.abs()), style: t.displaySmall?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                if (owes) Text('Rent ${kes(b.rentCents)} · Water ${kes(b.waterCents)}'
                      '${b.totalCents - b.rentCents - b.waterCents != 0 ? ' · Other ${kes(b.totalCents - b.rentCents - b.waterCents)}' : ''}', style: t.bodyMedium),
                if (owes && b.oldestUnpaidPeriod != null) Text('Oldest unpaid month: ${b.oldestUnpaidPeriod}', style: t.bodySmall),
              ]),
            ),
          ),
          const SizedBox(height: 12),
          FutureBuilder<Map<String, dynamic>>(
            future: home._pay,
            builder: (context, s) {
              if (!s.hasData) return const SizedBox.shrink();
              final p = s.data!;
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('How to pay', style: t.titleMedium),
                    const SizedBox(height: 8),
                    if (p['payInApp'] == true) ...[
                      FilledButton.icon(
                        icon: const Icon(Icons.phone_android),
                        label: const Text('Pay with M-Pesa'),
                        onPressed: () => showModalBottomSheet(
                          context: context,
                          isScrollControlled: true,
                          builder: (_) => _PaySheet(
                              agency: home.agency, owedCents: b.totalCents > 0 ? b.totalCents : 0),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text('You get a prompt on your phone: enter your M-Pesa PIN to pay. Or pay from M-Pesa yourself:',
                          style: t.bodySmall),
                      const SizedBox(height: 8),
                    ],
                    Text('M-Pesa › Lipa na M-Pesa › Pay Bill', style: t.bodyMedium),
                    const SizedBox(height: 8),
                    _row(t, 'Business number', p['paybill'] ?? 'Ask the office'),
                    _row(t, 'Account number', p['account']),
                    const SizedBox(height: 8),
                    Text('Rent is due by the ${p['dueDay']}th. Your payment shows here within a minute and you get an SMS receipt.',
                        style: t.bodySmall),
                  ]),
                ),
              );
            },
          ),
          const SizedBox(height: 12),
          StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: home.agency
                .collection('payments')
                .where('leaseId', isEqualTo: home.widget.leaseId)
                .orderBy('paidAt', descending: true)
                .limit(5)
                .snapshots(),
            builder: (context, s) {
              final docs = s.data?.docs ?? [];
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Recent payments', style: t.titleMedium),
                    if (s.hasError) Text('${s.error}', style: t.bodySmall),
                    if (docs.isEmpty && !s.hasError) Text('None yet.', style: t.bodySmall),
                    for (final d in docs)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.check_circle_outline, color: Color(0xFF2F855A)),
                        title: Text(kes((d['amountCents'] as num).toInt())),
                        subtitle: Text('${(d['paidAt'] as String).substring(0, 10)} · ${switch (d['method']) {
                              'mpesa' || 'import' => 'M-Pesa',
                              'bank' => 'Bank',
                              'cash' => 'Cash',
                              _ => d['method'],
                            }}'
                            '${(d.data()['mpesaReceipts'] as List?)?.isNotEmpty == true ? ' · ${(d['mpesaReceipts'] as List).first}' : ''}'),
                      ),
                  ]),
                ),
              );
            },
          ),
        ]);
      },
    );
  }

  Widget _row(TextTheme t, String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: [
          SizedBox(width: 150, child: Text(k, style: t.bodyMedium)),
          SelectableText(v, style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: 1)),
        ]),
      );
}

class _Statement extends StatelessWidget {
  final DocumentReference agency;
  final String leaseId;
  const _Statement({required this.agency, required this.leaseId});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: agency.collection('leases').doc(leaseId).collection('ledgerEntries').snapshots(),
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final lines = snap.data!.docs.map(LedgerLine.fromDoc).toList()
          ..sort((a, b) => '${a.period}${a.effectiveAt}'.compareTo('${b.period}${b.effectiveAt}'));
        var running = 0;
        final rows = [
          for (final l in lines) (l, running += l.amountCents),
        ].reversed.toList();
        return ListView(padding: const EdgeInsets.all(16), children: [
          Text('Statement', style: t.titleLarge),
          Text('Every bill and payment on your account, newest first.', style: t.bodySmall),
          const SizedBox(height: 8),
          for (final (l, bal) in rows)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(l.description ?? '${l.typeLabel} · ${l.account}'),
              subtitle: Text('${l.effectiveAt.substring(0, 10)} · balance ${kes(bal)}'),
              trailing: Text(l.amountCents < 0 ? '−${kes(-l.amountCents)}' : kes(l.amountCents),
                  style: t.titleSmall?.copyWith(color: l.amountCents < 0 ? const Color(0xFF2F855A) : null)),
            ),
        ]);
      },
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
      setState(() => _error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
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
                labelText: 'M-Pesa number (optional)', helperText: 'Leave empty to use the number the office has for you'),
          ),
          if (_error != null)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: Colors.red))),
          const SizedBox(height: 16),
          FilledButton(onPressed: _busy ? null : _pay, child: Text(_busy ? 'Sending…' : 'Send the prompt to my phone')),
        ] else
          StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: widget.agency.collection('stkRequests').doc(_requestId).snapshots(),
            builder: (context, s) {
              final d = s.data?.data();
              final status = d?['status'] ?? 'pending';
              final (IconData icon, Color color, String text) = switch (status) {
                'paid' => (Icons.check_circle, const Color(0xFF2F855A), 'Paid ${kes((d!['paidCents'] as num).toInt())}. Receipt ${d['receipt']}. Your balance is updated.'),
                'pending' => (Icons.phone_android, const Color(0xFF2B6CB0), 'Check your phone ($_sentTo) and enter your M-Pesa PIN.'),
                _ => (Icons.error_outline, const Color(0xFFC05621), '${d?['resultText'] ?? 'Not paid'}. Nothing was taken from your M-Pesa.'),
              };
              return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Icon(icon, color: color, size: 32),
                  const SizedBox(width: 12),
                  Expanded(child: Text(text, style: t.bodyLarge)),
                ]),
                if (status == 'pending') const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
                const SizedBox(height: 16),
                if (status != 'pending' && status != 'paid')
                  OutlinedButton(onPressed: () => setState(() => _requestId = null), child: const Text('Try again')),
                TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
              ]);
            },
          ),
      ]),
    );
  }
}
