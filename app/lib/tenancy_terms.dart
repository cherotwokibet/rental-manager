// A sitting tenant's rent changed from a chosen month, and a lease renewed.
// The server checks the month, the notice and the dates; this only asks and shows.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import 'call_error.dart';
import 'models.dart';
import 'payments.dart' show CallFunction, callFunction, parseAmount;
import 'tenancy_notices.dart' show regimeOf;
import 'ui/date_picker.dart';
import 'ui/format.dart' show friendlyDay;
import 'ui/theme.dart';
import 'ui/widgets.dart';

String _ym(DateTime d) => isoDay(DateTime.utc(d.year, d.month)).substring(0, 7);

/// The first month that starts with enough notice: 30 days, or two months for business premises.
String suggestedRentMonth(DateTime today, String regime, {String? leaseEnd}) {
  final ready = regime == 'business_premises' ? DateTime.utc(today.year, today.month + 2, today.day) : DateTime.utc(today.year, today.month, today.day + 30);
  var m = ready.day == 1 ? ready : DateTime.utc(ready.year, ready.month + 1);
  final end = parseDay(leaseEnd ?? '');
  if (end != null && !DateTime.utc(end.year, end.month, end.day).isBefore(m)) m = DateTime.utc(end.year, end.month + 1);
  return _ym(m);
}

/// Loads the lease and the unit's use, then opens the pop-up.
Future<void> openTenancyTerms(BuildContext context, DocumentReference agency, {required String leaseId, required String unitId, bool renew = false}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final (lease, unit, log) = await (
      agency.collection('leases').doc(leaseId).get(),
      agency.collection('units').doc(unitId).get(),
      agency.collection('leaseChanges').where('leaseId', isEqualTo: leaseId).get(),
    ).wait;
    if (!context.mounted) return;
    await showDialog(
      context: context,
      builder: (_) => TenancyTermsDialog(
        agencyId: agency.id,
        leaseId: leaseId,
        unitId: unitId,
        use: unit.data()?['use'] as String? ?? 'unknown',
        lease: lease.data() ?? {},
        changes: log.docs.map((d) => d.data()).toList()..sort((a, b) => '${b['at']}'.compareTo('${a['at']}')),
        renew: renew,
      ),
    );
  } catch (_) {
    messenger.showSnackBar(const SnackBar(content: Text('Could not open the lease. Check the connection and try again.')));
  }
}

/// One line of what was changed before.
String termsChangeLine(Map<String, dynamic> c) => [
      if (c['rentCents'] != null) 'Rent ${kes((c['wasCents'] as num).toInt())} to ${kes((c['rentCents'] as num).toInt())} from ${formatMonth('${c['rentFrom']}')}',
      if (c.containsKey('renewedTo')) c['renewedTo'] == null ? 'Lease made month to month' : 'Lease renewed to ${formatDay(DateTime.parse('${c['renewedTo']}'))}',
      if (c['cancelledRentFrom'] != null) 'Change of rent from ${formatMonth('${c['cancelledRentFrom']}')} cancelled',
    ].join('. ');

class TenancyTermsDialog extends StatefulWidget {
  final String agencyId, leaseId, unitId, use;
  final Map<String, dynamic> lease;
  final List<Map<String, dynamic>> changes;
  /// Renewing the lease (the rent can change with it), or only changing the rent.
  final bool renew;
  final CallFunction call;
  const TenancyTermsDialog({
    super.key,
    required this.agencyId,
    required this.leaseId,
    required this.unitId,
    required this.use,
    required this.lease,
    this.changes = const [],
    this.renew = false,
    this.call = callFunction,
  });
  @override
  State<TenancyTermsDialog> createState() => _TenancyTermsDialogState();
}

class _TenancyTermsDialogState extends State<TenancyTermsDialog> {
  final _rent = TextEditingController();
  late final int _now = (widget.lease['rentCents'] as num?)?.toInt() ?? 0;
  late final String? _ends = widget.lease['endDate'] as String?;
  late final _regime = regimeOf(widget.use, _now);
  late String _from = suggestedRentMonth(DateTime.now(), _regime, leaseEnd: _ends);
  late String? _newEnd = _ends == null ? null : _afterEnd(12);
  /// Renewing: the rent changes too. Otherwise always on.
  late bool _changeRent = !widget.renew;
  bool _tell = true, _busy = false;
  String? _problem;
  /// What the server wants the office to be sure of; saving again says the tenant agreed.
  String? _caution;

  String? get _waiting => widget.lease['nextRentFrom'] as String?;

  /// The last day of a term of [months] after the present one.
  String _afterEnd(int months) {
    final e = DateTime.parse(_ends ?? isoDay(DateTime.now()));
    final next = DateTime.utc(e.year, e.month, e.day + 1);
    return isoDay(DateTime.utc(next.year, next.month + months, next.day - 1));
  }

  @override
  void dispose() {
    _rent.dispose();
    super.dispose();
  }

  void _changed(VoidCallback f) => setState(() {
        f();
        _caution = _problem = null;
      });

