import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'theme.dart';
import 'widgets.dart';

/// The app's date and month pickers. Every date in the app is chosen through
/// these, so they look the same everywhere: a small branded card on desktop,
/// a bottom sheet on phones, with one-tap shortcuts for the usual choices.

final _long = DateFormat('EEE d MMM yyyy');
final _monthYear = DateFormat('MMMM yyyy');
final _short = DateFormat('d MMM yyyy');

/// 2027-01-14 → "14 Jan 2027", for fields where space is tight.
String formatDayShort(DateTime d) => _short.format(d);

/// 2027-01-14 → "Thu 14 Jan 2027".
String formatDay(DateTime d) => _long.format(d);

/// "2027-01" → "January 2027". Returns the input when it is not a month.
String formatMonth(String ym) {
  final d = parseMonth(ym);
  return d == null ? ym : _monthYear.format(d);
}

/// "YYYY-MM-DD" for storing.
String isoDay(DateTime d) => d.toIso8601String().substring(0, 10);

/// "YYYY-MM" for storing.
String isoMonth(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}';

DateTime? parseDay(String s) => DateTime.tryParse(s.trim());

DateTime? parseMonth(String s) {
  final m = RegExp(r'^(\d{4})-(\d{1,2})$').firstMatch(s.trim());
  if (m == null) return null;
  final month = int.parse(m[2]!);
  if (month < 1 || month > 12) return null;
  return DateTime(int.parse(m[1]!), month);
}

DateTime _today() => DateUtils.dateOnly(DateTime.now());

/// A one-tap choice shown above the calendar, e.g. "In 30 days".
class DateShortcut {
  const DateShortcut(this.label, this.date);
  final String label;
  final DateTime date;

  static DateShortcut today() => DateShortcut('Today', _today());
  static DateShortcut yesterday() => DateShortcut('Yesterday', _today().subtract(const Duration(days: 1)));
  static DateShortcut inDays(int n, [String? label]) =>
      DateShortcut(label ?? 'In $n days', _today().add(Duration(days: n)));
  static DateShortcut endOfMonth([int monthsAhead = 0]) {
    final t = _today();
    return DateShortcut(monthsAhead == 0 ? 'End of this month' : 'End of next month',
        DateTime(t.year, t.month + monthsAhead + 1, 0));
  }

  static DateShortcut firstOfNextMonth() {
    final t = _today();
    return DateShortcut('1st of next month', DateTime(t.year, t.month + 1, 1));
  }

  static DateShortcut monthsFrom(DateTime from, int months, String label) =>
      DateShortcut(label, DateTime(from.year, from.month + months, from.day));
}

/// Opens the date picker. Returns the chosen day, or null when cancelled.
Future<DateTime?> pickDate(
  BuildContext context, {
  required String title,
  DateTime? initial,
  DateTime? first,
  DateTime? last,
  List<DateShortcut> shortcuts = const [],
  String confirmLabel = 'Set date',
}) {
  final f = DateUtils.dateOnly(first ?? DateTime(2020));
  final l = DateUtils.dateOnly(last ?? _today().add(const Duration(days: 3650)));
  var init = DateUtils.dateOnly(initial ?? _today());
  if (init.isBefore(f)) init = f;
  if (init.isAfter(l)) init = l;
  final body = _DatePickerBody(
    title: title,
    initial: init,
    first: f,
    last: l,
    shortcuts: [for (final s in shortcuts) if (!s.date.isBefore(f) && !s.date.isAfter(l)) s],
    confirmLabel: confirmLabel,
  );
  return _present<DateTime>(context, body);
}

/// Opens the month picker. Returns "YYYY-MM", or null when cancelled.
Future<String?> pickMonth(
  BuildContext context, {
  required String title,
  String? initial,
  String confirmLabel = 'Set month',
}) {
  final body = _MonthPickerBody(
    title: title,
    initial: parseMonth(initial ?? '') ?? DateTime(_today().year, _today().month),
    confirmLabel: confirmLabel,
  );
  return _present<String>(context, body);
}

Future<T?> _present<T>(BuildContext context, Widget body) {
  if (isPhone(context)) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (c) => SingleChildScrollView(child: body),
    );
  }
  return showDialog<T>(
    context: context,
    builder: (c) => Dialog(
      insetPadding: const EdgeInsets.all(24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 360), child: SingleChildScrollView(child: body)),
    ),
  );
}

