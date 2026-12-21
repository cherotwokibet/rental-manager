import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import 'models.dart';
import 'ui/format.dart';
import 'ui/pager.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

// The Unmatched payments page as a pure view: no Firebase here, so it can be
// previewed and widget-tested. inbox.dart feeds it from Firestore and the
// matching functions.
//
// How it works (the bank-feed pattern: suggest, check, one tap):
//  - every payment shows the units it most likely belongs to, with the reasons
//    (account typed, name, last phone digits, amount, matched before);
//  - "Match to SC-102" asks once, showing where the money goes;
//  - one payment for several units is split; money that is not ours is set aside
//    with a reason and can be reopened; matched and set-aside payments keep who and when;
//  - when several payments have a strong match, they can be matched together.

/// A payment in the inbox.
class InboxItem {
  const InboxItem({
    required this.id,
    this.name = '',
    this.accountTyped,
    this.amountCents,
    this.amountAsRead,
    this.receipts = const [],
    this.source = '',
    this.landlordId,
    this.createdAt,
    this.paidAt,
    this.status = 'open',
    this.flags = const [],
    this.phoneLast3,
    this.matchedTo = const [],
    this.ignoreReason,
    this.ignoreNote,
    this.resolvedAt,
    this.resolvedBy,
  });

  factory InboxItem.fromMap(String id, Map<String, dynamic> d) => InboxItem(
        id: id,
        name: (d['nameAsWritten'] as String?) ?? '',
        accountTyped: d['accountAsTyped'] as String?,
        amountCents: (d['amountCents'] as num?)?.toInt(),
        amountAsRead: d['amountAsRead'],
        receipts: ((d['receipts'] as List?) ?? const []).cast<String>(),
        source: (d['source'] as String?) ?? '',
        landlordId: d['landlordId'] as String?,
        createdAt: d['createdAt'] as String?,
        paidAt: d['paidAt'] as String?,
        status: (d['status'] as String?) ?? 'open',
        flags: ((d['flags'] as List?) ?? const []).cast<String>(),
        phoneLast3: d['phoneLast3'] as String?,
        matchedTo: [
          for (final m in (d['matchedTo'] as List?) ?? const [])
            MatchPart(unitId: m['unitId'], leaseId: m['leaseId'], amountCents: (m['amountCents'] as num?)?.toInt() ?? 0),
          if (d['matchedTo'] == null && d['status'] == 'matched' && d['matchedPaymentId'] != null)
            MatchPart(unitId: '', amountCents: (d['amountCents'] as num?)?.toInt() ?? 0),
        ],
        ignoreReason: d['ignoreReason'] as String?,
        ignoreNote: d['ignoreNote'] as String?,
        resolvedAt: d['resolvedAt'] as String?,
        resolvedBy: d['resolvedBy'] as String?,
      );

  final String id, name, source, status;
  final String? accountTyped, landlordId, createdAt, paidAt, phoneLast3, ignoreReason, ignoreNote, resolvedAt, resolvedBy;
  final int? amountCents;
  final Object? amountAsRead;
  final List<String> receipts, flags;
  final List<MatchPart> matchedTo;

  bool get isOpen => status == 'open' || status == 'matching';
  bool get amountUnknown => amountCents == null;
  bool get fromMpesa => source.startsWith('M-Pesa');
  String get when => paidAt ?? createdAt ?? '';
  int daysWaiting(DateTime now) {
    final d = DateTime.tryParse(when);
    return d == null ? 0 : now.difference(d).inDays;
  }
}

/// A suggested unit for a payment, from the getInboxSuggestions function.
class MatchSuggestion {
  const MatchSuggestion({
    required this.unitId,
    required this.leaseId,
    this.former = false,
    this.tenantName = '',
    this.propertyName = '',
    this.rentCents = 0,
    this.owedCents = 0,
    this.score = 0,
    this.level = 'possible',
    this.reasons = const [],
    this.splitWith,
  });
  factory MatchSuggestion.fromMap(Map m) => MatchSuggestion(
        unitId: m['unitId'],
        leaseId: m['leaseId'],
        former: m['former'] == true,
        tenantName: m['tenantName'] ?? '',
        propertyName: m['propertyName'] ?? '',
        rentCents: (m['rentCents'] as num?)?.toInt() ?? 0,
        owedCents: (m['owedCents'] as num?)?.toInt() ?? 0,
        score: (m['score'] as num?)?.toInt() ?? 0,
        level: m['level'] ?? 'possible',
        reasons: ((m['reasons'] as List?) ?? const []).cast<String>(),
        splitWith: m['splitWith'] as String?,
      );
  final String unitId, leaseId, tenantName, propertyName, level;
  /// Another suggested unit whose rent, with this one's, adds up to the payment.
  final String? splitWith;
  final bool former;
  final int rentCents, owedCents, score;
  final List<String> reasons;
  bool get strong => level == 'strong';
}

/// Where (part of) a payment goes: a unit's current tenancy, or a named tenancy.
class MatchPart {
  const MatchPart({required this.unitId, this.leaseId, required this.amountCents, this.label});
  final String unitId;
  final String? leaseId;
  final int amountCents;
  /// Who that is, for the confirm step ("Amani Demo", "Former tenant").
  final String? label;
  MatchPart withAmount(int c) => MatchPart(unitId: unitId, leaseId: leaseId, amountCents: c, label: label);
  Map<String, dynamic> toJson() => {'unitId': unitId, if (leaseId != null) 'leaseId': leaseId, 'amountKes': amountCents / 100};
}

