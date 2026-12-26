// Caretaker screens that hold no Firebase code, so they can be tested and
// previewed with made-up buildings: the Buildings list, a building's Units
// list and its water meter list. caretaker.dart feeds them from Firestore.
//
// Built for caretakers who look after many buildings with many units:
// - Buildings: one row per building with what needs doing (owing, meters left,
//   repairs open), search, sort and pages. A building's figures load only when
//   its row is on screen, unless a sort or filter needs them all.
// - Units and meters: the whole building stays on the phone (it works with no
//   signal in a basement) and the screen shows it a page at a time, grouped by
//   floor, with floor chips and a search.
import 'package:flutter/material.dart';

import 'units_board_view.dart' show ageingColor;
import 'models.dart';
import 'properties_view.dart' show compareCodes, floorLabel;
import 'ui/date_picker.dart' show formatMonth;
import 'ui/format.dart' hide floorLabel;
import 'ui/pager.dart';
import 'ui/resident_shell.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'water.dart';

/// "1 unit", "3 units".
String nOf(int n, String noun) => '$n ${n == 1 ? noun : '${noun}s'}';

/// What one building needs from the caretaker. [loaded] is false until its
/// units, readings and repairs have arrived; the counts are 0 till then.
class CaretakerBuilding {
  const CaretakerBuilding({
    required this.id,
    required this.name,
    this.loaded = false,
    this.units = 0,
    this.let = 0,
    this.empty = 0,
    this.owing = 0,
    this.notice = 0,
    this.owedCents = 0,
    this.metersRead = 0,
    this.metersDue = 0,
    this.metersChanged = 0,
    this.openRepairs = 0,
  });
  final String id, name;
  final bool loaded;
  final int units, let, empty, owing, notice, owedCents, metersRead, metersDue, openRepairs;

  /// Meters to read because a tenant moved out or in, on top of the monthly round.
  final int metersChanged;

  int get metersLeft => (metersDue - metersRead).clamp(0, metersDue) + metersChanged;

  /// Jobs waiting: meters to read and repairs open (owing is the office's to chase).
  int get toDo => metersLeft + openRepairs;

  /// Sums up a building from its units, this month's readings and open repairs.
  factory CaretakerBuilding.of({
    required String id,
    required String name,
    required List<Unit> units,
    required Set<String> readThisMonth,
    required int openRepairs,
  }) {
    final live = units.where((u) => u.status != 'archived').toList();
    final let = live.where((u) => u.occupied).toList();
    final owing = let.where((u) => u.balance.totalCents > 0).toList();
    return CaretakerBuilding(
      id: id,
      name: name,
      loaded: true,
      units: live.length,
      let: let.length,
      empty: live.where(isEmptyUnit).length,
      owing: owing.length,
      notice: live.where((u) => u.status == 'notice').length,
      owedCents: owing.fold(0, (s, u) => s + u.balance.totalCents),
      metersRead: let.where((u) => readThisMonth.contains(u.code)).length,
      metersDue: let.length,
      metersChanged: MeterDue.of(live, DateTime.now().toIso8601String().substring(0, 10)).length,
      openRepairs: openRepairs,
    );
  }
}

/// Empty and could be let (not "not rented", not out of use).
bool isEmptyUnit(Unit u) => !u.occupied && u.status != 'not_rented' && u.status != 'archived';
bool isOwing(Unit u) => u.occupied && u.balance.totalCents > 0;

enum CaretakerSort { name, toDo, owing }

const caretakerSorts = {CaretakerSort.name: 'A–Z', CaretakerSort.toDo: 'Most to do', CaretakerSort.owing: 'Most owing'};

enum CaretakerBuildingFilter { all, meters, repairs, owing }

/// The Buildings list for a filter, sort and search. Buildings not loaded yet
/// stay in name order after the loaded ones when sorting by figures.
List<CaretakerBuilding> caretakerBuildingsToShow(
  List<CaretakerBuilding> all, {
  String query = '',
  CaretakerSort sort = CaretakerSort.name,
  CaretakerBuildingFilter filter = CaretakerBuildingFilter.all,
}) {
  final q = query.trim().toLowerCase();
  final out = all.where((b) {
    if (q.isNotEmpty && !b.name.toLowerCase().contains(q)) return false;
    return switch (filter) {
      CaretakerBuildingFilter.all => true,
      CaretakerBuildingFilter.meters => b.metersLeft > 0,
      CaretakerBuildingFilter.repairs => b.openRepairs > 0,
      CaretakerBuildingFilter.owing => b.owing > 0,
    };
  }).toList();
  int byName(CaretakerBuilding a, CaretakerBuilding b) => a.name.toLowerCase().compareTo(b.name.toLowerCase());
  out.sort((a, b) {
    if (sort == CaretakerSort.name) return byName(a, b);
    if (a.loaded != b.loaded) return a.loaded ? -1 : 1;
    final c = sort == CaretakerSort.toDo ? b.toDo.compareTo(a.toDo) : b.owedCents.compareTo(a.owedCents);
    return c != 0 ? c : byName(a, b);
  });
  return out;
}