/// Title, the chosen value in large type and a muted line under it.
class _PickerHeader extends StatelessWidget {
  const _PickerHeader({required this.title, required this.value, this.caption, required this.phone});
  final String title, value;
  final String? caption;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, phone ? 0 : 20, 20, 12),
      child: Row(children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(color: b.primarySoft, borderRadius: BorderRadius.circular(b.radiusMd)),
          child: Icon(Icons.event_outlined, color: scheme.primary, size: 22),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title.toUpperCase(), style: t.labelSmall?.copyWith(letterSpacing: 0.8, fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(value, style: t.titleLarge?.copyWith(fontSize: 19, height: 1.2)),
            if (caption != null) Text(caption!, style: t.bodySmall),
          ]),
        ),
      ]),
    );
  }
}

/// Cancel and confirm. Full width on phones.
class _PickerActions extends StatelessWidget {
  const _PickerActions({required this.confirmLabel, required this.onConfirm, required this.phone});
  final String confirmLabel;
  final VoidCallback onConfirm;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    final cancel = OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'));
    final ok = FilledButton(onPressed: onConfirm, child: Text(confirmLabel));
    return Container(
      decoration: BoxDecoration(border: Border(top: BorderSide(color: Theme.of(context).dividerTheme.color!))),
      padding: EdgeInsets.fromLTRB(16, 12, 16, phone ? 16 : 12),
      child: phone
          ? Row(children: [Expanded(child: cancel), const SizedBox(width: 12), Expanded(child: ok)])
          : Row(mainAxisAlignment: MainAxisAlignment.end, children: [cancel, const SizedBox(width: 8), ok]),
    );
  }
}

String _relative(DateTime d) {
  final n = d.difference(_today()).inDays;
  if (n == 0) return 'Today';
  if (n == 1) return 'Tomorrow';
  if (n == -1) return 'Yesterday';
  return n > 0 ? 'In $n days' : '${-n} days ago';
}

class _DatePickerBody extends StatefulWidget {
  const _DatePickerBody({
    required this.title,
    required this.initial,
    required this.first,
    required this.last,
    required this.shortcuts,
    required this.confirmLabel,
  });
  final String title, confirmLabel;
  final DateTime initial, first, last;
  final List<DateShortcut> shortcuts;

  @override
  State<_DatePickerBody> createState() => _DatePickerBodyState();
}

class _DatePickerBodyState extends State<_DatePickerBody> {
  late DateTime _value = widget.initial;
  // Bumped when a shortcut is tapped, so the calendar jumps to that month.
  int _jump = 0;

  @override
  Widget build(BuildContext context) {
    final phone = isPhone(context);
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _PickerHeader(title: widget.title, value: formatDay(_value), caption: _relative(_value), phone: phone),
      if (widget.shortcuts.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final s in widget.shortcuts)
              ChoiceChip(
                label: Text(s.label),
                selected: DateUtils.isSameDay(s.date, _value),
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                labelStyle: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: DateUtils.isSameDay(s.date, _value) ? scheme.primary : scheme.onSurface,
                    fontWeight: FontWeight.w600),
                side: BorderSide(color: DateUtils.isSameDay(s.date, _value) ? scheme.primary : b.borderStrong),
                onSelected: (_) => setState(() {
                  _value = s.date;
                  _jump++;
                }),
              ),
          ]),
        ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: CalendarDatePicker(
          key: ValueKey(_jump),
          initialDate: _value,
          firstDate: widget.first,
          lastDate: widget.last,
          onDateChanged: (d) => setState(() => _value = d),
        ),
      ),
      _PickerActions(confirmLabel: widget.confirmLabel, phone: phone, onConfirm: () => Navigator.pop(context, _value)),
    ]);
  }
}

class _MonthPickerBody extends StatefulWidget {
  const _MonthPickerBody({required this.title, required this.initial, required this.confirmLabel});
  final String title, confirmLabel;
  final DateTime initial;

  @override
  State<_MonthPickerBody> createState() => _MonthPickerBodyState();
}

class _MonthPickerBodyState extends State<_MonthPickerBody> {
  late DateTime _value = widget.initial;
  late int _year = widget.initial.year;
  static final _mon = DateFormat('MMM');