const ignoreReasons = {
  'refunded': 'Sent back to the payer',
  'wrong_paybill': 'Not for this agency or landlord',
  'duplicate': 'Already recorded (duplicate)',
  'not_rent': 'Not rent (e.g. a supplier refund)',
  'other': 'Other',
};

typedef MatchFn = Future<String?> Function(InboxItem item, List<MatchPart> parts, {int? totalCents, bool rememberAccount});
typedef IgnoreFn = Future<String?> Function(InboxItem item, String reason, String note);
typedef ReopenFn = Future<String?> Function(InboxItem item);

enum InboxTab { open, matched, ignored }

enum InboxSort { oldest, largest, bestMatch }

Color levelColor(BuildContext context, String level) => switch (level) {
      'strong' => context.brand.success,
      'likely' => context.brand.accentText,
      _ => context.brand.textMuted,
    };
String levelLabel(String level) => switch (level) {
      'strong' => 'Strong match',
      'likely' => 'Likely',
      _ => 'Possible',
    };

final _when = DateFormat('d MMM, HH:mm');
String _stamp(String? iso) {
  final d = DateTime.tryParse(iso ?? '');
  return d == null ? '' : _when.format(d.toUtc().add(const Duration(hours: 3)));
}

class InboxView extends StatefulWidget {
  const InboxView({
    super.key,
    required this.items,
    required this.suggestions,
    required this.units,
    required this.onMatch,
    required this.onIgnore,
    required this.onReopen,
    this.suggestionsLoading = false,
    this.suggestionsError,
    this.now,
    this.whoIs,
  });
  final List<InboxItem> items;
  final Map<String, List<MatchSuggestion>> suggestions;
  final List<Unit> units;
  final MatchFn onMatch;
  final IgnoreFn onIgnore;
  final ReopenFn onReopen;
  final bool suggestionsLoading;
  final String? suggestionsError;
  final DateTime? now;
  /// A user id as a name ("you", an email); the id itself if unknown.
  final String Function(String uid)? whoIs;

  @override
  State<InboxView> createState() => _InboxViewState();
}

class _InboxViewState extends State<InboxView> {
  InboxTab _tab = InboxTab.open;
  InboxSort _sort = InboxSort.oldest;
  String _q = '';
  bool _strongOnly = false;
  final _busy = <String>{};

  DateTime get _now => widget.now ?? DateTime.now();
  List<MatchSuggestion> _sugg(InboxItem i) => widget.suggestions[i.id] ?? const [];
  MatchSuggestion? _ready(InboxItem i) {
    final s = _sugg(i);
    return s.isNotEmpty && s.first.strong && !i.amountUnknown ? s.first : null;
  }

  bool _hit(InboxItem i) {
    if (_q.isEmpty) return true;
    final q = _q.toLowerCase();
    final amt = i.amountCents == null ? '' : '${i.amountCents! ~/ 100}';
    return [i.name, i.accountTyped ?? '', ...i.receipts, amt, i.source, for (final p in i.matchedTo) p.unitId]
        .any((s) => s.toLowerCase().contains(q.replaceAll(',', '')));
  }

