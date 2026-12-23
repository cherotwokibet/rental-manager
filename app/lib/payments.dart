// Payments the office puts right by hand: cash, bank and M-Pesa payments typed in,
// a payment taken off (typed twice, bounced), a payment moved to the right tenant,
// and the water meter reading when a unit changes hands.
// The server does the money; these pop-ups only ask and show.
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'inbox_view.dart' show pickUnit, MatchPart;
import 'models.dart';
import 'statements.dart' show functions;
import 'ui/date_picker.dart';
import 'ui/format.dart' show friendlyDay;
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'water.dart';

/// Calls a Cloud Function and returns its answer. Tests pass their own.
typedef CallFunction = Future<Map<String, dynamic>> Function(String name, Map<String, dynamic> data);

Future<Map<String, dynamic>> callFunction(String name, Map<String, dynamic> data) async =>
    ((await functions.httpsCallable(name).call(data)).data as Map? ?? {}).cast<String, dynamic>();

num? parseAmount(String s) => num.tryParse(s.replaceAll(',', '').trim());

const paymentMethods = {'cash': 'Cash', 'bank': 'Bank', 'mpesa': 'M-Pesa'};

/// "Counted on the November 2026 statement" when the payment's own month is already paid out.
String? laterStatement(String paidOn, Object? statementPeriod) => statementPeriod is String && statementPeriod != paidOn.substring(0, 7)
    ? 'The landlord\'s ${formatMonth(paidOn.substring(0, 7))} payout is already approved, so this goes on the ${formatMonth(statementPeriod)} statement.'
    : null;

String _formId() {
  final r = Random.secure();
  return List.generate(24, (_) => 'abcdefghijkmnpqrstuvwxyz23456789'[r.nextInt(32)]).join();
}

Widget _error(BuildContext context, String text) => Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Text(text, style: TextStyle(color: Theme.of(context).colorScheme.error)),
    );

/// Money received outside the paybill, put on one tenant's balance.
class RecordPaymentDialog extends StatefulWidget {
  final String agencyId, unitId;
  /// A past tenancy of the unit; null for the tenant there now.
  final String? leaseId;
  final String? tenantName;
  final int owedCents;
  final CallFunction call;
  const RecordPaymentDialog(
      {super.key, required this.agencyId, required this.unitId, this.leaseId, this.tenantName, this.owedCents = 0, this.call = callFunction});
  @override
  State<RecordPaymentDialog> createState() => _RecordPaymentDialogState();
}

class _RecordPaymentDialogState extends State<RecordPaymentDialog> {
  final _amount = TextEditingController();
  final _reference = TextEditingController();
  /// The same form sent twice is one payment.
  final _requestId = _formId();
  String _method = 'cash';
  String _paidOn = isoDay(DateTime.now());
  bool _busy = false;
  String? _problem;
  /// The server found one like it: saving again records it anyway.
  String? _duplicate;

  @override
  void dispose() {
    _amount.dispose();
    _reference.dispose();
    super.dispose();
  }

