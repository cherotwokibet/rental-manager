// Breach notices and notices to vacate, worded and timed to Kenyan law (the server
// checks every rule again; see functions/src/domain/tenancyNotice.ts):
// - notice to remedy: names the breach, at least 30 days to put it right (Land Act s.75);
// - notice to vacate: only after an unremedied notice to remedy, at least one full rent
//   month, ending on a month end (s.57); a tenant who stays is removed only by court order;
// - rent of KES 2,500 or less (Rent Restriction Act) and business premises (Cap 301):
//   the demand to remedy only; ending the tenancy goes to the tribunal or an advocate.
// The office issues them on the landlord's instruction; the tenant and the building's
// caretakers are told by SMS, and the tenant sees the notice in their app.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'call_error.dart';
import 'models.dart';
import 'statements.dart' show functions;
import 'ui/date_picker.dart';
import 'ui/format.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'ui/live.dart';
import 'notice_clauses.dart';

const breachLabels = {
  'rent_arrears': 'Rent not paid',
  'nuisance': 'Nuisance or disturbing neighbours',
  'damage': 'Damage to the premises',
  'subletting': 'Subletting without consent',
  'unlawful_use': 'Unlawful or different use',
  'other': 'Other breach of the agreement',
};

const _howLabels = {
  'in_writing': 'Letter signed by the landlord',
  'email': 'Email from the landlord',
  'whatsapp': 'WhatsApp or SMS from the landlord',
  'phone': 'Phone call',
  'in_person': 'In person',
};

/// Same rule as the server's regimeFor (functions/src/domain/tenancyNotice.ts).
String regimeOf(String use, int rentCents) {
  if (use == 'commercial') return 'business_premises';
  return rentCents > 0 && rentCents <= 250000 ? 'rent_restriction' : 'land_act';
}

const regimeNotes = {
  'land_act': 'Land Act 2012: a notice to remedy gives at least 30 days. If the breach is not put right, a notice to vacate gives at least one full rent month. A tenant who stays can only be removed by court order.',
  'rent_restriction': 'Rent of KES 2,500 a month or less: the Rent Restriction Act applies. You can send a demand to remedy, but only the Rent Restriction Tribunal can order the tenant out.',
  'business_premises': 'Business premises: Cap 301 applies. You can send a demand to remedy. Ending the tenancy needs the prescribed Form A (at least two months), which the tenant can refer to the Business Premises Rent Tribunal: ask your advocate.',
};

String noticeName(String stage) => switch (stage) {
      'remedy' => 'Notice to remedy',
      'vacate' => 'Notice to vacate',
      'court' => 'In court',
      _ => 'Notice',
    };

String _day(String? iso) => iso == null ? '' : formatDay(DateTime.parse(iso));

Future<void> openNoticePdf(BuildContext context, String? path) async {
  if (path == null) return;
  try {
    final url = await FirebaseStorage.instance.ref(path).getDownloadURL();
    await launchUrl(Uri.parse(url));
  } on FirebaseException catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.plainOr('Could not open the notice'))));
  }
}

int _daysTo(String iso) => DateTime.parse(iso).difference(DateUtils.dateOnly(DateTime.now())).inDays;

/// The line on a unit page (office) or unit sheet (caretaker) while a notice is open.
class NoticeBanner extends StatelessWidget {
  const NoticeBanner({super.key, required this.notice, this.onTap});
  final Map<String, dynamic> notice;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final b = context.brand;
    final stage = notice['stage'] as String? ?? '';
    final by = notice['by'] as String?;
    final text = switch (stage) {
      'remedy' => 'Notice to remedy: deadline ${friendlyDay(by!)}',
      'vacate' => 'Notice to vacate: leave by ${friendlyDay(by!)}',
      _ => 'Notice to vacate: gone to court',
    };
    return Material(
      color: b.danger.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(b.radiusMd),
      child: InkWell(
        borderRadius: BorderRadius.circular(b.radiusMd),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(children: [
            Icon(Icons.gavel_rounded, size: 18, color: b.danger),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: b.danger, fontWeight: FontWeight.w600))),
            if (onTap != null) Icon(Icons.chevron_right, color: b.danger),
          ]),
        ),
      ),
    );
  }
}

