import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
    return showAppSheet<T>(context, builder: (c) => body);
  }
  return showDialog<T>(
    context: context,
    builder: (c) => Dialog(insetPadding: const EdgeInsets.all(24), clipBehavior: Clip.antiAlias, child: body),
  );
}

/// How wide the calendar is on a computer, and the shortcut list beside it.
const _calendarWidth = 336.0;
const _railWidth = 168.0;

/// Header, content and buttons of a picker. The header and buttons stay put
/// and only the middle scrolls, so Cancel and the confirm button are always in
/// view, however short the window. Enter confirms, Escape closes.
class _PickerFrame extends StatelessWidget {
  const _PickerFrame({
    required this.header,
    required this.content,
    required this.actions,
    required this.onConfirm,
    required this.width,
    this.keys = const {},
  });
  final Widget header, content, actions;
  final VoidCallback onConfirm;
  final double width;
  final Map<ShortcutActivator, VoidCallback> keys;

  @override
  Widget build(BuildContext context) {
    final phone = isPhone(context);
    Widget middle = SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(phone ? 16 : 24, 0, phone ? 16 : 0, 8),
      child: content,
    );
    if (!phone) {
      middle = Padding(
        padding: const EdgeInsets.only(right: PopupGeometry.closeInset),
        child: PopupBody(child: middle),
      );
    }
    final frame = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): onConfirm,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): onConfirm,
        ...keys,
      },
      child: Focus(
        autofocus: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            Flexible(child: middle),
            actions,
          ],
        ),
      ),
    );
    return phone
        ? frame
        : ConstrainedBox(
            constraints: BoxConstraints(maxWidth: width),
            child: frame,
          );
  }
}

/// Title, the chosen value in large type and a muted line under it.
class _PickerHeader extends StatelessWidget {
  const _PickerHeader({required this.title, required this.value, this.caption});
  final String title, value;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final phone = isPhone(context);
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: phone
          ? const EdgeInsets.fromLTRB(20, 0, 20, 12)
          : const EdgeInsets.fromLTRB(24, 16, PopupGeometry.closeInset, 12),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: b.primarySoft, borderRadius: BorderRadius.circular(b.radiusMd)),
            child: Icon(Icons.event_outlined, color: scheme.primary, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.labelSmall?.copyWith(letterSpacing: 0.8, fontWeight: FontWeight.w600, color: b.textMuted),
                ),
                const SizedBox(height: 2),
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: value),
                      if (caption != null)
                        TextSpan(
                          text: '  ·  $caption',
                          style: t.bodyMedium?.copyWith(color: b.textMuted, fontWeight: FontWeight.w500),
                        ),
                    ],
                  ),
                  key: const Key('picker-value'),
                  style: t.titleLarge?.copyWith(fontSize: 19, height: 1.25),
                ),
              ],
            ),
          ),
          if (!phone) ...[const SizedBox(width: 8), const PopupCloseButton()],
        ],
      ),
    );
  }
}

/// Cancel and confirm. Full width on phones.
class _PickerActions extends StatelessWidget {
  const _PickerActions({required this.confirmLabel, required this.onConfirm});
  final String confirmLabel;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    final phone = isPhone(context);
    final cancel = OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'));
    final ok = FilledButton(key: const Key('picker-confirm'), onPressed: onConfirm, child: Text(confirmLabel));
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Theme.of(context).dividerTheme.color!)),
      ),
      padding: EdgeInsets.fromLTRB(phone ? 16 : 24, 12, phone ? 16 : 24, phone ? 16 : 16),
      child: phone
          ? Row(
              children: [
                Expanded(child: cancel),
                const SizedBox(width: 12),
                Expanded(child: ok),
              ],
            )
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

  void _confirm() => Navigator.pop(context, _value);

  DateTime _clamp(DateTime d) => d.isBefore(widget.first) ? widget.first : (d.isAfter(widget.last) ? widget.last : d);

  void _move(int days) => setState(() => _value = _clamp(DateUtils.addDaysToDate(_value, days)));

  void _moveMonths(int months) {
    final target = DateTime(_value.year, _value.month + months);
    final day = _value.day.clamp(1, DateUtils.getDaysInMonth(target.year, target.month));
    setState(() => _value = _clamp(DateTime(target.year, target.month, day)));
  }

  @override
  Widget build(BuildContext context) {
    final phone = isPhone(context);
    final rail = !phone && widget.shortcuts.isNotEmpty;
    final calendar = _Calendar(
      selected: _value,
      first: widget.first,
      last: widget.last,
      onSelect: (d) => setState(() => _value = d),
    );
    Widget content;
    if (rail) {
      // On a computer the shortcuts sit in a column beside the calendar, each
      // with the date it stands for, so the pop-up stays short.
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: _railWidth,
            child: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final s in widget.shortcuts)
                    _ShortcutTile(
                      shortcut: s,
                      selected: DateUtils.isSameDay(s.date, _value),
                      onTap: () => setState(() => _value = s.date),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(child: calendar),
        ],
      );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.shortcuts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final s in widget.shortcuts)
                    _ShortcutChip(
                      shortcut: s,
                      selected: DateUtils.isSameDay(s.date, _value),
                      onTap: () => setState(() => _value = s.date),
                    ),
                ],
              ),
            ),
          calendar,
        ],
      );
    }
    return _PickerFrame(
      width: rail ? _calendarWidth + _railWidth + 16 + 24 + 24 : _calendarWidth + 48,
      onConfirm: _confirm,
      // Arrow keys move the chosen day, Page Up/Down the month.
      keys: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _move(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _move(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-7),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(7),
        const SingleActivator(LogicalKeyboardKey.pageUp): () => _moveMonths(-1),
        const SingleActivator(LogicalKeyboardKey.pageDown): () => _moveMonths(1),
      },
      header: _PickerHeader(title: widget.title, value: formatDay(_value), caption: _relative(_value)),
      content: content,
      actions: _PickerActions(confirmLabel: widget.confirmLabel, onConfirm: _confirm),
    );
  }
}

