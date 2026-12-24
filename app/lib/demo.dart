// Demo controls: run a month of operations on mock data without real M-Pesa
// or SMS. Calls demo-only Cloud Functions that refuse to run unless the
// backend has DEMO_MODE=true.
//
// Every action answers where it was made (a result line under its button and
// a snackbar) and in the Activity panel, which sits beside the steps on wide
// screens so a result is never below the fold.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import 'call_error.dart';
import 'board.dart' show showUnitDetail;
import 'demo_people_view.dart' show matchTenants;
import 'demo_sign_in.dart';
import 'models.dart';
import 'ui/date_picker.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

import 'statements.dart' show functions;
import 'ui/live.dart';

/// One thing the demo did, newest first in the Activity panel.
class DemoEvent {
  DemoEvent(this.step, this.title, this.detail, {required this.ok, this.unitCode}) : at = DateTime.now();
  final String step, title, detail;
  final bool ok;
  /// The unit it touched, for an "Open" link to its statement.
  final String? unitCode;
  final DateTime at;
}

class DemoScreen extends StatefulWidget {
  final DocumentReference agency;
  const DemoScreen({super.key, required this.agency});
  @override
  State<DemoScreen> createState() => _DemoScreenState();
}

class _DemoScreenState extends State<DemoScreen> {
  final _log = <DemoEvent>[];
  /// Steps running now ('invoices', 'pay', 'reminders'). Each button waits
  /// only for its own step, so invoices, a payment and reminders can all be
  /// started at once; a step cannot be sent twice while it is still running.
  final _running = <String>{};
  String _period = isoMonth(DateTime.now());
  String _date = isoDay(DateTime.now());
  String? _landlord;
  String? _lastReceipt;
  final _account = TextEditingController();
  final _amount = TextEditingController(text: '6500');
  final _name = TextEditingController(text: 'DEMO TENANT');
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _landlords = widget.agency.collection('landlords').liveSnapshots();
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _units = widget.agency.collection('units').liveSnapshots();