  Future<void> _run(String name, Map<String, dynamic> data, String done) async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    try {
      final r = await widget.call(name, {'agencyId': widget.agencyId, 'leaseId': widget.leaseId, 'tellTenant': _tell, ...data});
      if (!mounted) return;
      Navigator.pop(context);
      messenger.showSnackBar(SnackBar(
          content: Text('$done${r['told'] == true ? ' The tenant was told by SMS.' : (_tell ? ' There is no phone number to tell the tenant on.' : '')}')));
    } on FirebaseFunctionsException catch (e) {
      if (!mounted) return;
      final ask = e.details is Map && (e.details as Map)['needsAgreement'] == true;
      setState(() => ask ? _caution = e.plain : _problem = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() {
    final rent = parseAmount(_rent.text) ?? 0;
    return _run('changeTenancyTerms', {
      if (_changeRent) ...{'rentKes': rent, 'rentFrom': _from},
      if (widget.renew) ...{'renew': true, 'endDate': _newEnd},
      if (_caution != null) 'agreed': true,
    }, [
      if (widget.renew) _newEnd == null ? '${widget.unitId} now runs month to month.' : '${widget.unitId} renewed to ${formatDay(DateTime.parse(_newEnd!))}.',
      if (_changeRent) 'Rent for ${widget.unitId} is ${kes((rent * 100).round())} from ${formatMonth(_from)}.',
    ].join(' '));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final muted = t.bodySmall?.copyWith(color: b.textMuted);
    final start = (widget.lease['termStart'] ?? widget.lease['startDate']) as String?;
    final upcoming = _waiting == null ? null : rentFor(widget.lease, _waiting!);
    final rentReady = !_changeRent || (parseAmount(_rent.text) ?? 0) > 0;
    final endReady = !widget.renew || _newEnd != null || _ends != null;
    return AppDialog(
      title: Text(widget.renew ? 'Renew the lease: ${widget.unitId}' : 'Change the rent: ${widget.unitId}'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              [
                ?widget.lease['tenantName'] as String?,
                '${kes(_now)} a month',
                _ends == null ? 'month to month' : 'lease ${start == null ? '' : '${formatDay(DateTime.parse(start))} '}to ${formatDay(DateTime.parse(_ends))}',
              ].join(' · '),
              style: t.bodyMedium?.copyWith(color: b.textMuted),
            ),
            if (upcoming != null)
              Container(
                key: const Key('terms-waiting'),
                margin: const EdgeInsets.only(top: 12),
                padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusMd)),
                child: Row(children: [
                  Expanded(child: Text('${kes(upcoming)} from ${formatMonth(_waiting!)} is waiting to start.')),
                  TextButton(
                    key: const Key('terms-cancel-change'),
                    onPressed: _busy ? null : () => _run('cancelTenantRentChange', {}, 'The rent for ${widget.unitId} stays ${kes(_now)}.'),
                    child: const Text('Cancel it'),
                  ),
                ]),
              ),
            const SizedBox(height: 12),
            if (widget.renew) ...[
              DateField(
                label: 'Renewed to',
                value: _newEnd,
                emptyText: 'Month to month, no end date',
                pickerTitle: 'The renewed lease ends',
                first: DateTime.parse(_ends ?? isoDay(DateTime.now())).add(const Duration(days: 1)),
                last: DateTime(DateTime.now().year + 30),
                shortcuts: [
                  for (final (m, label) in const [(6, '6 months'), (12, '1 year'), (24, '2 years'), (60, '5 years')])
                    DateShortcut(label, DateTime.parse(_afterEnd(m))),
                ],
                onChanged: (v) => _changed(() => _newEnd = v),
                onClear: () => _changed(() => _newEnd = null),
              ),
              CheckboxListTile(
                key: const Key('terms-rent-too'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Change the rent too'),
                value: _changeRent,
                onChanged: _busy ? null : (v) => _changed(() => _changeRent = v ?? false),
              ),
            ],
            if (_changeRent) ...[
              FieldRow(children: [
                TextField(
                  key: const Key('terms-rent'),
                  controller: _rent,
                  autofocus: !widget.renew,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'New rent a month', prefixText: 'KES '),
                  onChanged: (_) => _changed(() {}),
                ),
                MonthField(label: 'From the bill for', value: _from, pickerTitle: 'First month at the new rent', onChanged: (v) => _changed(() => _from = v)),
              ]),
              const SizedBox(height: 6),
              Text(
                [
                  if (upcoming != null) 'This takes the place of the change that is waiting.',
                  'Bills before ${formatMonth(_from)} stay as they are.',
                  if (_regime == 'business_premises') 'A higher rent for business premises also needs the prescribed form under Cap 301; this SMS does not replace it.',
                ].join(' '),
                style: muted,
              ),
            ],
            CheckboxListTile(
              key: const Key('terms-tell'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('Tell the tenant by SMS now'),
              value: _tell,
              onChanged: _busy ? null : (v) => setState(() => _tell = v ?? true),
            ),
            if (widget.renew)
              Text('To put the new dates in writing, open More, Tenancy agreement on the unit and make a new draft.', style: muted),
            if (_caution != null)
              Container(
                key: const Key('terms-caution'),
                margin: const EdgeInsets.only(top: 12),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: b.warning.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(b.radiusMd)),
                child: Text('$_caution\n\nGo on only if this is settled, in writing.'),
              ),
            if (_problem != null)
              Padding(padding: const EdgeInsets.only(top: 10), child: Text(_problem!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
            if (widget.changes.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text('Earlier changes', style: t.titleSmall),
              for (final c in widget.changes.take(5))
                Padding(padding: const EdgeInsets.only(top: 4), child: Text('${termsChangeLine(c)} · ${friendlyDay('${c['at']}')}', style: muted)),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Close')),
        FilledButton(
          key: const Key('terms-save'),
          onPressed: _busy || !rentReady || !endReady ? null : _save,
          child: Text(_caution != null ? 'It is settled: save' : (widget.renew ? 'Renew lease' : 'Change rent')),
        ),
      ],
    );
  }
}
