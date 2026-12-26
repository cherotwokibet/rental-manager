import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'ui/format.dart';

import 'call_error.dart';
import 'models.dart' show kes;
import 'statements.dart' show functions;
import 'ui/widgets.dart';
import 'ui/theme.dart';

/// Rows of "what was damaged" + cost in shillings.
class _Items extends StatefulWidget {
  final List<(TextEditingController, TextEditingController)> rows;
  final VoidCallback onChanged;
  const _Items({required this.rows, required this.onChanged});
  @override
  State<_Items> createState() => _ItemsState();
}

class _ItemsState extends State<_Items> {
  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final (i, r) in widget.rows.indexed)
        Row(children: [
          Expanded(
            flex: 3,
            child: TextField(
                controller: r.$1,
                decoration: const InputDecoration(labelText: 'What was damaged', isDense: true),
                onChanged: (_) => widget.onChanged()),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: TextField(
                controller: r.$2,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Cost', prefixText: 'KES ', isDense: true),
                onChanged: (_) => widget.onChanged()),
          ),
          IconButton(
            tooltip: 'Remove',
            icon: const Icon(Icons.close, size: 18),
            onPressed: () {
              setState(() => widget.rows.removeAt(i));
              widget.onChanged();
            },
          ),
        ]),
      TextButton.icon(
        icon: const Icon(Icons.add, size: 18),
        label: const Text('Add item'),
        onPressed: () {
          setState(() => widget.rows.add((TextEditingController(), TextEditingController())));
          widget.onChanged();
        },
      ),
    ]);
  }
}

List<Map<String, dynamic>> _payload(List<(TextEditingController, TextEditingController)> rows) => [
      for (final r in rows)
        if (r.$1.text.trim().isNotEmpty || r.$2.text.trim().isNotEmpty)
          {'description': r.$1.text.trim(), 'amountKes': num.tryParse(r.$2.text.trim().replaceAll(',', '')) ?? 0},
    ];

/// A tenant who still lives in the unit pays for damage with their next rent.
class DamageDialog extends StatefulWidget {
  final DocumentReference agency;
  final String leaseId, unitId;
  const DamageDialog({super.key, required this.agency, required this.leaseId, required this.unitId});
  @override
  State<DamageDialog> createState() => _DamageDialogState();
}

class _DamageDialogState extends State<DamageDialog> {
  final _rows = [(TextEditingController(), TextEditingController())];
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await functions.httpsCallable('chargeTenantDamage').call(
          {'agencyId': widget.agency.id, 'leaseId': widget.leaseId, 'items': _payload(_rows)});
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Billed ${kes((r.data['totalCents'] as num).toInt())} to ${widget.unitId}. The tenant gets an SMS.')));
      }
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppDialog(
      title: Text('Charge for damage: ${widget.unitId}'),
      content: SizedBox(
        width: 460,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Added to the tenant\'s bill now and due with the next rent.', style: Theme.of(context).textTheme.bodySmall),
          _Items(rows: _rows, onChanged: () => setState(() {})),
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('Add to bill')),
      ],
    );
  }
}

const _refundMethods = {'mpesa': 'M-Pesa', 'bank': 'bank', 'cash': 'cash'};

/// Move-out: assess damage, take it from the deposit, refund the rest.
class DepositDialog extends StatefulWidget {
  final DocumentReference agency;
  final String leaseId, unitId;
  const DepositDialog({super.key, required this.agency, required this.leaseId, required this.unitId});
  @override
  State<DepositDialog> createState() => _DepositDialogState();
}

class _DepositDialogState extends State<DepositDialog> {
  final List<(TextEditingController, TextEditingController)> _rows = [];
  bool _deductUnpaid = false, _busy = false;
  String? _error;
  Map<String, dynamic>? _preview;
  /// Their last water is not billed: nobody typed the meter at move-out.
  bool _waterWaits = false;
  String _method = 'mpesa';
  final _reference = TextEditingController();

  Map<String, dynamic> get _args =>
      {'agencyId': widget.agency.id, 'leaseId': widget.leaseId, 'items': _payload(_rows), 'deductUnpaid': _deductUnpaid};

