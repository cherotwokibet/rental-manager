import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'call_error.dart';
import 'models.dart';
import 'invoices.dart' show openTenantSms;
import 'statement_format.dart';
import 'ui/date_picker.dart';
import 'ui/format.dart';
import 'ui/pager.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'ui/live.dart';
import 'water.dart' show unitsText;
import 'picked_file.dart' if (dart.library.js_interop) 'web_files.dart' show downloadBytes;

FirebaseFunctions get functions => FirebaseFunctions.instanceFor(region: 'africa-south1');

String lastMonth() {
  final n = DateTime.now();
  final d = DateTime(n.year, n.month - 1, 1);
  return '${d.year}-${d.month.toString().padLeft(2, '0')}';
}

/// How a landlord was paid, as in the form.
const _payoutMethods = {'mpesa': 'M-Pesa', 'bank': 'bank transfer', 'cheque': 'cheque', 'cash': 'cash'};

class StatementsScreen extends StatefulWidget {
  final DocumentReference agency;
  const StatementsScreen({super.key, required this.agency});
  @override
  State<StatementsScreen> createState() => _StatementsScreenState();
}

class _StatementsScreenState extends State<StatementsScreen> {
  String? _landlord;
  String _period = lastMonth();
  bool _busy = false;
  String? _msg;

  Future<void> _generate() async {
    if (_landlord == null) return;
    setState(() {
      _busy = true;
      _msg = null;
    });
    try {
      final r = await functions.httpsCallable('generateLandlordStatement').call({
        'agencyId': widget.agency.id,
        'landlordId': _landlord,
        'period': _period,
      });
      final w = (r.data['warnings'] as List).cast<String>();
      setState(() => _msg = 'Statement for ${formatMonth(_period)} is ready${w.isEmpty ? '' : '. ${w.join('. ')}'}');
    } on FirebaseFunctionsException catch (e) {
      setState(() => _msg = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final phone = isPhone(context);
    return ListView(padding: pagePadding(context), children: [
      const PageHeader(
        title: 'Landlord statements',
        subtitle: 'Rent collected, commission, tax, expenses and net due. Made automatically on the 3rd of each month.',
      ),
      Panel(
        title: 'Make a statement now',
        child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: widget.agency.collection('landlords').snapshots(),
          builder: (context, snap) {
            final docs = snap.data?.docs ?? [];
            return Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
              SizedBox(
                width: phone ? double.infinity : 280,
                child: DropdownButtonFormField<String>(
                  initialValue: _landlord,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Landlord', prefixIcon: Icon(Icons.person_outline, size: 20)),
                  items: [for (final d in docs) DropdownMenuItem(value: d.id, child: Text(d['name']))],
                  onChanged: (v) => setState(() => _landlord = v),
                ),
              ),
              SizedBox(
                width: phone ? double.infinity : 210,
                child: MonthField(label: 'Month', pickerTitle: 'Statement month', value: _period, onChanged: (v) => setState(() => _period = v)),
              ),
              FilledButton.icon(
                onPressed: _busy || _landlord == null ? null : _generate,
                icon: const Icon(Icons.description_outlined, size: 18),
                label: const Text('Generate statement'),
              ),
              if (_msg != null) Text(_msg!, style: t.bodySmall),
            ]);
          },
        ),
      ),
      const SizedBox(height: 20),
      StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: widget.agency.collection('landlordStatements').orderBy('generatedAt', descending: true).snapshots(),
        builder: (context, snap) {
          if (snap.hasError) return Text('${snap.error}');
          if (!snap.hasData) return const LinearProgressIndicator();
          if (snap.data!.docs.isEmpty) return const Panel(child: EmptyState(icon: Icons.request_quote_outlined, line: 'No statements yet.'));
          return Column(children: [for (final d in snap.data!.docs) _StatementCard(doc: d)]);
        },
      ),
    ]);
  }
}