  @override
  Widget build(BuildContext context) {
    final open = widget.items.where((i) => i.isOpen).toList();
    final matched = widget.items.where((i) => i.status == 'matched').toList();
    final ignored = widget.items.where((i) => i.status == 'ignored').toList();
    final waitingCents = open.fold<int>(0, (s, i) => s + (i.amountCents ?? 0));
    final oldest = open.fold<int>(0, (m, i) => i.daysWaiting(_now) > m ? i.daysWaiting(_now) : m);
    final ready = open.where((i) => _ready(i) != null).toList();

    var list = switch (_tab) { InboxTab.open => open, InboxTab.matched => matched, InboxTab.ignored => ignored }.where(_hit).toList();
    if (_tab == InboxTab.open && _strongOnly) list = list.where((i) => _ready(i) != null).toList();
    int cmpWhen(InboxItem a, InboxItem b) => a.when.compareTo(b.when);
    list.sort(switch ((_tab, _sort)) {
      (InboxTab.open, InboxSort.largest) => (a, b) => (b.amountCents ?? 0).compareTo(a.amountCents ?? 0),
      (InboxTab.open, InboxSort.bestMatch) => (a, b) {
          final sa = _sugg(a).isEmpty ? 0 : _sugg(a).first.score, sb = _sugg(b).isEmpty ? 0 : _sugg(b).first.score;
          return sb.compareTo(sa);
        },
      (InboxTab.open, _) => cmpWhen,
      _ => (a, b) => (b.resolvedAt ?? '').compareTo(a.resolvedAt ?? ''),
    });

    final phone = isPhone(context);
    return ListView(padding: pagePadding(context), children: [
      PageHeader(
        title: 'Unmatched payments',
        subtitle: 'Money that came in without a unit we could place it on. Check the suggested unit and match it, '
            'split it, or set it aside.',
        leading: StatusPill(label: '${open.length}', color: Theme.of(context).colorScheme.primary),
      ),
      StatGrid(maxAcross: 3, children: [
        StatCard(
          icon: Icons.move_to_inbox_outlined,
          label: 'Waiting to be matched',
          value: '${open.length}',
          caption: open.isEmpty ? 'All clear' : '${kes(waitingCents)} not on any tenant yet',
          tone: open.isEmpty ? StatTone.good : StatTone.attention,
          onTap: () => setState(() {
            _tab = InboxTab.open;
            _strongOnly = false;
          }),
        ),
        StatCard(
          icon: Icons.hourglass_bottom_outlined,
          label: 'Oldest waiting',
          value: open.isEmpty ? '–' : (oldest == 0 ? 'Today' : '$oldest day${oldest == 1 ? '' : 's'}'),
          caption: oldest > 7 ? 'The tenant may be shown as owing' : 'Tenants see their balance once matched',
          tone: oldest > 7 ? StatTone.bad : StatTone.normal,
          onTap: () => setState(() {
            _tab = InboxTab.open;
            _sort = InboxSort.oldest;
            _strongOnly = false;
          }),
        ),
        StatCard(
          icon: Icons.auto_awesome_outlined,
          label: 'Strong matches',
          value: '${ready.length}',
          caption: ready.isEmpty ? 'None ready to match in one go' : 'Ready to check and match',
          tone: ready.isEmpty ? StatTone.normal : StatTone.good,
          onTap: () => setState(() {
            _tab = InboxTab.open;
            _strongOnly = true;
          }),
        ),
      ]),
      SizedBox(height: phone ? 14 : 20),
      Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
        SegmentedButton<InboxTab>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: InboxTab.open, label: Text('To match (${open.length})')),
            ButtonSegment(value: InboxTab.matched, label: Text('Matched (${matched.length})')),
            ButtonSegment(value: InboxTab.ignored, label: Text('Set aside (${ignored.length})')),
          ],
          selected: {_tab},
          onSelectionChanged: (s) => setState(() {
            _tab = s.first;
            _strongOnly = false;
          }),
        ),
        SizedBox(
          width: phone ? double.infinity : 300,
          child: TextField(
            decoration: toolbarInput(context, hint: 'Search name, receipt, amount, unit', icon: Icons.search),
            onChanged: (v) => setState(() => _q = v.trim()),
          ),
        ),
        if (_tab == InboxTab.open)
          DropdownButtonHideUnderline(
            child: DropdownButton<InboxSort>(
              value: _sort,
              borderRadius: BorderRadius.circular(12),
              items: const [
                DropdownMenuItem(value: InboxSort.oldest, child: Text('Oldest first')),
                DropdownMenuItem(value: InboxSort.largest, child: Text('Largest first')),
                DropdownMenuItem(value: InboxSort.bestMatch, child: Text('Best match first')),
              ],
              onChanged: (v) => setState(() => _sort = v!),
            ),
          ),
      ]),
      const SizedBox(height: 16),
      if (_tab == InboxTab.open && ready.length >= 2) ...[_bulkBanner(context, ready), const SizedBox(height: 12)],
      if (_tab == InboxTab.open && widget.suggestionsError != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text('Suggestions could not load: ${widget.suggestionsError}. You can still choose units by hand.',
              style: TextStyle(color: context.brand.danger)),
        ),
      if (_strongOnly)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: InputChip(label: const Text('Strong matches only'), onDeleted: () => setState(() => _strongOnly = false)),
          ),
        ),
      if (list.isEmpty)
        Panel(
          child: EmptyState(
            icon: Icons.done_all,
            line: _q.isNotEmpty
                ? 'Nothing matches "$_q".'
                : switch (_tab) {
                    InboxTab.open => 'Nothing waiting. Every payment is on a tenant.',
                    InboxTab.matched => 'No payments matched from here yet.',
                    InboxTab.ignored => 'Nothing set aside.',
                  },
          ),
        ),
      if (list.isNotEmpty)
        PagedColumn(
          id: 'inbox',
          items: list,
          noun: 'payments',
          signature: (_tab, _q, _strongOnly),
          itemBuilder: (context, i, _) => Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: switch (_tab) {
              InboxTab.open => _openCard(context, i),
              _ => _doneCard(context, i),
            },
          ),
        ),
    ]);
  }

  // ---------------------------------------------------------------- open card
  Widget _openCard(BuildContext context, InboxItem i) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final phone = isPhone(context);
    final sugg = _sugg(i);
    final days = i.daysWaiting(_now);
    final busy = _busy.contains(i.id) || i.status == 'matching';
    final amount = Column(crossAxisAlignment: phone ? CrossAxisAlignment.start : CrossAxisAlignment.end, children: [
      Text(i.amountUnknown ? 'Amount unknown' : kes(i.amountCents!),
          style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700, color: i.amountUnknown ? b.danger : null)),
      Text(i.when.isEmpty ? '' : 'Paid ${friendlyDay(i.when)}', style: t.bodySmall),
    ]);
    final facts = Wrap(spacing: 6, runSpacing: 6, children: [
      for (final r in i.receipts) _Fact(icon: Icons.receipt_long_outlined, text: r, mono: true),
      _Fact(
        icon: Icons.keyboard_outlined,
        text: (i.accountTyped ?? '').trim().isEmpty ? (i.fromMpesa ? 'No account typed' : 'No room on the sheet') : 'Typed "${i.accountTyped}"',
      ),
      if (i.phoneLast3 != null) _Fact(icon: Icons.phone_iphone, text: 'Phone ends ${i.phoneLast3}'),
      // Where it came from matters less on a small screen; the receipt and what was typed come first.
      if (!phone) _Fact(icon: i.fromMpesa ? Icons.account_balance_outlined : Icons.table_chart_outlined, text: i.source),
      if (days >= 1) _Fact(icon: Icons.schedule, text: 'Waiting $days day${days == 1 ? '' : 's'}', warn: days > 7),
    ]);

    return Panel(
      padding: EdgeInsets.all(phone ? 14 : 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _Bubble(icon: Icons.payments_outlined, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(i.name.isEmpty ? '(no name)' : _titleCase(i.name), style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              if (phone) ...[amount, const SizedBox(height: 8)],
              facts,
            ]),
          ),
          if (!phone) ...[const SizedBox(width: 16), amount],
        ]),
        if (i.flags.contains('amount_looks_like_phone'))
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text('The amount column held ${i.amountAsRead}, which looks like a phone number. Check the original sheet and type the amount when matching.',
                style: t.bodySmall?.copyWith(color: b.danger)),
          ),
        const SizedBox(height: 14),
        const Divider(height: 1),
        const SizedBox(height: 12),
        if (widget.suggestionsLoading && sugg.isEmpty)
          Row(children: [
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 10),
            Text('Looking for the tenant…', style: t.bodySmall),
          ])
        else if (sugg.isEmpty)
          Text('No unit looks like this payer. Choose a unit by hand, or set it aside if it is not rent.',
              style: t.bodyMedium?.copyWith(color: b.textMuted))
        else ...[
          Text(sugg.length == 1 ? 'Suggested unit' : 'Suggested units, best first',
              style: t.labelMedium?.copyWith(color: b.textMuted, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          if (sugg.first.splitWith != null) _splitHint(context, i, sugg.first, busy: busy),
          for (final (n, s) in sugg.indexed) _suggestionRow(context, i, s, best: n == 0 && s.splitWith == null, busy: busy),
        ],
        const SizedBox(height: 6),
        Wrap(spacing: 4, runSpacing: 0, children: [
          TextButton.icon(
            onPressed: busy ? null : () => _chooseUnit(context, i),
            icon: const Icon(Icons.search, size: 18),
            label: Text(sugg.isEmpty ? 'Choose a unit' : 'Choose another unit'),
          ),
          TextButton.icon(
            onPressed: busy ? null : () => _split(context, i),
            icon: const Icon(Icons.call_split, size: 18),
            label: const Text('Split across units'),
          ),
          TextButton.icon(
            onPressed: busy ? null : () => _ignore(context, i),
            icon: const Icon(Icons.block_outlined, size: 18),
            label: const Text('Set aside'),
          ),
        ]),
      ]),
    );
  }

  Widget _suggestionRow(BuildContext context, InboxItem i, MatchSuggestion s, {required bool best, required bool busy}) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final phone = isPhone(context);
    final c = levelColor(context, s.level);
    final label = s.former ? 'Former tenancy ${s.leaseId}' : s.unitId;
    final button = best
        ? FilledButton.icon(
            onPressed: busy ? null : () => _confirm(context, i, [_partFrom(i, s)]),
            icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.check, size: 18),
            label: Text('Match to ${s.unitId}'),
          )
        : OutlinedButton(onPressed: busy ? null : () => _confirm(context, i, [_partFrom(i, s)]), child: Text('Match to ${s.unitId}'));
    final body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text(s.tenantName.isEmpty ? '(no name)' : s.tenantName, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        StatusPill(label: levelLabel(s.level), color: c),
        if (s.former) StatusPill(label: 'Former tenant', color: b.textMuted),
      ]),
      const SizedBox(height: 2),
      Text(
        [
          if (s.former) label,
          s.propertyName,
          if (s.rentCents > 0) 'rent ${kes(s.rentCents)}',
          s.owedCents > 0 ? 'owes ${kes(s.owedCents)}' : (s.owedCents < 0 ? 'in credit ${kes(-s.owedCents)}' : 'paid up'),
        ].where((x) => x.isNotEmpty).join(' · '),
        style: t.bodySmall,
      ),
      const SizedBox(height: 6),
      for (final r in s.reasons)
        Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(r.contains('fits almost as well') ? Icons.warning_amber_rounded : Icons.check_circle_outline,
                size: 15, color: r.contains('fits almost as well') ? b.warning : c),
            const SizedBox(width: 6),
            Expanded(child: Text(r, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurface))),
          ]),
        ),
    ]);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: EdgeInsets.all(phone ? 10 : 12),
      decoration: BoxDecoration(
        color: best ? c.withValues(alpha: 0.05) : null,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: best ? c.withValues(alpha: 0.35) : Theme.of(context).colorScheme.outlineVariant),
      ),
      child: phone
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [CodeBadge(s.unitId, width: 70), const SizedBox(width: 10), Expanded(child: body)]),
              const SizedBox(height: 8),
              button,
            ])
          : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              CodeBadge(s.unitId, width: 76),
              const SizedBox(width: 12),
              Expanded(child: body),
              const SizedBox(width: 12),
              button,
            ]),
    );
  }

  Widget _splitHint(BuildContext context, InboxItem i, MatchSuggestion s, {required bool busy}) {
    final b = context.brand;
    final t = Theme.of(context).textTheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: b.accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: b.accent.withValues(alpha: 0.45)),
      ),
      child: Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, alignment: WrapAlignment.spaceBetween, children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.call_split, color: b.accentText),
          const SizedBox(width: 8),
          Flexible(
            child: Text('Looks like one payment for ${s.unitId} and ${s.splitWith}: their rents add up to it.',
                style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
          ),
        ]),
        FilledButton.icon(
          onPressed: busy ? null : () => _split(context, i),
          icon: const Icon(Icons.call_split, size: 18),
          label: Text('Split between ${s.unitId} and ${s.splitWith}'),
        ),
      ]),
    );
  }

  MatchPart _partFrom(InboxItem i, MatchSuggestion s) => MatchPart(
        unitId: s.unitId,
        leaseId: s.former ? s.leaseId : null,
        amountCents: i.amountCents ?? 0,
        label: s.former ? '${s.tenantName} (former tenant)' : s.tenantName,
      );

  // ---------------------------------------------------------------- done card
  Widget _doneCard(BuildContext context, InboxItem i) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final matched = i.status == 'matched';
    final who = i.resolvedBy == null ? '' : (widget.whoIs?.call(i.resolvedBy!) ?? i.resolvedBy!);
    final byLine = [if (who.isNotEmpty) 'by $who', if (i.resolvedAt != null) _stamp(i.resolvedAt)].join(' · ');
    return Panel(
      padding: const EdgeInsets.all(16),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _Bubble(icon: matched ? Icons.check : Icons.block_outlined, color: matched ? b.success : b.textMuted),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text(i.name.isEmpty ? '(no name)' : _titleCase(i.name), style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              Text(i.amountUnknown ? '' : kes(i.amountCents!), style: t.titleSmall),
            ]),
            const SizedBox(height: 4),
            if (matched)
              for (final p in i.matchedTo)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Row(children: [
                    if (p.unitId.isNotEmpty) ...[CodeBadge(p.unitId, width: 64), const SizedBox(width: 8)],
                    Expanded(
                      child: Text(
                        p.unitId.isEmpty
                            ? 'Matched'
                            : '${kes(p.amountCents)}${p.leaseId != null ? ' · tenancy ${p.leaseId}' : ''}',
                        style: t.bodySmall,
                      ),
                    ),
                  ]),
                )
            else
              Text('${ignoreReasons[i.ignoreReason] ?? 'Set aside'}${(i.ignoreNote ?? '').isNotEmpty ? ': ${i.ignoreNote}' : ''}',
                  style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurface)),
            const SizedBox(height: 4),
            Text([...i.receipts, if (byLine.isNotEmpty) byLine].join(' · '), style: t.bodySmall),
          ]),
        ),
        if (!matched)
          TextButton(
            onPressed: _busy.contains(i.id) ? null : () => _run(context, i, () => widget.onReopen(i), 'Back in To match'),
            child: const Text('Reopen'),
          ),
      ]),
    );
  }

  // ---------------------------------------------------------------- bulk
  Widget _bulkBanner(BuildContext context, List<InboxItem> ready) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final total = ready.fold<int>(0, (s, i) => s + i.amountCents!);
    return Panel(
      color: b.success.withValues(alpha: 0.06),
      padding: const EdgeInsets.all(14),
      child: Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, alignment: WrapAlignment.spaceBetween, children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.auto_awesome, color: b.success),
          const SizedBox(width: 10),
          Flexible(
            child: Text('${ready.length} payments (${kes(total)}) have a strong match.',
                style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
          ),
        ]),
        FilledButton.tonal(onPressed: () => _bulk(context, ready), child: Text('Review and match all ${ready.length}')),
      ]),
    );
  }

  Future<void> _bulk(BuildContext context, List<InboxItem> ready) async {
    final picked = await showDialog<Set<String>>(
      context: context,
      builder: (_) => _BulkDialog(items: ready, best: {for (final i in ready) i.id: _ready(i)!}),
    );
    if (picked == null || picked.isEmpty || !context.mounted) return;
    var ok = 0;
    final failed = <String>[];
    for (final i in ready.where((i) => picked.contains(i.id))) {
      setState(() => _busy.add(i.id));
      final s = _ready(i)!;
      final err = await widget.onMatch(i, [_partFrom(i, s)]);
      if (mounted) setState(() => _busy.remove(i.id));
      err == null ? ok++ : failed.add('${_titleCase(i.name)}: $err');
    }
    if (!context.mounted) return;
    _toast(context, failed.isEmpty ? '$ok payment${ok == 1 ? '' : 's'} matched' : '$ok matched. Not matched: ${failed.join('; ')}');
  }

  // ---------------------------------------------------------------- actions
  Future<void> _confirm(BuildContext context, InboxItem i, List<MatchPart> parts) async {
    final r = await showDialog<(int?, bool)>(context: context, builder: (_) => _ConfirmDialog(item: i, parts: parts));
    if (r == null || !context.mounted) return;
    final (total, remember) = r;
    final ps = parts.length == 1 && total != null ? [parts.first.withAmount(total)] : parts;
    await _run(context, i, () => widget.onMatch(i, ps, totalCents: i.amountUnknown ? total : null, rememberAccount: remember),
        'Matched to ${ps.map((p) => p.unitId).join(' and ')}');
  }

  Future<void> _chooseUnit(BuildContext context, InboxItem i) async {
    final part = await pickUnit(context, units: widget.units, suggestions: _sugg(i), landlordId: i.landlordId);
    if (part == null || !context.mounted) return;
    await _confirm(context, i, [part.withAmount(i.amountCents ?? 0)]);
  }

  Future<void> _split(BuildContext context, InboxItem i) async {
    final r = await showDialog<(List<MatchPart>, int)>(
      context: context,
      builder: (_) => _SplitDialog(item: i, units: widget.units, suggestions: _sugg(i)),
    );
    if (r == null || !context.mounted) return;
    final (parts, total) = r;
    await _run(context, i, () => widget.onMatch(i, parts, totalCents: i.amountUnknown ? total : null),
        'Split across ${parts.map((p) => p.unitId).join(', ')}');
  }

  Future<void> _ignore(BuildContext context, InboxItem i) async {
    final r = await showDialog<(String, String)>(context: context, builder: (_) => _IgnoreDialog(item: i));
    if (r == null || !context.mounted) return;
    await _run(context, i, () => widget.onIgnore(i, r.$1, r.$2), 'Set aside. Find it under "Set aside" to reopen it.');
  }

  Future<void> _run(BuildContext context, InboxItem i, Future<String?> Function() f, String done) async {
    setState(() => _busy.add(i.id));
    final err = await f();
    if (mounted) setState(() => _busy.remove(i.id));
    if (context.mounted) _toast(context, err ?? done, error: err != null);
  }

  void _toast(BuildContext context, String m, {bool error = false}) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(m), backgroundColor: error ? context.brand.danger : null));
}