/// Office: a tenancy's notices: the open one with its delivery and next steps, a new
/// notice, and the history.
class TenancyNoticesDialog extends StatefulWidget {
  const TenancyNoticesDialog({super.key, required this.agency, required this.unit, required this.leaseId, this.isAdmin = true});
  final DocumentReference agency;
  final Unit unit;
  final String leaseId;
  final bool isAdmin;
  @override
  State<TenancyNoticesDialog> createState() => _TenancyNoticesDialogState();
}

class _TenancyNoticesDialogState extends State<TenancyNoticesDialog> {
  late final _stream = widget.agency.collection('tenancyNotices').where('leaseId', isEqualTo: widget.leaseId).liveSnapshots();
  String? _form; // 'remedy' | 'vacate'

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final regime = regimeOf(widget.unit.use, widget.unit.baseRentCents);
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 760),
        child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _stream,
          builder: (context, snap) {
            final docs = [...?snap.data?.docs]..sort((a, b) => '${b.data()['createdAt']}'.compareTo('${a.data()['createdAt']}'));
            final open = docs.where((d) => d.data()['status'] == 'open' || d.data()['status'] == 'court').firstOrNull;
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 8, 0),
                child: Row(children: [
                  Expanded(child: Text('Breach and vacate notices: ${widget.unit.code}', style: t.titleLarge)),
                  const PopupCloseButton(),
                ]),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(right: PopupGeometry.closeInset),
                  child: PopupBody(
                    child: ListView(padding: const EdgeInsets.fromLTRB(20, 4, 0, 20), children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: context.brand.surfaceAlt, borderRadius: BorderRadius.circular(context.brand.radiusMd)),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Icon(Icons.balance_outlined, size: 20),
                      const SizedBox(width: 10),
                      Expanded(child: Text(regimeNotes[regime]!, style: t.bodySmall)),
                    ]),
                  ),
                  const SizedBox(height: 12),
                  if (!snap.hasData)
                    const Center(child: Padding(padding: EdgeInsets.all(20), child: CircularProgressIndicator()))
                  else if (_form != null)
                    _NoticeForm(
                      agency: widget.agency,
                      unit: widget.unit,
                      leaseId: widget.leaseId,
                      stage: _form!,
                      regime: regime,
                      remedy: _form == 'vacate' ? open?.data() : null,
                      onDone: () => setState(() => _form = null),
                    )
                  else if (open != null)
                    _OpenNotice(
                      agency: widget.agency,
                      id: open.id,
                      n: open.data(),
                      regime: regime,
                      isAdmin: widget.isAdmin,
                      onVacate: () => setState(() => _form = 'vacate'),
                    )
                  else ...[
                    const EmptyState(icon: Icons.verified_outlined, line: 'No open notice for this tenancy.'),
                    if (widget.isAdmin)
                      Center(
                        child: FilledButton.icon(
                          key: const Key('new-remedy-notice'),
                          icon: const Icon(Icons.gavel_rounded, size: 18),
                          label: Text(regime == 'land_act' ? 'New notice to remedy' : 'New demand to remedy'),
                          onPressed: () => setState(() => _form = 'remedy'),
                        ),
                      )
                    else
                      Center(child: Text('An office admin issues notices.', style: t.bodySmall)),
                  ],
                  if (docs.where((d) => d.id != open?.id).isNotEmpty) ...[
                    const SizedBox(height: 18),
                    Text('Earlier notices', style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                    for (final d in docs.where((d) => d.id != open?.id))
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.history),
                        title: Text('${noticeName(d.data()['stage'])} · ${_day(d.data()['issuedOn'])}'),
                        subtitle: Text(switch (d.data()['status']) {
                          'remedied' => 'Remedied',
                          'withdrawn' => 'Withdrawn',
                          'vacate_issued' => 'Not remedied: notice to vacate followed',
                          'moved_out' => 'Tenant moved out',
                          _ => '${d.data()['status']}',
                        }),
                        trailing: IconButton(
                          tooltip: 'Open PDF',
                          icon: const Icon(Icons.picture_as_pdf_outlined),
                          onPressed: () => openNoticePdf(context, d.data()['pdfPath']),
                        ),
                      ),
                  ],
                ]),
                  ),
                ),
              ),
            ]);
          },
        ),
      ),
    );
  }
}

