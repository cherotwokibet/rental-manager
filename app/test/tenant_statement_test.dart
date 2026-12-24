import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/tenant_statement_choice.dart';

void main() {
  test('month choices for a statement', () {
    final now = DateTime(2026, 1, 18);
    expect(statementRange('all', now), (null, null));
    expect(statementRange('year', now), ('2026-01', '2026-01'));
    expect(statementRange('12', now), ('2025-02', '2026-01'));
    expect(statementRange('last', now), ('2025-12', '2025-12'));
    expect(statementRange('pick', now, from: '2024-03', to: null), ('2024-03', null));
  });

  test('a tenancy reads as current or with its dates', () {
    final c = TenancyChoice.fromMap({'leaseId': 'A1-L2', 'tenantName': 'Otieno', 'current': true, 'balanceCents': 0});
    expect(c.when, 'Lives here now');
    final p = TenancyChoice.fromMap({'leaseId': 'A1-L1', 'current': false, 'startDate': '2025-01-01', 'endedAt': '2025-12-31'});
    expect(p.tenantName, 'Tenant');
    expect(p.when, contains(' to '));
  });

  test('tenancies from a spreadsheet take the name from their unit', () {
    final names = tenantNamesByLease([
      {'code': 'A1', 'currentLeaseId': 'A1-L1', 'tenantName': 'Jane Wanjiku'},
      {'code': 'A2', 'currentLeaseId': null, 'tenantName': null},
    ]);
    expect(names, {'A1-L1': 'Jane Wanjiku'});
  });
}
