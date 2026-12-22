// Monthly tenant invoices (each landlord's own invoice day; PDF by SMS and
// email), SMS to tenants the office picks, and a tenant's contact details.
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'models.dart';
import 'statements.dart' show functions;
import 'payment_terms.dart' show Terms;
import 'ui/pager.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'ui/live.dart';
import 'tenant_identity.dart';

String _ordinal(int n) {
  if (n % 100 >= 11 && n % 100 <= 13) return '${n}th';
  return '$n${switch (n % 10) { 1 => 'st', 2 => 'nd', 3 => 'rd', _ => 'th' }}';
}

/// Same rule as functions/src/domain/tenantInvoice.ts describeInvoiceDay.
String describeInvoiceDay(int? day, int dueDay) {
  final d = day ?? 1;
  return 'Sent on the ${_ordinal(d)} for ${d <= dueDay ? 'that' : 'the next'} month\'s rent, due on the ${_ordinal(dueDay)}';
}

String _period(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}';
const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
String monthLabel(String p) => '${_months[int.parse(p.substring(5, 7)) - 1]} ${p.substring(0, 4)}';

Future<void> _openPdf(String path) async {
  final url = await FirebaseStorage.instance.ref(path).getDownloadURL();
  await launchUrl(Uri.parse(url));
}

class InvoicesScreen extends StatefulWidget {
  final DocumentReference agency;
  final bool isAdmin;
  const InvoicesScreen({super.key, required this.agency, this.isAdmin = false});
  @override
  State<InvoicesScreen> createState() => _InvoicesScreenState();
}

class _InvoicesScreenState extends State<InvoicesScreen> {
  late String _month = _period(DateTime.now());
  String _filter = 'all';
  // Streams kept in state: a new stream on every build would resubscribe the whole page.
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _agencyDoc =
      (widget.agency as DocumentReference<Map<String, dynamic>>).liveSnapshots();
  final _sends = <String, Stream<QuerySnapshot<Map<String, dynamic>>>>{};
  Stream<QuerySnapshot<Map<String, dynamic>>> _sendsFor(String m) =>
      _sends.putIfAbsent(m, () => widget.agency.collection('invoiceSends').where('period', isEqualTo: m).liveSnapshots());

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final months = [for (final k in [-1, 0, 1]) _period(DateTime(now.year, now.month + k, 1))];
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: _agencyDoc,
      builder: (context, a) {
        final dueDay = ((a.data?.data()?['settings'] as Map?)?['dueDay'] as num?)?.toInt() ?? 5;
        return ListView(padding: pagePadding(context), children: [
          PageHeader(
            title: 'Tenant invoices',
            subtitle: 'Each landlord\'s tenants get their monthly invoice on that landlord\'s invoice day: '
                'a PDF by email (when the tenant has an email address) and an SMS with the total due and how to pay.',
            actions: [
              FilledButton.icon(
                icon: const Icon(Icons.sms_outlined, size: 18),
                label: const Text('SMS to tenants'),
                onPressed: () => openTenantSms(context, widget.agency),
              ),
            ],
          ),
          _InvoiceDays(agency: widget.agency, agencyData: a.data?.data(), dueDay: dueDay, isAdmin: widget.isAdmin, month: _month),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(
              child: ChipRow<String>(
                options: {for (final m in months) m: monthLabel(m)},
                selected: months.contains(_month) ? _month : months[1],
                onSelected: (m) => setState(() => _month = m),
              ),
            ),
          ]),
          const SizedBox(height: 10),
          StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _sendsFor(_month),
            builder: (context, snap) {
              if (snap.hasError) return Text('${snap.error}');
              if (!snap.hasData) return const Center(child: CircularProgressIndicator());
              final all = snap.data!.docs..sort((x, y) => '${x['unitId']}'.compareTo('${y['unitId']}'));
              final emailed = all.where((d) => (d['email'] as Map?)?['status'] == 'sent').length;
              final texted = all.where((d) => (d['sms'] as Map?)?['status'] == 'sent').length;
              final noEmail = all.where((d) => (d['email'] as Map?)?['status'] == 'no_email').length;
              final problems = all.where((d) {
                final s = (d['sms'] as Map?)?['status'], e = (d['email'] as Map?)?['status'];
                return s == 'failed' || s == 'no_phone' || s == 'queued' || e == 'failed';
              }).length;
              final total = all.fold<int>(0, (s, d) => s + math.max(0, (d['totalDueCents'] as num?)?.toInt() ?? 0));
              final docs = switch (_filter) {
                'no_email' => all.where((d) => (d['email'] as Map?)?['status'] == 'no_email').toList(),
                'problems' => all.where((d) {
                    final s = (d['sms'] as Map?)?['status'], e = (d['email'] as Map?)?['status'];
                    return s == 'failed' || s == 'no_phone' || s == 'queued' || e == 'failed';
                  }).toList(),
                _ => all,
              };
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                StatGrid(children: [
                  StatCard(icon: Icons.request_quote_outlined, label: 'Invoices sent', value: '${all.length}', caption: monthLabel(_month)),
                  StatCard(icon: Icons.payments_outlined, label: 'Total due on them', value: kes(total), caption: 'incl. unpaid from before'),
                  StatCard(icon: Icons.sms_outlined, label: 'By SMS', value: '$texted', caption: 'of ${all.length}', tone: texted < all.length ? StatTone.attention : StatTone.good),
                  StatCard(icon: Icons.mark_email_read_outlined, label: 'By email with PDF', value: '$emailed', caption: '$noEmail tenants have no email', tone: StatTone.normal),
                ]),
                const SizedBox(height: 12),
                ChipRow<String>(
                  options: {'all': 'All', 'no_email': 'No email ($noEmail)', 'problems': 'Not delivered ($problems)'},
                  selected: _filter,
                  onSelected: (f) => setState(() => _filter = f),
                ),
                const SizedBox(height: 10),
                Panel(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: docs.isEmpty
                      ? EmptyState(
                          icon: Icons.request_quote_outlined,
                          line: all.isEmpty ? 'No invoices sent for ${monthLabel(_month)} yet.' : 'Nothing here.')
                      : PagedColumn(
                          id: 'invoices',
                          items: docs,
                          noun: 'invoices', signature: (_month, _filter),
                          separator: const Divider(height: 1),
                          itemBuilder: (context, d, i) =>
                            _InvoiceRow(doc: d, agency: widget.agency),
                        ),
                ),
              ]);
            },
          ),
        ]);
      },
    );
  }
}