  @override
  void dispose() {
    _account.dispose();
    _amount.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _run(String step, String title, String fn, Map<String, dynamic> data,
      (String, bool, String?) Function(dynamic) describe) async {
    if (_running.contains(step)) return;
    setState(() => _running.add(step));
    final messenger = ScaffoldMessenger.maybeOf(context);
    DemoEvent e;
    try {
      final r = await functions.httpsCallable(fn).call({'agencyId': widget.agency.id, ...data});
      final (detail, ok, unit) = describe(r.data);
      e = DemoEvent(step, title, detail, ok: ok, unitCode: unit);
    } on FirebaseFunctionsException catch (x) {
      e = DemoEvent(step, title, 'Failed: ${x.plain}', ok: false);
    } catch (x) {
      e = DemoEvent(step, title, 'Failed: $x', ok: false);
    }
    if (!mounted) return;
    setState(() {
      _running.remove(step);
      _log.insert(0, e);
    });
    // The newest result replaces the one showing, so results from steps run
    // together do not queue up behind each other.
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('${e.title}: ${e.detail}')));
  }

  (String, bool, String?) _describePayment(dynamic d) {
    _lastReceipt = d['transId'] as String?;
    if (d['accepted'] != true) return ('Refused at the paybill (${d['validation']['ResultDesc']}). No money taken.', false, null);
    final o = d['outcome'];
    return switch (o['kind']) {
      'posted' => ('Receipt ${d['transId']} recorded on ${o['unitId']}.', true, o['unitId'] as String?),
      'duplicate' => ('Receipt ${d['transId']} was already recorded, so it was not counted twice.', true, null),
      'inbox' => ('Receipt ${d['transId']} went to Unmatched payments: no unit has that account.', false, null),
      _ => ('Paybill not linked to any landlord (${o['kind']}).', false, null),
    };
  }

  void _pay({String? receipt}) {
    final amount = num.tryParse(_amount.text.replaceAll(',', '').trim()) ?? 0;
    _run('pay', 'M-Pesa ${_account.text.trim().isEmpty ? '(no account)' : _account.text.trim()} · ${kes((amount * 100).round())}',
        'demoSimulateMpesa', {
      'landlordId': _landlord,
      'accountTyped': _account.text,
      'amountKes': amount,
      'name': _name.text,
      'transId': ?receipt,
    }, _describePayment);
  }

  /// Fills the payment from a tenant picked by search: their paybill, unit code, what they owe, their name.
  void _payAs(Unit u) {
    final owed = u.balance.totalCents;
    setState(() {
      if (u.landlordId.isNotEmpty) _landlord = u.landlordId;
      _account.text = u.code;
      _amount.text = ((owed > 0 ? owed : u.baseRentCents) ~/ 100).toString();
      _name.text = (u.tenantName ?? 'Demo tenant').replaceAll(RegExp(r'\s*\(demo\)\s*', caseSensitive: false), '').toUpperCase();
    });
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _units,
      builder: (context, snap) {
        final units = snap.data?.docs.map(Unit.fromDoc).toList();
        final wide = MediaQuery.sizeOf(context).width >= 1280;
        final steps = _steps(context, units);
        final activity = _Activity(
          log: _log,
          onOpenUnit: (code) {
            final u = units?.where((x) => x.code == code).firstOrNull;
            if (u != null) showUnitDetail(context, unit: u, agency: widget.agency);
          },
          onClear: () => setState(_log.clear),
        );
        const header = PageHeader(
          title: 'Demo controls',
          subtitle: 'Mock data and mock operations: no real M-Pesa, no real SMS. Every action uses the same code as production.',
        );
        final people = units == null
            ? const Panel(child: Center(child: CircularProgressIndicator()))
            : DemoSignInPanel(agency: widget.agency, units: units);
        if (!wide) {
          return ListView(padding: pagePadding(context), children: [
            header,
            ...steps,
            if (_log.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 12), child: activity),
            people,
          ]);
        }
        // Wide: steps scroll on the left, Activity stays in view on the right.
        final pad = pagePadding(context);
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: ListView(padding: pad.copyWith(right: 12), children: [header, ...steps, people]),
          ),
          SizedBox(
            width: 340,
            child: Padding(
              padding: pad.copyWith(left: 12),
              child: Align(alignment: Alignment.topCenter, child: activity),
            ),
          ),
        ]);
      },
    );
  }

  List<Widget> _steps(BuildContext context, List<Unit>? units) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    Widget section(String step, String title, String help, List<Widget> children) {
      final last = _log.where((e) => e.step == step).firstOrNull;
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Panel(
          title: title,
          subtitle: help,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ...children,
            if (_running.contains(step) || last != null) ...[
              const SizedBox(height: 10),
              _ResultLine(event: _running.contains(step) ? null : last),
            ],
          ]),
        ),
      );
    }

    Widget runButton(String step, String label, VoidCallback? onPressed) => FilledButton.icon(
          key: Key('demo-run-$step'),
          onPressed: _running.contains(step) ? null : onPressed,
          icon: _running.contains(step)
              ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Icon(Icons.play_arrow_rounded, size: 18),
          label: Text(label),
        );

    final phone = isPhone(context);
    Widget sized(double w, Widget child) => phone ? child : SizedBox(width: w, child: child);

    return [
      section('invoices', '1. Issue rent invoices', 'Normally runs on the invoice day each landlord chose.', [
        Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.end, children: [
          sized(
              240,
              MonthField(
                  label: 'Month to invoice',
                  value: _period,
                  onChanged: (v) => setState(() => _period = v))),
          runButton(
              'invoices',
              'Issue invoices',
              () => _run('invoices', 'Invoices for ${formatMonth(_period)}', 'demoRunInvoicing', {'period': _period}, (d) {
                    final n = d[widget.agency.id] ?? 0;
                    return ('$n invoice${n == 1 ? '' : 's'} issued. Ones already issued for this month are skipped.', true, null);
                  })),
        ]),
      ]),
      section(
          'pay',
          '2. A tenant pays by M-Pesa',
          'Pick a tenant to fill in their paybill, unit and what they owe, or type anything to test the paybill checks.',
          [
            _TenantSearch(units: units ?? const [], onPicked: _payAs),
            const SizedBox(height: 4),
            _PayFields(
              phone: phone,
              paybill: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                stream: _landlords,
                builder: (context, snap) {
                  final docs = snap.data?.docs ?? const [];
                  // The first landlord until another is picked, so Pay works straight away.
                  final first = docs.firstOrNull?.id;
                  if (_landlord == null && first != null) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted && _landlord == null) setState(() => _landlord = first);
                    });
                  }
                  return DropdownButtonFormField<String>(
                    key: ValueKey('paybill-$_landlord'),
                    initialValue: docs.any((d) => d.id == _landlord) ? _landlord : null,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Paybill'),
                    selectedItemBuilder: (_) => [
                      for (final d in docs)
                        Text('${d.data()['paybill']?['shortcode'] ?? 'none'} · ${d['name']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                    ],
                    items: [
                      for (final d in docs)
                        DropdownMenuItem(
                            value: d.id,
                            child: Text('${d.data()['paybill']?['shortcode'] ?? 'no paybill'} · ${d['name']}',
                                overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) => setState(() => _landlord = v),
                  );
                },
              ),
              account: TextField(controller: _account, decoration: const InputDecoration(labelText: 'Account typed')),
              amount: TextField(
                  controller: _amount,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Amount', prefixText: 'KES ')),
              name: TextField(controller: _name, decoration: const InputDecoration(labelText: 'Name on M-Pesa')),
              pay: runButton('pay', 'Pay', _landlord == null ? null : () => _pay()),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 4, runSpacing: 0, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('Try:', style: t.bodySmall?.copyWith(color: b.textMuted)),
              TextButton(
                onPressed: () => setState(() => _account.text = 'room 7'),
                child: const Text('A wrong account'),
              ),
              TextButton(
                key: const Key('demo-pay-again'),
                onPressed: _running.contains('pay') || _lastReceipt == null || _landlord == null ? null : () => _pay(receipt: _lastReceipt),
                child: Text(_lastReceipt == null ? 'The same receipt twice' : 'Send receipt $_lastReceipt again'),
              ),
            ]),
          ]),
      section('reminders', '3. Run reminders', 'As if it were 08:00 on this date. Messages go through the mock SMS sender.', [
        Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.end, children: [
          sized(
            240,
            DateField(
                label: 'Date',
                pickerTitle: 'Run reminders as of',
                value: _date,
                shortcuts: [DateShortcut.today(), DateShortcut.inDays(1, 'Tomorrow'), DateShortcut.inDays(3, 'In 3 days')],
                onChanged: (v) => setState(() => _date = v)),
          ),
          runButton(
              'reminders',
              'Run reminders',
              () => _run('reminders', 'Reminders as of ${formatDayShort(DateTime.parse(_date))}', 'demoRunReminders', {'date': _date}, (d) {
                    final q = (d['queued'] as Map)[widget.agency.id] ?? 0;
                    return (
                      '$q queued, ${d['sent']} sent via ${d['provider']}.'
                          '${q == 0 ? ' Reminders only go out 3 days before, and 1 and 5 days after, the due day.' : ''}',
                      true,
                      null
                    );
                  })),
        ]),
      ]),
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Panel(
          title: '4. Landlord statements',
          subtitle: 'Open Statements in the menu to make a landlord\'s statement and its PDF for any month.',
          child: const SizedBox.shrink(),
        ),
      ),
    ];
  }
}