String _titleCase(String s) => s
    .split(RegExp(r'\s+'))
    .where((w) => w.isNotEmpty)
    .map((w) => w.length <= 1 || w.contains(RegExp(r'\d')) ? w : '${w[0].toUpperCase()}${w.substring(1).toLowerCase()}')
    .join(' ');

class _Bubble extends StatelessWidget {
  const _Bubble({required this.icon, required this.color});
  final IconData icon;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(color: color.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(10)),
        child: Icon(icon, size: 20, color: color),
      );
}

class _Fact extends StatelessWidget {
  const _Fact({required this.icon, required this.text, this.mono = false, this.warn = false});
  final IconData icon;
  final String text;
  final bool mono, warn;
  @override
  Widget build(BuildContext context) {
    final b = context.brand;
    final color = warn ? b.danger : Theme.of(context).colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(6)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 5),
        ConstrainedBox(
          // Room on a phone: page and card padding, the icon bubble, the chip's own icon.
          constraints: BoxConstraints(maxWidth: (MediaQuery.sizeOf(context).width - 160).clamp(80, 300)),
          child: Text(text,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: color, fontWeight: mono ? FontWeight.w600 : null, letterSpacing: mono ? 0.4 : null)),
        ),
      ]),
    );
  }
}

int? _parseKes(String s) {
  final n = double.tryParse(s.replaceAll(',', '').trim());
  return n == null || n <= 0 ? null : (n * 100).round();
}

