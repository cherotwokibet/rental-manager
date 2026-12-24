import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import 'call_error.dart';
import 'models.dart';
import 'statements.dart' show functions;
import 'ui/date_picker.dart';
import 'ui/pager.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'ui/live.dart';

/// Same list as functions/src/domain/payouts.ts.
const expenseCategories = [
  'Repairs and maintenance', 'Plumbing', 'Electrical', 'Painting', 'Cleaning', 'Security',
  'Caretaker wages', 'Garbage collection', 'Water bill', 'Electricity (common areas)',
  'Land rates', 'Insurance', 'Legal fees', 'Advertising', 'Bank charges', 'Other',
];

String thisMonth() {
  final n = DateTime.now();
  return '${n.year}-${n.month.toString().padLeft(2, '0')}';
}

Future<bool> _call(BuildContext context, String fn, Map<String, dynamic> data, String done) async {
  final m = ScaffoldMessenger.of(context);
  try {
    await functions.httpsCallable(fn).call(data);
    m.showSnackBar(SnackBar(content: Text(done)));
    return true;
  } on FirebaseFunctionsException catch (e) {
    m.showSnackBar(SnackBar(content: Text(e.plain)));
    return false;
  }
}

/// Money the agency pays out for landlords: one-off and monthly expenses, and
/// advances taken back from payouts. All of it lands on the landlord statement.
class ExpensesScreen extends StatefulWidget {
  final DocumentReference agency;
  const ExpensesScreen({super.key, required this.agency});
  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen> {
  String _view = 'expenses';
  String _month = thisMonth();
  late final _expenses = widget.agency.collection('expenses').orderBy('createdAt', descending: true).limit(300).liveSnapshots();
  late final _monthly = widget.agency.collection('recurringExpenses').liveSnapshots();
  late final _advances = widget.agency.collection('advances').orderBy('createdAt', descending: true).liveSnapshots();

  @override
  Widget build(BuildContext context) {
    return ListView(padding: pagePadding(context), children: [
      PageHeader(
        title: 'Expenses and advances',
        subtitle: 'Costs paid for a building and money advanced to a landlord. Each is taken off that landlord\'s statement.',
        actions: [
          if (_view == 'advances')
            FilledButton.icon(
              icon: const Icon(Icons.savings_outlined, size: 18),
              label: const Text('New advance'),
              onPressed: () => showDialog(context: context, builder: (_) => _AdvanceDialog(agency: widget.agency)),
            )
          else
            FilledButton.icon(
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Add expense'),
              onPressed: () => showDialog(context: context, builder: (_) => _ExpenseDialog(agency: widget.agency, month: _month)),
            ),
        ],
      ),
      ChipRow<String>(
        options: const {'expenses': 'Expenses', 'monthly': 'Monthly costs', 'advances': 'Advances to landlords'},
        selected: _view,
        onSelected: (v) => setState(() => _view = v),
      ),
      const SizedBox(height: 16),
      switch (_view) {
        'monthly' => _monthlyList(context),
        'advances' => _advanceList(context),
        _ => _expenseList(context),
      },
    ]);
  }

  Widget _monthPicker() {
    final n = DateTime.now();
    final months = [for (var i = -3; i <= 1; i++) DateTime(n.year, n.month + i, 1)]
        .map((d) => '${d.year}-${d.month.toString().padLeft(2, '0')}')
        .toList();
    return SizedBox(
      width: 190,
      child: DropdownButtonFormField<String>(
        initialValue: months.contains(_month) ? _month : null,
        isDense: true,
        decoration: const InputDecoration(labelText: 'Statement month', isDense: true),
        items: [for (final m in months) DropdownMenuItem(value: m, child: Text(formatMonth(m)))],
        onChanged: (v) => setState(() => _month = v ?? _month),
      ),
    );
  }

  Widget _expenseList(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _expenses,
      builder: (context, snap) {
        if (snap.hasError) return Text('${snap.error}');
        if (!snap.hasData) return const LinearProgressIndicator();
        final docs = snap.data!.docs.where((d) => d['period'] == _month).toList();
        final live = docs.where((d) => d.data()['cancelled'] != true);
        final total = live.fold<int>(0, (s, d) => s + (d['amountCents'] as num).toInt());
        return Panel(
          title: 'Expenses for ${formatMonth(_month)}',
          subtitle: '${live.length} ${live.length == 1 ? 'entry' : 'entries'} · ${kes(total)} · monthly costs are added on top when the statement is made',
          action: _monthPicker(),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: docs.isEmpty
              ? const EmptyState(icon: Icons.receipt_long_outlined, line: 'No expenses this month.')
              : PagedColumn(
                  id: 'expenses',
                  items: docs,
                  noun: 'expenses', signature: _month,
                  separator: const Divider(height: 1),
                  itemBuilder: (context, d, i) =>
                    Builder(builder: (context) {
                      final e = d.data();
                      final cancelled = e['cancelled'] == true;
                      final repair = d.id.startsWith('repair-');
                      return ListRow(
                        leading: CircleAvatar(
                          radius: 18,
                          backgroundColor: b.primarySoft,
                          child: Icon(repair ? Icons.handyman_outlined : Icons.receipt_long_outlined, size: 18, color: Theme.of(context).colorScheme.primary),
                        ),
                        title: '${e['description']}',
                        subtitle: [
                          e['category'] ?? (repair ? 'Repair' : null),
                          e['propertyName'] ?? e['propertyId'],
                          e['unitId'],
                          if (e['paidTo'] != null) 'paid to ${e['paidTo']}',
                          if (e['reference'] != null) 'ref ${e['reference']}',
                          if (cancelled) 'removed: ${e['cancelledReason']}',
                        ].whereType<String>().join(' · '),
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          Text(kes((e['amountCents'] as num).toInt()),
                              style: t.titleSmall?.copyWith(decoration: cancelled ? TextDecoration.lineThrough : null)),
                          if (!cancelled && !repair)
                            IconButton(
                              tooltip: 'Remove',
                              icon: const Icon(Icons.delete_outline, size: 20),
                              onPressed: () => _remove(context, d.id),
                            ),
                        ]),
                      );
                    }),
                ),
        );
      },
    );
  }

  Future<void> _remove(BuildContext context, String id) async {
    final reason = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AppDialog(
        title: const Text('Remove this expense?'),
        content: TextField(controller: reason, decoration: const InputDecoration(labelText: 'Why (e.g. entered twice)')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok == true && context.mounted) {
      await _call(context, 'removeExpense', {'agencyId': widget.agency.id, 'expenseId': id, 'reason': reason.text}, 'Expense removed');
    }
  }

  Widget _monthlyList(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _monthly,
      builder: (context, snap) {
        if (snap.hasError) return Text('${snap.error}');
        if (!snap.hasData) return const LinearProgressIndicator();
        final now = thisMonth();
        final docs = snap.data!.docs.toList()
          ..sort((a, c) => '${a['propertyName']}${a['description']}'.compareTo('${c['propertyName']}${c['description']}'));
        return Panel(
          title: 'Monthly costs',
          subtitle: 'Added to every statement from their first month until stopped. Use "Repeat every month" when adding an expense.',
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: docs.isEmpty
              ? const EmptyState(icon: Icons.event_repeat_outlined, line: 'No monthly costs yet.')
              : PagedColumn(
                  id: 'monthly-costs',
                  items: docs,
                  noun: 'monthly costs',
                  separator: const Divider(height: 1),
                  itemBuilder: (context, d, i) =>
                    Builder(builder: (context) {
                      final e = d.data();
                      final end = e['endPeriod'] as String?;
                      final running = end == null || end.compareTo(now) >= 0;
                      return ListRow(
                        leading: CircleAvatar(radius: 18, backgroundColor: b.primarySoft, child: Icon(Icons.event_repeat_outlined, size: 18, color: Theme.of(context).colorScheme.primary)),
                        title: '${e['description']}',
                        subtitle: [
                          e['category'], e['propertyName'], e['unitId'],
                          'from ${e['startPeriod']}${end != null ? ' to $end' : ''}',
                        ].whereType<String>().join(' · '),
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          Text('${kes((e['amountCents'] as num).toInt())} / month', style: t.titleSmall),
                          const SizedBox(width: 8),
                          running
                              ? TextButton(
                                  onPressed: () => _call(context, 'stopMonthlyExpense',
                                      {'agencyId': widget.agency.id, 'recurringId': d.id, 'fromPeriod': _nextMonth()},
                                      'Stopped from ${_nextMonth()}'),
                                  child: const Text('Stop'),
                                )
                              : StatusPill(label: 'stopped', color: b.textMuted),
                        ]),
                      );
                    }),
                ),
        );
      },
    );
  }

  String _nextMonth() {
    final n = DateTime.now();
    final d = DateTime(n.year, n.month + 1, 1);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}';
  }

  Widget _advanceList(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _advances,
      builder: (context, snap) {
        if (snap.hasError) return Text('${snap.error}');
        if (!snap.hasData) return const LinearProgressIndicator();
        final docs = snap.data!.docs;
        int c(Map e, String k) => ((e[k] ?? 0) as num).toInt();
        final active = docs.where((d) => d.data()['status'] == 'active');
        final owed = active.fold<int>(0, (s, d) => s + c(d.data(), 'amountCents') - c(d.data(), 'recoveredCents'));
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          StatGrid(maxAcross: 3, children: [
            StatCard(icon: Icons.savings_outlined, label: 'Still owed by landlords', value: kes(owed)),
            StatCard(icon: Icons.pending_actions_outlined, label: 'Active advances', value: '${active.length}'),
            StatCard(icon: Icons.task_alt_outlined, label: 'Cleared', value: '${docs.where((d) => d.data()['status'] == 'cleared').length}'),
          ]),
          const SizedBox(height: 16),
          Panel(
            title: 'Advances',
            subtitle: 'Taken back from each monthly payout when the payout is approved. A short month takes less; the rest waits.',
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: docs.isEmpty
                ? const EmptyState(icon: Icons.savings_outlined, line: 'No advances.')
                : PagedColumn(
                    id: 'advances',
                    items: docs,
                    noun: 'advances',
                    separator: const Divider(height: 1),
                    itemBuilder: (context, d, i) =>
                      Builder(builder: (context) {
                        final e = d.data();
                        final amount = c(e, 'amountCents'), back = c(e, 'recoveredCents');
                        final st = (e['status'] as String?) ?? 'active';
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                              Text('${e['landlordName']}', style: t.titleSmall),
                              Text('${e['description']}', style: t.bodyMedium),
                              StatusPill(label: st, color: switch (st) { 'cleared' => b.success, 'cancelled' => b.textMuted, _ => b.warning }),
                              if (st == 'active' && back == 0)
                                TextButton(
                                  onPressed: () => _call(context, 'cancelLandlordAdvance', {'agencyId': widget.agency.id, 'advanceId': d.id}, 'Advance cancelled'),
                                  child: const Text('Cancel'),
                                ),
                            ]),
                            const SizedBox(height: 6),
                            LinearProgressIndicator(value: amount == 0 ? 0 : back / amount, minHeight: 6, borderRadius: BorderRadius.circular(3)),
                            const SizedBox(height: 4),
                            Text('${kes(back)} of ${kes(amount)} recovered · ${kes(c(e, 'installmentCents'))} a month from ${e['startPeriod']}'
                                '${e['reference'] != null ? ' · ref ${e['reference']}' : ''}',
                                style: t.bodySmall),
                          ]),
                        );
                      }),
                  ),
          ),
        ]);
      },
    );
  }
}