  @override
  Widget build(BuildContext context) {
    final phone = isPhone(context);
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final now = _today();
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _PickerHeader(title: widget.title, value: _monthYear.format(_value), phone: phone),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
        child: Row(children: [
          IconButton(
              tooltip: 'Previous year',
              onPressed: () => setState(() => _year--),
              icon: const Icon(Icons.chevron_left)),
          Expanded(child: Text('$_year', textAlign: TextAlign.center, style: t.titleMedium)),
          IconButton(
              tooltip: 'Next year', onPressed: () => setState(() => _year++), icon: const Icon(Icons.chevron_right)),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: GridView.count(
          crossAxisCount: 3,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          childAspectRatio: 2.4,
          children: [
            for (var m = 1; m <= 12; m++)
              Builder(builder: (context) {
                final d = DateTime(_year, m);
                final selected = d.year == _value.year && d.month == _value.month;
                final current = d.year == now.year && d.month == now.month;
                return Material(
                  color: selected ? scheme.primary : Colors.transparent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(999),
                    side: BorderSide(color: selected ? scheme.primary : (current ? scheme.primary : b.borderStrong)),
                  ),
                  child: InkWell(
                    customBorder: const StadiumBorder(),
                    onTap: () => setState(() => _value = d),
                    child: Center(
                      child: Text(_mon.format(d),
                          style: t.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: selected ? scheme.onPrimary : (current ? scheme.primary : scheme.onSurface))),
                    ),
                  ),
                );
              }),
          ],
        ),
      ),
      _PickerActions(
          confirmLabel: widget.confirmLabel, phone: phone, onConfirm: () => Navigator.pop(context, isoMonth(_value))),
    ]);
  }
}

/// A form field that looks like the app's text inputs and opens [pickDate].
/// [value] and [onChanged] use "YYYY-MM-DD"; null or empty means not set.
class DateField extends StatelessWidget {
  const DateField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.pickerTitle,
    this.first,
    this.last,
    this.shortcuts = const [],
    this.emptyText = 'Choose a date',
    this.onClear,
    this.enabled = true,
  });
  final String label;
  final String? value;
  final ValueChanged<String> onChanged;
  final String? pickerTitle, emptyText;
  final DateTime? first, last;
  final List<DateShortcut> shortcuts;
  final VoidCallback? onClear;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final d = parseDay(value ?? '');
    return _PickerField(
      label: label,
      text: d == null ? null : formatDayShort(d),
      emptyText: emptyText,
      icon: Icons.event_outlined,
      enabled: enabled,
      onClear: d == null ? null : onClear,
      onTap: () async {
        final r = await pickDate(context,
            title: pickerTitle ?? label, initial: d, first: first, last: last, shortcuts: shortcuts);
        if (r != null) onChanged(isoDay(r));
      },
    );
  }
}

/// Like [DateField] for a statement month: "YYYY-MM", shown as "January 2027".
class MonthField extends StatelessWidget {
  const MonthField({super.key, required this.label, required this.value, required this.onChanged, this.pickerTitle});
  final String label;
  final String value;
  final ValueChanged<String> onChanged;
  final String? pickerTitle;

  @override
  Widget build(BuildContext context) {
    return _PickerField(
      label: label,
      text: value.isEmpty ? null : formatMonth(value),
      emptyText: 'Choose a month',
      icon: Icons.calendar_month_outlined,
      enabled: true,
      onTap: () async {
        final r = await pickMonth(context, title: pickerTitle ?? label, initial: value);
        if (r != null) onChanged(r);
      },
    );
  }
}

class _PickerField extends StatelessWidget {
  const _PickerField({
    required this.label,
    required this.text,
    required this.icon,
    required this.onTap,
    required this.enabled,
    this.emptyText,
    this.onClear,
  });
  final String label;
  final String? text, emptyText;
  final IconData icon;
  final VoidCallback onTap;
  final VoidCallback? onClear;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(context.brand.radiusSm),
      child: InputDecorator(
        isEmpty: false,
        decoration: InputDecoration(
          labelText: label,
          enabled: enabled,
          prefixIcon: Icon(icon, size: 20, color: scheme.primary),
          suffixIcon: onClear != null
              ? IconButton(tooltip: 'Clear', icon: const Icon(Icons.close, size: 18), onPressed: onClear)
              : null,
        ),
        child: Text(text ?? emptyText ?? '',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.bodyLarge?.copyWith(
                fontSize: 15, color: text == null ? scheme.onSurfaceVariant : scheme.onSurface)),
      ),
    );
  }
}