class _OpenNotice extends StatelessWidget {
  const _OpenNotice({required this.agency, required this.id, required this.n, required this.regime, required this.isAdmin, required this.onVacate});
  final DocumentReference agency;
  final String id, regime;
  final Map<String, dynamic> n;
  final bool isAdmin;
  final VoidCallback onVacate;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final stage = n['status'] == 'court' ? 'court' : n['stage'] as String;
    final deadline = (n['remedyBy'] ?? n['vacateBy']) as String?;
    final left = deadline == null ? null : _daysTo(deadline);
    final s = (n['service'] as Map?)?.cast<String, dynamic>() ?? {};
    final cts = ((n['caretakers'] as List?) ?? []).map((e) => (e as Map).cast<String, dynamic>()).toList();
    String st(Map? m) => switch (m?['status']) {
          'sent' || 'delivered' || 'queued' => 'sent',
          'no_phone' => 'no phone number',
          'no_email' => 'no email',
          null => 'not sent',
          final x => '$x',
        };
    final breaches = ((n['breaches'] as List?) ?? []).map((e) => (e as Map).cast<String, dynamic>()).toList();
    final canVacate = isAdmin && n['stage'] == 'remedy' && regime == 'land_act' && left != null && left < 0;
    Widget check(bool ok, String text) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Icon(ok ? Icons.check_circle : Icons.radio_button_unchecked, size: 16, color: ok ? b.success : b.textMuted),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: t.bodySmall)),
          ]),
        );
    final hand = (s['hand'] as Map?)?.cast<String, dynamic>();
    final post = (s['post'] as Map?)?.cast<String, dynamic>();
    return Panel(
      title: stage == 'court' ? 'Gone to court' : '${noticeName(stage)} · issued ${_day(n['issuedOn'])}',
      subtitle: 'No. $id · on the landlord\'s instruction (${_howLabels[(n['instruction'] as Map?)?['how']] ?? ''}, ${_day((n['instruction'] as Map?)?['on'])})',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (deadline != null)
          Text(
            '${n['stage'] == 'remedy' ? 'Put right by' : 'Leave by'} ${_day(deadline)} · ${left! >= 0 ? relativeDays(left) : 'passed ${relativeDays(left)}'}',
            style: t.titleMedium?.copyWith(color: left < 0 ? b.danger : b.warning, fontWeight: FontWeight.w700),
          ),
        const SizedBox(height: 6),
        for (final br in breaches)
          Text('• ${breachLabels[br['type']] ?? br['type']}${br['clause'] != null ? ' (clause ${br['clause']})' : ''}${(br['details'] ?? '').toString().isNotEmpty ? ': ${br['details']}' : ''}',
              style: t.bodyMedium),
        const SizedBox(height: 10),
        Text('Delivery', style: t.labelLarge),
        check(true, 'In the tenant app'),
        check(st(s['sms']) == 'sent', 'SMS to tenant: ${st(s['sms'])}'),
        check(st(s['email']) == 'sent', 'Email with PDF to tenant: ${st(s['email'])}'),
        check(st(s['landlordEmail']) == 'sent', 'Copy to landlord: ${st(s['landlordEmail'])}'),
        check(hand != null || post != null,
            hand != null ? 'By hand on ${_day(hand['on'])}${hand['receivedBy'] != null ? ', received by ${hand['receivedBy']}' : ''}' : post != null ? 'Registered post on ${_day(post['on'])}, ${post['reference']}' : 'By hand or registered post: not recorded yet (recommended: courts look for it)'),
        check(s['acknowledgedAt'] != null, s['acknowledgedAt'] != null ? 'Tenant confirmed receipt in the app' : 'Tenant has not confirmed receipt in the app'),
        for (final c in cts) check(st(c) == 'sent', '${c['name']} (caretaker) told by SMS: ${st(c)}'),
        if (cts.isEmpty) check(false, 'No caretaker on this building to tell'),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(
            icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
            label: const Text('Open PDF'),
            onPressed: () => openNoticePdf(context, n['pdfPath']),
          ),
          if (hand == null && post == null && stage != 'court')
            OutlinedButton.icon(
              key: const Key('record-delivery'),
              icon: const Icon(Icons.local_post_office_outlined, size: 18),
              label: const Text('Delivered by hand or post'),
              onPressed: () => showDialog(context: context, builder: (_) => _ServiceDialog(agency: agency, id: id, issuedOn: n['issuedOn'])),
            ),
          if (canVacate)
            FilledButton.icon(
              key: const Key('new-vacate-notice'),
              style: FilledButton.styleFrom(backgroundColor: b.danger),
              icon: const Icon(Icons.exit_to_app, size: 18),
              label: const Text('Not remedied: notice to vacate'),
              onPressed: onVacate,
            ),
          if (stage == 'remedy' || stage == 'vacate')
            OutlinedButton(onPressed: () => _close(context, 'remedied'), child: const Text('Remedied')),
          if (isAdmin && stage != 'court')
            OutlinedButton(onPressed: () => _close(context, 'withdrawn'), child: const Text('Withdraw')),
          if (isAdmin && stage == 'vacate' && left != null && left < 0)
            OutlinedButton(onPressed: () => _close(context, 'court'), child: const Text('Gone to court')),
          if (stage == 'vacate' || stage == 'court')
            OutlinedButton(onPressed: () => _close(context, 'moved_out'), child: const Text('Tenant moved out')),
        ]),
        if (n['stage'] == 'remedy' && regime == 'land_act' && left != null && left >= 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('A notice to vacate can follow after ${_day(deadline)} if the breach is not put right.', style: t.bodySmall),
          ),
        if (stage == 'vacate' || stage == 'court')
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('If the tenant does not leave, the landlord\'s advocate applies to court. Never lock out, cut water or power, or move belongings.',
                style: t.bodySmall?.copyWith(color: b.danger)),
          ),
      ]),
    );
  }

  Future<void> _close(BuildContext context, String outcome) async {
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AppDialog(
        title: Text(switch (outcome) {
          'remedied' => 'Mark as remedied?',
          'withdrawn' => 'Withdraw this notice?',
          'court' => 'Gone to court',
          _ => 'Tenant moved out',
        }),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(switch (outcome) {
              'remedied' => 'The tenant and caretaker get an SMS that the notice is closed.',
              'withdrawn' => 'The tenant and caretaker get an SMS that the notice is withdrawn and the tenancy continues.',
              'court' => 'Note the court and case number. The notice stays on the unit until the tenant leaves.',
              _ => 'Record the move-out on the unit as usual (Moved out) for the deposit and statement.',
            }),
            TextField(controller: note, decoration: InputDecoration(labelText: outcome == 'court' ? 'Court and case number' : 'Note (optional)')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await functions.httpsCallable('closeTenancyNotice').call({'agencyId': agency.id, 'noticeId': id, 'outcome': outcome, 'note': note.text});
    } on FirebaseFunctionsException catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.plainOr('Could not save'))));
    }
  }
}

