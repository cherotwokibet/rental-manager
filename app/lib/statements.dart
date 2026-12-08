import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'models.dart';

FirebaseFunctions get functions => FirebaseFunctions.instanceFor(region: 'africa-south1');

String lastMonth() {
  final n = DateTime.now();
  final d = DateTime(n.year, n.month - 1, 1);
  return '${d.year}-${d.month.toString().padLeft(2, '0')}';
}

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
      setState(() => _msg = 'Generated ${r.data['id']}${w.isEmpty ? '' : '. ${w.join('. ')}'}');
    } on FirebaseFunctionsException catch (e) {
      setState(() => _msg = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return ListView(padding: const EdgeInsets.all(24), children: [
      Text('Landlord statements', style: t.headlineSmall),
      Text('Monthly: rent collected, commission, tax withheld, expenses, net due. Generated automatically on the 3rd.',
          style: t.bodySmall),
      const SizedBox(height: 16),
      StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: widget.agency.collection('landlords').snapshots(),
        builder: (context, snap) {
          final docs = snap.data?.docs ?? [];
          return Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            DropdownButton<String>(
              value: _landlord,
              hint: const Text('Landlord'),
              items: [for (final d in docs) DropdownMenuItem(value: d.id, child: Text(d['name']))],
              onChanged: (v) => setState(() => _landlord = v),
            ),
            SizedBox(
              width: 120,
              child: TextFormField(
                initialValue: _period,
                decoration: const InputDecoration(labelText: 'Month (YYYY-MM)', isDense: true),
                onChanged: (v) => _period = v.trim(),
              ),
            ),
            FilledButton.icon(
              onPressed: _busy || _landlord == null ? null : _generate,
              icon: const Icon(Icons.description_outlined),
              label: const Text('Generate statement'),
            ),
            if (_msg != null) Text(_msg!, style: t.bodySmall),
          ]);
        },
      ),
      const SizedBox(height: 20),
      StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: widget.agency.collection('landlordStatements').orderBy('generatedAt', descending: true).snapshots(),
        builder: (context, snap) {
          if (snap.hasError) return Text('${snap.error}');
          if (!snap.hasData) return const LinearProgressIndicator();
          if (snap.data!.docs.isEmpty) return const Text('No statements yet.');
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
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text('${d['landlordName']} · ${d['period']}', style: t.titleMedium),
            const SizedBox(width: 8),
            Text('version ${d['version']}', style: t.bodySmall),
            const Spacer(),
            if (d['pdfPath'] != null)
              TextButton.icon(
                icon: const Icon(Icons.picture_as_pdf_outlined),
                label: const Text('Open PDF'),
                onPressed: () async {
                  final url = await FirebaseStorage.instance.ref(d['pdfPath']).getDownloadURL();
                  await launchUrl(Uri.parse(url));
                },
              ),
          ]),
          const SizedBox(height: 8),
          Wrap(runSpacing: 8, children: [
            kv('Rent billed', kes(c('rentBilledCents'))),
            kv('Rent collected', kes(c('rentCollectedCents'))),
            kv('Water collected', kes(c('waterCollectedCents'))),
            if ((tot['depositsReceivedCents'] ?? 0) != 0) kv('Deposits received (held)', kes(c('depositsReceivedCents'))),
            kv('Commission', kes(c('commissionCents'))),
            if ((tot['commissionVatCents'] ?? 0) != 0) kv('VAT on commission', kes(c('commissionVatCents'))),
            kv('Tax withheld', kes(c('taxWithheldCents'))),
            kv('Expenses', kes(c('expensesCents'))),
            kv('Net due to landlord', kes(c('netPayoutCents')), strong: true),
          ]),
          for (final w in warnings)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Note: $w', style: t.bodySmall?.copyWith(color: const Color(0xFFB45309))),
            ),
        ]),
      ),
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
        return ListView(padding: const EdgeInsets.all(24), children: [
          Row(children: [
            Expanded(child: Text('Messages (${docs.length})', style: t.headlineSmall)),
            FilledButton.icon(
              icon: const Icon(Icons.campaign_outlined, size: 18),
              label: const Text('Notice to a building'),
              onPressed: () => showDialog(context: context, builder: (_) => _NoticeDialog(agency: agency)),
            ),
          ]),
          Text(
              'SMS to tenants: a receipt for every payment, each new bill, reminders at D-3, D+1 and D+5 when they owe rent, '
              'and building notices. ${queued > 0 ? '$queued queued: they send once an SMS provider is connected.' : ''}',
              style: t.bodySmall),
          const SizedBox(height: 12),
          for (final d in docs)
            Card(
              margin: const EdgeInsets.only(bottom: 6),
              child: ListTile(
                leading: const Icon(Icons.sms_outlined),
                title: Text('${d['unitId']} · ${switch (d['kind']) {
                  'due_soon' => 'Due in 3 days',
                  'overdue_1' => '1 day overdue',
                  'overdue_5' => '5 days overdue',
                  'receipt' => 'Receipt',
                  'bill' => 'New bill',
                  'notice' => 'Building notice',
                  _ => d['kind'],
                }}'),
                subtitle: Text(d['text']),
                trailing: Chip(label: Text(d['status'])),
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
      setState(() => _msg = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return AlertDialog(
      title: const Text('Notice to a building'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: widget.agency.collection('properties').orderBy('name').snapshots(),
            builder: (context, s) => DropdownButtonFormField<String>(
              initialValue: _property,
              decoration: const InputDecoration(labelText: 'Building'),
              items: [for (final d in s.data?.docs ?? []) DropdownMenuItem(value: d.id, child: Text(d['name'] ?? d.id))],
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
