// Payments the office puts right by hand: cash, bank and M-Pesa payments typed in,
// a payment taken off (typed twice, bounced), a payment moved to the right tenant,
// and the water meter reading when a unit changes hands.
// The server does the money; these pop-ups only ask and show.
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'call_error.dart';
import 'inbox_view.dart' show pickUnit, MatchPart;
import 'models.dart';
import 'statements.dart' show functions;
import 'ui/date_picker.dart';
import 'ui/format.dart' show dayInLine, friendlyDay;
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'picked_file.dart' if (dart.library.js_interop) 'web_files.dart';
import 'water.dart';

/// Calls a Cloud Function and returns its answer. Tests pass their own.
typedef CallFunction = Future<Map<String, dynamic>> Function(String name, Map<String, dynamic> data);

Future<Map<String, dynamic>> callFunction(String name, Map<String, dynamic> data) async =>
    ((await functions.httpsCallable(name).call(data)).data as Map? ?? {}).cast<String, dynamic>();

/// Calls [name]; when the server asks whether a meter number is right (far more water than usual),
/// asks the person, and sends it again with [sureKey] once they say so. Null: they went back to check it.
Future<Map<String, dynamic>?> callSure(BuildContext context, String name, Map<String, dynamic> data, String sureKey, {CallFunction call = callFunction}) async {
  try {
    return await call(name, data);
  } on FirebaseFunctionsException catch (e) {
    final details = e.details;
    if (details is Map && details['askSure'] == true && context.mounted) {
      final sure = await showDialog<bool>(
        context: context,
        builder: (context) => AppDialog(
          title: const Text('Is the meter number right?'),
          content: SizedBox(width: 380, child: Text('${e.plain}.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('It is right, save it')),
            FilledButton(onPressed: () => Navigator.pop(context, false), child: const Text('Change the number')),
          ],
        ),
      );
      return sure == true ? call(name, {...data, sureKey: true}) : null;
    }
    rethrow;
  }
}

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

/// What an M-Pesa message says: "TLA1B2C3D4 Confirmed. You have received Ksh12,000.00 from ... on 3/12/26 at 4:05 PM".
({String? code, num? amount, String? day}) readMpesaMessage(String text) {
  final code = RegExp(r'\b(?=[A-Z0-9]*[A-Z])(?=[A-Z0-9]*\d)[A-Z0-9]{10}\b').firstMatch(text.toUpperCase())?[0];
  // The first amount is the payment; the balance and the cost come after it.
  final amount = RegExp(r'(?:Ksh|KES)\.?\s*([\d,]+(?:\.\d{1,2})?)', caseSensitive: false).firstMatch(text)?[1];
  final d = RegExp(r'\bon\s+(\d{1,2})/(\d{1,2})/(\d{2,4})\b', caseSensitive: false).firstMatch(text);
  String? day;
  if (d != null) {
    final y = int.parse(d[3]!), m = int.parse(d[2]!), dd = int.parse(d[1]!);
    final date = DateTime(y < 100 ? 2000 + y : y, m, dd);
    if (date.month == m && date.day == dd) day = isoDay(date);
  }
  return (code: code, amount: amount == null ? null : parseAmount(amount), day: day);
}

const maxProofFiles = 3;
const _proofTypes = {'pdf': 'application/pdf', 'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'png': 'image/png', 'webp': 'image/webp'};

/// Why a file cannot be attached, or null.
String? proofFileProblem(String name, int bytes) {
  if (!_proofTypes.containsKey(name.toLowerCase().split('.').last)) return 'Attach a PDF or a photo (JPG, PNG or WebP).';
  if (bytes >= 8 * 1024 * 1024) return 'That file is over 8 MB. Take a smaller photo, or save it as a PDF.';
  return null;
}

/// Puts a receipt or slip in Storage; returns its path.
Future<String> uploadProof(String agencyId, String id, PickedFile f) async {
  final ext = f.name.toLowerCase().split('.').last;
  final path = 'paymentProofs/$agencyId/${FirebaseAuth.instance.currentUser!.uid}/$id.$ext';
  await FirebaseStorage.instance.ref(path).putData(f.bytes, SettableMetadata(contentType: _proofTypes[ext]));
  return path;
}

/// Money received outside the paybill, put on one tenant's balance.
class RecordPaymentDialog extends StatefulWidget {
  final String agencyId, unitId;
  /// A past tenancy of the unit; null for the tenant there now.
  final String? leaseId;
  final String? tenantName;
  final int owedCents;
  final CallFunction call;
  final Future<PickedFile?> Function({String accept}) pick;
  final Future<String> Function(String agencyId, String id, PickedFile f) upload;
  const RecordPaymentDialog(
      {super.key,
      required this.agencyId,
      required this.unitId,
      this.leaseId,
      this.tenantName,
      this.owedCents = 0,
      this.call = callFunction,
      this.pick = pickFile,
      this.upload = uploadProof});
  @override
  State<RecordPaymentDialog> createState() => _RecordPaymentDialogState();
}

class _RecordPaymentDialogState extends State<RecordPaymentDialog> {
  final _amount = TextEditingController();
  final _reference = TextEditingController();
  final _message = TextEditingController();
  final _files = <PickedFile>[];
  /// Files already sent, so trying again does not send them twice.
  final _uploaded = <PickedFile, String>{};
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
    _message.dispose();
    super.dispose();
  }

  void _changed() => setState(() => _duplicate = _problem = null);

  /// A pasted message fills the code, amount and day; the office can still correct them.
  void _readMessage(String text) {
    final m = readMpesaMessage(text);
    if (m.code != null) _reference.text = m.code!;
    if (m.amount != null) _amount.text = kes((m.amount! * 100).round()).replaceFirst('KES ', '');
    final today = isoDay(DateTime.now()), first = isoDay(DateTime.now().subtract(const Duration(days: 365)));
    if (m.day != null && m.day!.compareTo(today) <= 0 && m.day!.compareTo(first) >= 0) _paidOn = m.day!;
    _changed();
  }

  Future<void> _attach() async {
    final f = await widget.pick(accept: '.pdf,.jpg,.jpeg,.png,.webp');
    if (f == null || !mounted) return;
    setState(() {
      _problem = proofFileProblem(f.name, f.bytes.length);
      if (_problem == null) _files.add(f);
    });
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    final amount = parseAmount(_amount.text) ?? 0;
    try {
      for (final f in _files) {
        _uploaded[f] ??= await widget.upload(widget.agencyId, _formId(), f);
      }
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
        if (_method == 'mpesa' && _message.text.trim().isNotEmpty) 'mpesaMessage': _message.text.trim(),
        if (_files.isNotEmpty) 'proofFiles': [for (final f in _files) {'path': _uploaded[f], 'name': f.name}],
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
      setState(() => like ? _duplicate = e.plain : _problem = e.plain);
    } on FirebaseException catch (_) {
      if (mounted) setState(() => _problem = 'Could not send the file, so nothing was recorded. Check the connection and try again.');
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
            if (_method == 'mpesa')
              TextField(
                key: const Key('pay-message'),
                controller: _message,
                minLines: 2,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: 'M-Pesa message (optional)',
                  helperText: 'Paste it whole: it fills in the code, amount and day.',
                ),
                onChanged: _readMessage,
              ),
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
            for (final f in _files)
              Row(children: [
                Icon(Icons.attach_file, size: 18, color: b.textMuted),
                const SizedBox(width: 6),
                Expanded(child: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
                IconButton(
                  tooltip: 'Remove ${f.name}',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: _busy ? null : () => setState(() => _files.remove(f)),
                ),
              ]),
            if (_files.length < maxProofFiles)
              OutlinedButton.icon(
                key: const Key('pay-attach'),
                icon: const Icon(Icons.upload_file, size: 18),
                label: Text(_files.isNotEmpty
                    ? 'Attach another'
                    : switch (_method) {
                        'mpesa' => 'Attach a screenshot',
                        'bank' => 'Attach bank slip or receipt',
                        _ => 'Attach receipt',
                      }),
                onPressed: _busy ? null : _attach,
              ),
            const SizedBox(height: 10),
            Text(
              _method == 'mpesa'
                  ? 'Only for M-Pesa money that did not come in by itself, such as one sent to an office phone. Check the money arrived first: messages can be faked.'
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
        loadProof: () async => (await agency.collection('paymentProofs').doc('${doc.data()!['proofId']}').get()).data(),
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
  /// The receipt, slip or message kept with it. Office staff only.
  final Future<Map<String, dynamic>?> Function()? loadProof;
  final CallFunction call;
  const PaymentDialog({
    super.key,
    required this.agencyId,
    required this.paymentId,
    required this.payment,
    required this.isAdmin,
    required this.loadUnits,
    this.loadProof,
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
  late final _proof = p['proofId'] == null ? null : widget.loadProof?.call();
  bool _busy = false;
  String? _problem;

  Map<String, dynamic> get p => widget.payment;
  int get _cents => (p['amountCents'] as num).toInt();
  bool get _mpesa => p['method'] == 'mpesa';

  Future<void> _openFile(String path) async {
    try {
      final url = await FirebaseStorage.instance.ref(path).getDownloadURL();
      await launchUrl(Uri.parse(url));
    } catch (_) {
      if (mounted) setState(() => _problem = 'Could not open the file. Check the connection and try again.');
    }
  }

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
      if (mounted) setState(() => _problem = e.plain);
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
            if (_proof != null)
              FutureBuilder(
                future: _proof,
                builder: (context, s) {
                  if (s.hasError) return fact('Proof', 'Could not load it. Close this and try again.');
                  final d = s.data;
                  if (d == null) return const SizedBox.shrink();
                  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    if (d['message'] != null) fact('M-Pesa message', '${d['message']}'),
                    for (final f in (d['files'] as List? ?? []).cast<Map>())
                      TextButton.icon(
                        icon: const Icon(Icons.attach_file, size: 18),
                        label: Text('${f['name']}', overflow: TextOverflow.ellipsis),
                        onPressed: () => _openFile('${f['path']}'),
                      ),
                  ]);
                },
              ),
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

/// What the unit's meter showed last, by [day] (today when not given). Null with no signal: the pop-up then works without it.
Future<MeterBefore?> meterBefore(String agencyId, String unitId, {String? day, String? withoutSwap}) async {
  try {
    return MeterBefore.from(await callFunction('unitMeterNow', {'agencyId': agencyId, 'unitId': unitId, 'day': ?day, 'withoutSwap': ?withoutSwap}));
  } catch (_) {
    return null;
  }
}

/// Asks before a move-out is recorded. Pops with (water meter reading or null) when confirmed.
class MoveOutDialog extends StatefulWidget {
  final String unitId;
  final bool metered;

  /// What the meter showed last; null when it could not be loaded.
  final MeterBefore? meter;
  const MoveOutDialog({super.key, required this.unitId, required this.metered, this.meter});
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
    final line = widget.meter == null ? null : handoverLine(widget.meter!, m3, leaving: true);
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
            if (line != null)
              Text(line.text,
                  key: const Key('moveout-water-line'),
                  style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: line.warn ? context.brand.warning : null)),
            if (line == null || !typed) Text(
              typed
                  ? 'Their water up to this reading is billed now, so it can come off the deposit.'
                  : 'Read the meter before they leave. They pay up to this number, and water used after it is not theirs. Without it, their last water waits until you or the caretaker type it.',
              style: t.bodySmall,
            ),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('moveout-confirm'),
          onPressed: typed && (m3 == null || m3 < 0 || line?.wrong == true) ? null : () => Navigator.pop(context, (waterM3: m3)),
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
    final due = (await widget.agency.collection('units').doc(widget.unitId).get()).data()?['meterDue'] as Map?;
    // The last tenant's own move-in number is asked for only when it was never typed.
    final lastIn = (due?['in'] as Map?)?['leaseId'] == widget.lastLeaseId ? widget.lastLeaseId : null;
    for (final (id, kind) in [(lastIn, 'in'), (widget.lastLeaseId, 'out'), (widget.leaseId, 'in')]) {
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
      final a = await callSure(context, 'recordMeterHandover',
          {'agencyId': widget.agency.id, 'leaseId': r.leaseId, 'kind': r.kind, 'readingM3': parseAmount(r.text.text)}, 'sure');
      if (a == null) return;
      final cents = (a['billedCents'] as num? ?? 0).toInt(), off = (a['cancelledCents'] as num? ?? 0).toInt();
      if (mounted) {
        setState(() => _done = [
              'Saved.',
              if (off > 0) 'The wrong water bill of ${kes(off)} is cancelled.',
              if (cents > 0) 'Water billed: ${kes(cents)}.',
            ].join(' '));
      }
    } on FirebaseFunctionsException catch (e) {
      if (mounted) setState(() => _problem = e.plain);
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
              Text('The tenant who left pays up to the number at move-out. The new tenant pays from the number at move-in. Water used in between is the landlord\'s. $meterHelp',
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
                          labelText: '${r.tenant} moved ${r.kind}${r.day == null ? '' : ' ${dayInLine(r.day!)}'}',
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