class _StatementCard extends StatelessWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  const _StatementCard({required this.doc});

  @override
  Widget build(BuildContext context) {
    final d = doc.data();
    final tot = (d['totals'] as Map).cast<String, dynamic>();
    int c(String k) => (tot[k] as num).toInt();
    final warnings = (d['warnings'] as List?)?.cast<String>() ?? [];
    final t = Theme.of(context).textTheme;
    Widget kv(String k, String v, {bool strong = false}) => Padding(
          padding: const EdgeInsets.only(right: 28),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(k, style: t.labelSmall),
            Text(v, style: strong ? t.titleMedium?.copyWith(fontWeight: FontWeight.w700) : t.titleSmall),
          ]),
        );
    final b = context.brand;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Panel(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('${d['landlordName']}', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            StatusPill(label: formatMonth(d['period'] as String), color: Theme.of(context).colorScheme.primary),
            Text('version ${d['version']}', style: t.bodySmall),
          ]),
          const SizedBox(height: 4),
          Wrap(spacing: 4, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            _EmailButton(doc: doc),
            _DownloadButton(doc: doc),
          ]),
          const Divider(height: 20),
          Wrap(runSpacing: 12, children: [
            kv('Rent billed', kes(c('rentBilledCents'))),
            kv('Rent collected', kes(c('rentCollectedCents'))),
            if ((tot['waterBilledCents'] ?? 0) != 0)
              kv('Water billed${(tot['waterUnits'] ?? 0) == 0 ? '' : ' (${unitsText(tot['waterUnits'] as num)})'}', kes(c('waterBilledCents'))),
            kv('Water collected', kes(c('waterCollectedCents'))),
            if ((tot['serviceCollectedCents'] ?? 0) != 0) kv('Service charge collected', kes(c('serviceCollectedCents'))),
            if ((tot['penaltiesCollectedCents'] ?? 0) != 0) kv('Penalties collected', kes(c('penaltiesCollectedCents'))),
            if ((tot['damageCollectedCents'] ?? 0) != 0) kv('Damage paid for by tenants', kes(c('damageCollectedCents'))),
            if ((tot['depositsReceivedCents'] ?? 0) != 0) kv('Deposits received (held)', kes(c('depositsReceivedCents'))),
            kv('Commission', kes(c('commissionCents'))),
            if ((tot['commissionVatCents'] ?? 0) != 0) kv('VAT on commission', kes(c('commissionVatCents'))),
            kv('Tax withheld', kes(c('taxWithheldCents'))),
            if ((tot['waterKeptCents'] ?? 0) != 0) kv('Kept to pay the water bill', kes(c('waterKeptCents'))),
            if ((tot['emptyWaterCents'] ?? 0) != 0) kv('Water while empty', kes(c('emptyWaterCents'))),
            kv('Expenses', kes(c('expensesCents'))),
            if ((tot['advanceRecoveredCents'] ?? 0) != 0) kv('Advance recovered', kes(c('advanceRecoveredCents'))),
            kv('Net due to landlord', kes(c('netPayoutCents')), strong: true),
          ]),
          for (final c in ((d['carriedItems'] as List?) ?? []).cast<Map>())
            Text(
                'From ${formatMonth(c['period'] as String)}: ${c['unitId']} · ${kes((c['amountCents'] as num).toInt())} · '
                '${c['kind'] == 'late' ? 'recorded after that payout was approved' : 'counted then, reversed since'}',
                style: t.bodySmall),
          for (final e in ((d['expenseItems'] as List?) ?? []).cast<Map>())
            Text('Expense: ${e['unitId'] != null ? '${e['unitId']} · ' : ''}${e['description']} · ${kes((e['amountCents'] as num).toInt())}',
                style: t.bodySmall),
          for (final e in ((d['emptyWater'] as List?) ?? []).cast<Map>())
            Text('Water while empty: ${e['unitId']} · ${unitsText(e['units'] as num)}, worth ${kes((e['amountCents'] as num).toInt())} · ${e['deducted'] == true ? 'taken off the payout' : 'the landlord\'s, not taken off the payout'}',
                style: t.bodySmall),
          for (final a in ((d['advanceItems'] as List?) ?? []).cast<Map>())
            Text('Advance: ${a['description']} · ${kes((a['amountCents'] as num).toInt())} taken back, ${kes((a['remainingAfterCents'] as num).toInt())} still owed',
                style: t.bodySmall),
          for (final w in warnings)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Note: $w', style: t.bodySmall?.copyWith(color: b.warning)),
            ),
          const Divider(height: 20),
          PayoutSteps(statement: doc),
        ]),
      ),
    );
  }
}

/// Payout steps for the month: checked, approved (admin), paid with a reference.
/// Shown on the latest statement version only; older versions say they were replaced.
class PayoutSteps extends StatefulWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> statement;
  const PayoutSteps({super.key, required this.statement});
  @override
  State<PayoutSteps> createState() => _PayoutStepsState();
}