class _ShortcutChip extends StatelessWidget {
  const _ShortcutChip({required this.shortcut, required this.selected, required this.onTap});
  final DateShortcut shortcut;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final b = context.brand;
    return ChoiceChip(
      label: Text(shortcut.label),
      selected: selected,
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      labelStyle: Theme.of(context).textTheme.bodySmall
          ?.copyWith(color: selected ? scheme.primary : scheme.onSurface, fontWeight: FontWeight.w600),
      side: BorderSide(color: selected ? scheme.primary : b.borderStrong),
      onSelected: (_) => onTap(),
    );
  }
}

/// A shortcut in the column beside the calendar: its name, and the date under it.
class _ShortcutTile extends StatelessWidget {
  const _ShortcutTile({required this.shortcut, required this.selected, required this.onTap});
  final DateShortcut shortcut;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? b.primarySoft : Colors.transparent,
        borderRadius: BorderRadius.circular(b.radiusSm),
        child: InkWell(
          borderRadius: BorderRadius.circular(b.radiusSm),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  shortcut.label,
                  style: t.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: selected ? scheme.primary : scheme.onSurface,
                  ),
                ),
                Text(formatDayShort(shortcut.date), style: t.bodySmall?.copyWith(color: b.textMuted)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A month of days, six rows high so the pop-up never changes size. Tap the
/// month's name to jump to another month or year. Swipe sideways to change month.
class _Calendar extends StatefulWidget {
  const _Calendar({required this.selected, required this.first, required this.last, required this.onSelect});
  final DateTime selected, first, last;
  final ValueChanged<DateTime> onSelect;

  @override
  State<_Calendar> createState() => _CalendarState();
}

class _CalendarState extends State<_Calendar> {
  late DateTime _month = _monthOf(widget.selected);
  bool _choosingMonth = false;
  late int _year = _month.year;
  // Which way the last month change went, for the slide.
  int _direction = 0;

  static DateTime _monthOf(DateTime d) => DateTime(d.year, d.month);

  @override
  void didUpdateWidget(_Calendar old) {
    super.didUpdateWidget(old);
    // A shortcut or arrow key chose a day in another month: show that month.
    final m = _monthOf(widget.selected);
    if (!DateUtils.isSameDay(old.selected, widget.selected) && m != _month) {
      _direction = m.isAfter(_month) ? 1 : -1;
      _month = m;
      _choosingMonth = false;
    }
  }

  bool get _canGoBack => _month.isAfter(_monthOf(widget.first));
  bool get _canGoOn => _month.isBefore(_monthOf(widget.last));

  void _shift(int months) {
    final m = DateTime(_month.year, _month.month + months);
    if (m.isBefore(_monthOf(widget.first)) || m.isAfter(_monthOf(widget.last))) return;
    setState(() {
      _direction = months.sign;
      _month = m;
    });
  }

  @override
  Widget build(BuildContext context) {
    final phone = isPhone(context);
    final cell = phone ? 44.0 : 40.0;
    final grid = _choosingMonth ? _monthChooser(cell) : _dayGrid(context, cell);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _topBar(context),
        GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragEnd: _choosingMonth
              ? null
              : (d) {
                  final v = d.primaryVelocity ?? 0;
                  if (v < -150) _shift(1);
                  if (v > 150) _shift(-1);
                },
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            transitionBuilder: (child, anim) {
              final from = Offset(_direction * 0.12, 0);
              return FadeTransition(
                opacity: anim,
                child: SlideTransition(
                  position: Tween(begin: from, end: Offset.zero).animate(anim),
                  child: child,
                ),
              );
            },
            layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.topCenter,
              children: [
                ...previous.map((p) => IgnorePointer(child: p)),
                ?current,
              ],
            ),
            child: KeyedSubtree(key: ValueKey('${_choosingMonth ? 'm$_year' : 'd'}-$_month'), child: grid),
          ),
        ),
      ],
    );
  }

  Widget _topBar(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final b = context.brand;
    final label = _choosingMonth ? '$_year' : _monthYear.format(_month);
    final canBack = _choosingMonth ? _year > widget.first.year : _canGoBack;
    final canOn = _choosingMonth ? _year < widget.last.year : _canGoOn;
    return SizedBox(
      height: 44,
      child: Row(
        children: [
          Material(
            color: _choosingMonth ? b.primarySoft : Colors.transparent,
            borderRadius: BorderRadius.circular(b.radiusSm),
            child: InkWell(
              key: const Key('calendar-month-label'),
              borderRadius: BorderRadius.circular(b.radiusSm),
              onTap: () => setState(() {
                _choosingMonth = !_choosingMonth;
                _year = _month.year;
                _direction = 0;
              }),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(label, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w600, fontSize: 15)),
                    Icon(
                      _choosingMonth ? Icons.arrow_drop_up_rounded : Icons.arrow_drop_down_rounded,
                      color: scheme.primary,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const Spacer(),
          IconButton(
            key: const Key('calendar-previous'),
            tooltip: _choosingMonth ? 'Previous year' : 'Previous month',
            visualDensity: VisualDensity.compact,
            onPressed: canBack ? () => _choosingMonth ? setState(() => _year--) : _shift(-1) : null,
            icon: const Icon(Icons.chevron_left_rounded),
          ),
          IconButton(
            key: const Key('calendar-next'),
            tooltip: _choosingMonth ? 'Next year' : 'Next month',
            visualDensity: VisualDensity.compact,
            onPressed: canOn ? () => _choosingMonth ? setState(() => _year++) : _shift(1) : null,
            icon: const Icon(Icons.chevron_right_rounded),
          ),
        ],
      ),
    );
  }

  Widget _dayGrid(BuildContext context, double cell) {
    final loc = MaterialLocalizations.of(context);
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final firstDow = loc.firstDayOfWeekIndex; // 0 = Sunday
    final lead = (DateTime(_month.year, _month.month, 1).weekday % 7 - firstDow) % 7;
    final start = DateTime(_month.year, _month.month, 1 - lead);
    final names = [for (var i = 0; i < 7; i++) loc.narrowWeekdays[(firstDow + i) % 7]];
    return Column(
      children: [
        SizedBox(
          height: 28,
          child: Row(
            children: [
              for (final n in names)
                Expanded(
                  child: Center(
                    child: Text(
                      n,
                      style: t.labelSmall?.copyWith(color: b.textMuted, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
            ],
          ),
        ),
        for (var w = 0; w < 6; w++)
          SizedBox(
            height: cell,
            child: Row(
              children: [
                for (var d = 0; d < 7; d++)
                  Expanded(child: _day(context, DateTime(start.year, start.month, start.day + w * 7 + d), cell)),
              ],
            ),
          ),
      ],
    );
  }

  Widget _day(BuildContext context, DateTime d, double cell) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final b = context.brand;
    final inMonth = d.month == _month.month;
    final enabled = !d.isBefore(widget.first) && !d.isAfter(widget.last);
    final selected = DateUtils.isSameDay(d, widget.selected);
    final today = DateUtils.isSameDay(d, _today());
    final size = cell - 4;
    Color fg = scheme.onSurface;
    if (!inMonth) fg = b.textMuted.withValues(alpha: 0.7);
    if (!enabled) fg = scheme.onSurface.withValues(alpha: 0.25);
    if (today) fg = scheme.primary;
    if (selected) fg = scheme.onPrimary;
    final label = Text(
      '${d.day}',
      style: t.bodyMedium?.copyWith(
        color: fg,
        fontWeight: selected || today ? FontWeight.w700 : (inMonth ? FontWeight.w500 : FontWeight.w400),
      ),
    );
    return Center(
      child: Semantics(
        button: enabled,
        selected: selected,
        label: formatDay(d),
        excludeSemantics: true,
        child: SizedBox(
          width: size,
          height: size,
          child: Material(
            key: ValueKey('day-${isoDay(d)}'),
            color: selected ? scheme.primary : Colors.transparent,
            shape: CircleBorder(
              side: today && !selected ? BorderSide(color: scheme.primary, width: 1.5) : BorderSide.none,
            ),
            child: InkWell(
              customBorder: const CircleBorder(),
              hoverColor: b.primarySoft,
              onTap: enabled ? () => widget.onSelect(d) : null,
              child: Center(child: label),
            ),
          ),
        ),
      ),
    );
  }

  Widget _monthChooser(double cell) {
    // Same height as the days, so the pop-up does not jump.
    return SizedBox(
      height: 28 + cell * 6,
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: _MonthGrid(
          year: _year,
          selected: widget.selected,
          enabled: (m) => !DateTime(m.year, m.month + 1, 0).isBefore(widget.first) && !m.isAfter(widget.last),
          aspect: 1.9,
          onTap: (m) => setState(() {
            _direction = 0;
            _month = m;
            _choosingMonth = false;
          }),
        ),
      ),
    );
  }
}

/// Twelve months of [year] as pills. The current month has an outline.
class _MonthGrid extends StatelessWidget {
  const _MonthGrid({required this.year, required this.selected, required this.onTap, this.enabled, this.aspect = 2.4});
  final int year;
  final DateTime selected;
  final ValueChanged<DateTime> onTap;
  final bool Function(DateTime month)? enabled;
  final double aspect;
  static final _mon = DateFormat('MMM');

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final now = _today();
    return GridView.count(
      crossAxisCount: 3,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 8,
      crossAxisSpacing: 8,
      childAspectRatio: aspect,
      children: [
        for (var m = 1; m <= 12; m++)
          Builder(
            builder: (context) {
              final d = DateTime(year, m);
              final on = enabled?.call(d) ?? true;
              final isSelected = d.year == selected.year && d.month == selected.month;
              final current = d.year == now.year && d.month == now.month;
              Color fg = isSelected ? scheme.onPrimary : (current ? scheme.primary : scheme.onSurface);
              if (!on) fg = scheme.onSurface.withValues(alpha: 0.3);
              return Material(
                key: ValueKey('month-${isoMonth(d)}'),
                color: isSelected ? scheme.primary : Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                  side: BorderSide(
                    color: isSelected || current ? scheme.primary : b.borderStrong.withValues(alpha: on ? 1 : 0.4),
                    width: current && !isSelected ? 1.5 : 1,
                  ),
                ),
                child: InkWell(
                  customBorder: const StadiumBorder(),
                  hoverColor: b.primarySoft,
                  onTap: on ? () => onTap(d) : null,
                  child: Center(
                    child: Text(
                      _mon.format(d),
                      style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: fg),
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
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

  void _confirm() => Navigator.pop(context, isoMonth(_value));

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final now = _today();
    final thisMonth = DateTime(now.year, now.month);
    final lastMonth = DateTime(now.year, now.month - 1);
    return _PickerFrame(
      width: 360,
      onConfirm: _confirm,
      header: _PickerHeader(title: widget.title, value: _monthYear.format(_value)),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (label, m) in [('This month', thisMonth), ('Last month', lastMonth)])
                  _ShortcutChip(
                    shortcut: DateShortcut(label, m),
                    selected: _value == m,
                    onTap: () => setState(() {
                      _value = m;
                      _year = m.year;
                    }),
                  ),
              ],
            ),
          ),
          SizedBox(
            height: 44,
            child: Row(
              children: [
                IconButton(
                  key: const Key('calendar-previous'),
                  tooltip: 'Previous year',
                  onPressed: () => setState(() => _year--),
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
                Expanded(
                  child: Text('$_year', textAlign: TextAlign.center, style: t.titleMedium),
                ),
                IconButton(
                  key: const Key('calendar-next'),
                  tooltip: 'Next year',
                  onPressed: () => setState(() => _year++),
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          _MonthGrid(year: _year, selected: _value, onTap: (m) => setState(() => _value = m)),
          const SizedBox(height: 8),
        ],
      ),
      actions: _PickerActions(confirmLabel: widget.confirmLabel, onConfirm: _confirm),
    );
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
          suffixIcon: onClear != null
              ? IconButton(tooltip: 'Clear', icon: const Icon(Icons.close, size: 18), onPressed: onClear)
              : Icon(icon, size: 20, color: scheme.primary),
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