  void _changed() => setState(() => _duplicate = _problem = null);

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    final amount = parseAmount(_amount.text) ?? 0;
    try {
      final r = await widget.call('recordManualPayment', {
        'agencyId': widget.agencyId,
        'unitId': widget.unitId,
        'leaseId': ?widget.leaseId,
        'amountKes': amount,
        'method': _method,
        'reference': _reference.text.trim(),
        'paidOn': _paidOn,
        'requestId': _requestId,
        if (_duplicate != null) 'sureNotDuplicate': true,
      });
      if (!mounted) return;
      Navigator.pop(context);
      messenger.showSnackBar(SnackBar(
          content: Text([
        'Recorded ${kes((amount * 100).round())} for ${widget.unitId}. The tenant gets a receipt by SMS.',
        ?laterStatement(_paidOn, r['statementPeriod']),
      ].join(' '))));
    } on FirebaseFunctionsException catch (e) {
      if (!mounted) return;
      final like = e.details is Map && (e.details as Map)['possibleDuplicate'] == true;
      setState(() => like ? _duplicate = e.message : _problem = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final today = DateTime.now();
    final owed = widget.owedCents;
    return AppDialog(
      title: Text('Record a payment: ${widget.unitId}'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              [
                ?widget.tenantName,
                owed > 0 ? 'owes ${kes(owed)}' : (owed < 0 ? '${kes(-owed)} in credit' : 'nothing owed'),
              ].join(' · '),
              style: t.bodyMedium?.copyWith(color: b.textMuted),
            ),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              key: const Key('pay-method'),
              showSelectedIcon: false,
              segments: [for (final m in paymentMethods.entries) ButtonSegment(value: m.key, label: Text(m.value))],
              selected: {_method},
              onSelectionChanged: _busy
                  ? null
                  : (s) {
                      _method = s.first;
                      _changed();
                    },
            ),
            const SizedBox(height: 8),
            FieldRow(children: [
              TextField(
                key: const Key('pay-amount'),
                controller: _amount,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Amount received', prefixText: 'KES '),
                onChanged: (_) => _changed(),
              ),
              DateField(
                label: 'Paid on',
                value: _paidOn,
                first: today.subtract(const Duration(days: 365)),
                last: today,
                shortcuts: [DateShortcut.today()],
                onChanged: (v) {
                  _paidOn = v;
                  _changed();
                },
              ),
            ]),
            TextField(
              key: const Key('pay-reference'),
              controller: _reference,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(
                labelText: switch (_method) {
                  'mpesa' => 'M-Pesa code',
                  'bank' => 'Bank reference or slip number',
                  _ => 'Receipt number (optional)',
                },
              ),
              onChanged: (_) => _changed(),
            ),
            const SizedBox(height: 10),
            Text(
              _method == 'mpesa'
                  ? 'Only for M-Pesa money that did not come in by itself, such as one sent to an office phone.'
                  : 'It pays any deposit still owed first, then the oldest bills. The tenant gets a receipt by SMS.',
              style: t.bodySmall?.copyWith(color: b.textMuted),
            ),
            if (_duplicate != null)
              Container(
                key: const Key('pay-duplicate'),
                margin: const EdgeInsets.only(top: 12),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: b.warning.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(b.radiusMd)),
                child: Text('$_duplicate. Record this one only if the tenant paid twice.'),
              ),
            if (_problem != null) _error(context, _problem!),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('pay-save'),
          onPressed: _busy || (parseAmount(_amount.text) ?? 0) <= 0 ? null : _save,
          child: Text(_duplicate == null ? 'Record payment' : 'Record it anyway'),
        ),
      ],
    );
  }
}

/// Opens a payment from a tenant's statement, with "Move" and "Reverse" for admins.
Future<void> openPayment(BuildContext context, DocumentReference agency, String paymentId) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final (doc, token) = await (
      agency.collection('payments').doc(paymentId).get(),
      FirebaseAuth.instance.currentUser?.getIdTokenResult() ?? Future<IdTokenResult?>.value(),
    ).wait;
    if (!context.mounted) return;
    if (!doc.exists) {
      messenger.showSnackBar(const SnackBar(content: Text('That payment could not be found.')));
      return;
    }
    await showDialog(
      context: context,
      builder: (_) => PaymentDialog(
        agencyId: agency.id,
        paymentId: paymentId,
        payment: doc.data()!,
        isAdmin: token?.claims?['role'] == 'admin',
        loadUnits: () async => (await agency.collection('units').get()).docs.map(Unit.fromDoc).toList(),
      ),
    );
  } catch (_) {
    messenger.showSnackBar(const SnackBar(content: Text('Could not open the payment. Check the connection and try again.')));
  }
}