class _ServiceDialog extends StatefulWidget {
  const _ServiceDialog({required this.agency, required this.id, required this.issuedOn});
  final DocumentReference agency;
  final String id, issuedOn;
  @override
  State<_ServiceDialog> createState() => _ServiceDialogState();
}

class _ServiceDialogState extends State<_ServiceDialog> {
  String _how = 'hand';
  late String _on = isoDay(DateTime.now());
  final _by = TextEditingController(), _to = TextEditingController(), _witness = TextEditingController(), _ref = TextEditingController();
  String? _error;
  bool _busy = false;

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      final r = await functions.httpsCallable('recordNoticeService').call({
        'agencyId': widget.agency.id, 'noticeId': widget.id, 'how': _how, 'on': _on,
        'deliveredBy': _by.text, 'receivedBy': _to.text, 'witness': _witness.text, 'reference': _ref.text,
      });
      final warning = (r.data as Map)['warning'];
      if (mounted) {
        Navigator.pop(context);
        if (warning != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$warning'), duration: const Duration(seconds: 8)));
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
      title: const Text('Delivered by hand or post'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SegmentedButton<String>(
            segments: const [ButtonSegment(value: 'hand', label: Text('By hand')), ButtonSegment(value: 'post', label: Text('Registered post'))],
            selected: {_how},
            onSelectionChanged: (s) => setState(() => _how = s.first),
          ),
          const SizedBox(height: 10),
          DateField(label: 'Delivered on', value: _on, onChanged: (v) => setState(() => _on = v), first: DateTime.parse(widget.issuedOn), last: DateTime.now()),
          if (_how == 'hand') ...[
            TextField(controller: _by, decoration: const InputDecoration(labelText: 'Delivered by')),
            TextField(controller: _to, decoration: const InputDecoration(labelText: 'Received by (tenant, or who took it)')),
            TextField(controller: _witness, decoration: const InputDecoration(labelText: 'Witness (optional)')),
          ] else
            TextField(controller: _ref, decoration: const InputDecoration(labelText: 'Registered post receipt number')),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
      ],
    );
  }
}