class _PayoutStepsState extends State<PayoutSteps> {
  late final _agency = widget.statement.reference.parent.parent!;
  late final _payout = _agency
      .collection('payouts')
      .doc('${widget.statement['landlordId']}-${widget.statement['period']}')
      .liveSnapshots();
  bool _busy = false;

  Future<void> _step(String action, [Map<String, dynamic> extra = const {}]) async {
    setState(() => _busy = true);
    final m = ScaffoldMessenger.of(context);
    try {
      final r = await functions.httpsCallable('landlordPayoutStep').call({
        'agencyId': _agency.id, 'landlordId': widget.statement['landlordId'], 'period': widget.statement['period'],
        'action': action, ...extra,
      });
      m.showSnackBar(SnackBar(content: Text('Payout ${r.data['status']}')));
    } on FirebaseFunctionsException catch (e) {
      m.showSnackBar(SnackBar(content: Text(e.plain)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pay() async {
    String method = 'mpesa';
    final ref = TextEditingController();
    final n = DateTime.now();
    final paidOn = TextEditingController(text: '${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AppDialog(
          title: Text('Record payout to ${widget.statement['landlordName']}'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              DropdownButtonFormField<String>(
                initialValue: method,
                decoration: const InputDecoration(labelText: 'Paid by'),
                items: const [
                  DropdownMenuItem(value: 'mpesa', child: Text('M-Pesa')),
                  DropdownMenuItem(value: 'bank', child: Text('Bank transfer')),
                  DropdownMenuItem(value: 'cheque', child: Text('Cheque')),
                  DropdownMenuItem(value: 'cash', child: Text('Cash')),
                ],
                onChanged: (v) => set(() => method = v ?? method),
              ),
              TextField(controller: ref, decoration: const InputDecoration(labelText: 'M-Pesa code, bank ref or cheque no.')),
              DateField(
                label: 'Paid on',
                pickerTitle: 'Payout date',
                value: paidOn.text,
                last: DateTime.now(),
                shortcuts: [DateShortcut.today(), DateShortcut.yesterday()],
                onChanged: (v) => set(() => paidOn.text = v),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Mark paid')),
          ],
        ),
      ),
    );
    if (ok == true) await _step('pay', {'method': method, 'reference': ref.text, 'paidOn': paidOn.text});
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: _payout,
      builder: (context, snap) {
        final p = snap.data?.data();
        if (p == null) return const SizedBox.shrink();
        if (p['statementId'] != widget.statement.id) {
          return Text('Replaced by version ${p['version']}; payout steps are on that version.', style: t.bodySmall);
        }
        final status = (p['status'] as String?) ?? 'draft';
        Widget dot(String label, bool done) => Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(done ? Icons.check_circle : Icons.radio_button_unchecked, size: 18, color: done ? b.success : b.textMuted),
              const SizedBox(width: 4),
              Text(label, style: t.bodySmall?.copyWith(fontWeight: done ? FontWeight.w600 : null)),
            ]);
        const order = ['draft', 'checked', 'approved', 'paid'];
        final at = order.indexOf(status);
        return Wrap(spacing: 14, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text('Payout', style: t.labelMedium?.copyWith(fontWeight: FontWeight.w700)),
          dot('Checked', at >= 1),
          dot('Approved', at >= 2),
          dot(at >= 3 ? 'Paid ${dayInLine('${p['paidOn']}')} · ${_payoutMethods[p['method']] ?? p['method']}${p['reference'] != null ? ' ${p['reference']}' : ''}' : 'Paid', at >= 3),
          if (status == 'draft')
            FilledButton.tonal(onPressed: _busy ? null : () => _step('check'), child: const Text('Mark checked')),
          if (status == 'checked')
            FilledButton.tonal(onPressed: _busy ? null : () => _step('approve'), child: const Text('Approve (admin)')),
          if (status == 'approved')
            FilledButton(onPressed: _busy ? null : _pay, child: const Text('Record payment')),
          if (status == 'checked' || status == 'approved')
            TextButton(onPressed: _busy ? null : () => _step('reopen'), child: const Text('Reopen')),
          if (p['sameCheckerAndApprover'] == true && at >= 2)
            Text('Checked and approved by the same person', style: t.bodySmall?.copyWith(color: b.warning)),
        ]);
      },
    );
  }
}

/// This statement version as the PDF made with it, or its figures as Excel or CSV.
class _DownloadButton extends StatefulWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  const _DownloadButton({required this.doc});
  @override
  State<_DownloadButton> createState() => _DownloadButtonState();
}

class _DownloadButtonState extends State<_DownloadButton> {
  StatementFormat? _busy;