  Future<void> _call(String fn, [Map<String, dynamic>? args]) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await functions.httpsCallable(fn).call(args ?? _args);
      if (fn == 'previewDepositSettlement') {
        setState(() {
          _preview = (r.data['settlement'] as Map).cast<String, dynamic>();
          _waterWaits = r.data['waterWaits'] == true;
        });
      }
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _sum(TextTheme t, Map s) {
    int c(String k) => (s[k] as num? ?? 0).toInt();
    Widget row(String k, int v, {bool strong = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(child: Text(k, style: strong ? t.titleSmall : t.bodyMedium)),
            Text(kes(v), style: strong ? t.titleSmall : t.bodyMedium),
          ]),
        );
    // Money paid ahead covers what they owe before the deposit does.
    final used = c('appliedCents') + c('creditCents') - c('creditRefundCents');
    final other = used - (c('damageCents') < used ? c('damageCents') : used);
    return Column(children: [
      row('Deposit held', c('heldCents')),
      if (c('creditCents') > 0) row('Rent paid ahead', c('creditCents')),
      row('Damage', c('damageCents')),
      if (other > 0) row(c('creditCents') > 0 ? 'Unpaid rent and bills taken off' : 'Unpaid rent and bills taken from the deposit', other),
      row('Refund to the tenant', c('refundCents'), strong: true),
      if (c('stillOwedCents') > 0) row('Still owed by the tenant', c('stillOwedCents')),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: widget.agency.collection('depositSettlements').doc(widget.leaseId).snapshots(),
      builder: (context, snap) {
        final done = snap.data?.data();
        return AppDialog(
          title: Text('Deposit at move-out: ${widget.unitId}'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (snap.hasError)
                  Text('${snap.error}')
                else if (!snap.hasData)
                  const LinearProgressIndicator()
                else if (done != null) ...[
                  Text('Settled ${dayInLine(done['settledAt'] as String)}', style: t.labelMedium),
                  for (final i in (done['items'] as List).cast<Map>())
                    Text('${i['description']} · ${kes((i['amountCents'] as num).toInt())}', style: t.bodySmall),
                  const SizedBox(height: 8),
                  _sum(t, done),
                  const Divider(),
                  if (done['refundStatus'] == 'paid')
                    Text('Refund paid by ${_refundMethods[done['refundMethod']] ?? done['refundMethod']}${done['refundReference'] != null ? ' (${done['refundReference']})' : ''}',
                        style: t.bodyMedium)
                  else if (done['refundStatus'] == 'due') ...[
                    Text('Record the refund once it is paid to the tenant:', style: t.bodyMedium),
                    Row(children: [
                      DropdownButton<String>(
                        value: _method,
                        items: const [
                          DropdownMenuItem(value: 'mpesa', child: Text('M-Pesa')),
                          DropdownMenuItem(value: 'bank', child: Text('Bank')),
                          DropdownMenuItem(value: 'cash', child: Text('Cash')),
                        ],
                        onChanged: (v) => setState(() => _method = v!),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                          child: TextField(
                              controller: _reference,
                              decoration: const InputDecoration(labelText: 'M-Pesa code or reference', isDense: true))),
                    ]),
                  ] else
                    Text('No refund due.', style: t.bodyMedium),
                ] else ...[
                  Text('List the damage found at the inspection (leave empty if none). It is taken from the deposit and the rest is refunded, with any rent paid ahead.',
                      style: t.bodySmall),
                  _Items(rows: _rows, onChanged: () => setState(() => _preview = null)),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _deductUnpaid,
                    onChanged: (v) => setState(() {
                      _deductUnpaid = v ?? false;
                      _preview = null;
                    }),
                    title: const Text('Also take unpaid rent and bills from the deposit'),
                  ),
                  if (_preview != null) _sum(t, _preview!),
                  if (_preview != null && _waterWaits)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        'Their last water is not billed yet: nobody has typed the meter number at move-out. Type it first, so it can come off the deposit: '
                        'open the unit, then More, Water meter at change of tenant.',
                        key: const Key('deposit-water-waits'),
                        style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: context.brand.warning),
                      ),
                    ),
                ],
                if (_error != null) Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Close')),
            if (snap.hasData && done == null)
              _preview == null
                  ? FilledButton(onPressed: _busy ? null : () => _call('previewDepositSettlement'), child: const Text('Work it out'))
                  : FilledButton(onPressed: _busy ? null : () => _call('settleTenantDeposit'), child: Text(_waterWaits ? 'Settle without the water' : 'Settle and tell the tenant')),
            if (done?['refundStatus'] == 'due')
              FilledButton(
                onPressed: _busy
                    ? null
                    : () => _call('recordDepositRefund', {
                          'agencyId': widget.agency.id,
                          'leaseId': widget.leaseId,
                          'method': _method,
                          'reference': _reference.text.trim(),
                        }),
                child: const Text('Refund paid'),
              ),
          ],
        );
      },
    );
  }
}