/// The caretaker's buildings: what each needs, a page at a time.
class CaretakerBuildingsView extends StatefulWidget {
  const CaretakerBuildingsView({
    super.key,
    required this.buildings,
    required this.onOpen,
    required this.onShown,
    required this.onNeedAll,
    this.current,
    this.period,
  });
  final List<CaretakerBuilding> buildings;
  final String? current;

  /// This month as YYYY-MM, for the meters line.
  final String? period;
  final ValueChanged<String> onOpen;

  /// A building's row is on screen: start loading its figures.
  final ValueChanged<String> onShown;

  /// A sort or filter needs every building's figures.
  final VoidCallback onNeedAll;

  @override
  State<CaretakerBuildingsView> createState() => _CaretakerBuildingsViewState();
}

class _CaretakerBuildingsViewState extends State<CaretakerBuildingsView> {
  final _search = TextEditingController();
  var _sort = CaretakerSort.name;
  var _filter = CaretakerBuildingFilter.all;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _needAll() => WidgetsBinding.instance.addPostFrameCallback((_) => widget.onNeedAll());

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final phone = isPhone(context);
    final all = widget.buildings;
    final loaded = all.where((x) => x.loaded).toList();
    final everyLoaded = loaded.length == all.length;
    int sum(int Function(CaretakerBuilding) f) => loaded.fold(0, (s, x) => s + f(x));
    final shown = caretakerBuildingsToShow(all, query: _search.text, sort: _sort, filter: _filter);
    final filters = {
      CaretakerBuildingFilter.all: 'All ${all.length}',
      CaretakerBuildingFilter.meters: 'Meters to read${everyLoaded ? ' ${loaded.where((x) => x.metersLeft > 0).length}' : ''}',
      CaretakerBuildingFilter.repairs: 'Repairs open${everyLoaded ? ' ${loaded.where((x) => x.openRepairs > 0).length}' : ''}',
      CaretakerBuildingFilter.owing: 'Tenants owing${everyLoaded ? ' ${loaded.where((x) => x.owing > 0).length}' : ''}',
    };
    final search = TextField(
      key: const Key('caretaker-building-search'),
      controller: _search,
      decoration: toolbarInput(context, hint: 'Find a building', icon: Icons.search),
      onChanged: (_) => setState(() {}),
    );
    final sort = PopupMenuButton<CaretakerSort>(
      tooltip: 'Sort',
      initialValue: _sort,
      onSelected: (s) {
        setState(() => _sort = s);
        if (s != CaretakerSort.name) _needAll();
      },
      itemBuilder: (_) => [for (final e in caretakerSorts.entries) PopupMenuItem(value: e.key, child: Text(e.value))],
      child: SizedBox(
        height: 46,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sort_rounded, size: 20, color: b.textMuted),
            const SizedBox(width: 6),
            Text(caretakerSorts[_sort]!, style: t.bodyMedium),
            Icon(Icons.arrow_drop_down, color: b.textMuted),
          ],
        ),
      ),
    );
    return ResidentPage(
      title: phone ? null : 'Your buildings',
      subtitle: everyLoaded
          ? '${nOf(all.length, 'building')} · ${nOf(sum((x) => x.units), 'unit')} · ${nOf(sum((x) => x.metersLeft), 'meter')} to read · '
                '${nOf(sum((x) => x.openRepairs), 'repair')} open'
          : '${all.length} buildings. Open one to see its units, meters and repairs.',
      children: [
        if (phone)
          Row(
            children: [
              Expanded(child: search),
              const SizedBox(width: 8),
              sort,
            ],
          )
        else
          Row(
            children: [
              SizedBox(width: 320, child: search),
              const Spacer(),
              sort,
            ],
          ),
        const SizedBox(height: 10),
        ChipRow<CaretakerBuildingFilter>(
          options: filters,
          selected: _filter,
          onSelected: (f) {
            setState(() => _filter = f);
            if (f != CaretakerBuildingFilter.all) _needAll();
          },
        ),
        if (!everyLoaded && (_sort != CaretakerSort.name || _filter != CaretakerBuildingFilter.all)) ...[
          const SizedBox(height: 8),
          Text('Loading every building\'s figures (${loaded.length} of ${all.length})…', style: t.bodySmall),
        ],
        const SizedBox(height: 12),
        Panel(
          padding: EdgeInsets.symmetric(horizontal: phone ? 6 : 10, vertical: 6),
          child: shown.isEmpty
              ? FriendlyEmpty(
                  icon: _filter == CaretakerBuildingFilter.all ? Icons.search_off_rounded : Icons.task_alt_rounded,
                  title: _filter == CaretakerBuildingFilter.all ? 'No building matches' : 'Nothing here',
                  line: switch (_filter) {
                    CaretakerBuildingFilter.meters => 'Every meter is read for this month.',
                    CaretakerBuildingFilter.repairs => 'No repairs are open in your buildings.',
                    CaretakerBuildingFilter.owing => 'No tenant owes rent in your buildings.',
                    _ => 'Try another name.',
                  },
                )
              : PagedColumn<CaretakerBuilding>(
                  id: 'caretaker-buildings',
                  items: shown,
                  noun: 'buildings',
                  signature: (_search.text, _sort, _filter),
                  separator: const Divider(height: 1),
                  itemBuilder: (context, x, _) {
                    if (!x.loaded) widget.onShown(x.id);
                    return CaretakerBuildingRow(building: x, current: x.id == widget.current, onTap: () => widget.onOpen(x.id));
                  },
                ),
        ),
      ],
    );
  }
}