class _BreachRow {
  _BreachRow(this.type);
  final String type;
  final clause = TextEditingController();
  final details = TextEditingController();
}

/// New notice to remedy (or, after an unremedied one, notice to vacate).
class _NoticeForm extends StatefulWidget {
  const _NoticeForm({required this.agency, required this.unit, required this.leaseId, required this.stage, required this.regime, required this.onDone, this.remedy});
  final DocumentReference agency;
  final Unit unit;
  final String leaseId, stage, regime;
  final Map<String, dynamic>? remedy;
  final VoidCallback onDone;
  @override
  State<_NoticeForm> createState() => _NoticeFormState();
}

class _NoticeFormState extends State<_NoticeForm> {
  final _rows = <String, _BreachRow>{};
  late final DateTime _today = DateUtils.dateOnly(DateTime.now());
  late String _by = widget.stage == 'remedy' ? isoDay(_today.add(const Duration(days: 30))) : isoDay(_earliestVacate);
  final _comp = TextEditingController(text: '0');
  String _how = 'in_writing';
  late String _insOn = isoDay(_today);
  final _insNote = TextEditingController();
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _result;

  DateTime get _earliestVacate => DateTime(_today.year, _today.month + 2, 0);

  /// Clause numbers from the tenancy's agreement, once read (null: none to fill in).
  AgreementClauses? _clauses;

  @override
  void initState() {
    super.initState();
    if (widget.stage == 'remedy' && widget.unit.balance.totalCents > 0) _rows['rent_arrears'] = _BreachRow('rent_arrears');
    _readClauses();
  }

  Future<void> _readClauses() async {
    try {
      final q = await widget.agency.collection('agreements').where('leaseId', isEqualTo: widget.leaseId).get();
      final c = agreementClauses([for (final d in q.docs) d.data()]);
      if (!mounted || c == null) return;
      setState(() {
        _clauses = c;
        for (final r in _rows.values) {
          _fillClause(r);
        }
      });
    } catch (_) {
      // Not essential: the office types the clause in.
    }
  }

