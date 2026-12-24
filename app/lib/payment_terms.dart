// Payment terms: the last day to pay each month and the late fee, per landlord
// (else the agency's default), an exemption per tenancy, and waiving a fee.
// Same rules as functions/src/domain/charges.ts (paymentTerms, penaltyDate).
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'ui/format.dart';
import 'ui/date_picker.dart';

import 'call_error.dart';
import 'models.dart';
import 'statements.dart' show functions;
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'ui/live.dart';

String ordinal(int n) {
  if (n % 100 >= 11 && n % 100 <= 13) return '${n}th';
  return '$n${switch (n % 10) { 1 => 'st', 2 => 'nd', 3 => 'rd', _ => 'th' }}';
}

class Terms {
  final int dueDay;
  final Map<String, dynamic> penalty;
  final bool ownDay, ownPenalty;
  Terms(this.dueDay, this.penalty, this.ownDay, this.ownPenalty);

  factory Terms.of(Map<String, dynamic>? agency, Map<String, dynamic>? landlord) {
    final settings = (agency?['settings'] as Map?) ?? {};
    final ownDay = landlord?['dueDay'] != null;
    final ownPenalty = landlord?['penalty'] != null;
    return Terms(
      ((ownDay ? landlord!['dueDay'] : settings['dueDay']) as num?)?.toInt() ?? 5,
      Map<String, dynamic>.from(((ownPenalty ? landlord!['penalty'] : settings['penalty']) as Map?) ?? {}),
      ownDay,
      ownPenalty,
    );
  }

  bool get feeOn => penalty['enabled'] == true && ((penalty['value'] as num?) ?? 0) > 0;
  int get grace => (penalty['graceDays'] as num?)?.toInt() ?? 0;

  String get fee => penalty['type'] == 'flat'
      ? kes((penalty['value'] as num).toInt())
      : '${(penalty['value'] as num) / 100}% of unpaid rent';

  /// "Pay by the 5th. Late fee 10% of unpaid rent if still unpaid on the 8th."
  String get describe {
    final pay = 'Pay by the ${ordinal(dueDay)}${ownDay ? '' : ' (agency default)'}.';
    if (!feeOn) return '$pay No late fee${ownPenalty ? '' : ' (agency default)'}.';
    return '$pay Late fee $fee if still unpaid on the ${ordinal(dueDay + grace + 1)}${ownPenalty ? '' : ' (agency default)'}.';
  }
}

/// Admin: a landlord's own last day to pay and late fee, or the agency's.
class PaymentTermsDialog extends StatefulWidget {
  final DocumentSnapshot<Map<String, dynamic>> landlord;
  final Map<String, dynamic>? agency;
  const PaymentTermsDialog({super.key, required this.landlord, required this.agency});
  @override
  State<PaymentTermsDialog> createState() => _PaymentTermsDialogState();
}

class _PaymentTermsDialogState extends State<PaymentTermsDialog> {
  late final Map<String, dynamic> _l = widget.landlord.data() ?? {};
  late final Terms _agency = Terms.of(widget.agency, null);
  late int? _day = (_l['dueDay'] as num?)?.toInt();
  // 'agency' | 'none' | 'own'
  late String _fee = _l['penalty'] == null ? 'agency' : ((_l['penalty'] as Map)['enabled'] == true ? 'own' : 'none');
  late String _type = ((_l['penalty'] as Map?)?['type'] as String?) ?? 'percent';
  late final _value = TextEditingController(text: () {
    final v = (_l['penalty'] as Map?)?['value'] as num?;
    if (v == null) return '10';
    return _type == 'flat' ? '${v ~/ 100}' : '${v / 100}';
  }());
  late final _grace = TextEditingController(text: '${((_l['penalty'] as Map?)?['graceDays'] as num?) ?? 2}');
  bool _busy = false;
  String? _error;

  Map<String, dynamic>? get _rule => switch (_fee) {
        'agency' => null,
        'none' => {'enabled': false, 'type': 'percent', 'value': 0, 'graceDays': 0},
        _ => {
            'enabled': true,
            'type': _type,
            'value': ((num.tryParse(_value.text.replaceAll(',', '')) ?? 0) * 100).round(),
            'graceDays': int.tryParse(_grace.text) ?? 0,
          },
      };

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await functions.httpsCallable('setLandlordPaymentTerms').call({
        'agencyId': widget.landlord.reference.parent.parent!.id,
        'landlordId': widget.landlord.id,
        'dueDay': _day,
        'penalty': _rule,
      });
      if (mounted) Navigator.pop(context);
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final preview = Terms.of(widget.agency, {'dueDay': _day, 'penalty': _rule});
    return AppDialog(
      title: Text('Payment terms: ${_l['name'] ?? widget.landlord.id}'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            DropdownButtonFormField<int?>(
              initialValue: _day,
              decoration: const InputDecoration(labelText: 'Last day to pay each month', prefixIcon: Icon(Icons.event_outlined, size: 20)),
              items: [
                DropdownMenuItem(value: null, child: Text('Agency default (the ${ordinal(_agency.dueDay)})')),
                for (var d = 1; d <= 28; d++) DropdownMenuItem(value: d, child: Text('The ${ordinal(d)}')),
              ],
              onChanged: (v) => setState(() => _day = v),
            ),
            const SizedBox(height: 16),
            Text('Late fee', style: t.titleSmall),
            const SizedBox(height: 6),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'agency', label: Text('Agency default')),
                ButtonSegment(value: 'none', label: Text('None')),
                ButtonSegment(value: 'own', label: Text('Own rule')),
              ],
              selected: {_fee},
              onSelectionChanged: (s) => setState(() => _fee = s.first),
            ),
            if (_fee == 'agency')
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_agency.feeOn ? 'Agency default: ${_agency.fee}, ${_agency.grace} grace days.' : 'Agency default: no late fee.',
                    style: t.bodySmall),
              ),
            if (_fee == 'own') ...[
              const SizedBox(height: 12),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'percent', label: Text('% of unpaid rent')),
                  ButtonSegment(value: 'flat', label: Text('Fixed amount')),
                ],
                selected: {_type},
                onSelectionChanged: (s) => setState(() => _type = s.first),
              ),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: _value,
                    onChanged: (_) => setState(() {}),
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                        labelText: _type == 'flat' ? 'Amount' : 'Percent',
                        prefixText: _type == 'flat' ? 'KES ' : null,
                        suffixText: _type == 'flat' ? null : '%'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _grace,
                    onChanged: (_) => setState(() {}),
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Grace days'),
                  ),
                ),
              ]),
            ],
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: context.brand.surfaceAlt, borderRadius: BorderRadius.circular(context.brand.radiusMd)),
              child: Text(preview.describe, style: t.bodyMedium),
            ),
            const SizedBox(height: 10),
            Text(
                'Charged once a month on the month\'s unpaid rent, as its own "penalty" line (not rent, so no commission on it). '
                'Shown on invoices and reminders. Only charge a late fee that is written in the signed tenancy agreement; '
                'a tenancy without one can be exempted on its unit. Up to 20%. Tenancies at KES 2,500 a month or less fall under the Rent Restriction Act: take advice before charging them.',
                style: t.bodySmall),
            if (_error != null) Text(_error!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
      ],
    );
  }

}