class _InvoiceDays extends StatelessWidget {
  final DocumentReference agency;
  final Map<String, dynamic>? agencyData;
  final int dueDay;
  final bool isAdmin;
  final String month;
  const _InvoiceDays({required this.agency, this.agencyData, required this.dueDay, required this.isAdmin, required this.month});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Panel(
      title: 'Invoice day for each landlord',
      subtitle: 'Agreed with the landlord. An invoice day after the last day to pay bills the next month in advance. '
          'Last day to pay and late fees are set on Landlords.',
      child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: agency.collection('landlords').orderBy('name').snapshots(),
        builder: (context, s) {
          final docs = s.data?.docs ?? [];
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final (i, l) in docs.indexed) ...[
              if (i > 0) const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Builder(builder: (context) {
                  final name = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${l['name']}', style: t.titleSmall),
                    Text(describeInvoiceDay((l.data()['invoiceDay'] as num?)?.toInt(), dueDay), style: t.bodySmall),
                  ]);
                  if (!isAdmin) return Align(alignment: Alignment.centerLeft, child: name);
                  final buttons = Wrap(spacing: 6, runSpacing: 6, children: [
                    OutlinedButton.icon(
                      icon: const Icon(Icons.event_outlined, size: 18),
                      label: Text('Day ${(l.data()['invoiceDay'] as num?)?.toInt() ?? 1}'),
                      onPressed: () => showDialog(context: context, builder: (_) => InvoiceDayDialog(landlord: l, dueDay: Terms.of(agencyData, l.data()).dueDay)),
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.send_outlined, size: 18),
                      label: const Text('Send now'),
                      onPressed: () => showDialog(context: context, builder: (_) => _SendNowDialog(agency: agency, landlord: l, month: month)),
                    ),
                  ]);
                  if (isPhone(context)) {
                    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [name, const SizedBox(height: 6), buttons]);
                  }
                  return Row(children: [Expanded(child: name), buttons]);
                }),
              ),
            ],
          ]);
        },
      ),
    );
  }
}