/// Under a step: spinner while it runs, then what happened.
class _ResultLine extends StatelessWidget {
  const _ResultLine({required this.event});
  final DemoEvent? event;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final e = event;
    if (e == null) {
      return Row(children: [
        const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2)),
        const SizedBox(width: 10),
        Text('Working…', style: t.bodySmall),
      ]);
    }
    final c = e.ok ? b.success : b.warning;
    return Container(
      key: const Key('demo-result'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(b.radiusMd)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(e.ok ? Icons.check_circle : Icons.info_outline, size: 18, color: c),
        const SizedBox(width: 8),
        Expanded(child: Text(e.detail, style: t.bodyMedium)),
      ]),
    );
  }
}

/// Every result of this visit, newest first, with a link to the unit a payment landed on.
class _Activity extends StatelessWidget {
  const _Activity({required this.log, required this.onOpenUnit, required this.onClear});
  final List<DemoEvent> log;
  final ValueChanged<String> onOpenUnit;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    String time(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    return Panel(
      title: 'Activity',
      subtitle: log.isEmpty ? 'What each step did shows here.' : '${log.length} this visit',
      action: log.isEmpty ? null : TextButton(onPressed: onClear, child: const Text('Clear')),
      child: log.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(children: [
                Icon(Icons.history, color: b.textMuted),
                const SizedBox(width: 10),
                Expanded(child: Text('Run a step on the left. Results stay here while you try the next one.', style: t.bodySmall)),
              ]),
            )
          : ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height - 220),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: log.length,
                separatorBuilder: (_, _) => const Divider(height: 16),
                itemBuilder: (_, i) {
                  final e = log[i];
                  return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(e.ok ? Icons.check_circle : Icons.info_outline, size: 18, color: e.ok ? b.success : b.warning),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Expanded(child: Text(e.title, style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600))),
                          Text(time(e.at), style: t.labelSmall?.copyWith(color: b.textMuted)),
                        ]),
                        Text(e.detail, style: t.bodySmall),
                        if (e.unitCode case final code?)
                          TextButton(
                            style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                            onPressed: () => onOpenUnit(code),
                            child: Text('Open $code\'s statement'),
                          ),
                      ]),
                    ),
                  ]);
                },
              ),
            ),
    );
  }
}

