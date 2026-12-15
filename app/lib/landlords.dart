import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import 'models.dart';
import 'ui/date_picker.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'statements.dart' show functions;
import 'vacancies.dart' show PenaltyRuleCard;
import 'invoices.dart' show InvoiceDayDialog, describeInvoiceDay;
import 'payment_terms.dart';

const _amber = Color(0xFFB45309);

String thisMonth() {
  final n = DateTime.now();
  return '${n.year}-${n.month.toString().padLeft(2, '0')}';
}

/// "10% of rent collected + KES 2,000 a month + 16% VAT"
String describeCommission(Map<String, dynamic>? c, {num? legacyBps}) {
  final bps = (c?['rateBps'] ?? legacyBps) as num?;
  if (bps == null) return 'Not set';
  final parts = ['${bps / 100}% of ${c?['basis'] == 'rent_billed' ? 'rent billed' : 'rent collected'}'];
  final flat = (c?['flatMonthlyCents'] ?? 0) as num;
  if (flat > 0) parts.add('${kes(flat.toInt())} a month');
  final vat = (c?['vatBps'] ?? 0) as num;
  if (vat > 0) parts.add('${vat / 100}% VAT');
  return parts.join(' + ');
}

String _from(String m) => m == '0000-01' ? 'From import' : 'From $m';

class LandlordsScreen extends StatelessWidget {
  final DocumentReference agency;
  const LandlordsScreen({super.key, required this.agency});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: agency.collection('landlords').orderBy('name').snapshots(),
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final docs = snap.data!.docs;
        final placeholders = docs.where((d) => d.data()['commissionPlaceholder'] == true).length;
        return ListView(padding: pagePadding(context), children: [
          PageHeader(
            title: 'Landlords',
            leading: StatusPill(label: '${docs.length}', color: Theme.of(context).colorScheme.primary),
            subtitle: 'Commission agreed with each landlord. A change applies from the month you choose; '
                'earlier statements keep the rate they had.'
                '${placeholders > 0 ? ' $placeholders ${placeholders == 1 ? 'still uses' : 'still use'} a placeholder rate.' : ''}',
          ),
          PenaltyRuleCard(agency: agency),
          const SizedBox(height: 12),
          for (final d in docs) _LandlordCard(doc: d),
        ]);
      },
    );
  }
}

class _LandlordCard extends StatelessWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  const _LandlordCard({required this.doc});

  @override
  Widget build(BuildContext context) {
    final d = doc.data();
    final t = Theme.of(context).textTheme;
    final placeholder = d['commissionPlaceholder'] == true;
    final c = (d['commission'] as Map?)?.cast<String, dynamic>();
    final paybill = (d['paybill'] as Map?)?['shortcode'];
    final b = context.brand;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Panel(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            CircleAvatar(
              radius: 20,
              backgroundColor: b.primarySoft,
              child: Text((d['name'] as String? ?? doc.id).substring(0, 1).toUpperCase(),
                  style: t.titleMedium?.copyWith(color: Theme.of(context).colorScheme.primary)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(d['name'] ?? doc.id, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                if (paybill != null) Text('Paybill $paybill', style: t.bodySmall),
              ]),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Set commission'),
              onPressed: () => showDialog(context: context, builder: (_) => CommissionDialog(landlord: doc)),
            ),
          ]),
          const SizedBox(height: 12),
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
            Icon(Icons.mail_outline, size: 16, color: t.bodySmall?.color),
            const SizedBox(width: 6),
            Text(
              d['email'] == null
                  ? 'No email address: statements cannot be emailed'
                  : '${d['email']} · ${d['emailStatements'] == true ? 'statements emailed each month' : 'statements emailed when you send them'}',
              style: t.bodySmall,
            ),
            TextButton(
              onPressed: () => showDialog(context: context, builder: (_) => ContactDialog(landlord: doc)),
              child: Text(d['email'] == null ? 'Add email' : 'Change'),
            ),
          ]),
          StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: doc.reference.parent.parent!.snapshots() as Stream<DocumentSnapshot<Map<String, dynamic>>>,
            builder: (context, a) {
              final terms = Terms.of(a.data?.data(), d);
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Icon(Icons.event_available_outlined, size: 16, color: t.bodySmall?.color),
                  const SizedBox(width: 6),
                  Text(terms.describe, style: t.bodySmall),
                  TextButton(
                    onPressed: () => showDialog(context: context, builder: (_) => PaymentTermsDialog(landlord: doc, agency: a.data?.data())),
                    child: const Text('Change'),
                  ),
                ]),
                Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Icon(Icons.request_quote_outlined, size: 16, color: t.bodySmall?.color),
                  const SizedBox(width: 6),
                  Text('Tenant invoices: ${describeInvoiceDay((d['invoiceDay'] as num?)?.toInt(), terms.dueDay).replaceFirst('Sent', 'sent')}', style: t.bodySmall),
                  TextButton(
                    onPressed: () => showDialog(context: context, builder: (_) => InvoiceDayDialog(landlord: doc, dueDay: terms.dueDay)),
                    child: const Text('Change'),
                  ),
                ]),
              ]);
            },
          ),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusMd)),
            child: Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Icon(Icons.percent, size: 18, color: b.textMuted),
              Text(describeCommission(c, legacyBps: d['commissionBps'] as num?), style: t.titleSmall),
              if (placeholder) StatusPill(label: 'Placeholder, not agreed', color: _amber, icon: Icons.warning_amber_rounded),
            ]),
          ),
          StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: doc.reference.collection('commissionTerms').orderBy('effectiveFrom', descending: true).snapshots(),
            builder: (context, s) {
              final h = s.data?.docs ?? [];
              if (h.length < 2) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('History', style: t.labelSmall),
                  for (final e in h)
                    Text('${_from(e['effectiveFrom'])}: ${describeCommission(e.data())}'
                        '${e.data()['placeholder'] == true ? ' (placeholder)' : ''}',
                        style: t.bodySmall),
                ]),
              );
            },
          ),
        ]),
      ),
    );
  }
}