class _InvoiceRow extends StatelessWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  final DocumentReference agency;
  const _InvoiceRow({required this.doc, required this.agency});

  Future<void> _resend(BuildContext context, List<String> channels) async {
    final m = ScaffoldMessenger.of(context);
    try {
      final r = await functions.httpsCallable('resendInvoice').call({'agencyId': agency.id, 'invoiceId': doc.id, 'channels': channels});
      final d = r.data as Map;
      m.showSnackBar(SnackBar(
          content: Text('${doc['unitId']}: '
              '${[if (channels.contains('sms')) 'SMS ${d['sms']?['status']}', if (channels.contains('email')) 'email ${_label(d['email']?['status'])}'].join(', ')}')));
    } on FirebaseFunctionsException catch (e) {
      m.showSnackBar(SnackBar(content: Text(e.message ?? e.code)));
    }
  }

  static String _label(Object? s) => switch (s) {
        'sent' => 'sent',
        'no_email' => 'no email address',
        'no_phone' => 'no phone',
        'queued' => 'waiting for SMS provider',
        'failed' => 'failed',
        _ => '—',
      };

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final d = doc.data();
    final sms = (d['sms'] as Map?) ?? {};
    final email = (d['email'] as Map?) ?? {};
    final due = (d['totalDueCents'] as num?)?.toInt() ?? 0;
    Color c(Object? s) => switch (s) { 'sent' => b.success, 'failed' || 'no_phone' => b.danger, 'no_email' => b.textMuted, _ => b.warning };
    final phone = isPhone(context);
    final pills = Wrap(spacing: 6, runSpacing: 4, children: [
      StatusPill(label: 'SMS ${_label(sms['status'])}', color: c(sms['status']), icon: Icons.sms_outlined),
      StatusPill(label: email['status'] == 'no_email' ? 'No email address' : 'Email ${_label(email['status'])}', color: c(email['status']), icon: Icons.mail_outline),
    ]);
    final actions = Row(mainAxisSize: MainAxisSize.min, children: [
      if (d['pdfPath'] != null)
        IconButton(tooltip: 'Open PDF', icon: const Icon(Icons.picture_as_pdf_outlined), onPressed: () => _openPdf(d['pdfPath'])),
      PopupMenuButton<String>(
        tooltip: 'Send again',
        icon: const Icon(Icons.more_vert),
        onSelected: (v) {
          if (v == 'contact') {
            showDialog(context: context, builder: (_) => TenantContactDialog(agency: agency, leaseId: d['leaseId'], unitId: d['unitId']));
          } else {
            _resend(context, v == 'both' ? ['sms', 'email'] : [v]);
          }
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'sms', child: Text('Send SMS again')),
          PopupMenuItem(value: 'email', child: Text('Send email again')),
          PopupMenuItem(value: 'both', child: Text('Send both again')),
          PopupMenuItem(value: 'contact', child: Text('Phone and email…')),
        ],
      ),
    ]);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CodeBadge('${d['unitId']}', width: 76),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('${d['tenantName']}', style: t.titleSmall),
              Text(due > 0 ? '${kes(due)} due' : 'Nothing to pay (credit)', style: t.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
            ]),
            Text(
                'This month ${kes((d['invoiceCents'] as num?)?.toInt() ?? 0)}'
                '${(d['sendCount'] as num? ?? 1) > 1 ? ' · sent ${d['sendCount']} times' : ''}',
                style: t.bodySmall),
            if (email['to'] != null) Text('${email['to']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
            const SizedBox(height: 6),
            pills,
            if (email['error'] != null && email['status'] == 'failed')
              Text('${email['error']}', style: t.bodySmall?.copyWith(color: b.danger)),
          ]),
        ),
        if (!phone) const SizedBox(width: 8),
        actions,
      ]),
    );
  }
}

