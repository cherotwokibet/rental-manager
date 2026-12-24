// Writing to one tenant from their unit: SMS and/or email, ready-made
// messages filled in for them, an exact preview with the SMS count, and every
// earlier message to this tenancy (invoices, receipts, reminders, the office's).
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import 'call_error.dart';
import 'invoices.dart' show TenantContactDialog;
import 'message_text.dart';
import 'message_pages.dart';
import 'models.dart';
import 'statements.dart' show functions;
import 'ui/format.dart' show friendlyDay;
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'ui/live.dart';
import 'ui/pager.dart' show PageSlice, PagerBar;

/// Opens the message sheet for the tenant of [unit]: a bottom sheet on phones,
/// a dialog on wider screens.
Future<void> openTenantMessage(BuildContext context, DocumentReference agency, Unit unit) {
  final body = TenantMessageSheet(agency: agency, unit: unit);
  if (isPhone(context)) {
    return showAppSheet(
      context,
      builder: (c) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
        child: SizedBox(height: MediaQuery.sizeOf(c).height * 0.92 - 48, child: body),
      ),
    );
  }
  return showDialog(
    context: context,
    builder: (c) => Dialog(
      clipBehavior: Clip.antiAlias,
      // The same size as the unit pop-up it usually opens from, so it covers that
      // one exactly: one X and one scrollbar in view, not two side by side.
      child: SizedBox(
        width: 720,
        height: math.min(720, MediaQuery.sizeOf(c).height - 48),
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
  final _historyScroll = ScrollController();
  // 0: write a message, 1: earlier messages.
  int _tab = 0;
  // Earlier messages come ten to a page, newest first, however many there are
  // (see message_pages.dart): page [_pageNo], reached by [_jump] from [_at].
  static const _page = 10;
  String _filter = 'all';
  int _pageNo = 0;
  PageJump _jump = PageJump.first;
  int _take = _page;
  DocumentSnapshot? _at;
  // The page on screen, to move on from; and how many messages match the filter.
  List<QueryDocumentSnapshot<Map<String, dynamic>>> _shown = const [];
  int? _count;
  late Stream<QuerySnapshot<Map<String, dynamic>>> _history;
  // Every message to this tenancy, for the tab's label.
  late Future<int?> _allCount;
  final _open = <String>{};
  String? _phone, _email, _paybill, _template, _error;
  bool _loaded = false, _busy = false, _sms = true, _byEmail = false;

  String get _leaseId => widget.unit.leaseId!;

  @override
  void initState() {
    super.initState();
    _refresh();
    _countAll();
    _load();
  }

  void _countAll() => _allCount = widget.agency
      .collection('messages')
      .where('leaseId', isEqualTo: _leaseId)
      .count()
      .get()
      .then<int?>((a) => a.count)
      .catchError((_) => null);

  Query<Map<String, dynamic>> _base() {
    Query<Map<String, dynamic>> q = widget.agency.collection('messages').where('leaseId', isEqualTo: _leaseId);
    final f = _messageFilters.firstWhere((f) => f.key == _filter);
    if (f.kinds != null) q = q.where('kind', whereIn: f.kinds);
    if (f.key == 'failed') q = q.where('status', isEqualTo: 'failed');
    return q.orderBy('createdAt', descending: true);
  }

  /// Opens the page that [_jump] points at, and (for a new list) counts it.
  void _refresh({bool recount = true}) {
    final base = _base();
    final q = switch (_jump) {
      PageJump.first || PageJump.upTo => base.limit(_take),
      PageJump.after => base.startAfterDocument(_at!).limit(_take),
      PageJump.before => base.endBeforeDocument(_at!).limitToLast(_take),
      PageJump.last => base.limitToLast(_take),
    };
    _history = q.liveSnapshots();
    if (recount) {
      _count = null;
      base.count().get().then((a) {
        if (mounted) setState(() => _count = a.count);
      }).catchError((_) {});
    }
  }

  void _setFilter(String key) => setState(() {
        _filter = key;
        _pageNo = 0;
        _jump = PageJump.first;
        _take = _page;
        _shown = const [];
        _open.clear();
        _refresh();
      });

  void _goTo(int to) {
    final r = pageRequest(from: _pageNo, to: to, total: _count, size: _page, shown: _shown.length);
    setState(() {
      _at = switch (r.jump) {
        PageJump.after => _shown.last,
        PageJump.before => _shown.first,
        _ => null,
      };
      _jump = r.jump;
      _take = r.count;
      _pageNo = to;
      _open.clear();
      _refresh(recount: false);
    });
    if (_historyScroll.hasClients) _historyScroll.jumpTo(0);
  }

  @override
  void dispose() {
    _historyScroll.dispose();
    _text.dispose();
    _subject.dispose();
    super.dispose();
  }

  void _showTab(int tab) {
    if (tab != _tab) setState(() => _tab = tab);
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
        _countAll();
        // Back to the newest page, where the message just sent shows.
        _pageNo = 0;
        _jump = PageJump.first;
        _take = _page;
        _shown = const [];
        _refresh();
      });
      messenger.showSnackBar(SnackBar(content: Text('${widget.unit.code}: ${said[0].toUpperCase()}${said.substring(1)}.')));
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.plain);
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
      padding: EdgeInsets.fromLTRB(20, phone ? 0 : 16, phone ? 8 : PopupGeometry.closeInset, 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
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
        if (!phone) const PopupCloseButton(),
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

    final filters = Wrap(spacing: 6, runSpacing: 6, children: [
      for (final f in _messageFilters)
        ChoiceChip(
          key: Key('msg-filter-${f.key}'),
          label: Text(f.label),
          selected: _filter == f.key,
          showCheckmark: false,
          visualDensity: VisualDensity.compact,
          onSelected: (_) => _setFilter(f.key),
        ),
    ]);

    // Earlier messages: the filters and the pager stay put at the top; only the
    // page of messages under them scrolls.
    final earlier = StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _history,
      builder: (context, snap) {
        Widget list;
        var page = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
        if (snap.hasError) {
          list = Text('${snap.error}', style: t.bodySmall);
        } else if (!snap.hasData) {
          list = const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()));
        } else {
          final docs = snap.data!.docs;
          page = _jump == PageJump.upTo && docs.length > _page ? docs.sublist(docs.length - _page) : docs;
          if (page.isEmpty) {
            list = Padding(
              padding: const EdgeInsets.symmetric(vertical: 32),
              child: Column(children: [
                Icon(Icons.forum_outlined, size: 32, color: b.textMuted),
                const SizedBox(height: 8),
                Text(_filter == 'all' ? 'No messages to this tenant yet.' : 'No messages of this kind.',
                    style: t.bodyMedium?.copyWith(color: b.textMuted)),
              ]),
            );
          } else {
            // A heading for each month, so a long history is easy to find your way in.
            String? month;
            list = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final d in page) ...[
                if (_monthOf(d.data()) != month)
                  Padding(
                    padding: EdgeInsets.only(top: month == null ? 0 : 8, bottom: 6),
                    child: Text(month = _monthOf(d.data()),
                        style: t.labelMedium?.copyWith(color: b.textMuted, fontWeight: FontWeight.w700, letterSpacing: 0.3)),
                  ),
                _Bubble(
                  d.data(),
                  key: ValueKey(d.id),
                  open: _open.contains(d.id),
                  onTap: () => setState(() => _open.contains(d.id) ? _open.remove(d.id) : _open.add(d.id)),
                ),
              ],
            ]);
          }
        }
        _shown = page;
        // Until the count arrives, the pager offers the next page when this one is full.
        final start = _pageNo * _page;
        final total = _count ?? start + page.length + (page.length == _page ? 1 : 0);
        final slice = PageSlice<Object?>(page,
            page: _pageNo, pages: pageCount(total, _page), start: start, total: total, size: _page);
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: EdgeInsets.fromLTRB(20, 12, phone ? 20 : PopupGeometry.gutter, 0),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              filters,
              if (page.isNotEmpty)
                PagerBar(slice: slice, noun: 'messages', dense: phone, onPage: _goTo)
              else
                const SizedBox(height: 8),
            ]),
          ),
          const Divider(height: 1),
          Expanded(
            child: popupLane(
              phone,
              ListView(
                controller: _historyScroll,
                padding: EdgeInsets.fromLTRB(20, 12, phone ? 20 : 0, 24),
                children: [list],
              ),
            ),
          ),
        ]);
      },
    );

    // Two tabs: writing a message, and the messages already sent. The tab row
    // stays put under the header; only the part below it scrolls.
    final tabs = FutureBuilder<int?>(
      future: _allCount,
      builder: (context, snap) {
        final n = snap.data;
        return Padding(
          padding: EdgeInsets.fromLTRB(20, 4, phone ? 20 : 24, 12),
          child: SegmentedButton<int>(
            key: const Key('msg-tabs'),
            showSelectedIcon: false,
            segments: [
              const ButtonSegment(value: 0, icon: Icon(Icons.edit_outlined, size: 18), label: Text('Write')),
              ButtonSegment(
                value: 1,
                icon: const Icon(Icons.history_rounded, size: 18),
                label: Text(n == null || n == 0 ? (phone ? 'Earlier' : 'Earlier messages') : (phone ? 'Earlier ($n)' : 'Earlier messages ($n)')),
              ),
            ],
            selected: {_tab},
            onSelectionChanged: (v) => _showTab(v.first),
          ),
        );
      },
    );

    // Each tab has its own scrolling part, with its scrollbar in a lane under the X.
    Widget body = _tab == 0
        ? popupLane(
            phone,
            ListView(padding: EdgeInsets.fromLTRB(20, 16, phone ? 20 : 0, 24), children: [compose]),
          )
        : earlier;
    body = KeyedSubtree(key: ValueKey('tab-$_tab'), child: body);
    if (!phone) body = Padding(padding: const EdgeInsets.only(right: PopupGeometry.closeInset), child: body);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      header,
      tabs,
      const Divider(height: 1),
      Expanded(child: body),
    ]);
  }
}