Widget _dialogFrame(BuildContext context, {required String title, required Widget child, required List<Widget> actions, double width = 520}) {
  final phone = isPhone(context);
  return Dialog(
    insetPadding: EdgeInsets.symmetric(horizontal: phone ? 12 : 40, vertical: 24),
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: Padding(
        padding: EdgeInsets.fromLTRB(phone ? 18 : 24, 14, PopupGeometry.closeInset, 14),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
            const PopupCloseButton(),
          ]),
          const SizedBox(height: 8),
          // Scrollbar in its own lane, straight under the X.
          Flexible(child: PopupBody(child: SingleChildScrollView(child: child))),
          const SizedBox(height: 12),
          Padding(
            padding: EdgeInsets.only(right: phone ? 10 : PopupGeometry.gutter),
            child: Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: actions),
          ),
        ]),
      ),
    ),
  );
}

// ---------------------------------------------------------------- confirm
class _ConfirmDialog extends StatefulWidget {
  const _ConfirmDialog({required this.item, required this.parts});
  final InboxItem item;
  final List<MatchPart> parts;
  @override
  State<_ConfirmDialog> createState() => _ConfirmDialogState();
}

class _ConfirmDialogState extends State<_ConfirmDialog> {
  final _amount = TextEditingController();
  bool _remember = false;
  String? _err;