class _ExpenseDialog extends StatefulWidget {
  final DocumentReference agency;
  final String month;
  const _ExpenseDialog({required this.agency, required this.month});
  @override
  State<_ExpenseDialog> createState() => _ExpenseDialogState();
}

class _ExpenseDialogState extends State<_ExpenseDialog> {
  String? _property, _unit, _category;
  late String _month = widget.month;
  final _desc = TextEditingController(), _amount = TextEditingController(), _paidTo = TextEditingController(), _ref = TextEditingController();
  bool _repeat = false, _busy = false;
  String? _err;
  late final _props = widget.agency.collection('properties').orderBy('name').liveSnapshots();

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      await functions.httpsCallable('addExpense').call({
        'agencyId': widget.agency.id, 'propertyId': _property, 'unitId': _unit, 'category': _category,
        'description': _desc.text, 'amountKes': double.tryParse(_amount.text.replaceAll(',', '')) ?? 0,
        'period': _month, 'paidTo': _paidTo.text, 'reference': _ref.text, 'repeat': _repeat,
      });
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_repeat ? 'Monthly cost added from $_month' : 'Expense added to $_month')));
    } on FirebaseFunctionsException catch (e) {
      setState(() => _err = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return AppDialog(
      title: const Text('Add expense'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: _props,
              builder: (context, s) => DropdownButtonFormField<String>(
                initialValue: _property,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Building'),
                items: [for (final d in s.data?.docs ?? []) DropdownMenuItem(value: d.id, child: Text(d['name'] ?? d.id))],
                onChanged: (v) => setState(() {
                  _property = v;
                  _unit = null;
                }),
              ),
            ),
            if (_property != null)
              StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                key: ValueKey(_property),
                stream: widget.agency.collection('units').where('propertyId', isEqualTo: _property).snapshots(),
                builder: (context, s) {
                  final ids = (s.data?.docs ?? []).map((d) => d.id).toList()..sort();
                  return DropdownButtonFormField<String?>(
                    initialValue: _unit,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Unit (optional)'),
                    items: [
                      const DropdownMenuItem<String?>(value: null, child: Text('Whole building')),
                      for (final id in ids) DropdownMenuItem<String?>(value: id, child: Text(id)),
                    ],
                    onChanged: (v) => setState(() => _unit = v),
                  );
                },
              ),
            DropdownButtonFormField<String>(
              initialValue: _category,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Category'),
              items: [for (final c in expenseCategories) DropdownMenuItem(value: c, child: Text(c))],
              onChanged: (v) => setState(() => _category = v),
            ),
            TextField(controller: _desc, maxLength: 120, decoration: const InputDecoration(labelText: 'What for', hintText: 'e.g. Replaced stairway bulbs')),
            FieldRow(children: [
              TextField(controller: _amount, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Amount (KES)')),
              MonthField(label: 'Statement month', value: _month, onChanged: (v) => setState(() => _month = v)),
            ]),
            FieldRow(children: [
              TextField(controller: _paidTo, decoration: const InputDecoration(labelText: 'Paid to (optional)')),
              TextField(controller: _ref, decoration: const InputDecoration(labelText: 'Receipt or M-Pesa ref')),
            ]),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _repeat,
              onChanged: (v) => setState(() => _repeat = v),
              title: const Text('Repeat every month'),
              subtitle: Text('For fixed costs like a guard or caretaker wage. Added to each statement until stopped.', style: t.bodySmall),
            ),
            if (_err != null) Text(_err!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy || _property == null || _category == null ? null : _save, child: const Text('Save')),
      ],
    );
  }
}