class PaymentDialog extends StatefulWidget {
  final String agencyId, paymentId;
  final Map<String, dynamic> payment;
  final bool isAdmin;
  final Future<List<Unit>> Function() loadUnits;
  final CallFunction call;
  const PaymentDialog({
    super.key,
    required this.agencyId,
    required this.paymentId,
    required this.payment,
    required this.isAdmin,
    required this.loadUnits,
    this.call = callFunction,
  });
  @override
  State<PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends State<PaymentDialog> {
  final _reason = TextEditingController();
  /// null: just looking; 'move' or 'reverse' once chosen.
  String? _doing;
  MatchPart? _to;
  bool _busy = false;
  String? _problem;

  Map<String, dynamic> get p => widget.payment;
  int get _cents => (p['amountCents'] as num).toInt();
  bool get _mpesa => p['method'] == 'mpesa';

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    setState(() => _busy = true);
    try {
      final units = await widget.loadUnits();
      if (!mounted) return;
      final to = await pickUnit(context, units: units, landlordId: _mpesa ? p['landlordId'] as String? : null);
      if (to != null && mounted) {
        setState(() {
          _to = to;
          _problem = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _problem = 'Could not load the units. Check the connection and try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    final move = _doing == 'move';
    try {
      final r = await widget.call(move ? 'moveTenantPayment' : 'reverseTenantPayment', {
        'agencyId': widget.agencyId,
        'paymentId': widget.paymentId,
        'reason': _reason.text.trim(),
        if (move) 'unitId': _to!.unitId,
        if (move) 'leaseId': ?_to!.leaseId,
      });
      if (!mounted) return;
      Navigator.pop(context);
      messenger.showSnackBar(SnackBar(
          content: Text([
        move ? '${kes(_cents)} moved from ${p['unitId']} to ${_to!.unitId}.' : '${kes(_cents)} taken off ${p['unitId']}.',
        ?laterStatement(p['period'] as String, r['statementPeriod']),
      ].join(' '))));
    } on FirebaseFunctionsException catch (e) {
      if (mounted) setState(() => _problem = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final code = ((p['mpesaReceipts'] as List?)?.isNotEmpty ?? false) ? (p['mpesaReceipts'] as List).join(', ') : p['reference'] as String?;
    final reversed = p['reversed'] == true;
    final settlement = p['source'] == 'deposit' || p['source'] == 'refund';
    final canChange = widget.isAdmin && !reversed && !settlement;
    Widget fact(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 110, child: Text(k, style: t.bodySmall?.copyWith(color: b.textMuted))),
            Expanded(child: Text(v)),
          ]),
        );
    return AppDialog(
      title: Text('Payment of ${kes(_cents)}'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            fact('Unit', '${p['unitId']}'),
            fact('Paid on', friendlyDay('${p['paidAt']}')),
            fact('How', [paymentMethods[p['method']] ?? (settlement ? 'Deposit settlement' : 'From the spreadsheet'), ?code].join(' · ')),
            if (reversed)
              fact(p['movedTo'] != null ? 'Moved' : 'Reversed',
                  [friendlyDay('${p['reversedAt']}'), if (p['reversedReason'] != null) '${p['reversedReason']}'].join(' · ')),
            if (!widget.isAdmin && !reversed && !settlement)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text('Wrong unit, or typed twice? An office admin can move or reverse it.', style: t.bodySmall),
              ),
            if (canChange) ...[
              const SizedBox(height: 14),
              if (_doing == null)
                Wrap(spacing: 8, runSpacing: 8, children: [
                  OutlinedButton.icon(
                    key: const Key('payment-move'),
                    icon: const Icon(Icons.drive_file_move_outline, size: 18),
                    label: const Text('Wrong tenant: move it'),
                    onPressed: () => setState(() => _doing = 'move'),
                  ),
                  OutlinedButton.icon(
                    key: const Key('payment-reverse'),
                    icon: const Icon(Icons.undo, size: 18),
                    label: const Text('Reverse it'),
                    onPressed: () => setState(() => _doing = 'reverse'),
                  ),
                ])
              else ...[
                Text(
                  _doing == 'move'
                      ? 'It comes off ${p['unitId']} and goes on the tenant you choose, with the same date and code.'
                      : 'Use this when the money never came or was typed twice. ${p['unitId']} will owe ${kes(_cents)} more. It stays on the statement as reversed.',
                  style: t.bodyMedium,
                ),
                const SizedBox(height: 8),
                if (_doing == 'move')
                  OutlinedButton.icon(
                    key: const Key('payment-pick'),
                    icon: const Icon(Icons.search, size: 18),
                    label: Text(_to == null
                        ? 'Choose the tenant'
                        : [_to!.unitId, if ((_to!.label ?? '').isNotEmpty) _to!.label!, ?_to!.leaseId].join(' · ')),
                    onPressed: _busy ? null : _pick,
                  ),
                TextField(
                  key: const Key('payment-reason'),
                  controller: _reason,
                  maxLength: 200,
                  decoration: const InputDecoration(labelText: 'Why (kept on record)'),
                  onChanged: (_) => setState(() {}),
                ),
                Text('The tenant is not told by SMS that it was taken off. Message them from the unit page if they had a receipt.',
                    style: t.bodySmall?.copyWith(color: b.textMuted)),
              ],
            ],
            if (_problem != null) _error(context, _problem!),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: Text(_doing == null ? 'Close' : 'Cancel')),
        if (_doing != null)
          FilledButton(
            key: const Key('payment-save'),
            onPressed: _busy || _reason.text.trim().length < 3 || (_doing == 'move' && _to == null) ? null : _save,
            child: Text(_doing == 'move' ? 'Move payment' : 'Reverse payment'),
          ),
      ],
    );
  }
}

/// Is this unit's water billed from its meter? (The building has a price per unit of water.)
Future<bool> billsWaterByMeter(DocumentReference agency, String unitId) async {
  final u = await agency.collection('units').doc(unitId).get();
  final propertyId = u.data()?['propertyId'] as String?;
  if (propertyId == null) return false;
  final p = await agency.collection('properties').doc(propertyId).get();
  return ((p.data()?['waterRateCents'] as num?) ?? 0) > 0;
}

/// Asks before a move-out is recorded. Pops with (water meter reading or null) when confirmed.
class MoveOutDialog extends StatefulWidget {
  final String unitId;
  final bool metered;
  const MoveOutDialog({super.key, required this.unitId, required this.metered});
  @override
  State<MoveOutDialog> createState() => _MoveOutDialogState();
}

class _MoveOutDialogState extends State<MoveOutDialog> {
  final _water = TextEditingController();

