import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/notice_clauses.dart';

const clauses = [
  {'n': '2', 'title': 'Rent'},
  {'n': '5', 'title': 'Use'},
  {'n': '6', 'title': 'Subletting'},
  {'n': '7', 'title': 'Care and damage'},
  {'n': '8', 'title': 'Neighbours'},
];

void main() {
  test('each breach gets its clause from the draft agreement', () {
    final c = agreementClauses([
      {'kind': 'tenancy', 'status': 'active', 'source': 'template', 'clauses': clauses, 'createdAt': '2026-12-21'},
    ])!;
    expect(c.clauseFor('rent_arrears'), '2');
    expect(c.clauseFor('nuisance'), '8');
    expect(c.clauseFor('damage'), '7');
    expect(c.clauseFor('subletting'), '6');
    expect(c.clauseFor('unlawful_use'), '5');
    expect(c.clauseFor('other'), isNull);
    expect(c.fromDraftOnly, isFalse);
  });

  test('a signed copy on file: numbers from the draft, with a warning to check', () {
    final c = agreementClauses([
      {'kind': 'tenancy', 'status': 'replaced', 'source': 'template', 'clauses': clauses, 'createdAt': '2026-11-01'},
      {'kind': 'tenancy', 'status': 'active', 'source': 'upload', 'createdAt': '2026-11-05'},
    ])!;
    expect(c.clauseFor('nuisance'), '8');
    expect(c.fromDraftOnly, isTrue);
    expect(c.note, contains('signed copy'));
  });

  test('no draft made in the app: nothing is filled in', () {
    expect(agreementClauses([]), isNull);
    expect(agreementClauses([{'kind': 'tenancy', 'status': 'active', 'source': 'upload'}]), isNull);
    expect(agreementClauses([{'kind': 'house_rules', 'status': 'active', 'clauses': clauses}]), isNull);
  });

  test('the newest draft wins', () {
    final c = agreementClauses([
      {'kind': 'tenancy', 'status': 'replaced', 'clauses': [{'n': '9', 'title': 'Rent'}], 'createdAt': '2026-01-01'},
      {'kind': 'tenancy', 'status': 'active', 'clauses': clauses, 'createdAt': '2026-12-01'},
    ])!;
    expect(c.clauseFor('rent_arrears'), '2');
  });
}