  // Not for filler like "rent" or "house no": that would send every such payment to one unit (same words as the server).
  static const _filler = {'ROOM', 'RM', 'HSE', 'HOUSE', 'UNIT', 'APT', 'NO', 'NUMBER', 'DOOR', 'SHOP', 'RENT', 'FOR', 'PAY', 'PAYMENT', 'AND'};
  bool get _canRemember {
    final words = (widget.item.accountTyped ?? '').toUpperCase().split(RegExp(r'[^A-Z0-9]+')).where((w) => w.isNotEmpty && !_filler.contains(w));
    return widget.parts.length == 1 && words.isNotEmpty && widget.item.landlordId != null && widget.item.fromMpesa;
  }

  @override
  Widget build(BuildContext context) {
    final i = widget.item;
    final t = Theme.of(context).textTheme;
    final p = widget.parts.first;
    return _dialogFrame(
      context,
      title: 'Match this payment?',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('${_titleCase(i.name)} · ${i.receipts.join(', ')}', style: t.bodyMedium),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: context.brand.surfaceAlt, borderRadius: BorderRadius.circular(10)),
          child: Row(children: [
            CodeBadge(p.unitId, width: 76),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                [if ((p.label ?? '').isNotEmpty) p.label!, if (p.leaseId != null) 'tenancy ${p.leaseId}'].join(' · '),
                style: t.bodyMedium,
              ),
            ),
            if (!i.amountUnknown) Text(kes(i.amountCents!), style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          ]),
        ),
        if (i.amountUnknown) ...[
          TextField(
            controller: _amount,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
            decoration: InputDecoration(labelText: 'Amount paid (KES)', errorText: _err, helperText: 'The original amount is missing; take it from the M-Pesa statement'),
          ),
        ],
        const SizedBox(height: 10),
        Text('It is posted to this tenancy as rent and the tenant\'s balance updates at once. '
            'A posted payment can only be corrected with a reversal, so check the unit.',
            style: t.bodySmall),
        if (_canRemember)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _remember,
            onChanged: (v) => setState(() => _remember = v ?? false),
            title: Text('Next time "${i.accountTyped!.trim()}" is typed on this paybill, send it straight to ${p.unitId}', style: t.bodyMedium),
          ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            int? total;
            if (i.amountUnknown) {
              total = _parseKes(_amount.text);
              if (total == null) return setState(() => _err = 'Type the amount');
            }
            Navigator.pop(context, (total, _remember));
          },
          child: Text('Match to ${p.unitId}'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- bulk
class _BulkDialog extends StatefulWidget {
  const _BulkDialog({required this.items, required this.best});
  final List<InboxItem> items;
  final Map<String, MatchSuggestion> best;
  @override
  State<_BulkDialog> createState() => _BulkDialogState();
}

class _BulkDialogState extends State<_BulkDialog> {
  late final Set<String> _on = {for (final i in widget.items) i.id};
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final total = widget.items.where((i) => _on.contains(i.id)).fold<int>(0, (s, i) => s + i.amountCents!);
    return _dialogFrame(
      context,
      width: 620,
      title: 'Match ${_on.length} payments',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Each goes to its strong match. Untick any you want to check one by one.', style: t.bodySmall),
        const SizedBox(height: 8),
        for (final i in widget.items)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _on.contains(i.id),
            onChanged: (v) => setState(() => v == true ? _on.add(i.id) : _on.remove(i.id)),
            title: Text('${_titleCase(i.name)} → ${widget.best[i.id]!.unitId} (${widget.best[i.id]!.tenantName})', style: t.bodyMedium),
            subtitle: Text('${kes(i.amountCents!)} · ${widget.best[i.id]!.reasons.first}', style: t.bodySmall),
          ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: _on.isEmpty ? null : () => Navigator.pop(context, _on),
          child: Text('Match ${_on.length} (${kes(total)})'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- unit picker
/// Search all units (and former tenancies) for where a payment goes.
Future<MatchPart?> pickUnit(BuildContext context,
        {required List<Unit> units, List<MatchSuggestion> suggestions = const [], String? landlordId}) =>
    showDialog<MatchPart>(context: context, builder: (_) => _UnitPicker(units: units, suggestions: suggestions, landlordId: landlordId));

class _UnitPicker extends StatefulWidget {
  const _UnitPicker({required this.units, required this.suggestions, this.landlordId});
  final List<Unit> units;
  final List<MatchSuggestion> suggestions;
  final String? landlordId;
  @override
  State<_UnitPicker> createState() => _UnitPickerState();
}

class _UnitPickerState extends State<_UnitPicker> {
  String _q = '';
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final q = _q.toLowerCase().replaceAll(RegExp(r'[^a-z0-9 ]'), '');
    bool hit(Unit u) =>
        q.isEmpty ||
        [u.code, u.tenantName ?? '', u.propertyName].any((s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9 ]'), '').contains(q)) ||
        u.code.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '').contains(q.replaceAll(' ', ''));
    final scoped = widget.units.where((u) => u.status != 'archived' && (widget.landlordId == null || u.landlordId == widget.landlordId));
    final rows = <MatchPart>[];
    final sub = <String, String>{};
    for (final u in scoped.where(hit).take(60)) {
      if (u.leaseId != null) {
        final p = MatchPart(unitId: u.code, amountCents: 0, label: u.tenantName ?? '');
        rows.add(p);
        sub['${u.code}/'] = [u.propertyName, if (u.balance.totalCents > 0) 'owes ${kes(u.balance.totalCents)}'].join(' · ');
      }
      if (u.lastLeaseId != null) {
        rows.add(MatchPart(unitId: u.code, leaseId: u.lastLeaseId, amountCents: 0, label: 'Former tenant'));
        sub['${u.code}/${u.lastLeaseId}'] = '${u.propertyName} · tenancy ${u.lastLeaseId}';
      }
    }
    return _dialogFrame(
      context,
      title: 'Choose where this payment goes',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (widget.landlordId != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text("Only this landlord's units: the money is on their paybill.", style: t.bodySmall),
          ),
        TextField(
          autofocus: true,
          decoration: toolbarInput(context, hint: 'Unit, tenant or building', icon: Icons.search),
          onChanged: (v) => setState(() => _q = v.trim()),
        ),
        const SizedBox(height: 8),
        if (_q.isEmpty && widget.suggestions.isNotEmpty) ...[
          Text('Suggested', style: t.labelMedium?.copyWith(color: b.textMuted)),
          for (final s in widget.suggestions)
            _pickRow(context, MatchPart(unitId: s.unitId, leaseId: s.former ? s.leaseId : null, amountCents: 0, label: s.tenantName),
                s.propertyName, pill: levelLabel(s.level), pillColor: levelColor(context, s.level)),
          const Divider(),
        ],
        if (rows.isEmpty) Padding(padding: const EdgeInsets.all(12), child: Text('No let unit or past tenancy matches "$_q".', style: t.bodyMedium)),
        for (final p in rows) _pickRow(context, p, sub['${p.unitId}/${p.leaseId ?? ''}'] ?? ''),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))],
    );
  }

  Widget _pickRow(BuildContext context, MatchPart p, String sub, {String? pill, Color? pillColor}) => ListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        leading: CodeBadge(p.unitId, width: 70),
        title: Row(children: [
          Flexible(child: Text((p.label ?? '').isEmpty ? '(no name)' : p.label!, overflow: TextOverflow.ellipsis)),
          if (pill != null) ...[const SizedBox(width: 8), StatusPill(label: pill, color: pillColor!)],
        ]),
        subtitle: Text(sub),
        onTap: () => Navigator.pop(context, p),
      );
}

