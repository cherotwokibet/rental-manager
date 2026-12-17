// Writing to one tenant from their unit: SMS and/or email, ready-made
// messages filled in for them, an exact preview with the SMS count, and every
// earlier message to this tenancy (invoices, receipts, reminders, the office's).
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'invoices.dart' show TenantContactDialog;
import 'message_text.dart';
import 'models.dart';
import 'statements.dart' show functions;
import 'ui/format.dart' show friendlyDay;
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// Opens the message sheet for the tenant of [unit]: a bottom sheet on phones,
/// a dialog on wider screens.
Future<void> openTenantMessage(BuildContext context, DocumentReference agency, Unit unit) {
  final body = TenantMessageSheet(agency: agency, unit: unit);
  if (isPhone(context)) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (c) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
        child: SizedBox(height: MediaQuery.sizeOf(c).height * 0.92, child: body),
      ),
    );
  }
  return showDialog(
    context: context,
    builder: (c) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 620, maxHeight: MediaQuery.sizeOf(c).height * 0.9),
        child: body,
      ),
    ),
  );
}

class TenantMessageSheet extends StatefulWidget {
  final DocumentReference agency;
  final Unit unit;
  const TenantMessageSheet({super.key, required this.agency, required this.unit});
  @override
  State<TenantMessageSheet> createState() => _TenantMessageSheetState();
}

class _TenantMessageSheetState extends State<TenantMessageSheet> {
  final _text = TextEditingController();
  final _subject = TextEditingController();
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _history;
  String? _phone, _email, _paybill, _template, _error;
  bool _loaded = false, _busy = false, _sms = true, _byEmail = false;

  String get _leaseId => widget.unit.leaseId!;

  @override
  void initState() {
    super.initState();
    _history = widget.agency
        .collection('messages')
        .where('leaseId', isEqualTo: _leaseId)
        .orderBy('createdAt', descending: true)
        .limit(30)
        .snapshots();
    _load();
  }

  Future<void> _load() async {
    // The sheet is usable at once; phone, email and paybill fill in as they arrive.
    Future<void> contact() async {
      final lease = await widget.agency.collection('leases').doc(_leaseId).get();
      final t = await widget.agency.collection('tenants').doc(lease.get('tenantId')).get();
      final phones = ((t.data()?['phones'] as List?) ?? []).cast<String>();
      _phone = phones.isEmpty ? null : phones.first;
      final e = (t.data()?['email'] as String?)?.trim();
      _email = (e == null || e.isEmpty) ? null : e;
    }

    Future<void> paybill() async {
      if (widget.unit.landlordId.isEmpty) return;
      final l = await widget.agency.collection('landlords').doc(widget.unit.landlordId).get();
      _paybill = (l.data()?['paybill'] as Map?)?['shortcode'] as String?;
    }

    try {
      await Future.wait([contact(), paybill()]);
    } catch (e) {
      _error = '$e';
    }
    if (!mounted) return;
    setState(() {
      _loaded = true;
      _sms = _phone != null;
      if (_phone == null && _email != null) _byEmail = true;
    });
  }

  TenantFacts get _facts => TenantFacts(
        name: widget.unit.tenantName ?? '',
        unit: widget.unit.code,
        balanceCents: widget.unit.balance.totalCents,
        paybill: _paybill,
        moveOut: widget.unit.moveOutDate == null ? null : friendlyDay(widget.unit.moveOutDate!),
      );