  @override
  void dispose() {
    _water.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final typed = _water.text.trim().isNotEmpty;
    final m3 = parseAmount(_water.text);
    return AppDialog(
      title: Text('Moved out of ${widget.unitId}'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('The lease ends and the unit becomes vacant. Anything they still owe stays on their lease.'),
          if (widget.metered) ...[
            const SizedBox(height: 8),
            TextField(
              key: const Key('moveout-water'),
              controller: _water,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Number on the water meter now', helperText: meterHelp),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 6),
            Text(
              typed
                  ? 'Their water up to this reading is billed now, so it can come off the deposit.'
                  : 'Read the meter today: it is how their last water is told apart from the next tenant\'s. Without it, that water is not billed until you type it.',
              style: t.bodySmall,
            ),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('moveout-confirm'),
          onPressed: typed && (m3 == null || m3 < 0) ? null : () => Navigator.pop(context, (waterM3: m3)),
          child: Text(widget.metered && !typed ? 'Moved out, no reading' : 'Moved out'),
        ),
      ],
    );
  }
}

/// The meter at a change of tenant, typed afterwards. Water waiting for it is billed.
class MeterHandoverDialog extends StatefulWidget {
  final DocumentReference agency;
  final String unitId;
  final String? leaseId, lastLeaseId;
  const MeterHandoverDialog({super.key, required this.agency, required this.unitId, this.leaseId, this.lastLeaseId});
  @override
  State<MeterHandoverDialog> createState() => _MeterHandoverDialogState();
}

class _MeterHandoverDialogState extends State<MeterHandoverDialog> {
  late final _data = _load();
  bool _busy = false;
  String? _problem, _done;

  Future<(bool, List<HandoverRow>)> _load() async {
    final metered = await billsWaterByMeter(widget.agency, widget.unitId);
    final rows = <HandoverRow>[];
    for (final (id, kind) in [(widget.lastLeaseId, 'out'), (widget.leaseId, 'in')]) {
      if (id == null) continue;
      final l = (await widget.agency.collection('leases').doc(id).get()).data() ?? {};
      rows.add(HandoverRow(
        leaseId: id,
        kind: kind,
        tenant: l['tenantName'] as String? ?? 'Tenant',
        day: (kind == 'out' ? l['endedAt'] : l['startDate']) as String?,
        readingM3: ((kind == 'out' ? l['waterOut'] : l['waterIn']) as Map?)?['readingM3'] as num?,
      ));
    }
    return (metered, rows);
  }

  Future<void> _save(HandoverRow r) async {
    setState(() {
      _busy = true;
      _problem = _done = null;
    });
    try {
      final a = await callFunction('recordMeterHandover',
          {'agencyId': widget.agency.id, 'leaseId': r.leaseId, 'kind': r.kind, 'readingM3': parseAmount(r.text.text)});
      final cents = (a['billedCents'] as num? ?? 0).toInt();
      if (mounted) setState(() => _done = cents > 0 ? 'Saved. Water billed: ${kes(cents)}.' : 'Saved.');
    } on FirebaseFunctionsException catch (e) {
      if (mounted) setState(() => _problem = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return AppDialog(
      title: Text('Water meter at change of tenant: ${widget.unitId}'),
      content: SizedBox(
        width: 440,
        child: FutureBuilder(
          future: _data,
          builder: (context, snap) {
            if (snap.hasError) return const Text('Could not load the tenancies. Close this and try again.');
            if (!snap.hasData) return const LinearProgressIndicator();
            final (metered, rows) = snap.data!;
            if (!metered) {
              return const Text('This building is not billed by water meter. Set its price per unit of water on Properties and units to use this.');
            }
            return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Each tenant pays for water up to, or from, the reading on the day they changed. One reading is enough when nobody used water in between. $meterHelp',
                  style: t.bodySmall),
              for (final r in rows)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Expanded(
                      child: TextField(
                        controller: r.text,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: '${r.tenant} moved ${r.kind}${r.day == null ? '' : ' ${friendlyDay(r.day!)}'}',
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                        onPressed: _busy || parseAmount(r.text.text) == null ? null : () => _save(r), child: const Text('Save')),
                  ]),
                ),
              if (_done != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_done!)),
              if (_problem != null) _error(context, _problem!),
            ]);
          },
        ),
      ),
      actions: [TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}

class HandoverRow {
  final String leaseId, kind, tenant;
  final String? day;
  final TextEditingController text;
  HandoverRow({required this.leaseId, required this.kind, required this.tenant, this.day, num? readingM3})
      : text = TextEditingController(text: readingM3 == null ? '' : '${wholeUnits(readingM3)}');
}