// ---------------------------------------------------------------- split
class _SplitDialog extends StatefulWidget {
  const _SplitDialog({required this.item, required this.units, required this.suggestions});
  final InboxItem item;
  final List<Unit> units;
  final List<MatchSuggestion> suggestions;
  @override
  State<_SplitDialog> createState() => _SplitDialogState();
}

class _SplitDialogState extends State<_SplitDialog> {
  late final _total = TextEditingController(text: widget.item.amountUnknown ? '' : '${widget.item.amountCents! ~/ 100}');
  final _rows = <(MatchPart?, TextEditingController)>[];
  String? _err;

  @override
  void initState() {
    super.initState();
    // Start from the two best suggestions, each with its rent, when that adds up.
    final first = widget.suggestions.isEmpty ? null : widget.suggestions.first;
    final partner = first?.splitWith == null ? null : widget.suggestions.where((x) => x.unitId == first!.splitWith).firstOrNull;
    final s = partner != null ? [first!, partner] : widget.suggestions.take(2).toList();
    final total = widget.item.amountCents ?? 0;
    final rentSum = s.fold<int>(0, (a, x) => a + x.rentCents);
    for (final x in s) {
      final part = MatchPart(unitId: x.unitId, leaseId: x.former ? x.leaseId : null, amountCents: 0, label: x.tenantName);
      _rows.add((part, TextEditingController(text: s.length == 2 && rentSum == total ? '${x.rentCents ~/ 100}' : '')));
    }
    while (_rows.length < 2) {
      _rows.add((null, TextEditingController()));
    }
  }

