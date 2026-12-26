import 'package:intl/intl.dart';

import 'date_picker.dart' show formatMonth;

/// Friendly words for dates and months in the tenant and caretaker apps,
/// so nobody has to read "2026-11" or "2026-12-09".

final _dayMonth = DateFormat('d MMM');
final _dayMonthYear = DateFormat('d MMM yyyy');
final _weekdayDay = DateFormat('EEE d MMM');

/// 1 → "1st", 2 → "2nd", 11 → "11th", 23 → "23rd".
String ordinal(int n) {
  if (n % 100 >= 11 && n % 100 <= 13) return '${n}th';
  return '$n${switch (n % 10) {
    1 => 'st',
    2 => 'nd',
    3 => 'rd',
    _ => 'th',
  }}';
}

DateTime _today() {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day);
}

/// "2026-11-15T…" → "15 Nov" this year, "15 Nov 2025" other years, "Today", "Yesterday".
String friendlyDay(String iso) {
  final parsed = DateTime.tryParse(iso);
  if (parsed == null) return iso;
  // Times are stored in UTC; tenants and caretakers are in Kenya (UTC+3, no daylight saving).
  final d = parsed.isUtc ? parsed.add(const Duration(hours: 3)) : parsed;
  final day = DateTime(d.year, d.month, d.day);
  final diff = _today().difference(day).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  return d.year == DateTime.now().year ? _dayMonth.format(d) : _dayMonthYear.format(d);
}

/// [friendlyDay] inside a sentence: "moved out today", "paid yesterday", "charged 15 Nov".
String dayInLine(String iso) => switch (friendlyDay(iso)) {
  'Today' => 'today',
  'Yesterday' => 'yesterday',
  final d => d,
};

/// When something was so: "today", "yesterday", "on 15 Nov".
String onDay(String iso) => switch (dayInLine(iso)) {
  final d && ('today' || 'yesterday') => d,
  final d => 'on $d',
};

/// "Fri 5 Dec".
String weekdayDay(DateTime d) => _weekdayDay.format(d);

/// Every "YYYY-MM" in a text written as "Month YYYY": "Rent 2026-12" → "Rent December 2026".
String friendlyPeriods(String s) => s.replaceAllMapped(RegExp(r'\b(\d{4}-\d{2})\b'), (m) => formatMonth(m[1]!));

/// The day rent for [period] ("YYYY-MM") is due, given the agency's due day.
DateTime dueDateOf(String period, int dueDay) {
  final y = int.parse(period.substring(0, 4)), m = int.parse(period.substring(5, 7));
  final last = DateTime(y, m + 1, 0).day;
  return DateTime(y, m, dueDay.clamp(1, last));
}

/// Whole days from today to [d]: positive in the future, negative in the past.
int daysFromToday(DateTime d) => DateTime(d.year, d.month, d.day).difference(_today()).inDays;

/// "in 3 days", "tomorrow", "today", "2 days ago".
String relativeDays(int n) => switch (n) {
  0 => 'today',
  1 => 'tomorrow',
  -1 => 'yesterday',
  > 0 => 'in $n days',
  _ => '${-n} days ago',
};

/// "Floor 1" from a floor field that may hold "1", "Floor 1" or "Ground floor",
/// so it never reads "Floor Floor 1".
String floorLabel(String floor) {
  final f = floor.trim();
  return RegExp(r'floor', caseSensitive: false).hasMatch(f) ? f : 'Floor $f';
}