  void _use(MessageTemplate m) {
    setState(() {
      _template = m.key;
      _text.text = m.text;
      _error = null;
    });
    final blanks = blanksIn(m.text);
    if (blanks.isNotEmpty) {
      final at = m.text.indexOf(blanks.first);
      _text.selection = TextSelection(baseOffset: at, extentOffset: at + blanks.first.length);
    }
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    try {
      final r = await functions.httpsCallable('sendTenantDirectMessage').call({
        'agencyId': widget.agency.id,
        'leaseId': _leaseId,
        'text': _text.text.trim(),
        'channels': [if (_sms) 'sms', if (_byEmail) 'email'],
        if (_byEmail && _subject.text.trim().isNotEmpty) 'subject': _subject.text.trim(),
      });
      final d = r.data as Map;
      final said = [
        if (d['sms'] != null) switch (d['sms']) {
          'sent' => 'SMS sent',
          'queued' => 'SMS queued until the SMS provider is connected',
          'no_phone' => 'no phone number for SMS',
          _ => 'SMS failed${d['smsError'] != null ? ': ${d['smsError']}' : ''}',
        },
        if (d['email'] != null) switch (d['email']) {
          'sent' => 'email sent',
          'no_email' => 'no email address',
          _ => 'email failed${d['emailError'] != null ? ': ${d['emailError']}' : ''}',
        },
      ].join(', ');
      if (!mounted) return;
      setState(() {
        _text.clear();
        _subject.clear();
        _template = null;
      });
      messenger.showSnackBar(SnackBar(content: Text('${widget.unit.code}: ${said[0].toUpperCase()}${said.substring(1)}.')));
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editContact() async {
    await showDialog(
        context: context,
        builder: (_) => TenantContactDialog(agency: widget.agency, leaseId: _leaseId, unitId: widget.unit.code));
    setState(() => _loaded = false);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final u = widget.unit;
    final phone = isPhone(context);

    final header = Padding(
      padding: EdgeInsets.fromLTRB(20, phone ? 0 : 18, 8, 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CircleAvatar(
          radius: 20,
          backgroundColor: b.primarySoft,
          child: Text(_facts.first[0], style: t.titleMedium?.copyWith(color: Theme.of(context).colorScheme.primary)),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Message ${u.tenantName ?? 'tenant'}', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(
                [
                  u.code,
                  if (u.balance.totalCents > 0) 'owes ${kes(u.balance.totalCents)}',
                  if (u.balance.totalCents < 0) '${kes(-u.balance.totalCents)} in credit',
                  if (u.balance.totalCents == 0) 'paid up',
                ].join(' · '),
                style: t.bodySmall?.copyWith(color: u.balance.totalCents > 0 ? b.danger : b.textMuted)),
          ]),
        ),
        if (_phone != null) ...[
          IconButton(
            tooltip: 'Call ${localPhone(_phone!)}',
            icon: const Icon(Icons.call_outlined),
            onPressed: () => launchUrl(Uri.parse('tel:+$_phone')),
          ),
          IconButton(
            key: const Key('msg-whatsapp'),
            tooltip: 'Open a WhatsApp chat (message typed in)',
            icon: const Icon(Icons.chat_outlined),
            onPressed: () => launchUrl(whatsAppLink(_phone!, _text.text), mode: LaunchMode.externalApplication),
          ),
        ],
        if (!phone) IconButton(icon: const Icon(Icons.close), tooltip: 'Close', onPressed: () => Navigator.pop(context)),
      ]),
    );

    final count = smsCount(_text.text);
    final canSend = _loaded && !_busy && (_sms || _byEmail) && _text.text.trim().length >= 3 && blanksIn(_text.text).isEmpty;
    final sendLabel = _busy
        ? 'Sending…'
        : _sms && _byEmail
            ? 'Send SMS and email'
            : _byEmail
                ? 'Send email'
                : 'Send SMS';

    final to = Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      FilterChip(
        key: const Key('msg-sms'),
        avatar: const Icon(Icons.sms_outlined, size: 18),
        label: Text(!_loaded ? 'SMS' : _phone == null ? 'SMS: no phone' : 'SMS ${localPhone(_phone!)}'),
        selected: _sms,
        onSelected: !_loaded || _phone == null ? null : (v) => setState(() => _sms = v),
      ),
      FilterChip(
        key: const Key('msg-email'),
        avatar: const Icon(Icons.mail_outline, size: 18),
        label: Text(!_loaded ? 'Email' : _email == null ? 'Email: none on file' : 'Email $_email'),
        selected: _byEmail,
        onSelected: _email == null ? null : (v) => setState(() => _byEmail = v),
      ),
      if (_loaded && (_email == null || _phone == null))
        TextButton(onPressed: _editContact, child: Text(_phone == null ? 'Add phone' : 'Add email')),
    ]);

    final templates = templatesFor(_facts);
    final compose = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Send to', style: t.labelMedium?.copyWith(color: b.textMuted)),
      const SizedBox(height: 6),
      to,
      const SizedBox(height: 14),
      Text('Start from', style: t.labelMedium?.copyWith(color: b.textMuted)),
      const SizedBox(height: 6),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final m in templates)
          ChoiceChip(label: Text(m.label), selected: _template == m.key, onSelected: (_) => _use(m)),
      ]),
      if (_byEmail)
        TextField(
          controller: _subject,
          decoration: InputDecoration(labelText: 'Email subject', hintText: 'Message about ${u.code}'),
        ),
      TextField(
        key: const Key('msg-text'),
        controller: _text,
        minLines: 4,
        maxLines: 8,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: 'Message',
          hintText: 'Hello ${_facts.first}, …',
          alignLabelWithHint: true,
        ),
      ),
      const SizedBox(height: 6),
      if (_sms)
        Text(
          '${count.chars} characters · ${count.parts} SMS'
          '${count.parts > 1 ? ' (billed as ${count.parts})' : ''} · ${count.leftInPart} left before the next SMS',
          style: t.bodySmall?.copyWith(color: count.parts > 3 || count.chars > 459 ? b.danger : b.textMuted),
        ),
      if (_sms && count.unicode)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('${count.unicodeChars.take(3).join(' ')} makes this a Unicode SMS: 70 characters each, not 160. ',
                style: t.bodySmall?.copyWith(color: b.warning)),
            if (plainSms(_text.text) != _text.text)
              TextButton(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: EdgeInsets.zero),
                onPressed: () => setState(() => _text.text = plainSms(_text.text)),
                child: const Text('Use plain quotes and dashes'),
              ),
          ]),
        ),
      if (blanksIn(_text.text).isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('Fill in ${blanksIn(_text.text).join(', ')} before sending.', style: t.bodySmall?.copyWith(color: b.warning)),
        ),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(_error!, style: t.bodySmall?.copyWith(color: b.danger)),
        ),
      const SizedBox(height: 12),
      FilledButton.icon(
        key: const Key('msg-send'),
        icon: const Icon(Icons.send, size: 18),
        label: Text(sendLabel),
        onPressed: canSend ? _send : null,
      ),
    ]);

    final history = StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _history,
      builder: (context, snap) {
        if (snap.hasError) return Text('${snap.error}', style: t.bodySmall);
        if (!snap.hasData) return const SizedBox(height: 40, child: Center(child: CircularProgressIndicator()));
        final docs = snap.data!.docs;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(docs.isEmpty ? 'No messages to this tenant yet.' : 'Earlier messages to this tenant',
              style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          for (final d in docs) _Bubble(d.data()),
        ]);
      },
    );

    return Column(children: [
      header,
      const Divider(height: 1),
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(20, 16, 20, 24), children: [
          compose,
          const SizedBox(height: 22),
          history,
        ]),
      ),
    ]);
  }
}

