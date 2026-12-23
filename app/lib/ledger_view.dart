// A tenancy's ledger as people read a bank statement: newest month first, each
// month with what was owed at its end, charges and payments told apart. Long
// tenancies (years of months) show the latest months and fold the rest.
// Pure view, no Firebase, so it can be previewed and tested.
import 'package:flutter/material.dart';

import 'models.dart';
import 'ui/date_picker.dart' show formatMonth;
import 'ui/format.dart' show friendlyDay, friendlyPeriods;
import 'ui/theme.dart';
import 'ui/widgets.dart' show isPhone;
import 'water.dart' show waterDetail;

class LedgerMonth {
  LedgerMonth(this.period, this.lines, this.closingCents);
  final String period;
  /// Oldest first, as they happened.
  final List<LedgerLine> lines;
  /// What the tenant owed when the month's last line was posted (minus = in credit).
  final int closingCents;
  int get chargedCents => lines.where((l) => l.amountCents > 0).fold(0, (a, l) => a + l.amountCents);
  int get paidCents => -lines.where((l) => l.amountCents < 0).fold(0, (a, l) => a + l.amountCents);
}

/// Months newest first, with the running balance at the end of each.
List<LedgerMonth> ledgerMonths(List<LedgerLine> lines) {
  final sorted = [...lines]..sort((a, b) => '${a.period}${a.effectiveAt}'.compareTo('${b.period}${b.effectiveAt}'));
  final out = <LedgerMonth>[];
  var running = 0;
  for (final l in sorted) {
    running += l.amountCents;
    if (out.isEmpty || out.last.period != l.period) {
      out.add(LedgerMonth(l.period, [l], running));
    } else {
      out[out.length - 1] = LedgerMonth(l.period, [...out.last.lines, l], running);
    }
  }
  return out.reversed.toList();
}

String _accountLabel(String a) => switch (a) {
      'rent' => 'Rent',
      'water' => 'Water',
      'penalty' => 'Late fee',
      'deposit' => 'Deposit',
      'damage' => 'Damage',
      'garbage' => 'Garbage',
      'service' => 'Service charge',
      '' => '',
      _ => a[0].toUpperCase() + a.substring(1),
    };

/// What a line was, in words: "Rent invoice", "Payment", "Late fee".
String ledgerLineTitle(LedgerLine l) {
  final acc = _accountLabel(l.account);
  return switch (l.type) {
    'invoice' => l.account == 'penalty' ? 'Late fee' : '$acc invoice',
    'payment' => acc.isEmpty ? 'Payment' : 'Payment · $acc',
    'opening_balance' => 'Balance brought forward',
    'adjustment' => l.amountCents < 0 ? '$acc credit' : '$acc adjustment',
    'reversal' => 'Reversal',
    _ => l.typeLabel,
  };
}

class LedgerView extends StatefulWidget {
  const LedgerView({super.key, required this.lines, this.monthsShown = 6, this.onPayment});
  final List<LedgerLine> lines;
  /// Months shown before "Show earlier months".
  final int monthsShown;
  /// Opens a payment (to move or reverse it). Without it payments are plain lines.
  final void Function(String paymentId)? onPayment;
  @override
  State<LedgerView> createState() => _LedgerViewState();
}