  _BreachRow _fillClause(_BreachRow r) {
    final n = _clauses?.clauseFor(r.type);
    if (n != null && r.clause.text.trim().isEmpty) r.clause.text = n;
    return r;
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await functions.httpsCallable('issueTenancyNotice').call({
        'agencyId': widget.agency.id,
        'leaseId': widget.leaseId,
        'stage': widget.stage,
        if (widget.stage == 'remedy') ...{
          'breaches': [for (final b in _rows.values) {'type': b.type, 'clause': b.clause.text, 'details': b.details.text}],
          'remedyBy': _by,
          if (_rows.keys.any((k) => k != 'rent_arrears') && widget.regime == 'land_act') 'compensationKes': _comp.text.replaceAll(',', ''),
        } else
          'vacateBy': _by,
        'instruction': {'how': _how, 'on': _insOn, 'note': _insNote.text},
      });
      setState(() => _result = (r.data as Map).cast<String, dynamic>());
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    if (_result != null) {
      final s = (_result!['service'] as Map?)?.cast<String, dynamic>() ?? {};
      final cts = ((_result!['caretakers'] as List?) ?? []).length;
      return Panel(
        title: '${noticeName(widget.stage)} sent',
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('SMS to tenant: ${(s['sms'] as Map?)?['status'] ?? '-'} · email: ${(s['email'] as Map?)?['status'] ?? '-'} · caretakers told: $cts', style: t.bodyMedium),
          const SizedBox(height: 6),
          Text('Next: print the PDF, deliver it by hand (have the tenant sign the slip) or by registered post, and record it here.', style: t.bodySmall),
          const SizedBox(height: 10),
          Wrap(spacing: 8, children: [
            OutlinedButton.icon(icon: const Icon(Icons.picture_as_pdf_outlined, size: 18), label: const Text('Open PDF'), onPressed: () => openNoticePdf(context, _result!['pdfPath'])),
            FilledButton(onPressed: widget.onDone, child: const Text('Done')),
          ]),
        ]),
      );
    }
    final remedyBy = widget.remedy?['remedyBy'] as String?;
    return Panel(
      title: widget.stage == 'remedy' ? (widget.regime == 'land_act' ? 'Notice to remedy' : 'Demand to remedy') : 'Notice to vacate',
      subtitle: widget.stage == 'remedy'
          ? 'Name each breach and what happened. The tenant gets at least 30 days to put it right.'
          : 'The notice to remedy ran out on ${_day(remedyBy)} without the breach being put right.',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (widget.stage == 'remedy') ...[
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final e in breachLabels.entries)
              FilterChip(
                label: Text(e.key == 'rent_arrears' ? '${e.value} (${kes(widget.unit.balance.totalCents)})' : e.value),
                selected: _rows.containsKey(e.key),
                onSelected: e.key == 'rent_arrears' && widget.unit.balance.totalCents <= 0
                    ? null
                    : (v) => setState(() => v ? _rows[e.key] = _fillClause(_BreachRow(e.key)) : _rows.remove(e.key)),
              ),
          ]),
          for (final r in _rows.values)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 90, child: TextField(controller: r.clause, decoration: const InputDecoration(labelText: 'Clause', hintText: 'e.g. 8', isDense: true))),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: r.details,
                    minLines: 1,
                    maxLines: 3,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: r.type == 'rent_arrears' ? 'Details (optional)' : '${breachLabels[r.type]}: what happened, when',
                    ),
                  ),
                ),
              ]),
            ),
          if (_clauses != null && _rows.values.any((r) => _clauses!.clauseFor(r.type) != null))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(_clauses!.note, style: Theme.of(context).textTheme.bodySmall),
            ),
          if (widget.regime == 'land_act' && _rows.keys.any((k) => k != 'rent_arrears'))
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: TextField(
                controller: _comp,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Compensation asked', prefixText: 'KES ', helperText: 'The Land Act asks for reasonable compensation for a breach other than rent. 0 if none.'),
              ),
            ),
          const SizedBox(height: 12),
          DateField(
            key: const Key('remedy-by'),
            label: 'Put right by',
            value: _by,
            onChanged: (v) => setState(() => _by = v),
            first: _today.add(const Duration(days: 30)),
            last: _today.add(const Duration(days: 180)),
            shortcuts: [DateShortcut.inDays(30, '30 days (shortest)'), DateShortcut.inDays(45), DateShortcut.inDays(60)],
          ),
        ] else
          DateField(
            key: const Key('vacate-by'),
            label: 'Leave by',
            value: _by,
            onChanged: (v) => setState(() => _by = v),
            first: _earliestVacate,
            shortcuts: [
              DateShortcut('End of next month (shortest)', _earliestVacate),
              DateShortcut('End of the month after', DateTime(_today.year, _today.month + 3, 0)),
            ],
          ),
        const SizedBox(height: 14),
        Text("Landlord's instruction", style: t.labelLarge),
        const SizedBox(height: 4),
        FieldRow(children: [
          DropdownButtonFormField<String>(
            initialValue: _how,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'How the landlord told you'),
            items: [for (final e in _howLabels.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
            onChanged: (v) => setState(() => _how = v!),
          ),
          DateField(label: 'On', value: _insOn, onChanged: (v) => setState(() => _insOn = v), last: _today),
        ]),
        TextField(controller: _insNote, decoration: const InputDecoration(labelText: 'Note (optional)', hintText: 'e.g. email of 16 Dec, kept on file')),
        const SizedBox(height: 10),
        Text(
          'Sending this: the tenant gets an SMS, an email with the PDF and the notice in their app; the building\'s caretakers get an SMS not to lock out or cut services; the landlord gets a copy by email.',
          style: t.bodySmall,
        ),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: b.danger))),
        const SizedBox(height: 10),
        Wrap(alignment: WrapAlignment.end, spacing: 8, children: [
          TextButton(onPressed: _busy ? null : widget.onDone, child: const Text('Cancel')),
          FilledButton.icon(
            key: const Key('send-notice'),
            style: widget.stage == 'vacate' ? FilledButton.styleFrom(backgroundColor: b.danger) : null,
            icon: const Icon(Icons.send, size: 18),
            label: Text(widget.stage == 'remedy' ? 'Send notice' : 'Send notice to vacate'),
            onPressed: _busy || (widget.stage == 'remedy' && _rows.isEmpty) ? null : _send,
          ),
        ]),
      ]),
    );
  }
}