/// One earlier message: what kind, how it went, when, and the text.
class _Bubble extends StatelessWidget {
  final Map<String, dynamic> m;
  const _Bubble(this.m);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final email = m['channel'] == 'email';
    final kind = switch (m['kind']) {
      'direct' || 'former_tenant' => 'From the office',
      'invoice' => 'Invoice',
      'receipt' => 'Receipt',
      'bill' => 'New bill',
      'notice' => 'Building notice',
      'due_soon' => 'Reminder: due in 3 days',
      'overdue_1' => 'Reminder: 1 day overdue',
      'overdue_5' => 'Reminder: 5 days overdue',
      _ => '${m['kind'] ?? 'Message'}',
    };
    final status = '${m['status'] ?? ''}';
    final statusColor = switch (status) { 'sent' || 'delivered' => b.success, 'failed' => b.danger, _ => b.textMuted };
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: m['kind'] == 'direct' ? b.primarySoft.withValues(alpha: 0.5) : b.surfaceAlt,
        borderRadius: BorderRadius.circular(b.radiusMd),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Icon(email ? Icons.mail_outline : Icons.sms_outlined, size: 16, color: b.textMuted),
          Text(kind, style: t.labelMedium?.copyWith(fontWeight: FontWeight.w600)),
          Text(friendlyDay('${m['createdAt'] ?? ''}'), style: t.bodySmall?.copyWith(color: b.textMuted)),
          StatusPill(label: m['provider'] == 'mock' ? '$status (mock)' : status, color: statusColor),
        ]),
        if (email && m['subject'] != null) ...[
          const SizedBox(height: 4),
          Text('${m['subject']}', style: t.titleSmall),
        ],
        const SizedBox(height: 4),
        Text('${m['text'] ?? ''}', style: t.bodyMedium, maxLines: email ? 5 : null, overflow: TextOverflow.fade),
        if (status == 'failed' && m['error'] != null)
          Text('${m['error']}', style: t.bodySmall?.copyWith(color: b.danger)),
      ]),
    );
  }
}