/// One building in the list: name, units, and what is waiting there.
class CaretakerBuildingRow extends StatelessWidget {
  const CaretakerBuildingRow({super.key, required this.building, required this.onTap, this.current = false});
  final CaretakerBuilding building;
  final bool current;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final x = building;
    final phone = isPhone(context);
    Widget tag(IconData icon, String text, Color color) => Padding(
      padding: const EdgeInsets.only(right: 10, top: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 4),
          Text(
            text,
            style: t.bodySmall?.copyWith(color: color, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
    final tags = !x.loaded
        ? [
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('Loading…', style: t.bodySmall),
            ),
          ]
        : [
            if (x.metersLeft > 0)
              tag(Icons.water_drop_outlined, '${x.metersLeft} to read', scheme.primary)
            else if (x.metersDue > 0)
              tag(Icons.check_circle_outline, 'Meters read', b.success),
            if (x.openRepairs > 0) tag(Icons.handyman_outlined, '${x.openRepairs} ${x.openRepairs == 1 ? 'repair' : 'repairs'}', b.warning),
            if (x.notice > 0) tag(Icons.logout_rounded, '${x.notice} moving out', b.textMuted),
          ];
    final meter = x.loaded && x.metersDue > 0
        ? SizedBox(
            width: phone ? 64 : 120,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('${x.metersRead}/${x.metersDue}', style: t.labelSmall?.copyWith(color: b.textMuted)),
                const SizedBox(height: 3),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(minHeight: 5, value: x.metersRead / x.metersDue),
                ),
              ],
            ),
          )
        : null;
    return Material(
      color: current ? b.primarySoft : Colors.transparent,
      borderRadius: BorderRadius.circular(b.radiusMd),
      child: InkWell(
        borderRadius: BorderRadius.circular(b.radiusMd),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: phone ? 8 : 12, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.apartment_outlined, color: current ? scheme.primary : b.textMuted),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      x.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodyLarge?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    if (x.loaded)
                      Text(
                        [nOf(x.units, 'unit'), if (x.empty > 0) '${x.empty} empty', if (x.owing > 0) '${x.owing} owing'].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.bodySmall,
                      ),
                    Wrap(children: tags),
                  ],
                ),
              ),
              if (meter != null) ...[const SizedBox(width: 10), meter],
              if (!phone && x.loaded && x.owedCents > 0) ...[
                const SizedBox(width: 16),
                SizedBox(
                  width: 110,
                  child: Text(
                    kes(x.owedCents),
                    textAlign: TextAlign.right,
                    style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ),
              ],
              const SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded, color: b.textMuted),
            ],
          ),
        ),
      ),
    );
  }
}

/// Floors in the order their first units come (by code); '' (no floor) last.
List<String> unitFloors(List<Unit> units) {
  final sorted = [...units]..sort((a, b) => compareCodes(a.code, b.code));
  final out = <String>[];
  for (final u in sorted) {
    final f = floorLabel(u.floor);
    if (f.isNotEmpty && !out.contains(f)) out.add(f);
  }
  if (units.any((u) => floorLabel(u.floor).isEmpty)) out.add('');
  return out;
}

/// Units by floor, then code.
List<Unit> byFloorThenCode(List<Unit> units) {
  final floors = unitFloors(units);
  return [...units]..sort((a, b) {
    final fa = floors.indexOf(floorLabel(a.floor)), fb = floors.indexOf(floorLabel(b.floor));
    return fa != fb ? fa.compareTo(fb) : compareCodes(a.code, b.code);
  });
}

bool unitHit(Unit u, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  return u.code.toLowerCase().replaceAll('-', '').contains(q.replaceAll('-', '')) || (u.tenantName ?? '').toLowerCase().contains(q);
}