/// Office page tab: every open notice across the agency, soonest deadline first.
class OpenNoticesList extends StatelessWidget {
  const OpenNoticesList({super.key, required this.agency, required this.onOpenUnit});
  final DocumentReference agency;
  final void Function(String unitId) onOpenUnit;

  @override
  Widget build(BuildContext context) {
    final b = context.brand;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: agency.collection('tenancyNotices').where('status', whereIn: ['open', 'court']).snapshots(),
      builder: (context, snap) {
        if (snap.hasError) return Text('${snap.error}');
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final docs = [...snap.data!.docs]..sort((x, y) => '${x.data()['remedyBy'] ?? x.data()['vacateBy']}'.compareTo('${y.data()['remedyBy'] ?? y.data()['vacateBy']}'));
        if (docs.isEmpty) {
          return const Panel(child: FriendlyEmpty(icon: Icons.verified_outlined, title: 'No open notices', line: 'Notices to remedy and to vacate show here until they are closed. Issue one from a unit page: More, Breach or vacate notice.'));
        }
        return Panel(
          child: Column(children: [
            for (final d in docs)
              Builder(builder: (context) {
                final n = d.data();
                final by = (n['remedyBy'] ?? n['vacateBy']) as String?;
                final left = by == null ? 0 : _daysTo(by);
                final s = (n['service'] as Map?) ?? {};
                return ListRow(
                  leading: CodeBadge('${n['unitId']}'),
                  title: '${n['tenantName']} · ${n['status'] == 'court' ? 'In court' : noticeName(n['stage'])}',
                  subtitle: [
                    if (by != null) '${n['stage'] == 'remedy' ? 'Put right by' : 'Leave by'} ${_day(by)}',
                    (n['breaches'] as List? ?? []).map((e) => breachLabels[(e as Map)['type']] ?? '').join(', '),
                    if (s['hand'] == null && s['post'] == null) 'not yet delivered by hand',
                  ].join(' · '),
                  trailing: StatusPill(label: left >= 0 ? relativeDays(left) : 'Deadline passed', color: left < 0 ? b.danger : b.warning),
                  onTap: () => onOpenUnit('${n['unitId']}'),
                );
              }),
          ]),
        );
      },
    );
  }
}

/// Tenant app: an open notice, with the PDF and "I have received it".
class TenantNoticeCard extends StatefulWidget {
  const TenantNoticeCard({super.key, required this.agency, required this.leaseId});
  final DocumentReference agency;
  final String leaseId;
  @override
  State<TenantNoticeCard> createState() => _TenantNoticeCardState();
}

