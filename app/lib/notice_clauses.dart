// Which clause of the tenancy agreement each breach falls under, so the notice form fills it in.
// Pure (no Firebase), tested in test/notice_clauses_test.dart.

/// The clause titles of the draft agreement (functions/src/domain/agreement.ts tenancyClauses)
/// that each kind of breach falls under. "Other" has no clause of its own.
const breachClauseTitles = {
  'rent_arrears': 'Rent',
  'nuisance': 'Neighbours',
  'damage': 'Care and damage',
  'subletting': 'Subletting',
  'unlawful_use': 'Use',
};

/// The clause numbers found for one tenancy, and where they came from.
class AgreementClauses {
  const AgreementClauses(this.byTitle, {required this.fromDraftOnly});
  /// Clause title -> number, e.g. {'Rent': '2'}.
  final Map<String, String> byTitle;
  /// True when the agreement on file is an uploaded signed copy and the numbers come from
  /// the draft made in the app: the office should check they match what was signed.
  final bool fromDraftOnly;

  String? clauseFor(String breach) => byTitle[breachClauseTitles[breach]];

  String get note => fromDraftOnly
      ? 'Clause numbers filled in from the draft agreement made in the app. Check they match the signed copy.'
      : 'Clause numbers filled in from the tenancy agreement.';
}

/// From the tenancy's agreement records (as stored in agreements/): the newest draft made in
/// the app carries its clause numbers. Null when there is none, so nothing is filled in.
AgreementClauses? agreementClauses(List<Map<String, dynamic>> agreements) {
  final tenancy = agreements.where((a) => a['kind'] == 'tenancy' && a['status'] != 'removed').toList();
  final drafts = tenancy.where((a) => a['clauses'] is List && (a['clauses'] as List).isNotEmpty).toList()
    ..sort((a, b) => '${b['createdAt'] ?? ''}'.compareTo('${a['createdAt'] ?? ''}'));
  if (drafts.isEmpty) return null;
  final byTitle = <String, String>{
    for (final c in (drafts.first['clauses'] as List).whereType<Map>())
      if (c['title'] is String && c['n'] != null) c['title'] as String: '${c['n']}',
  };
  if (byTitle.isEmpty) return null;
  final uploadOnFile = tenancy.any((a) => a['status'] == 'active' && a['source'] == 'upload');
  return AgreementClauses(byTitle, fromDraftOnly: uploadOnFile);
}