/// Type a unit code or name, pick a tenant: fills the payment as if they paid.
class _TenantSearch extends StatelessWidget {
  const _TenantSearch({required this.units, required this.onPicked});
  final List<Unit> units;
  final ValueChanged<Unit> onPicked;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return LayoutBuilder(
      builder: (context, c) => Autocomplete<Unit>(
        displayStringForOption: (u) => '${u.code} · ${u.tenantName ?? ''}',
        optionsBuilder: (v) => v.text.trim().isEmpty ? const [] : matchTenants(units, query: v.text).take(8),
        onSelected: onPicked,
        fieldViewBuilder: (context, controller, focus, submit) => Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(
          width: isPhone(context) ? double.infinity : 460,
          child: TextField(
            key: const Key('demo-pay-tenant'),
            controller: controller,
            focusNode: focus,
            onSubmitted: (_) => submit(),
            decoration: InputDecoration(
              labelText: 'Who pays? Unit code or tenant name',
              prefixIcon: const Icon(Icons.person_search_outlined),
              hintText: units.isEmpty ? null : 'Search ${units.where((u) => u.leaseId != null).length} tenants, e.g. KS-6',
            ),
          ),
        )),
        optionsViewBuilder: (context, select, options) => Align(
          alignment: Alignment.topLeft,
          child: Material(
            elevation: 6,
            borderRadius: BorderRadius.circular(b.radiusMd),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: isPhone(context) ? c.maxWidth : 460, maxHeight: 340),
              child: ListView(shrinkWrap: true, padding: const EdgeInsets.symmetric(vertical: 6), children: [
                for (final u in options)
                  ListTile(
                    dense: true,
                    leading: CodeBadge(u.code, width: 72),
                    title: Text(u.tenantName ?? 'Tenant', maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(u.propertyName, maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: Text(
                      u.balance.totalCents > 0 ? 'Owes ${kes(u.balance.totalCents)}' : 'Paid up',
                      style: t.bodySmall?.copyWith(
                          fontWeight: FontWeight.w700, color: u.balance.totalCents > 0 ? b.danger : b.success),
                    ),
                    onTap: () => select(u),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Paybill, account, amount, name and Pay on one line on wide screens (each field
/// taking its share, so none is cut short); stacked on phones.
class _PayFields extends StatelessWidget {
  const _PayFields({required this.phone, required this.paybill, required this.account, required this.amount, required this.name, required this.pay});
  final bool phone;
  final Widget paybill, account, amount, name, pay;
  @override
  Widget build(BuildContext context) {
    if (phone) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        paybill,
        Row(children: [Expanded(child: account), const SizedBox(width: 12), Expanded(child: amount)]),
        name,
        const SizedBox(height: 12),
        pay,
      ]);
    }
    return LayoutBuilder(builder: (context, c) {
      if (c.maxWidth < 820) {
        // Two lines, so every label shows in full.
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(flex: 5, child: paybill),
            const SizedBox(width: 12),
            Expanded(flex: 3, child: account),
            const SizedBox(width: 12),
            Expanded(flex: 3, child: amount),
          ]),
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(child: name),
            const SizedBox(width: 12),
            Padding(padding: const EdgeInsets.only(bottom: 2), child: pay),
          ]),
        ]);
      }
      return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
      Expanded(flex: 7, child: paybill),
      const SizedBox(width: 12),
      Expanded(flex: 4, child: account),
      const SizedBox(width: 12),
      Expanded(flex: 4, child: amount),
      const SizedBox(width: 12),
      Expanded(flex: 5, child: name),
      const SizedBox(width: 12),
      Padding(padding: const EdgeInsets.only(bottom: 2), child: pay),
    ]);
    });
  }
}