class _TenantNoticeCardState extends State<TenantNoticeCard> {
  late final _stream = widget.agency.collection('tenancyNotices').where('leaseId', isEqualTo: widget.leaseId).liveSnapshots();
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _stream,
      builder: (context, snap) {
        final open = snap.data?.docs.where((d) => d.data()['status'] == 'open' || d.data()['status'] == 'court').toList() ?? [];
        if (open.isEmpty) return const SizedBox.shrink();
        final d = open.first;
        final n = d.data();
        final by = (n['remedyBy'] ?? n['vacateBy']) as String?;
        final acked = (n['service'] as Map?)?['acknowledgedAt'] != null;
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Container(
            key: const Key('tenant-notice'),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: b.danger.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(b.radiusCard),
              border: Border.all(color: b.danger.withValues(alpha: 0.35)),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(Icons.gavel_rounded, color: b.danger),
                const SizedBox(width: 8),
                Expanded(child: Text(noticeName(n['stage']), style: t.titleMedium?.copyWith(color: b.danger, fontWeight: FontWeight.w700))),
              ]),
              const SizedBox(height: 6),
              Text(
                n['stage'] == 'remedy'
                    ? 'You have been given a formal notice for: ${(n['breaches'] as List).map((e) => (breachLabels[(e as Map)['type']] ?? '').toLowerCase()).join(', ')}. Please put it right by ${_day(by)}.'
                    : 'The breach was not put right. Please leave and hand back the keys by ${_day(by)}.',
                style: t.bodyMedium,
              ),
              const SizedBox(height: 6),
              Text('Nobody may lock you out or cut your water or power. If you have fixed it or disagree, call the office.', style: t.bodySmall),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: [
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: b.danger),
                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                  label: const Text('Read the notice'),
                  onPressed: () => openNoticePdf(context, n['pdfPath']),
                ),
                if (!acked)
                  OutlinedButton(
                    key: const Key('ack-notice'),
                    onPressed: _busy
                        ? null
                        : () async {
                            setState(() => _busy = true);
                            try {
                              await functions.httpsCallable('acknowledgeTenancyNotice').call({'agencyId': widget.agency.id, 'noticeId': d.id});
                            } finally {
                              if (mounted) setState(() => _busy = false);
                            }
                          },
                    child: const Text('I have received it'),
                  )
                else
                  Padding(padding: const EdgeInsets.all(8), child: Text('Receipt confirmed', style: t.bodySmall?.copyWith(color: b.success))),
              ]),
            ]),
          ),
        );
      },
    );
  }
}

/// Caretaker app: notices open in this building, and what not to do.
class CaretakerNoticesCard extends StatelessWidget {
  const CaretakerNoticesCard({super.key, required this.agency, required this.propertyId});
  final DocumentReference agency;
  final String propertyId;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: agency.collection('tenancyNotices').where('propertyId', isEqualTo: propertyId).snapshots(),
      builder: (context, snap) {
        final open = [...?snap.data?.docs.where((d) => d.data()['status'] == 'open' || d.data()['status'] == 'court')];
        if (open.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Panel(
            key: const Key('caretaker-notices'),
            title: 'Notices in this building',
            subtitle: 'Do not lock anyone out, cut water or power, or move belongings. Only a court bailiff with a court order can evict.',
            child: Column(children: [
              for (final d in open)
                ListRow(
                  leading: CodeBadge('${d.data()['unitId']}'),
                  title: '${d.data()['tenantName']} · ${d.data()['status'] == 'court' ? 'In court' : noticeName(d.data()['stage'])}',
                  subtitle: d.data()['stage'] == 'remedy'
                      ? 'Put right by ${_day(d.data()['remedyBy'])}'
                      : 'Leave by ${_day(d.data()['vacateBy'])}',
                  trailing: Icon(Icons.gavel_rounded, color: b.danger, size: 18),
                ),
              Text('The office will tell you when a notice is closed.', style: t.bodySmall),
            ]),
          ),
        );
      },
    );
  }
}
