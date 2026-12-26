// Water in "units", as on a Kenyan water bill: 1 unit = 1,000 litres (1 m³), the black
// numbers on the meter. Words, checks and the tenant's water card. Pure, no Firebase.
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;

import 'models.dart';
import 'ui/date_picker.dart' show formatMonth;
import 'ui/format.dart' show onDay;
import 'ui/theme.dart';
import 'ui/widgets.dart' show Panel;

/// What to type, said wherever a meter number is asked for.
const meterHelp = 'Type the black numbers only. Leave out the red ones.';

/// The black numbers of a reading: whole units.
int wholeUnits(num reading) => reading.floor();

final _thousands = NumberFormat('#,##0', 'en');

/// "1 unit", "8 units", "3,544 units".
String unitsText(num n) => '${_thousands.format(wholeUnits(n))} unit${wholeUnits(n) == 1 ? '' : 's'}';

/// What a water line says besides its month. Same as functions/src/domain/water.ts `waterDetail`:
/// bills made before "units" (m³) read the same way.
String waterDetail(String description) => description
    .replaceFirst(RegExp(r'^Water (?:\d{4}-\d{2}|[A-Z][a-z]+ \d{4})(?:: |$)'), '')
    .replaceAllMapped(RegExp(r'([\d.,]+) m³'), (m) => '${m[1]} unit${m[1] == '1' ? '' : 's'}')
    .replaceAll('/m³', ' each');

/// Far more than usual here? Same rule as functions/src/domain/water.ts `checkReading`,
/// so the caretaker hears about it at the meter.
bool tooManyUnits(int used, List<num> recent) {
  final usual = recent.where((c) => c > 0).toList();
  if (usual.length < 2) return used > 100;
  final avg = usual.reduce((a, b) => a + b) / usual.length;
  return used > (avg * 3 > avg + 10 ? avg * 3 : avg + 10);
}

/// What a unit's meter showed last (callable `unitMeterNow`), so a move-out or move-in shows
/// its units and amount before it is saved.
class MeterBefore {
  const MeterBefore({this.rateCents, this.last, this.day, this.outDue = false, this.recent = const []});
  MeterBefore.from(Map<String, dynamic> d)
      : rateCents = (d['rateCents'] as num?)?.toInt(),
        last = ((d['last'] as Map?)?['m3'] as num?)?.toInt(),
        day = (d['last'] as Map?)?['day'] as String?,
        outDue = d['outDue'] == true,
        recent = [...(d['recent'] as List? ?? const []).whereType<num>()];
  final int? rateCents, last;
  final String? day;

  /// Nobody has typed the number from the day the last tenant left.
  final bool outDue;

  /// Units used in the last few months, to notice a number typed wrong.
  final List<num> recent;
}

/// The line under a move-out ([leaving]) or move-in number: what it comes to, and whose it is.
({String text, bool warn, bool wrong}) handoverLine(MeterBefore b, num? typed, {required bool leaving}) {
  final last = b.last;
  if (last == null) {
    return (
      text: leaving ? 'No earlier number for this unit, so nothing is billed now. This one is kept.' : 'They pay for water from this number on.',
      warn: false,
      wrong: false,
    );
  }
  final since = b.day == null ? '' : ' ${onDay(b.day!)}';
  if (typed == null) return (text: 'The meter was at $last$since.', warn: false, wrong: false);
  final used = wholeUnits(typed) - last;
  if (used < 0) return (text: 'Lower than the last number ($last$since). Look at the meter again.', warn: true, wrong: true);
  final high = tooManyUnits(used, b.recent);
  final lot = high ? ' That is a lot: were the red numbers typed too?' : '';
  if (leaving) {
    final amount = b.rateCents == null ? '' : ', ${kes((used * b.rateCents! / 100).round() * 100)}';
    return (
      text: used == 0 ? 'Nothing used since the last number.' : '${unitsText(used)} used since the last number ($last$since)$amount. Billed to them now, so it can come off the deposit.$lot',
      warn: high,
      wrong: false,
    );
  }
  if (b.outDue) {
    return (
      text: 'The meter was at $last$since, but nobody typed it when the last tenant left. Type that number too, so each pays their own part: '
          'open the unit, then More, Water meter at change of tenant.$lot',
      warn: true,
      wrong: false,
    );
  }
  return (
    text: used == 0
        ? 'Nothing used since the last number ($last$since).'
        : '${unitsText(used)} used since the last number ($last$since), while the unit was empty. The landlord\'s, not this tenant\'s.$lot',
    warn: high,
    wrong: false,
  );
}

/// The tenant's latest meter reading (leases/{l}.waterUse): units used and what they come to.
class WaterUseCard extends StatelessWidget {
  const WaterUseCard({super.key, required this.use});
  final Map<String, dynamic> use;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final units = use['units'] as num?;
    final amount = (use['amountCents'] as num?)?.toInt();
    final rate = kes((use['rateCents'] as num).toInt());
    final readAt = use['readAt'] as String?;
    final period = use['period'] as String;
    final big = t.headlineSmall?.copyWith(fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()]);
    final day = readAt == null ? '' : ', read ${onDay(readAt)}';
    return Panel(
      key: const Key('water-use'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.water_drop_outlined, size: 20, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(child: Text('Water · ${formatMonth(period)}', style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
            ],
          ),
          const SizedBox(height: 10),
          if (units == null) ...[
            Text('Meter at ${use['to']}', style: big),
            const SizedBox(height: 4),
            Text(use['start'] == true
                  ? 'The number when you moved in. You pay only for units used from here, at $rate a unit.'
                  : 'First reading$day. Nothing to pay for it: your units are counted from here, at $rate a unit.', style: t.bodySmall),
          ] else ...[
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 16,
                children: [
                  Text('${unitsText(units)} used', style: big),
                  Text(kes(amount!), style: big?.copyWith(color: scheme.primary)),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Text('Meter was ${use['from']}, now ${use['to']}$day. $rate a unit.', style: t.bodySmall),
            if (units > 0) ...[
              const SizedBox(height: 2),
              Text(
                use['billed'] == true ? 'This is already on your bill.' : 'Not on your balance yet: the bill comes on 1 ${_monthAfter(period)}.',
                style: t.bodySmall?.copyWith(color: context.brand.textMuted),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

String _monthAfter(String period) {
  final y = int.parse(period.substring(0, 4)), m = int.parse(period.substring(5, 7));
  final n = DateTime(y, m + 1);
  return formatMonth('${n.year}-${n.month.toString().padLeft(2, '0')}');
}