  Future<void> _get(StatementFormat f) async {
    setState(() => _busy = f);
    final m = ScaffoldMessenger.of(context);
    try {
      if (f == StatementFormat.pdf) {
        final url = await FirebaseStorage.instance.ref(widget.doc['pdfPath'] as String).getDownloadURL();
        await launchUrl(Uri.parse(url));
      } else {
        final r = await functions.httpsCallable('exportLandlordStatement').call({
          'agencyId': widget.doc.reference.parent.parent!.id, 'statementId': widget.doc.id, 'format': f.name,
        });
        final file = statementFile(r.data as Map);
        downloadBytes(file.name, file.bytes, type: file.type);
        m.showSnackBar(SnackBar(content: Text('Saved ${file.name}')));
      }
    } on FirebaseException catch (e) {
      m.showSnackBar(SnackBar(content: Text(e.plain)));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) => StatementDownloadMenu(
        busy: _busy,
        onPick: _get,
        formats: [for (final f in StatementFormat.values) if (f != StatementFormat.pdf || widget.doc.data()['pdfPath'] != null) f],
      );
}

/// Email this statement version to its landlord; shows when it was sent.
class _EmailButton extends StatefulWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  const _EmailButton({required this.doc});
  @override
  State<_EmailButton> createState() => _EmailButtonState();
}

class _EmailButtonState extends State<_EmailButton> {
  bool _busy = false;

  Future<void> _send(bool resend) async {
    setState(() => _busy = true);
    final m = ScaffoldMessenger.of(context);
    try {
      final r = await functions.httpsCallable('emailLandlordStatement').call({
        'agencyId': widget.doc.reference.parent.parent!.id,
        'statementId': widget.doc.id,
        'resend': resend,
      });
      final st = r.data['status'];
      m.showSnackBar(SnackBar(
          content: Text(st == 'sent' ? 'Emailed to ${r.data['to']}' : 'Not sent: ${r.data['error'] ?? st}')));
    } on FirebaseFunctionsException catch (e) {
      m.showSnackBar(SnackBar(content: Text(e.plain)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final ref = widget.doc.reference.parent.parent!.collection('statementEmails').doc(widget.doc.id);
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: ref.snapshots(),
      builder: (context, s) {
        final e = s.data?.data();
        final sent = e?['status'] == 'sent';
        return Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
          if (sent)
            Text('Emailed ${dayInLine(e!['sentAt'] as String)}${e['provider'] == 'mock' ? ' (mock)' : ''}',
                style: t.bodySmall),
          if (e?['status'] == 'failed') Text('Email failed: ${e!['error']}', style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
          TextButton.icon(
            icon: const Icon(Icons.forward_to_inbox_outlined),
            label: Text(sent ? 'Send again' : 'Email to landlord'),
            onPressed: _busy ? null : () => _send(sent),
          ),
        ]);
      },
    );
  }
}

class MessagesScreen extends StatelessWidget {
  final DocumentReference agency;
  const MessagesScreen({super.key, required this.agency});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: agency.collection('messages').orderBy('createdAt', descending: true).limit(300).snapshots(),
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final docs = snap.data!.docs;
        final queued = docs.where((d) => d['status'] == 'queued').length;
        final b = context.brand;
        return ListView(padding: pagePadding(context), children: [
          PageHeader(
            title: 'Messages',
            subtitle: 'SMS and email to tenants: invoices, receipts, new bills, reminders at D-3, D+1 and D+5, notices and messages from the office.'
                '${queued > 0 ? ' $queued queued until an SMS provider is connected.' : ''}',
            actions: [
              FilledButton.icon(
                icon: const Icon(Icons.sms_outlined, size: 18),
                label: const Text('SMS to tenants'),
                onPressed: () => openTenantSms(context, agency),
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.campaign_outlined, size: 18),
                label: const Text('Notice to a building'),
                onPressed: () => showDialog(context: context, builder: (_) => _NoticeDialog(agency: agency)),
              ),
            ],
          ),
          if (docs.isEmpty) const Panel(child: EmptyState(icon: Icons.sms_outlined, line: 'No messages yet.')),
          if (docs.isNotEmpty)
            Panel(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: PagedColumn(
                id: 'messages',
                items: docs,
                noun: 'messages',
                separator: const Divider(height: 1),
                itemBuilder: (context, d, i) =>
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      CircleAvatar(
                        radius: 18,
                        backgroundColor: b.primarySoft,
                        child: Icon(d.data()['channel'] == 'email' ? Icons.mail_outline : switch (d['kind']) {
                          'invoice' => Icons.request_quote_outlined,
                          'direct' => Icons.sms_outlined,
                          'receipt' => Icons.receipt_long_outlined,
                          'bill' => Icons.request_quote_outlined,
                          'notice' => Icons.campaign_outlined,
                          _ => Icons.notifications_active_outlined,
                        }, size: 18, color: Theme.of(context).colorScheme.primary),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                            Text('${d['unitId']}', style: t.titleSmall),
                            Text(switch (d['kind']) {
                              'due_soon' => 'Due in 3 days',
                              'overdue_1' => '1 day overdue',
                              'overdue_5' => '5 days overdue',
                              'receipt' => 'Receipt',
                              'bill' => 'New bill',
                              'notice' => 'Building notice',
                              'invoice' => d.data()['channel'] == 'email' ? 'Invoice email' : 'Invoice SMS',
                              'direct' => 'From the office',
                              'tenancy_terms' => 'Rent or lease change',
                              _ => '${d['kind']}',
                            }, style: t.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
                            if (d.data()['channel'] == 'email') Text('to ${d['to']}', style: t.bodySmall),
                            if (d.data()['provider'] == 'mock') Text('(mock)', style: t.bodySmall),
                            StatusPill(
                                label: '${d['status']}',
                                color: switch (d['status']) { 'sent' || 'delivered' => b.success, 'failed' => b.danger, _ => b.textMuted }),
                          ]),
                          const SizedBox(height: 4),
                          if (d.data()['subject'] != null) Text('${d['subject']}', style: t.titleSmall),
                          Text(d['text'], style: t.bodyMedium, maxLines: d.data()['channel'] == 'email' ? 4 : null, overflow: TextOverflow.fade),
                          if (d.data()['attachment'] != null && d.data()['pdfPath'] != null)
                            TextButton.icon(
                              style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                              icon: const Icon(Icons.attach_file, size: 16),
                              label: Text('${d['attachment']}'),
                              onPressed: () async {
                                final url = await FirebaseStorage.instance.ref(d['pdfPath']).getDownloadURL();
                                await launchUrl(Uri.parse(url));
                              },
                            ),
                          if (d.data()['error'] != null && d['status'] == 'failed')
                            Text('${d['error']}', style: t.bodySmall?.copyWith(color: b.danger)),
                        ]),
                      ),
                    ]),
                  ),
              ),
            ),
        ]);
      },
    );
  }
}