class _LedgerViewState extends State<LedgerView> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final months = ledgerMonths(widget.lines);
    final reversed = reversedIds(widget.lines);
    if (months.isEmpty) return Text('Nothing on this ledger yet.', style: t.bodyMedium?.copyWith(color: b.textMuted));
    final shown = _all ? months : months.take(widget.monthsShown).toList();
    final hidden = months.length - shown.length;
    final phone = isPhone(context);

    Widget month(LedgerMonth m) {
      final owed = m.closingCents;
      final endColor = owed > 0 ? b.danger : (owed < 0 ? b.info : b.success);
      final endText = owed > 0 ? 'owed ${kes(owed)}' : (owed < 0 ? 'in credit ${kes(-owed)}' : 'paid up');
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(color: Theme.of(context).dividerColor),
            borderRadius: BorderRadius.circular(b.radiusMd),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: b.surfaceAlt,
                borderRadius: BorderRadius.vertical(top: Radius.circular(b.radiusMd)),
              ),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 2,
                children: [
                  Text(formatMonth(m.period), style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                  Text.rich(TextSpan(children: [
                    TextSpan(text: 'End of month: ', style: t.bodySmall?.copyWith(color: b.textMuted)),
                    TextSpan(text: endText, style: t.bodySmall?.copyWith(color: endColor, fontWeight: FontWeight.w700)),
                  ])),
                ],
              ),
            ),
            for (final l in m.lines) _line(context, l, phone, reversed.contains(l.id)),
          ]),
        ),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final m in shown) month(m),
      if (hidden > 0)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('ledger-show-all'),
            onPressed: () => setState(() => _all = true),
            icon: const Icon(Icons.expand_more, size: 18),
            label: Text('Show $hidden earlier month${hidden == 1 ? '' : 's'}'),
          ),
        ),
    ]);
  }

  Widget _line(BuildContext context, LedgerLine l, bool phone, bool reversed) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final paid = l.amountCents < 0;
    final paymentId = widget.onPayment == null ? null : l.paymentId;
    final amount = paid ? '− ${kes(-l.amountCents)}' : kes(l.amountCents);
    // Water says its units, price and meter numbers; the month is the heading above.
    final water = l.type == 'invoice' && l.account == 'water' ? waterDetail(l.description?.trim() ?? '') : '';
    final detail = [
      if (water.isNotEmpty)
        water
      // "Rent November 2026" under "Rent invoice" in November says nothing new.
      else if (l.description != null && l.description!.trim().isNotEmpty && !friendlyPeriods(l.description!).contains(formatMonth(l.period)))
        friendlyPeriods(l.description!.trim())
      // An invoice issued in another month (on the 25th for next month's rent): which month it bills.
      else if (l.type == 'invoice' && l.effectiveAt.length >= 7 && l.effectiveAt.substring(0, 7) != l.period)
        'For ${formatMonth(l.period)}',
      if (l.effectiveAt.length >= 10) friendlyDay(l.effectiveAt),
      if (reversed) 'Reversed',
    ].join(' · ');
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      child: Row(children: [
        Icon(paid ? Icons.south_west : Icons.north_east, size: 16, color: paid ? b.success : b.textMuted),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(ledgerLineTitle(l), style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
            if (detail.isNotEmpty)
              Text(detail, maxLines: phone ? 2 : 1, overflow: TextOverflow.ellipsis, style: t.bodySmall?.copyWith(color: b.textMuted)),
          ]),
        ),
        const SizedBox(width: 12),
        Text(amount,
            style: t.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: reversed ? b.textMuted : (paid ? b.success : null),
                decoration: reversed ? TextDecoration.lineThrough : null,
                fontFeatures: const [FontFeature.tabularFigures()])),
        if (widget.onPayment != null)
          SizedBox(width: 24, child: paymentId == null ? null : Icon(Icons.chevron_right, size: 18, color: b.textMuted)),
      ]),
    );
    if (paymentId == null) return row;
    return InkWell(
      key: Key('payment-line-${l.id}'),
      onTap: () => widget.onPayment!(paymentId),
      child: Tooltip(message: 'Open this payment', child: row),
    );
  }
}

/// Grey placeholder rows while the statement loads, so the page does not jump.
class LedgerLoading extends StatelessWidget {
  const LedgerLoading({super.key});
  @override
  Widget build(BuildContext context) {
    final b = context.brand;
    Widget bar(double w) => Container(
        height: 12, width: w, margin: const EdgeInsets.symmetric(vertical: 6),
        decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(4)));
    return Semantics(
      label: 'Loading statement',
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [bar(140), bar(320), bar(280), bar(300)]),
    );
  }
}