/// A tenancy's late fees: exempt it, or waive one fee.
class LateFeesDialog extends StatefulWidget {
  final DocumentReference agency;
  final String leaseId, unitId;
  final bool isAdmin;
  const LateFeesDialog({super.key, required this.agency, required this.leaseId, required this.unitId, this.isAdmin = true});
  @override
  State<LateFeesDialog> createState() => _LateFeesDialogState();
}

class _LateFeesDialogState extends State<LateFeesDialog> {
  late final _lease = widget.agency.collection('leases').doc(widget.leaseId).liveSnapshots();
  // Read once (and again after a waiver): invoices never change after they are posted.
  late Future<QuerySnapshot<Map<String, dynamic>>> _fees = _loadFees();
  Future<QuerySnapshot<Map<String, dynamic>>> _loadFees() =>
      widget.agency.collection('invoices').where('leaseId', isEqualTo: widget.leaseId).get() as Future<QuerySnapshot<Map<String, dynamic>>>;
  late final _waivers = widget.agency.collection('penaltyWaivers').where('leaseId', isEqualTo: widget.leaseId).liveSnapshots();
  String? _error;

  Future<void> _exempt(bool v) async {
    try {
      await functions.httpsCallable('setLeasePenaltyExempt').call({'agencyId': widget.agency.id, 'leaseId': widget.leaseId, 'exempt': v});
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.plain);
    }
  }

  Future<void> _waive(String invoiceId, int cents) async {
    final reason = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AppDialog(
        title: Text('Waive ${kes(cents)} late fee?'),
        content: SizedBox(
          width: 380,
          child: TextField(
            controller: reason,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Why', hintText: 'e.g. Paid at the bank on time; bank delay'),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Waive')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await functions.httpsCallable('waiveLateFee').call({'agencyId': widget.agency.id, 'invoiceId': invoiceId, 'reason': reason.text});
      setState(() {
        _error = null;
        _fees = _loadFees();
      });
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.plain);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return AppDialog(
      title: Text('Late fees: ${widget.unitId}'),
      content: SizedBox(
        width: 440,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: _lease,
            builder: (context, s) => SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('No late fees for this tenancy'),
              subtitle: Text('For an agreement without a late-fee clause.', style: t.bodySmall),
              value: s.data?.data()?['penaltyExempt'] == true,
              onChanged: widget.isAdmin ? _exempt : null,
            ),
          ),
          const Divider(),
          StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _waivers,
            builder: (context, w) {
              final waived = {for (final d in w.data?.docs ?? <QueryDocumentSnapshot<Map<String, dynamic>>>[]) d.id: d.data()};
              return FutureBuilder<QuerySnapshot<Map<String, dynamic>>>(
                future: _fees,
                builder: (context, s) {
                  if (s.hasError) return Text('${s.error}', style: t.bodySmall);
                  if (!s.hasData) return const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()));
                  final fees = s.data!.docs.where((d) => d.id.endsWith('-penalty')).toList()
                    ..sort((x, y) => y.id.compareTo(x.id));
                  if (fees.isEmpty) return Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text('No late fees charged.', style: t.bodyMedium));
                  return Column(children: [
                    for (final f in fees)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text('${formatMonth(f['period'] as String)} · ${kes((f['totalCents'] as num).toInt())}'),
                        subtitle: waived[f.id] != null
                            ? Text('Waived: ${waived[f.id]!['reason']}', style: t.bodySmall?.copyWith(color: b.success))
                            : Text('Charged ${dayInLine(f['issuedAt'] as String)}', style: t.bodySmall),
                        trailing: waived[f.id] != null || !widget.isAdmin
                            ? null
                            : TextButton(onPressed: () => _waive(f.id, (f['totalCents'] as num).toInt()), child: const Text('Waive')),
                      ),
                  ]);
                },
              );
            },
          ),
          if (_error != null) Text(_error!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}
