// The pure parts of the statement maker (tenant_statement.dart), kept apart
// from the browser download code so they can be tested.
import 'ui/date_picker.dart' show isoMonth;
import 'ui/format.dart' show friendlyDay;

/// A unit's tenancy, as listUnitTenancies returns it.
class TenancyChoice {
  TenancyChoice.fromMap(Map m)
      : leaseId = m['leaseId'] as String,
        tenantName = (m['tenantName'] as String?) ?? 'Tenant',
        startDate = m['startDate'] as String?,
        endedAt = m['endedAt'] as String?,
        current = m['current'] == true,
        balanceCents = (m['balanceCents'] as num?)?.toInt() ?? 0;
  final String leaseId, tenantName;
  final String? startDate, endedAt;
  final bool current;
  final int balanceCents;

  String get when => current
      ? (startDate == null ? 'Lives here now' : 'Lives here since ${friendlyDay(startDate!)}')
      : [if (startDate != null) friendlyDay(startDate!), if (endedAt != null) friendlyDay(endedAt!)].join(' to ');
}

/// The month choices, and the (from, to) months each one means. Null: open end.
const statementPeriods = {
  'all': 'Whole tenancy',
  'year': 'This year',
  '12': 'Last 12 months',
  'last': 'Last month',
  'pick': 'Choose months',
};

(String?, String?) statementRange(String choice, DateTime now, {String? from, String? to}) {
  String m(DateTime d) => isoMonth(DateTime(d.year, d.month));
  return switch (choice) {
    'year' => ('${now.year}-01', m(now)),
    '12' => (m(DateTime(now.year, now.month - 11)), m(now)),
    'last' => (m(DateTime(now.year, now.month - 1)), m(DateTime(now.year, now.month - 1))),
    'pick' => (from, to),
    _ => (null, null),
  };
}

/// Who lives in each unit now, by lease id, from the units themselves. Tenancies loaded from a
/// spreadsheet have no name of their own, so lists of tenancies fall back on this.
Map<String, String> tenantNamesByLease(Iterable<Map<String, dynamic>> units) => {
  for (final u in units)
    if (u['currentLeaseId'] is String && u['tenantName'] is String) u['currentLeaseId'] as String: u['tenantName'] as String,
};
