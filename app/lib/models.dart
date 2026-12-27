// Read-only views of Firestore documents. The app never writes money:
// balances are projections maintained by Cloud Functions.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';

final _kes = NumberFormat.decimalPattern('en_KE');

/// Cents -> "KES 12,500" (or "KES 12,500.50").
String kes(int cents) {
  final neg = cents < 0;
  final abs = cents.abs();
  final whole = _kes.format(abs ~/ 100);
  final frac = abs % 100;
  return '${neg ? '-' : ''}KES $whole${frac == 0 ? '' : '.${frac.toString().padLeft(2, '0')}'}';
}

/// A lease's rent for a month's bill. Same rule as the server's rentFor (functions/src/domain/rent.ts).
int rentFor(Map<String, dynamic> lease, String period) {
  final steps = [for (final s in (lease['rentSteps'] as List? ?? const [])) (s as Map)]
    ..sort((a, b) => '${a['from']}'.compareTo('${b['from']}'));
  final started = steps.where((s) => '${s['from']}'.compareTo(period) <= 0);
  final cents = started.isNotEmpty ? started.last['rentCents'] : (steps.isNotEmpty ? steps.first['wasCents'] : lease['rentCents']);
  return (cents as num?)?.toInt() ?? 0;
}

enum Ageing { credit, clear, current, d1to30, d31to60, d60plus }

extension AgeingLabel on Ageing {
  String get label => switch (this) {
        Ageing.credit => 'In credit',
        Ageing.clear => 'Paid up',
        Ageing.current => 'Due',
        Ageing.d1to30 => '1–30 days',
        Ageing.d31to60 => '31–60 days',
        Ageing.d60plus => '60+ days',
      };
}

class Balance {
  final int totalCents;
  final int rentCents;
  final int waterCents;
  final String? oldestUnpaidPeriod;

  /// Last day to pay of the oldest unpaid bill (YYYY-MM-DD); null when no bill gives one.
  final String? oldestUnpaidDue;
  const Balance(this.totalCents, this.rentCents, this.waterCents, this.oldestUnpaidPeriod, [this.oldestUnpaidDue]);

  static Balance fromMap(Map<String, dynamic>? m) {
    if (m == null) return const Balance(0, 0, 0, null);
    final by = (m['byAccount'] as Map?)?.cast<String, dynamic>() ?? {};
    int n(Object? v) => (v as num?)?.toInt() ?? 0;
    return Balance(n(m['totalCents']), n(by['rent']), n(by['water']), m['oldestUnpaidPeriod'] as String?, m['oldestUnpaidDue'] as String?);
  }

  /// Same rule as functions/src/domain/ledger.ts `ageing`: days past the oldest unpaid bill's last day to pay.
  Ageing ageing(DateTime asOf) {
    if (totalCents < 0) return Ageing.credit;
    if (totalCents == 0 || oldestUnpaidPeriod == null) return Ageing.clear;
    final due = DateTime.parse(oldestUnpaidDue ?? '$oldestUnpaidPeriod-01');
    final days = asOf.difference(due).inDays;
    if (days <= 0) return Ageing.current;
    if (days <= 30) return Ageing.d1to30;
    if (days <= 60) return Ageing.d31to60;
    return Ageing.d60plus;
  }
}

class Unit {
  final String code, label, landlordId, propertyId, propertyName, status, use;
  final String? floor, tenantName, leaseId, landlordName, moveOutDate, lastLeaseId;
  final int baseRentCents;
  final int? depositCents;
  final Balance balance;
  /// The open breach notice or notice to vacate: {id, stage (remedy|vacate|court), by, issuedOn}.
  final Map<String, dynamic>? legalNotice;
  /// A change of rent waiting for its month: {from (YYYY-MM), rentCents}.
  final Map<String, dynamic>? nextRent;
  /// Water meter still to be read at a move-out or move-in: {out|in: {leaseId, day}}.
  final Map<String, dynamic>? meterDue;
  /// The water meter when a tenant last moved in or out: {m3, day, at (when it was typed)}.
  final Map<String, dynamic>? meterAt;