class CommissionDialog extends StatefulWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> landlord;
  const CommissionDialog({super.key, required this.landlord});
  @override
  State<CommissionDialog> createState() => _CommissionDialogState();
}

class _CommissionDialogState extends State<CommissionDialog> {
  late final Map<String, dynamic> _cur =
      (widget.landlord.data()['commission'] as Map?)?.cast<String, dynamic>() ?? {};
  late final _rate = TextEditingController(
      text: (((_cur['rateBps'] ?? widget.landlord.data()['commissionBps'] ?? 1000) as num) / 100).toString());
  late final _flat = TextEditingController(text: (((_cur['flatMonthlyCents'] ?? 0) as num) ~/ 100).toString());
  late final _from = TextEditingController(text: thisMonth());
  late String _basis = _cur['basis'] ?? 'rent_collected';
  late bool _vat = ((_cur['vatBps'] ?? 0) as num) > 0;
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    final rate = double.tryParse(_rate.text.trim().replaceAll('%', ''));
    final flat = int.tryParse(_flat.text.trim().replaceAll(',', '').isEmpty ? '0' : _flat.text.trim().replaceAll(',', ''));
    if (rate == null || flat == null) {
      setState(() => _error = 'Enter the rate as a percentage (e.g. 8.5) and the flat fee in shillings');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await functions.httpsCallable('setLandlordCommission').call({
        'agencyId': widget.landlord.reference.parent.parent!.id,
        'landlordId': widget.landlord.id,
        'rateBps': (rate * 100).round(),
        'basis': _basis,
        'flatMonthlyCents': flat * 100,
        'vatBps': _vat ? 1600 : 0,
        'effectiveFrom': _from.text.trim(),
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
    return AlertDialog(
      title: Text('Commission: ${widget.landlord.data()['name']}'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            controller: _rate,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Rate (%)', suffixText: '%'),
          ),
          const SizedBox(height: 12),
          Text('Charged on', style: t.labelMedium),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'rent_collected', label: Text('Rent collected')),
              ButtonSegment(value: 'rent_billed', label: Text('Rent billed')),
            ],
            selected: {_basis},
            onSelectionChanged: (s) => setState(() => _basis = s.first),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _flat,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Flat monthly fee (optional)', prefixText: 'KES '),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Add 16% VAT on commission'),
            subtitle: const Text('Only if the agency is VAT-registered'),
            value: _vat,
            onChanged: (v) => setState(() => _vat = v),
          ),
          const SizedBox(height: 12),
          MonthField(label: 'Applies from month', value: _from.text, onChanged: (v) => setState(() => _from.text = v)),
          const SizedBox(height: 8),
          Text('Water is never included. Statements already generated stay as they are; regenerate to update them.',
              style: t.bodySmall),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
            ),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
      ],
    );
  }
}


class ContactDialog extends StatefulWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> landlord;
  const ContactDialog({super.key, required this.landlord});
  @override
  State<ContactDialog> createState() => _ContactDialogState();
}

class _ContactDialogState extends State<ContactDialog> {
  late final _email = TextEditingController(text: widget.landlord.data()['email'] ?? '');
  late bool _monthly = widget.landlord.data()['emailStatements'] == true;
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await functions.httpsCallable('updateLandlordContact').call({
        'agencyId': widget.landlord.reference.parent.parent!.id,
        'landlordId': widget.landlord.id,
        'email': _email.text.trim(),
        'emailStatements': _monthly,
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
    return AlertDialog(
      title: Text('Statement email: ${widget.landlord.data()['name']}'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(labelText: 'Email address'),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Email each month automatically'),
            subtitle: const Text('Sent on the 3rd with the PDF attached'),
            value: _monthly,
            onChanged: (v) => setState(() => _monthly = v),
          ),
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
      ],
    );
  }
}
