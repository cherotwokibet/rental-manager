// Demo controls: run a month of operations on mock data without real M-Pesa
// or SMS. Calls demo-only Cloud Functions that refuse to run unless the
// backend has DEMO_MODE=true.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import 'demo_sign_in.dart';
import 'ui/date_picker.dart';
import 'ui/widgets.dart';

import 'statements.dart' show functions;

class DemoScreen extends StatefulWidget {
  final DocumentReference agency;
  const DemoScreen({super.key, required this.agency});
  @override
  State<DemoScreen> createState() => _DemoScreenState();
}

class _DemoScreenState extends State<DemoScreen> {
  final _log = <String>[];
  bool _busy = false;
  String _period = _thisMonth();
  String _date = DateTime.now().toIso8601String().substring(0, 10);
  String? _landlord;
  final _account = TextEditingController();
  final _amount = TextEditingController(text: '6500');
  final _name = TextEditingController(text: 'DEMO TENANT');

  static String _thisMonth() {
    final n = DateTime.now();
    return '${n.year}-${n.month.toString().padLeft(2, '0')}';
  }

  Future<void> _run(String label, String fn, Map<String, dynamic> data, String Function(dynamic) describe) async {
    setState(() => _busy = true);
    try {
      final r = await functions.httpsCallable(fn).call({'agencyId': widget.agency.id, ...data});
      setState(() => _log.insert(0, '$label: ${describe(r.data)}'));
    } on FirebaseFunctionsException catch (e) {
      setState(() => _log.insert(0, '$label failed: ${e.message ?? e.code}'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _describePayment(dynamic d) {
    if (d['accepted'] != true) return 'refused at the paybill (${d['validation']['ResultDesc']}), no money taken';
    final o = d['outcome'];
    return switch (o['kind']) {
      'posted' => 'receipt ${d['transId']} recorded on ${o['unitId']}',
      'duplicate' => 'receipt ${d['transId']} was already recorded, not counted twice',
      'inbox' => 'receipt ${d['transId']} went to the Unmatched inbox',
      _ => 'paybill not linked to any landlord (${o['kind']})',
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    Widget section(String title, String help, List<Widget> children) => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Panel(
            title: title,
            subtitle: help,
            child: Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: children),
          ),
        );
    Widget field(String label, TextEditingController c, double w) =>
        SizedBox(width: w, child: TextField(controller: c, decoration: InputDecoration(labelText: label, isDense: true)));

    return ListView(padding: pagePadding(context), children: [
      const PageHeader(
        title: 'Demo controls',
        subtitle: 'Mock data and mock operations: no real M-Pesa, no real SMS. Every action uses the same code as production.',
      ),
      section('1. Issue rent invoices', 'Normally runs on the 1st of each month.', [
        SizedBox(
          width: 120,
          child: TextFormField(
              initialValue: _period,
              decoration: const InputDecoration(labelText: 'Month', isDense: true),
              onChanged: (v) => _period = v.trim()),
        ),
        FilledButton(
          onPressed: _busy
              ? null
              : () => _run('Invoices $_period', 'demoRunInvoicing', {'period': _period},
                  (d) => '${d[widget.agency.id] ?? 0} invoices issued (already-issued ones are skipped)'),
          child: const Text('Issue invoices'),
        ),
      ]),
      section(
          '2. A tenant pays by M-Pesa',
          'Goes through paybill validation and confirmation. Try a wrong account (e.g. "room 7") to see it refused, '
              'or the same receipt twice to see the duplicate guard.',
          [
            StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: widget.agency.collection('landlords').snapshots(),
              builder: (context, snap) {
                // The first landlord until another is picked, so Pay works straight away.
                final first = snap.data?.docs.firstOrNull?.id;
                if (_landlord == null && first != null) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && _landlord == null) setState(() => _landlord = first);
                  });
                }
                return DropdownButton<String>(
                value: _landlord,
                hint: const Text('Landlord paybill'),
                items: [
                  for (final d in snap.data?.docs ?? <QueryDocumentSnapshot<Map<String, dynamic>>>[])
                    DropdownMenuItem(
                        value: d.id, child: Text('${d['name']} · ${d.data()['paybill']?['shortcode'] ?? 'no paybill'}')),
                ],
                onChanged: (v) => setState(() => _landlord = v),
              );
              },
            ),
            field('Account typed (unit)', _account, 170),
            field('Amount (KES)', _amount, 110),
            field('Name on M-Pesa', _name, 160),
            FilledButton(
              onPressed: _busy || _landlord == null
                  ? null
                  : () => _run('M-Pesa ${_account.text} KES ${_amount.text}', 'demoSimulateMpesa', {
                        'landlordId': _landlord,
                        'accountTyped': _account.text,
                        'amountKes': num.tryParse(_amount.text) ?? 0,
                        'name': _name.text,
                      }, _describePayment),
              child: const Text('Pay'),
            ),
          ]),
      section('3. Run reminders', 'As if it were 08:00 on this date. Messages go through the mock SMS sender.', [
        SizedBox(
          width: 220,
          child: DateField(
              label: 'Date',
              pickerTitle: 'Run reminders as of',
              value: _date,
              shortcuts: [DateShortcut.today(), DateShortcut.inDays(1, 'Tomorrow'), DateShortcut.inDays(3, 'In 3 days')],
              onChanged: (v) => setState(() => _date = v)),
        ),
        FilledButton(
          onPressed: _busy
              ? null
              : () => _run('Reminders $_date', 'demoRunReminders', {'date': _date}, (d) {
                    final q = (d['queued'] as Map)[widget.agency.id] ?? 0;
                    return '$q queued, ${d['sent']} sent via ${d['provider']}'
                        '${q == 0 ? ' (reminders only go out 3 days before, and 1 and 5 days after, the due day)' : ''}';
                  }),
          child: const Text('Run reminders'),
        ),
      ]),
      const Text('4. Statements: use the Statements screen to generate a landlord statement and PDF.'),
      const SizedBox(height: 16),
      DemoSignInPanel(agency: widget.agency),
      const SizedBox(height: 16),
      if (_log.isNotEmpty) Text('Activity', style: t.titleSmall),
      for (final l in _log) Padding(padding: const EdgeInsets.only(top: 4), child: Text('• $l')),
    ]);
  }
}