  int get _totalCents => _parseKes(_total.text) ?? 0;
  int get _placed => _rows.fold(0, (s, r) => s + (_parseKes(r.$2.text) ?? 0));

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final left = _totalCents - _placed;
    return _dialogFrame(
      context,
      width: 600,
      title: 'Split across units',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('For one payment that covers several units, e.g. a trader paying for two shops, '
            'or rent plus a former tenancy\'s arrears.', style: t.bodySmall),
        const SizedBox(height: 6),
        if (widget.item.amountUnknown)
          TextField(
            controller: _total,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Total paid (KES)'),
            onChanged: (_) => setState(() {}),
          ),
        for (final (n, r) in _rows.indexed)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(children: [
              Expanded(
                flex: 3,
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(alignment: Alignment.centerLeft, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14)),
                  onPressed: () async {
                    final p = await pickUnit(context, units: widget.units, suggestions: widget.suggestions, landlordId: widget.item.landlordId);
                    if (p != null) setState(() => _rows[n] = (p, r.$2));
                  },
                  child: Text(
                    r.$1 == null ? 'Choose unit' : '${r.$1!.unitId}${(r.$1!.label ?? '').isEmpty ? '' : ' · ${r.$1!.label}'}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: r.$2,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                  decoration: toolbarInput(context, hint: 'KES'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              IconButton(
                tooltip: 'Remove',
                onPressed: _rows.length <= 2 ? null : () => setState(() => _rows.removeAt(n)),
                icon: const Icon(Icons.remove_circle_outline),
              ),
            ]),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _rows.length >= 10 ? null : () => setState(() => _rows.add((null, TextEditingController(text: left > 0 ? '${left ~/ 100}' : '')))),
            icon: const Icon(Icons.add),
            label: const Text('Add a unit'),
          ),
        ),
        Text(
          left == 0 ? 'All ${kes(_totalCents)} placed.' : (left > 0 ? '${kes(left)} still to place' : '${kes(-left)} too much'),
          style: t.bodyMedium?.copyWith(color: left == 0 ? b.success : b.danger, fontWeight: FontWeight.w600),
        ),
        if (_err != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_err!, style: TextStyle(color: b.danger))),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            final parts = <MatchPart>[];
            for (final r in _rows) {
              final c = _parseKes(r.$2.text);
              if (r.$1 == null && c == null) continue;
              if (r.$1 == null) return setState(() => _err = 'Choose a unit for every amount');
              if (c == null) return setState(() => _err = 'Type an amount for ${r.$1!.unitId}');
              parts.add(r.$1!.withAmount(c));
            }
            if (parts.length < 2) return setState(() => _err = 'A split needs at least two units');
            if (_totalCents == 0 || left != 0) return setState(() => _err = 'The parts must add up to the payment');
            Navigator.pop(context, (parts, _totalCents));
          },
          child: const Text('Split and match'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- set aside
class _IgnoreDialog extends StatefulWidget {
  const _IgnoreDialog({required this.item});
  final InboxItem item;
  @override
  State<_IgnoreDialog> createState() => _IgnoreDialogState();
}

class _IgnoreDialogState extends State<_IgnoreDialog> {
  String? _reason;
  final _note = TextEditingController();
  String? _err;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return _dialogFrame(
      context,
      title: 'Set this payment aside?',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('It leaves the To match list and goes on no tenant. You can reopen it later.', style: t.bodySmall),
        const SizedBox(height: 6),
        RadioGroup<String>(
          groupValue: _reason,
          onChanged: (v) => setState(() => _reason = v),
          child: Column(children: [
            for (final e in ignoreReasons.entries)
              RadioListTile<String>(contentPadding: EdgeInsets.zero, dense: true, value: e.key, title: Text(e.value)),
          ]),
        ),
        TextField(controller: _note, decoration: InputDecoration(labelText: 'Note (who, when, refund receipt)', errorText: _err)),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            if (_reason == null) return setState(() => _err = 'Pick a reason');
            if (_reason == 'other' && _note.text.trim().isEmpty) return setState(() => _err = 'Say why');
            Navigator.pop(context, (_reason!, _note.text.trim()));
          },
          child: const Text('Set aside'),
        ),
      ],
    );
  }
}