/// Floor chips: "All floors" and each floor, when the building has more than one.
class FloorChips extends StatelessWidget {
  const FloorChips({super.key, required this.floors, required this.selected, required this.onSelected, this.counts});
  final List<String> floors;
  final String? selected;
  final ValueChanged<String?> onSelected;

  /// Optional figure after each floor, e.g. meters left there.
  final Map<String, int>? counts;

  @override
  Widget build(BuildContext context) => ChipRow<String?>(
    options: {
      null: 'All floors',
      for (final f in floors) f: '${f.isEmpty ? 'No floor' : f}${counts == null ? '' : ' · ${counts![f] ?? 0}'}',
    },
    selected: selected,
    onSelected: onSelected,
  );
}

class FloorHeading extends StatelessWidget {
  const FloorHeading({super.key, required this.label, required this.line, this.continued = false});
  final String label, line;
  final bool continued;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return Container(
      margin: const EdgeInsets.only(top: 8, bottom: 2),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusSm)),
      child: Row(
        children: [
          Text(label.isEmpty ? 'No floor set' : label, style: t.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              continued ? '$line · continued' : line,
              overflow: TextOverflow.ellipsis,
              style: t.bodySmall?.copyWith(color: b.textMuted),
            ),
          ),
        ],
      ),
    );
  }
}

/// A building's units for the caretaker: search, status chips, floor chips,
/// grouped by floor, a page at a time.
class CaretakerUnitsView extends StatefulWidget {
  const CaretakerUnitsView({super.key, required this.buildingId, required this.units, required this.onOpen, this.header});
  final String buildingId;
  final List<Unit> units;
  final ValueChanged<Unit> onOpen;

  /// Above the search (the building switcher on wide screens).
  final Widget? header;

  @override
  State<CaretakerUnitsView> createState() => _CaretakerUnitsViewState();
}

class _CaretakerUnitsViewState extends State<CaretakerUnitsView> {
  final _search = TextEditingController();
  String _filter = 'all';
  String? _floor;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final phone = isPhone(context);
    final units = widget.units.where((u) => u.status != 'archived').toList();
    final floors = unitFloors(units);
    if (_floor != null && !floors.contains(_floor)) _floor = null;
    bool inFilter(Unit u) => switch (_filter) {
      'owing' => isOwing(u),
      'empty' => isEmptyUnit(u),
      'notice' => u.status == 'notice',
      _ => true,
    };
    final onFloor = units.where((u) => _floor == null || floorLabel(u.floor) == _floor).toList();
    final counts = {
      'all': onFloor.length,
      'owing': onFloor.where(isOwing).length,
      'empty': onFloor.where(isEmptyUnit).length,
      'notice': onFloor.where((u) => u.status == 'notice').length,
    };
    final shown = byFloorThenCode(onFloor.where((u) => inFilter(u) && unitHit(u, _search.text)).toList());
    final groupByFloor = _floor == null && floors.length > 1;
    final search = TextField(
      key: const Key('caretaker-unit-search'),
      controller: _search,
      decoration: toolbarInput(context, hint: 'Find a unit or tenant', icon: Icons.search),
      onChanged: (_) => setState(() {}),
    );
    final chips = ChipRow<String>(
      options: {
        'all': 'All ${counts['all']}',
        'owing': 'Owing ${counts['owing']}',
        'empty': 'Empty ${counts['empty']}',
        'notice': 'Moving out ${counts['notice']}',
      },
      selected: _filter,
      onSelected: (v) => setState(() => _filter = v),
    );
    return ResidentPage(
      title: phone ? null : 'Units',
      subtitle:
          '${nOf(units.length, 'unit')} · ${units.where(isOwing).length} owing · ${units.where(isEmptyUnit).length} empty. '
          'Open a unit to record a notice, a move-out or a repair.',
      children: [
        if (widget.header != null) ...[widget.header!, const SizedBox(height: 12)],
        if (phone) ...[
          search,
          const SizedBox(height: 10),
          chips,
        ] else
          Row(
            children: [
              SizedBox(width: 320, child: search),
              const SizedBox(width: 16),
              Expanded(child: chips),
            ],
          ),
        if (floors.length > 1) ...[
          const SizedBox(height: 8),
          FloorChips(floors: floors, selected: _floor, onSelected: (f) => setState(() => _floor = f)),
        ],
        SizedBox(height: phone ? 10 : 14),
        Panel(
          padding: EdgeInsets.symmetric(horizontal: phone ? 6 : 10, vertical: 6),
          child: shown.isEmpty
              ? FriendlyEmpty(
                  icon: Icons.search_off_rounded,
                  title: 'No units match',
                  line: _filter == 'owing' ? 'Nobody here owes rent.' : 'Try another filter, floor or search.',
                )
              : PagedColumn<Unit>(
                  id: 'caretaker-units',
                  items: shown,
                  noun: 'units',
                  signature: (widget.buildingId, _search.text, _filter, _floor),
                  separator: const Divider(height: 1),
                  groupOf: groupByFloor ? (u) => floorLabel(u.floor) : null,
                  groupHeader: (context, f, continued) {
                    final n = shown.where((u) => floorLabel(u.floor) == f).length;
                    return FloorHeading(label: f, line: '$n ${n == 1 ? 'unit' : 'units'}', continued: continued);
                  },
                  itemBuilder: (context, u, _) =>
                      _UnitRow(unit: u, onTap: () => widget.onOpen(u), floorShown: groupByFloor || _floor != null),
                ),
        ),
        if (!phone && shown.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text('Tap a unit for its balance, a notice, a repair or a statement.', style: t.bodySmall?.copyWith(color: b.textMuted)),
        ],
      ],
    );
  }
}