class InvoiceDayDialog extends StatefulWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> landlord;
  final int dueDay;
  const InvoiceDayDialog({super.key, required this.landlord, required this.dueDay});
  @override
  State<InvoiceDayDialog> createState() => _InvoiceDayDialogState();
}

class _InvoiceDayDialogState extends State<InvoiceDayDialog> {
  late int _day = (widget.landlord.data()['invoiceDay'] as num?)?.toInt() ?? 1;
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await functions.httpsCallable('setLandlordInvoiceDay').call({
        'agencyId': widget.landlord.reference.parent.parent!.id,
        'landlordId': widget.landlord.id,
        'invoiceDay': _day,
      });
      if (mounted) Navigator.pop(context);
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return AppDialog(
      title: Text('Invoice day: ${widget.landlord['name']}'),
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          DropdownButtonFormField<int>(
            initialValue: _day,
            decoration: const InputDecoration(labelText: 'Day of the month', prefixIcon: Icon(Icons.event_outlined, size: 20)),
            items: [for (var d = 1; d <= 28; d++) DropdownMenuItem(value: d, child: Text(_ordinal(d)))],
            onChanged: (v) => setState(() => _day = v ?? _day),
          ),
          const SizedBox(height: 10),
          Text(describeInvoiceDay(_day, widget.dueDay), style: t.bodyMedium),
          const SizedBox(height: 6),
          Text('Invoices go out at 6am that day. Up to the 28th, so every month has the day. '
              'An invoice already sent for a month is never sent twice.', style: t.bodySmall),
          if (_error != null) Text(_error!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
      ],
    );
  }
}

class _SendNowDialog extends StatefulWidget {
  final DocumentReference agency;
  final QueryDocumentSnapshot<Map<String, dynamic>> landlord;
  final String month;
  const _SendNowDialog({required this.agency, required this.landlord, required this.month});
  @override
  State<_SendNowDialog> createState() => _SendNowDialogState();
}