class _AdvanceDialog extends StatefulWidget {
  final DocumentReference agency;
  const _AdvanceDialog({required this.agency});
  @override
  State<_AdvanceDialog> createState() => _AdvanceDialogState();
}

class _AdvanceDialogState extends State<_AdvanceDialog> {
  String? _landlord;
  String _start = thisMonth();
  final _desc = TextEditingController(), _amount = TextEditingController(), _inst = TextEditingController(), _ref = TextEditingController();
  bool _busy = false;
  String? _err;
  late final _landlords = widget.agency.collection('landlords').liveSnapshots();

  num _n(TextEditingController c) => num.tryParse(c.text.replaceAll(',', '')) ?? 0;

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      await functions.httpsCallable('addLandlordAdvance').call({
        'agencyId': widget.agency.id, 'landlordId': _landlord, 'description': _desc.text,
        'amountKes': _n(_amount), 'installmentKes': _n(_inst), 'startPeriod': _start, 'reference': _ref.text,
      });
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Advance recorded')));
    } on FirebaseFunctionsException catch (e) {
      setState(() => _err = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final months = _n(_inst) > 0 ? (_n(_amount) / _n(_inst)).ceil() : 0;
    return AppDialog(
      title: const Text('New advance to a landlord'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _landlords,
            builder: (context, s) => DropdownButtonFormField<String>(
              initialValue: _landlord,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Landlord'),
              items: [for (final d in s.data?.docs ?? []) DropdownMenuItem(value: d.id, child: Text(d['name'] ?? d.id))],
              onChanged: (v) => setState(() => _landlord = v),
            ),
          ),
          TextField(controller: _desc, decoration: const InputDecoration(labelText: 'What for', hintText: 'e.g. School fees advance, roof repair paid upfront')),
          FieldRow(children: [
            TextField(controller: _amount, keyboardType: TextInputType.number, onChanged: (_) => setState(() {}), decoration: const InputDecoration(labelText: 'Amount advanced (KES)')),
            TextField(controller: _inst, keyboardType: TextInputType.number, onChanged: (_) => setState(() {}), decoration: const InputDecoration(labelText: 'Take back each month')),
          ]),
          FieldRow(children: [
            MonthField(label: 'First month', pickerTitle: 'First month to take back', value: _start, onChanged: (v) => setState(() => _start = v)),
            TextField(controller: _ref, decoration: const InputDecoration(labelText: 'Payment ref (optional)')),
          ]),
          const SizedBox(height: 8),
          if (months > 0) Text('Recovered over about $months months, if payouts allow.', style: t.bodySmall),
          if (_err != null) Text(_err!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy || _landlord == null ? null : _save, child: const Text('Save')),
      ],
    );
  }
}