class _UnitRow extends StatelessWidget {
  const _UnitRow({required this.unit, required this.onTap, required this.floorShown});
  final Unit unit;
  final VoidCallback onTap;
  final bool floorShown;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final u = unit;
    final owing = isOwing(u);
    final floor = floorLabel(u.floor);
    final line = [
      if (!floorShown && floor.isNotEmpty) floor,
      u.status == 'notice' && u.moveOutDate != null
          ? 'Moving out ${friendlyDay(u.moveOutDate!)}'
          : owing
          ? (u.balance.ageing(DateTime.now()) == Ageing.current
                ? 'Owing · not late yet'
                : 'Owing · ${u.balance.ageing(DateTime.now()).label.toLowerCase()} late')
          : u.statusLabel,
    ].join(' · ');
    return InkWell(
      borderRadius: BorderRadius.circular(b.radiusMd),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
        child: Row(
          children: [
            CodeBadge(u.code),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    u.tenantName ?? (u.occupied ? 'Tenant' : 'No tenant'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  Text(line, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
                ],
              ),
            ),
            const SizedBox(width: 8),
            owing
                ? Text(
                    kes(u.balance.totalCents),
                    style: t.titleSmall?.copyWith(
                      color: ageingColor(u.balance.ageing(DateTime.now())),
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  )
                : (u.occupied ? StatusPill(label: 'Paid up', color: b.success) : StatusPill(label: u.statusLabel, color: b.textMuted)),
          ],
        ),
      ),
    );
  }
}

/// One occupied unit on the meters list.
class MeterRow {
  const MeterRow({required this.unit, this.last, this.now, this.used, this.status, this.reason, this.pending = false, this.billed = false, this.recent = const [], this.newMeter = false, this.carried = 0});
  final Unit unit;

  /// Last earlier reading, and this month's (null: not read yet).
  final num? last, now, used;

  /// Units used in the last few months, to notice a mistake or a leak at the meter.
  final List<num> recent;

  /// ok, baseline, check, or null while the office's check runs.
  final String? status, reason;

  /// Saved on the phone, waiting for signal.
  final bool pending;

  /// Already on a bill: only the office can put it right.
  final bool billed;

  /// The meter was replaced since the last reading: [last] is where the new one started, and
  /// [carried] is what the old one had still counted.
  final bool newMeter;
  final int carried;
  bool get read => now != null;
}

/// The meter when the tenant or the meter itself changed ([meterAt], units/{u}.meterAt), if that was after the
/// last reading and before this one: units are counted from there. Same rule as functions/src/water.ts.
num? meterFrom(Map<String, dynamic>? meterAt, {String? after, String? before}) {
  if (meterAt == null) return null;
  final day = '${meterAt['day']}', at = '${meterAt['at']}';
  // Times are stored in UTC; the days are Kenyan.
  String dayOf(String iso) => (DateTime.tryParse(iso)?.toUtc().add(const Duration(hours: 3)).toIso8601String() ?? iso).substring(0, 10);
  bool changedBy(String iso) => day.compareTo(dayOf(iso)) < 0 || (day == dayOf(iso) && at.compareTo(iso) <= 0);
  if (after != null && changedBy(after)) return null;
  if (before != null && !changedBy(before)) return null;
  return meterAt['m3'] as num?;
}

/// A meter to read because the tenant changed: units/{u}.meterDue, set until someone types the number.
class MeterDue {
  const MeterDue({required this.unit, required this.kind, required this.leaseId, required this.day});
  final Unit unit;

  /// 'out' (move-out) or 'in' (move-in).
  final String kind;
  final String leaseId, day;

  /// What is waiting in these units by [today] (YYYY-MM-DD), oldest first.
  static List<MeterDue> of(Iterable<Unit> units, String today) => [
        for (final u in units)
          for (final kind in const ['out', 'in'])
            if (u.meterDue?[kind] case final Map d when '${d['day']}'.compareTo(today) <= 0)
              MeterDue(unit: u, kind: kind, leaseId: '${d['leaseId']}', day: '${d['day']}'),
      ]..sort((a, b) => a.day.compareTo(b.day));
}