class _SendNowDialogState extends State<_SendNowDialog> {
  late String _month = widget.month;
  bool _busy = false;
  String? _msg;

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _msg = null;
    });
    try {
      final r = await functions.httpsCallable('issueInvoicesNow',
          options: HttpsCallableOptions(timeout: const Duration(minutes: 5))).call({
        'agencyId': widget.agency.id,
        'landlordId': widget.landlord.id,
        'period': _month,
      });
      final d = r.data as Map;
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(d['sent'] == 0
              ? 'Every ${monthLabel(_month)} invoice for ${widget.landlord['name']} was already sent.'
              : 'Sent ${d['sent']} invoices for ${monthLabel(_month)} (${d['issued']} new).')));
    } on FirebaseFunctionsException catch (e) {
      setState(() => _msg = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final now = DateTime.now();
    final months = [for (final k in [-1, 0, 1]) _period(DateTime(now.year, now.month + k, 1))];
    return AppDialog(
      title: Text('Send ${widget.landlord['name']}\'s invoices now'),
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          DropdownButtonFormField<String>(
            initialValue: months.contains(_month) ? _month : months[1],
            decoration: const InputDecoration(labelText: 'Month'),
            items: [for (final m in months) DropdownMenuItem(value: m, child: Text(monthLabel(m)))],
            onChanged: (v) => setState(() => _month = v ?? _month),
          ),
          const SizedBox(height: 10),
          Text('Use this when a landlord joins mid-month or the invoice day was missed. '
              'Bills the month for every current tenant and sends each invoice by SMS and email. '
              'Tenants who already have this month\'s invoice are skipped.', style: t.bodySmall),
          if (_msg != null) Text(_msg!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _send, child: Text(_busy ? 'Sending…' : 'Send invoices')),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// SMS to tenants the office picks
// ---------------------------------------------------------------------------
Future<void> openTenantSms(BuildContext context, DocumentReference agency, {List<String> leaseIds = const []}) {
  return showDialog(
    context: context,
    builder: (_) => Dialog.fullscreen(child: TenantSmsScreen(agency: agency, preselected: leaseIds)),
  );
}

class TenantSmsScreen extends StatefulWidget {
  final DocumentReference agency;
  final List<String> preselected;
  const TenantSmsScreen({super.key, required this.agency, this.preselected = const []});
  @override
  State<TenantSmsScreen> createState() => _TenantSmsScreenState();
}

class _TenantSmsScreenState extends State<TenantSmsScreen> {
  late final Set<String> _picked = {...widget.preselected};
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _units =
      widget.agency.collection('units').where('status', whereIn: ['occupied', 'notice']).liveSnapshots();
  String? _building;
  String _who = 'all';
  String _search = '';
  final _text = TextEditingController();
  bool _busy = false;
  String? _error;

  int get _parts => _text.text.length <= 160 ? 1 : (_text.text.length / 153).ceil();

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await functions.httpsCallable('sendSmsToTenants',
          options: HttpsCallableOptions(timeout: const Duration(minutes: 5))).call({
        'agencyId': widget.agency.id,
        'leaseIds': _picked.toList(),
        'text': _text.text,
      });
      final d = r.data as Map;
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('SMS sent to ${d['sent']} of ${d['queued']} tenants'
              '${d['noPhone'] > 0 ? '; ${d['noPhone']} have no phone number' : ''}'
              '${d['queued'] > d['sent'] ? '; the rest wait for the SMS provider' : ''}.')));
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _insert(String token) {
    final s = _text.selection;
    final at = s.isValid ? s.start : _text.text.length;
    final end = s.isValid ? s.end : _text.text.length;
    _text.value = TextEditingValue(
        text: _text.text.replaceRange(at, end, token), selection: TextSelection.collapsed(offset: at + token.length));
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    return Scaffold(
      appBar: AppBar(
        title: const Text('SMS to tenants'),
        leading: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
      ),
      body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _units,
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text('${snap.error}'));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final units = snap.data!.docs.map(Unit.fromDoc).where((u) => u.leaseId != null).toList()
            ..sort((x, y) => x.code.compareTo(y.code));
          final buildings = <String, String>{for (final u in units) u.propertyId: u.propertyName};
          final q = _search.trim().toLowerCase();
          final shown = units.where((u) {
            if (_building != null && u.propertyId != _building) return false;
            if (_who == 'owing' && u.balance.totalCents <= 0) return false;
            if (_who == 'notice' && u.status != 'notice') return false;
            if (q.isNotEmpty && !'${u.code} ${u.tenantName ?? ''}'.toLowerCase().contains(q)) return false;
            return true;
          }).toList();
          final allShownPicked = shown.isNotEmpty && shown.every((u) => _picked.contains(u.leaseId));
          final example = units.where((u) => _picked.contains(u.leaseId)).firstOrNull;

          final list = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
              SizedBox(
                width: 240,
                child: DropdownButtonFormField<String?>(
                  initialValue: _building,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Building', prefixIcon: Icon(Icons.apartment_outlined, size: 20)),
                  items: [
                    const DropdownMenuItem(value: null, child: Text('All buildings')),
                    for (final e in (buildings.entries.toList()..sort((x, y) => x.value.compareTo(y.value))))
                      DropdownMenuItem(value: e.key, child: Text(e.value.isEmpty ? e.key : e.value)),
                  ],
                  onChanged: (v) => setState(() => _building = v),
                ),
              ),
              SizedBox(
                width: 220,
                child: TextField(
                  decoration: const InputDecoration(labelText: 'Search unit or name', prefixIcon: Icon(Icons.search, size: 20)),
                  onChanged: (v) => setState(() => _search = v),
                ),
              ),
            ]),
            const SizedBox(height: 10),
            ChipRow<String>(
              options: const {'all': 'All tenants', 'owing': 'Owing', 'notice': 'Notice given'},
              selected: _who,
              onSelected: (v) => setState(() => _who = v),
            ),
            const SizedBox(height: 6),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: allShownPicked,
              title: Text('Select all ${shown.length} shown', style: t.titleSmall),
              subtitle: Text('${_picked.length} selected', style: t.bodySmall),
              onChanged: (v) => setState(() {
                for (final u in shown) {
                  v == true ? _picked.add(u.leaseId!) : _picked.remove(u.leaseId);
                }
              }),
            ),
            const Divider(height: 1),
            for (final u in shown)
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _picked.contains(u.leaseId),
                onChanged: (v) => setState(() => v == true ? _picked.add(u.leaseId!) : _picked.remove(u.leaseId)),
                title: Row(children: [
                  CodeBadge(u.code, width: 70),
                  const SizedBox(width: 10),
                  Expanded(child: Text(u.tenantName ?? '—', overflow: TextOverflow.ellipsis, style: t.bodyMedium)),
                ]),
                secondary: Text(u.balance.totalCents > 0 ? kes(u.balance.totalCents) : (u.balance.totalCents < 0 ? 'credit' : 'paid'),
                    style: t.bodySmall?.copyWith(color: u.balance.totalCents > 0 ? b.danger : b.textMuted, fontWeight: FontWeight.w600)),
              ),
          ]);

          final compose = Panel(
            title: 'Message',
            subtitle: 'Placeholders are filled in for each tenant.',
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final (tok, label) in [('{name}', 'First name'), ('{unit}', 'Unit'), ('{balance}', 'Balance'), ('{paybill}', 'Paybill'), ('{account}', 'Account to pay')])
                  ActionChip(label: Text(label), avatar: const Icon(Icons.add, size: 16), onPressed: () => _insert(tok)),
              ]),
              TextField(
                controller: _text,
                maxLines: 5,
                maxLength: 459,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                    hintText: 'e.g. Hello {name}, the water tank will be cleaned on Saturday. Please store water on Friday.'),
              ),
              Text('${_text.text.length} characters · $_parts SMS each · ${_picked.length} tenants', style: t.bodySmall),
              if (example != null && _text.text.trim().isNotEmpty) ...[
                const SizedBox(height: 10),
                Text('Preview for ${example.code}', style: t.labelSmall),
                const SizedBox(height: 4),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusMd)),
                  child: Text(
                      _text.text
                          .replaceAll('{name}', _first(example.tenantName))
                          .replaceAll('{unit}', example.code)
                          .replaceAll('{balance}', kes(example.balance.totalCents < 0 ? 0 : example.balance.totalCents))
                          .replaceAll('{paybill}', '(their paybill)')
                          .replaceAll('{account}', example.code),
                      style: t.bodyMedium),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
              ],
              const SizedBox(height: 12),
              FilledButton.icon(
                icon: const Icon(Icons.send, size: 18),
                label: Text(_busy ? 'Sending…' : 'Send to ${_picked.length} tenant${_picked.length == 1 ? '' : 's'}'),
                onPressed: _busy || _picked.isEmpty || _text.text.trim().length < 3 ? null : _send,
              ),
            ]),
          );

          if (wide) {
            return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(flex: 3, child: ListView(padding: const EdgeInsets.all(20), children: [list])),
              Expanded(flex: 2, child: ListView(padding: const EdgeInsets.all(20), children: [compose])),
            ]);
          }
          return ListView(padding: const EdgeInsets.all(16), children: [compose, const SizedBox(height: 16), list]);
        },
      ),
    );
  }
}