/// One earlier message: what kind, how it went, when, and the text.
class _Bubble extends StatelessWidget {
  final Map<String, dynamic> m;
  final bool open;
  final VoidCallback onTap;
  const _Bubble(this.m, {super.key, required this.open, required this.onTap});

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
      'tenancy_notice' => 'Tenancy notice',
      'deposit' => 'Deposit',
      'tenancy_terms' => 'Rent or lease change',
      'tenant_statement' => 'Statement',
      'due_soon' => 'Reminder: due in 3 days',
      'overdue_1' => 'Reminder: 1 day overdue',
      'overdue_5' => 'Reminder: 5 days overdue',
      _ => '${m['kind'] ?? 'Message'}',
    };
    final status = '${m['status'] ?? ''}';
    final statusColor = switch (status) { 'sent' || 'delivered' => b.success, 'failed' => b.danger, _ => b.textMuted };
    final text = '${m['text'] ?? ''}';
    // Two lines until tapped, so a long list of invoices and reminders stays easy to scan.
    final body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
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
        Text(text, style: t.bodyMedium, maxLines: open ? null : 2, overflow: open ? null : TextOverflow.ellipsis),
        if (status == 'failed' && m['error'] != null)
          Text('${m['error']}', style: t.bodySmall?.copyWith(color: b.danger)),
      ]);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: m['kind'] == 'direct' ? b.primarySoft.withValues(alpha: 0.5) : b.surfaceAlt,
        borderRadius: BorderRadius.circular(b.radiusMd),
        child: InkWell(
          borderRadius: BorderRadius.circular(b.radiusMd),
          onTap: onTap,
          child: Padding(padding: const EdgeInsets.all(12), child: body),
        ),
      ),
    );
  }
}

final _monthName = DateFormat('MMMM yyyy');

/// "December 2026" for a message, from its createdAt.
String _monthOf(Map<String, dynamic> m) {
  final d = DateTime.tryParse('${m['createdAt'] ?? ''}');
  return d == null ? 'Earlier' : _monthName.format(d.toLocal());
}

/// The filters above earlier messages. [kinds] null means any kind.
class _MessageFilter {
  const _MessageFilter(this.key, this.label, [this.kinds]);
  final String key, label;
  final List<String>? kinds;
}

const _messageFilters = [
  _MessageFilter('all', 'All'),
  _MessageFilter('office', 'From the office',
      ['direct', 'former_tenant', 'notice', 'tenancy_notice', 'deposit', 'tenant_statement']),
  _MessageFilter('bills', 'Bills and invoices', ['invoice', 'bill']),
  _MessageFilter('reminders', 'Reminders', ['due_soon', 'overdue_1', 'overdue_5']),
  _MessageFilter('receipts', 'Receipts', ['receipt']),
  _MessageFilter('failed', 'Not delivered'),
];