/// The month's water meter round for one building: progress, then the units
/// floor by floor, unread first, a page at a time. [onRead] starts entering at
/// one unit and walks on through the rest of [todo] (Save and next).
class CaretakerMetersView extends StatefulWidget {
  const CaretakerMetersView({
    super.key,
    required this.buildingId,
    required this.rows,
    required this.period,
    required this.rateLine,
    required this.onRead,
    this.onReadAgain,
    this.header,
    this.dues = const [],
    this.onReadDue,
    this.dueBusy,
  });

  /// Meters to read because a tenant moved out or in.
  final List<MeterDue> dues;
  final void Function(MeterDue due)? onReadDue;

  /// The one being loaded or saved.
  final MeterDue? dueBusy;
  final String buildingId;
  final List<MeterRow> rows;
  final String period;

  /// How the building bills water, under the progress bar.
  final String rateLine;

  /// Read [todo] in order from its first unit.
  final void Function(List<MeterRow> todo) onRead;

  /// Read a meter again when its number looked wrong.
  final void Function(MeterRow row)? onReadAgain;
  final Widget? header;

  @override
  State<CaretakerMetersView> createState() => _CaretakerMetersViewState();
}

class _CaretakerMetersViewState extends State<CaretakerMetersView> {
  final _search = TextEditingController();
  String _show = 'todo';
  String? _floor;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final phone = isPhone(context);
    final rows = widget.rows;
    final units = [for (final r in rows) r.unit];
    final floors = unitFloors(units);
    if (_floor != null && !floors.contains(_floor)) _floor = null;
    final order = {for (final (i, u) in byFloorThenCode(units).indexed) u.code: i};
    int byOrder(MeterRow a, MeterRow b) => order[a.unit.code]!.compareTo(order[b.unit.code]!);
    final done = rows.where((r) => r.read).length;
    final leftByFloor = <String, int>{};
    for (final r in rows.where((r) => !r.read)) {
      leftByFloor.update(floorLabel(r.unit.floor), (n) => n + 1, ifAbsent: () => 1);
    }
    final onFloor = rows.where((r) => _floor == null || floorLabel(r.unit.floor) == _floor).toList()..sort(byOrder);
    final todo = onFloor.where((r) => !r.read).toList();
    final checks = onFloor.where((r) => r.status == 'check').length;
    if (_show == 'check' && checks == 0) _show = 'todo';
    final shown = onFloor.where((r) {
      final f = switch (_show) {
        'todo' => !r.read,
        'done' => r.read,
        'check' => r.status == 'check',
        _ => true,
      };
      return f && unitHit(r.unit, _search.text);
    }).toList();
    final groupByFloor = _floor == null && floors.length > 1;
    final where = _floor == null ? '' : ' on ${_floor!.isEmpty ? 'units with no floor' : _floor}';
    return ResidentPage(
      title: phone ? null : 'Water meters',
      subtitle: 'Read every occupied unit once a month. Save and next moves to the next unit on the floor.',
      children: [
        if (widget.header != null) ...[widget.header!, const SizedBox(height: 12)],
        if (widget.dues.isNotEmpty) ...[
          Panel(
            key: const Key('meters-due'),
            title: 'Tenant changed: read these meters',
            subtitle: 'A tenant leaving pays up to this number; a new tenant pays from it. Read it the same day.',
            child: Column(
              children: [
                for (final (i, d) in widget.dues.indexed) ...[
                  if (i > 0) const Divider(height: 1),
                  ListRow(
                    leading: CodeBadge(d.unit.code),
                    title: 'Moved ${d.kind} · ${friendlyDay(d.day)}',
                    subtitle: d.kind == 'in' ? d.unit.tenantName : null,
                    trailing: FilledButton.tonal(
                      key: Key('due-${d.unit.code}-${d.kind}'),
                      onPressed: widget.onReadDue == null ? null : () => widget.onReadDue!(d),
                      child: widget.dueBusy?.leaseId == d.leaseId && widget.dueBusy?.kind == d.kind
                          ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Text('Read'),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        Panel(
          title: 'Water readings · ${formatMonth(widget.period)}',
          action: Text('$done / ${rows.length}', style: t.titleMedium?.copyWith(color: scheme.primary)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.rateLine, style: t.bodySmall),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(minHeight: 8, value: rows.isEmpty ? 0 : done / rows.length),
              ),
              const SizedBox(height: 8),
              Text(
                rows.isEmpty
                    ? 'No occupied units to read.'
                    : done == rows.length
                    ? 'All ${rows.length} occupied units read for ${formatMonth(widget.period)}. Well done.'
                    : '${rows.length - done} left to read. Readings save on the phone and send when there is signal.',
                style: t.bodySmall,
              ),
              if (todo.isNotEmpty) ...[
                const SizedBox(height: 12),
                FilledButton.icon(
                  key: const Key('meters-start'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: Text(
                    '${todo.length == onFloor.length ? 'Start' : 'Continue'} from ${todo.first.unit.code}$where',
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: () => widget.onRead(todo),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (phone) ...[
          TextField(
            controller: _search,
            decoration: toolbarInput(context, hint: 'Find a unit or tenant', icon: Icons.search),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 10),
        ],
        Row(
          children: [
            if (!phone) ...[
              SizedBox(
                width: 280,
                child: TextField(
                  controller: _search,
                  decoration: toolbarInput(context, hint: 'Find a unit or tenant', icon: Icons.search),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 16),
            ],
            Expanded(
              child: ChipRow<String>(
                options: {
                  'todo': 'To read ${todo.length}',
                  'done': 'Read ${onFloor.length - todo.length}',
                  if (checks > 0) 'check': 'Read again $checks',
                  'all': 'All ${onFloor.length}',
                },
                selected: _show,
                onSelected: (v) => setState(() => _show = v),
              ),
            ),
          ],
        ),
        if (floors.length > 1) ...[
          const SizedBox(height: 8),
          FloorChips(floors: floors, selected: _floor, counts: leftByFloor, onSelected: (f) => setState(() => _floor = f)),
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 2),
            child: Text('The figure on each floor is meters left to read.', style: t.labelSmall?.copyWith(color: b.textMuted)),
          ),
        ],
        const SizedBox(height: 12),
        Panel(
          padding: EdgeInsets.symmetric(horizontal: phone ? 6 : 10, vertical: 6),
          child: shown.isEmpty
              ? FriendlyEmpty(
                  icon: _show == 'todo' && todo.isEmpty ? Icons.task_alt_rounded : Icons.search_off_rounded,
                  title: _show == 'todo' && todo.isEmpty ? 'All read$where' : 'No units match',
                  line: _show == 'todo' && todo.isEmpty ? 'Every occupied unit here has this month\'s reading.' : 'Try another filter, floor or search.',
                )
              : PagedColumn<MeterRow>(
                  id: 'caretaker-meters',
                  items: shown,
                  noun: 'units',
                  signature: (widget.buildingId, _search.text, _show, _floor),
                  separator: const Divider(height: 1),
                  groupOf: groupByFloor ? (r) => floorLabel(r.unit.floor) : null,
                  groupHeader: (context, f, continued) {
                    final left = leftByFloor[f] ?? 0;
                    return FloorHeading(label: f, line: left == 0 ? 'all read' : '$left to read', continued: continued);
                  },
                  itemBuilder: (context, r, _) => _MeterRowTile(
                    row: r,
                    onReadAgain: widget.onReadAgain == null ? null : () => widget.onReadAgain!(r),
                    onRead: () {
                      final i = todo.indexWhere((x) => x.unit.code == r.unit.code);
                      widget.onRead(i < 0 ? [r] : todo.sublist(i));
                    },
                  ),
                ),
        ),
      ],
    );
  }
}

class _MeterRowTile extends StatelessWidget {
  const _MeterRowTile({required this.row, required this.onRead, this.onReadAgain});
  final MeterRow row;
  final VoidCallback? onReadAgain;
  final VoidCallback onRead;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final r = row;
    final now = r.now == null ? '' : '${wholeUnits(r.now!)}';
    final line = !r.read
        ? (r.last == null ? 'No reading yet' : r.newMeter ? 'New meter, started from ${wholeUnits(r.last!)}' : 'Last reading: ${wholeUnits(r.last!)}')
        : r.pending
        ? 'Meter $now · saved on phone, waiting for signal'
        : switch (r.status) {
            'ok' => 'Used ${unitsText(r.used ?? 0)} · meter $now',
            'baseline' => 'Meter $now · first reading',
            'check' => 'Meter $now · ${r.reason}',
            _ => 'Meter $now · checking…',
          };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Row(
        children: [
          CodeBadge(r.unit.code),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  r.unit.tenantName ?? r.unit.code,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
                Text(line, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.bodySmall),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (!r.read)
            FilledButton.tonal(onPressed: onRead, child: const Text('Read'))
          else if (r.status == 'check' && !r.pending && onReadAgain != null)
            OutlinedButton(onPressed: onReadAgain, child: const Text('Read again'))
          else ...[
            if (r.status != null && r.status != 'check' && !r.pending && !r.billed && onReadAgain != null)
              IconButton(
                key: Key('change-${r.unit.code}'),
                tooltip: 'Change this number',
                onPressed: onReadAgain,
                icon: const Icon(Icons.edit_outlined, size: 20),
              ),
            Icon(
              r.status == 'check' ? Icons.error_outline : (r.pending ? Icons.cloud_upload_outlined : Icons.check_circle),
              color: r.status == 'check' ? b.warning : b.success,
            ),
          ],
        ],
      ),
    );
  }
}

/// The current building and a button to change it, for the top of the
/// Units, Meters and Repairs pages when a caretaker has more than one building.
class CaretakerBuildingBar extends StatelessWidget {
  const CaretakerBuildingBar({super.key, required this.name, required this.detail, required this.onChange, this.compact = false});
  final String name, detail;
  final VoidCallback onChange;

  /// Phones: a slim bar under the app bar.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final body = Row(
      children: [
        Icon(Icons.apartment_rounded, size: compact ? 20 : 22, color: scheme.primary),
        SizedBox(width: compact ? 8 : 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: (compact ? t.bodyMedium : t.titleMedium)?.copyWith(fontWeight: FontWeight.w700),
              ),
              if (detail.isNotEmpty) Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
            ],
          ),
        ),
        TextButton.icon(
          key: const Key('change-building'),
          onPressed: onChange,
          icon: const Icon(Icons.swap_horiz_rounded, size: 18),
          label: const Text('Change'),
        ),
      ],
    );
    if (compact) {
      return Material(
        color: b.surfaceAlt,
        child: InkWell(
          onTap: onChange,
          child: Padding(padding: const EdgeInsets.fromLTRB(16, 4, 4, 4), child: body),
        ),
      );
    }
    return Panel(padding: const EdgeInsets.fromLTRB(16, 10, 8, 10), child: body);
  }
}

/// One meter reading: the number on the meter, and the units it comes to. Pops with
/// (reading, go on to the next unit).
class ReadingSheet extends StatefulWidget {
  final MeterRow row;
  final String period;
  final bool hasNext;

  /// Said instead of the tenant and month, when the meter is read because the tenant changed.
  final String? about;
  const ReadingSheet({super.key, required this.row, required this.period, required this.hasNext, this.about});
  @override
  State<ReadingSheet> createState() => _ReadingSheetState();
}

class _ReadingSheetState extends State<ReadingSheet> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final row = widget.row;
    // A pasted or typed decimal point starts the red numbers: only whole units count.
    final v = double.tryParse(_c.text.trim())?.floorToDouble();
    final last = row.last == null ? null : wholeUnits(row.last!);
    final low = v != null && last != null && v < last;
    final used = v != null && last != null ? v.toInt() - last + (low ? 0 : row.carried) : null;
    final high = used != null && tooManyUnits(used, row.recent);
    final again = row.status == 'check';
    // Typed wrong and noticed before it is billed.
    final fixing = row.read && !again;
    final same = row.read && v != null && v.toInt() == wholeUnits(row.now!);
    // At a change of tenant a lower number cannot be saved: the bill is made from it at once.
    final ready = v != null && !(fixing && same) && !(widget.about != null && low);
    void done(bool next) {
      if (ready) Navigator.pop(context, (v, next));
    }

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CodeBadge(row.unit.code),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Water meter', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                      Text(widget.about ?? '${row.unit.tenantName ?? ''} · ${formatMonth(widget.period)}', style: t.bodySmall),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (again) ...[
              Text('Typed before: ${wholeUnits(row.now!)}. ${row.reason ?? ''}', style: t.bodyMedium?.copyWith(color: context.brand.warning)),
              const SizedBox(height: 4),
              Text('Look at the meter again. If it is the same number, type it again to confirm it.', style: t.bodySmall),
              const SizedBox(height: 6),
            ],
            if (fixing) ...[
              Text('Typed before: ${wholeUnits(row.now!)}. Type the right number.', style: t.bodyMedium),
              const SizedBox(height: 4),
            ],
            if (last != null)
              Text(
                row.newMeter
                    ? 'New meter, started from $last.${row.carried > 0 ? ' ${unitsText(row.carried)} on the old one count too.' : ''}'
                    : 'Last reading: $last',
                style: t.bodyMedium,
              ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('meter-number'),
              controller: _c,
              autofocus: true,
              style: t.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Number on the meter', helperText: meterHelp),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => done(widget.hasNext),
            ),
            const SizedBox(height: 8),
            if (used != null)
              Text(
                low
                    ? 'Lower than ${row.newMeter ? 'the new meter started from' : 'the last reading'}. Look at the meter again.'
                    : same && again
                    ? '${unitsText(used)} used. Same number as before: saving confirms it.'
                    : high
                    ? '${unitsText(used)} used: much more than usual. Check the number, then look for a leak.'
                    : '${unitsText(used)} used',
                style: t.titleMedium?.copyWith(color: low || high ? context.brand.warning : context.brand.success),
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(onPressed: ready ? () => done(false) : null, child: const Text('Save')),
                ),
                if (widget.hasNext) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: ready ? () => done(true) : null,
                      icon: const Icon(Icons.arrow_forward_rounded),
                      label: const Text('Save and next'),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