String _first(String? full) {
  final f = (full ?? '').split(RegExp(r'[/(,&]')).first.trim().split(RegExp(r'\s+')).first;
  return f.isEmpty ? 'Tenant' : f[0].toUpperCase() + f.substring(1).toLowerCase();
}

// ---------------------------------------------------------------------------
// A tenant's phone and email
// ---------------------------------------------------------------------------
class TenantContactDialog extends StatefulWidget {
  final DocumentReference agency;
  final String leaseId, unitId;
  const TenantContactDialog({super.key, required this.agency, required this.leaseId, required this.unitId});
  @override
  State<TenantContactDialog> createState() => _TenantContactDialogState();
}

class _TenantContactDialogState extends State<TenantContactDialog> {
  final _phone = TextEditingController();
  final _email = TextEditingController();
  bool _loaded = false, _busy = false;
  String? _error, _name;
  ClashInfo? _clash;
  /// Units this person rents now (one record for all of them).
  List<String> _units = const [];

  @override
  void initState() {
    super.initState();
    _load();
    // Changing the details that clashed turns Save back on.
    for (final c in [_phone, _email]) {
      c.addListener(_detailsChanged);
    }
  }

  String _typed() => '${_phone.text.trim()}|${_email.text.trim().toLowerCase()}';
  String? _clashedWith;
  void _detailsChanged() {
    if (_clash != null && _typed() != _clashedWith) setState(() => _clash = null);
  }