class _NoticeDialog extends StatefulWidget {
  final DocumentReference agency;
  const _NoticeDialog({required this.agency});
  @override
  State<_NoticeDialog> createState() => _NoticeDialogState();
}

class _NoticeDialogState extends State<_NoticeDialog> {
  String? _property;
  final _text = TextEditingController();
  bool _busy = false;
  String? _msg;

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _msg = null;
    });
    try {
      final r = await functions.httpsCallable('sendNotice').call({
        'agencyId': widget.agency.id,
        'propertyId': _property,
        'text': _text.text,
      });
      final d = r.data as Map;
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Notice sent to ${d['sent']} of ${d['queued']} tenants'
              '${d['noPhone'] > 0 ? '; ${d['noPhone']} have no phone number' : ''}.')));
    } on FirebaseFunctionsException catch (e) {
      setState(() => _msg = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return AppDialog(
      title: const Text('Notice to a building'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: widget.agency.collection('properties').orderBy('name').snapshots(),
            builder: (context, s) => DropdownButtonFormField<String>(
              initialValue: _property,
              decoration: const InputDecoration(labelText: 'Building'),
              items: [
                for (final d in s.data?.docs ?? <QueryDocumentSnapshot<Map<String, dynamic>>>[])
                  if (d.data()['archived'] != true) DropdownMenuItem(value: d.id, child: Text(d['name'] ?? d.id))
              ],
              onChanged: (v) => setState(() => _property = v),
            ),
          ),
          TextField(
            controller: _text,
            maxLines: 4,
            maxLength: 300,
            decoration: const InputDecoration(labelText: 'Message', hintText: 'e.g. Water off on Tuesday 9am to 1pm for tank cleaning.'),
          ),
          Text('Goes by SMS to every current tenant in the building, with the building name in front.', style: t.bodySmall),
          if (_msg != null) Text(_msg!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy || _property == null ? null : _send, child: const Text('Send')),
      ],
    );
  }
}