  /// Times the unit's water meter was replaced, oldest first (functions/src/water.ts UnitSwap).
  final List<Map<String, dynamic>> meterSwaps;
  Unit.fromDoc(DocumentSnapshot<Map<String, dynamic>> d)
      : code = d.id,
        label = d.data()?['label'] ?? d.id,
        landlordId = d.data()?['landlordId'] ?? '',
        propertyId = d.data()?['propertyId'] ?? '',
        propertyName = d.data()?['propertyName'] ?? '',
        status = d.data()?['status'] ?? 'vacant',
        use = d.data()?['use'] ?? 'unknown',
        floor = d.data()?['floor'],
        tenantName = d.data()?['tenantName'],
        landlordName = d.data()?['landlordName'],
        moveOutDate = d.data()?['moveOutDate'],
        leaseId = d.data()?['currentLeaseId'],
        lastLeaseId = d.data()?['lastLeaseId'],
        baseRentCents = (d.data()?['baseRentCents'] as num?)?.toInt() ?? 0,
        depositCents = (d.data()?['depositCents'] as num?)?.toInt(),
        balance = Balance.fromMap((d.data()?['balance'] as Map?)?.cast<String, dynamic>()),
        legalNotice = (d.data()?['legalNotice'] as Map?)?.cast<String, dynamic>(),
        nextRent = (d.data()?['nextRent'] as Map?)?.cast<String, dynamic>(),
        meterDue = (d.data()?['meterDue'] as Map?)?.cast<String, dynamic>(),
        meterAt = (d.data()?['meterAt'] as Map?)?.cast<String, dynamic>(),
        meterSwaps = [for (final s in (d.data()?['meterSwaps'] as List? ?? const []).whereType<Map>()) s.cast<String, dynamic>()];

  /// A unit built in code (previews and tests).
  const Unit({
    required this.code,
    required this.propertyId,
    required this.propertyName,
    this.status = 'vacant',
    this.label = '',
    this.landlordId = '',
    this.use = 'residential',
    this.floor,
    this.tenantName,
    this.leaseId,
    this.landlordName,
    this.moveOutDate,
    this.lastLeaseId,
    this.baseRentCents = 0,
    this.depositCents,
    this.balance = const Balance(0, 0, 0, null),
    this.legalNotice,
    this.nextRent,
    this.meterDue,
    this.meterAt,
    this.meterSwaps = const [],
  });

  /// A tenant is in the unit (including one who has given notice).
  bool get occupied => status == 'occupied' || status == 'notice';
  String get statusLabel => switch (status) {
        'occupied' => 'Occupied',
        'vacant' => 'Vacant',
        'notice' => 'Notice given',
        'repair' => 'Under repair',
        'not_rented' => 'Not rented',
        'archived' => 'Out of use',
        _ => status,
      };
}

class LedgerLine {
  final String type, account, period, effectiveAt;
  final String? description;
  final int amountCents;
  /// The entry's own id, what made it ("payments/TLA0000001"), and for a reversal the entry it cancels.
  final String? id, ref, reversesEntryId;
  LedgerLine.fromDoc(DocumentSnapshot<Map<String, dynamic>> d)
      : type = d['type'],
        account = d['account'],
        period = d['period'],
        effectiveAt = d['effectiveAt'],
        description = d.data()?['description'],
        id = d.id,
        ref = d.data()?['ref'],
        reversesEntryId = d.data()?['reversesEntryId'],
        amountCents = (d['amountCents'] as num).toInt();

  /// A ledger line built in code (previews and tests).
  const LedgerLine({
    required this.type,
    required this.account,
    required this.period,
    required this.effectiveAt,
    required this.amountCents,
    this.description,
    this.id,
    this.ref,
    this.reversesEntryId,
  });

  /// The payment that made this line, when it is one the office can move or reverse.
  String? get paymentId =>
      type == 'payment' && description != 'Paid from deposit' && (ref ?? '').startsWith('payments/') ? ref!.substring(9) : null;

  String get typeLabel => switch (type) {
        'opening_balance' => 'Balance b/f',
        'invoice' => 'Invoice',
        'payment' => 'Payment',
        'adjustment' => 'Adjustment',
        'reversal' => 'Reversal',
        _ => type,
      };
}

/// Ids of lines that were reversed. A payment taken back is not money paid, nor its reversal a new bill.
Set<String> reversedIds(Iterable<LedgerLine> lines) => {for (final l in lines) ?l.reversesEntryId};
