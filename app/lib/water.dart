// Water in "units", as on a Kenyan water bill: 1 unit = 1,000 litres (1 m³), the black
// numbers on the meter. Words, checks and the tenant's water card. Pure, no Firebase.
import 'package:flutter/material.dart';

import 'models.dart';
import 'ui/date_picker.dart' show formatMonth;
import 'ui/format.dart' show friendlyDay;
import 'ui/theme.dart';
import 'ui/widgets.dart' show Panel;

/// What to type, said wherever a meter number is asked for.
const meterHelp = 'Type the black numbers only. Leave out the red ones.';

/// The black numbers of a reading: whole units.
int wholeUnits(num reading) => reading.floor();

/// "1 unit", "8 units".
String unitsText(num n) => '${wholeUnits(n)} unit${wholeUnits(n) == 1 ? '' : 's'}';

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
    final day = readAt == null ? '' : ', read ${friendlyDay(readAt).toLowerCase() == 'today' ? 'today' : 'on ${friendlyDay(readAt)}'}';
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
            Text('First reading$day. Nothing to pay for it: your units are counted from here, at $rate a unit.', style: t.bodySmall),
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