  Future<void> _load() async {
    try {
      final lease = await widget.agency.collection('leases').doc(widget.leaseId).get();
      final t = await widget.agency.collection('tenants').doc(lease.get('tenantId')).get();
      final d = t.data() ?? {};
      final p = ((d['phones'] as List?) ?? []).cast<String>();
      _phone.text = p.isEmpty ? '' : (p.first.startsWith('254') ? '0${p.first.substring(3)}' : p.first);
      _email.text = d['email'] ?? '';
      _name = d['name'];
      final mine = await widget.agency.collection('leases').where('tenantId', isEqualTo: lease.get('tenantId')).get();
      _units = mine.docs.where((l) => l.data()['status'] == 'active').map((l) => l.data()['unitId'] as String).toList()..sort();
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _loaded = true);
  }

  Future<void> _save({bool takeFromFormer = false}) async {
    setState(() {
      _busy = true;
      _error = null;
      _clash = null;
    });
    try {
      await functions.httpsCallable('updateTenantContact').call({
        'agencyId': widget.agency.id,
        'leaseId': widget.leaseId,
        'phone': _phone.text,
        'email': _email.text,
        if (takeFromFormer) 'takeFromFormer': true,
      });
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_units.length > 1
              ? 'Contact details saved for ${_units.join(', ')}.'
              : 'Contact details saved for ${widget.unitId}.')));
    } on FirebaseFunctionsException catch (e) {
      final clash = ClashInfo.from(e);
      _clashedWith = _typed();
      setState(() => clash != null ? _clash = clash : _error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// "Yes, same person": this tenancy joins the other record; their details are kept.
  Future<void> _join(Clash c) async {
    setState(() => _busy = true);
    try {
      await functions.httpsCallable('joinTenants').call({'agencyId': widget.agency.id, 'leaseId': widget.leaseId, 'intoTenantId': c.tenantId});
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('${widget.unitId} is now on ${c.name}\'s record, with ${{...c.units, ...c.formerUnits}.join(', ')}. '
              'Open Contact again to change their phone or email.')));
    } on FirebaseFunctionsException catch (e) {
      final clash = ClashInfo.from(e);
      setState(() => clash != null ? _clash = clash : _error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return AppDialog(
      title: Text('Contact: ${_name ?? widget.unitId}'),
      content: SizedBox(
        width: 400,
        child: !_loaded
            ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
            : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                TextField(
                  controller: _phone,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: 'Phone (for SMS)', prefixIcon: Icon(Icons.phone_outlined, size: 20)),
                ),
                TextField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                      labelText: 'Email (optional)', hintText: 'for invoice PDFs', prefixIcon: Icon(Icons.mail_outline, size: 20)),
                ),
                const SizedBox(height: 8),
                Text('Monthly invoices go by SMS to the phone and, with the PDF, to the email. The tenant can sign in to the tenant app with either: with the email, they tap "Set your password" the first time.', style: t.bodySmall),
                const SizedBox(height: 4),
                Text(
                    _units.length > 1
                        ? 'One person, one record: these details are for all ${_units.length} units they rent (${_units.join(', ')}).'
                        : 'The phone and email must be this tenant\'s own: another tenant cannot have them too.',
                    key: const Key('contact-units-note'),
                    style: t.bodySmall?.copyWith(fontWeight: _units.length > 1 ? FontWeight.w600 : null)),
                if (_clash != null)
                  ClashPanel(
                    info: _clash!,
                    busy: _busy,
                    onSamePerson: _join,
                    onDifferentPerson: () => _save(takeFromFormer: true),
                  ),
                if (_error != null) Text(_error!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
              ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        // Off while the details are another tenant's: nothing could be saved.
        FilledButton(
            key: const Key('contact-save'),
            onPressed: _busy || !_loaded || _clash != null ? null : () => _save(),
            child: const Text('Save')),
      ],
    );
  }
}
