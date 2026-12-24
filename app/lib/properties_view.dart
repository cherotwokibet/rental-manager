// Properties and units, as a pure view (no Firebase): a short list of
// buildings, and a page for one building with its units.
//
// Why a building page and not "Show units" inside each card: with a 40-unit
// building open, every building after it slid a screen or more down the page,
// and closing it meant scrolling back up to find "Hide units". Design systems
// (AWS Cloudscape "table with nested resources", SAP Fiori master-detail)
// keep expanding rows for a handful of children and send larger sets to a
// detail page. Property managers (Buildium, AppFolio) do the same: Properties
// list, then a property page with its Units.
//
// The building list: one line per building with an occupancy bar, search
// (building, landlord or unit code), sort, pages of 25.
// The building page: counts that filter (Let, Vacant, ...), floors, a search,
// units grouped by floor, pages of 25 (ui/pager.dart).
//
// properties.dart feeds it from Firestore and opens the dialogs.
import 'package:flutter/material.dart';

import 'models.dart';
import 'ui/pager.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// A building as this page shows it.
class PropertyBuilding {
  const PropertyBuilding({
    required this.id,
    required this.name,
    this.landlordName,
    this.paybill,
    this.location,
    this.prefix,
    this.archived = false,
    this.hasLandlord = true,
  });
  final String id, name;
  final String? landlordName, paybill, location, prefix;
  final bool archived, hasLandlord;

  String get details => [
        landlordName ?? 'No landlord',
        paybill == null ? 'no paybill yet' : 'paybill $paybill',
        if (location != null && location!.isNotEmpty) location!,
        if (prefix != null && prefix!.isNotEmpty) 'codes $prefix-…',
      ].join(' · ');
}

/// A unit and the extra the page shows (its type: bedsitter, shop...).
class PropertyUnit {
  const PropertyUnit(this.unit, {this.unitType});
  final Unit unit;
  final String? unitType;
  String get code => unit.code;
}

/// What the buttons do. Null hides the button.
class PropertyActions {
  const PropertyActions({
    this.addLandlord,
    this.addBuilding,
    this.addUnits,
    this.uploadSheet,
    this.editBuilding,
    this.editLandlord,
    this.archive,
    this.restore,
    this.editUnit,
    this.removeUnit,
    this.restoreUnit,
  });
  final VoidCallback? addLandlord, addBuilding;
  final void Function(PropertyBuilding)? addUnits, uploadSheet, editBuilding, editLandlord, archive, restore;
  final void Function(PropertyUnit)? editUnit, removeUnit, restoreUnit;
}

/// The counts on a building page; each one is also a filter.
enum UnitFilter { all, let, vacant, other, outOfUse }

UnitFilter unitFilterOf(Unit u) => switch (u.status) {
      'archived' => UnitFilter.outOfUse,
      'occupied' || 'notice' => UnitFilter.let,
      'vacant' => UnitFilter.vacant,
      _ => UnitFilter.other,
    };

/// How a building's units stand.
class BuildingCounts {
  BuildingCounts(Iterable<PropertyUnit> units) {
    for (final u in units) {
      switch (unitFilterOf(u.unit)) {
        case UnitFilter.let:
          let++;
        case UnitFilter.vacant:
          vacant++;
        case UnitFilter.other:
          other++;
        case UnitFilter.outOfUse:
          outOfUse++;
        case UnitFilter.all:
          break;
      }
    }
  }
  int let = 0, vacant = 0, other = 0, outOfUse = 0;

  /// Units in use (out of use ones left out).
  int get live => let + vacant + other;

  int of(UnitFilter f) => switch (f) {
        UnitFilter.all => live,
        UnitFilter.let => let,
        UnitFilter.vacant => vacant,
        UnitFilter.other => other,
        UnitFilter.outOfUse => outOfUse,
      };
}

enum BuildingSort { name, vacant, units }

const _sorts = {BuildingSort.name: 'A–Z', BuildingSort.vacant: 'Most vacant', BuildingSort.units: 'Most units'};

/// Floor as people say it: "Floor 3", "Ground floor"; '' when not set.
String floorLabel(String? floor) {
  final f = floor?.trim() ?? '';
  if (f.isEmpty) return '';
  return f.toLowerCase().contains('floor') ? f[0].toUpperCase() + f.substring(1) : 'Floor $f';
}

/// Unit codes in natural order: B2 before B10, letters first.
int compareCodes(String a, String b) {
  final la = a.replaceAll(RegExp(r'\d'), ''), lb = b.replaceAll(RegExp(r'\d'), '');
  if (la != lb) return la.compareTo(lb);
  final na = int.tryParse(a.replaceAll(RegExp(r'\D'), '')) ?? 0;
  final nb = int.tryParse(b.replaceAll(RegExp(r'\D'), '')) ?? 0;
  return na != nb ? na.compareTo(nb) : a.compareTo(b);
}

/// A unit matches a search on its code (dashes ignored), name, type or tenant.
bool unitMatches(PropertyUnit u, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  final bare = q.replaceAll('-', '');
  return u.code.toLowerCase().replaceAll('-', '').contains(bare) ||
      [u.unit.label, u.unitType ?? '', u.unit.tenantName ?? ''].any((s) => s.toLowerCase().contains(q));
}

/// The units a building page shows for a filter, floor and search, by floor then code.
List<PropertyUnit> unitsToShow(List<PropertyUnit> units, {UnitFilter filter = UnitFilter.all, String? floor, String query = ''}) {
  final out = units.where((u) {
    final f = unitFilterOf(u.unit);
    if (filter == UnitFilter.all ? f == UnitFilter.outOfUse : f != filter) return false;
    if (floor != null && floorLabel(u.unit.floor) != floor) return false;
    return unitMatches(u, query);
  }).toList();
  final floors = floorOrder(units);
  out.sort((a, b) {
    final fa = floors.indexOf(floorLabel(a.unit.floor)), fb = floors.indexOf(floorLabel(b.unit.floor));
    return fa != fb ? fa.compareTo(fb) : compareCodes(a.code, b.code);
  });
  return out;
}

/// The building's floors in the order their first units come (by code), so
/// "Ground floor" or "Floor 1" leads; '' (no floor) last.
List<String> floorOrder(List<PropertyUnit> units) {
  final sorted = [...units]..sort((a, b) => compareCodes(a.code, b.code));
  final out = <String>[];
  for (final u in sorted) {
    final f = floorLabel(u.unit.floor);
    if (f.isNotEmpty && !out.contains(f)) out.add(f);
  }
  return [...out, ''];
}

/// Buildings for the list: search on name, landlord, prefix or any unit code; sorted.
List<PropertyBuilding> buildingsToShow(
  List<PropertyBuilding> buildings,
  Map<String, List<PropertyUnit>> units, {
  String query = '',
  bool showArchived = false,
  BuildingSort sort = BuildingSort.name,
}) {
  final q = query.trim().toLowerCase();
  final out = buildings.where((b) {
    if (b.archived && !showArchived) return false;
    if (q.isEmpty) return true;
    return '${b.name} ${b.landlordName ?? ''} ${b.prefix ?? ''}'.toLowerCase().contains(q) ||
        unitCodeHits(units[b.id] ?? const [], q).isNotEmpty;
  }).toList();
  final counts = {for (final b in out) b.id: BuildingCounts(units[b.id] ?? const [])};
  int byName(PropertyBuilding a, PropertyBuilding b) => a.name.toLowerCase().compareTo(b.name.toLowerCase());
  out.sort((a, b) {
    // Buildings no longer managed always go last.
    if (a.archived != b.archived) return a.archived ? 1 : -1;
    final ca = counts[a.id]!, cb = counts[b.id]!;
    final by = switch (sort) {
      BuildingSort.name => 0,
      BuildingSort.vacant => cb.vacant.compareTo(ca.vacant),
      BuildingSort.units => cb.live.compareTo(ca.live),
    };
    return by != 0 ? by : byName(a, b);
  });
  return out;
}

/// Unit codes in a building that a search names (so the list can say why a building matched).
List<String> unitCodeHits(List<PropertyUnit> units, String query) {
  final q = query.trim().toLowerCase().replaceAll('-', '');
  if (q.length < 2) return const [];
  return [for (final u in units) if (u.code.toLowerCase().replaceAll('-', '').contains(q)) u.code]..sort(compareCodes);
}

class PropertiesView extends StatefulWidget {
  const PropertiesView({
    super.key,
    required this.buildings,
    required this.units,
    this.actions = const PropertyActions(),
    this.hasLandlords = true,
    this.isAdmin = true,
    this.initialBuilding,
  });
  final List<PropertyBuilding> buildings;

  /// Units by building id.
  final Map<String, List<PropertyUnit>> units;
  final PropertyActions actions;
  final bool hasLandlords, isAdmin;

  /// Opens on this building's page (previews and tests).
  final String? initialBuilding;

  @override
  State<PropertiesView> createState() => _PropertiesViewState();
}

class _PropertiesViewState extends State<PropertiesView> {
  final _search = TextEditingController();
  BuildingSort _sort = BuildingSort.name;
  bool _showArchived = false;
  late String? _open = widget.initialBuilding;

  /// Unit search to start the building page with (a unit code typed in the list's search).
  String _openWith = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _openBuilding(PropertyBuilding b) {
    final hits = unitCodeHits(widget.units[b.id] ?? const [], _search.text);
    setState(() {
      _open = b.id;
      _openWith = hits.isEmpty ? '' : _search.text.trim();
    });
  }

  @override
  Widget build(BuildContext context) {
    final open = widget.buildings.where((b) => b.id == _open).firstOrNull;
    if (open != null) {
      return BuildingPage(
        key: ValueKey('building-${open.id}'),
        building: open,
        units: widget.units[open.id] ?? const [],
        actions: widget.actions,
        isAdmin: widget.isAdmin,
        initialQuery: _openWith,
        onBack: () => setState(() => _open = null),
      );
    }
    return _list(context);
  }

  Widget _list(BuildContext context) {
    final a = widget.actions;
    final phone = isPhone(context);
    final archivedCount = widget.buildings.where((b) => b.archived).length;
    final managed = widget.buildings.length - archivedCount;
    final allCounts = BuildingCounts([
      for (final b in widget.buildings)
        if (!b.archived) ...?widget.units[b.id],
    ]);
    final shown = buildingsToShow(widget.buildings, widget.units, query: _search.text, showArchived: _showArchived, sort: _sort);

    return ListView(key: const PageStorageKey('properties-list'), padding: pagePadding(context), children: [
      PageHeader(
        title: 'Properties and units',
        leading: StatusPill(label: '$managed buildings · ${allCounts.live} units', color: Theme.of(context).colorScheme.primary),
        subtitle: 'Open a building to see its units, add more and set the asking rent and deposit. '
            'A unit\'s code is the account tenants type at M-Pesa.',
        actions: [
          if (a.addLandlord != null)
            OutlinedButton.icon(
              key: const Key('add-landlord'),
              icon: const Icon(Icons.person_add_alt_outlined, size: 18),
              label: const Text('Add landlord'),
              onPressed: a.addLandlord,
            ),
          if (a.addBuilding != null)
            FilledButton.icon(
              key: const Key('add-property'),
              icon: const Icon(Icons.add_business_outlined, size: 18),
              label: const Text('Add building'),
              onPressed: a.addBuilding,
            ),
        ],
      ),
      if (!widget.hasLandlords)
        Panel(
          child: EmptyState(
            icon: Icons.person_add_alt_outlined,
            line: widget.isAdmin
                ? 'Start by adding a landlord (the owner, with their paybill), then their building, then its units.'
                : 'No landlords yet. An office admin adds landlords and buildings.',
          ),
        )
      else if (widget.buildings.isEmpty)
        Panel(
          child: EmptyState(
            icon: Icons.apartment_outlined,
            line: widget.isAdmin ? 'No buildings yet. Add building to start.' : 'No buildings yet. An office admin adds them.',
          ),
        )
      else ...[
        Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SizedBox(
            width: phone ? double.infinity : 340,
            child: TextField(
              key: const Key('properties-search'),
              controller: _search,
              decoration: toolbarInput(context, icon: Icons.search, hint: 'Search building, landlord or unit code'),
              onChanged: (_) => setState(() {}),
            ),
          ),
          ChipRow<BuildingSort>(options: _sorts, selected: _sort, onSelected: (s) => setState(() => _sort = s)),
          if (archivedCount > 0)
            FilterChip(
              label: Text('Show $archivedCount no longer managed'),
              selected: _showArchived,
              onSelected: (v) => setState(() => _showArchived = v),
            ),
        ]),
        const SizedBox(height: 14),
        Panel(
          padding: EdgeInsets.symmetric(horizontal: phone ? 10 : 14, vertical: 6),
          child: shown.isEmpty
              ? EmptyState(icon: Icons.search_off, line: 'No building, landlord or unit matches "${_search.text.trim()}".')
              : PagedColumn<PropertyBuilding>(
                  id: 'properties',
                  items: shown,
                  noun: 'buildings',
                  signature: (_search.text, _sort, _showArchived),
                  separator: const Divider(height: 1),
                  itemBuilder: (context, b, _) => BuildingRow(
                    building: b,
                    counts: BuildingCounts(widget.units[b.id] ?? const []),
                    hits: unitCodeHits(widget.units[b.id] ?? const [], _search.text),
                    onTap: () => _openBuilding(b),
                  ),
                ),
        ),
      ],
    ]);
  }
}

/// Let / vacant / other as one thin bar, so a long list can be scanned for gaps.
class OccupancyBar extends StatelessWidget {
  const OccupancyBar({super.key, required this.counts, this.height = 6});
  final BuildingCounts counts;
  final double height;

  @override
  Widget build(BuildContext context) {
    final b = context.brand;
    final parts = [(counts.let, b.success), (counts.vacant, b.warning), (counts.other, b.textMuted)];
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: SizedBox(
        height: height,
        child: counts.live == 0
            ? Container(color: b.surfaceAlt)
            : Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final (n, c) in parts)
                  if (n > 0) Expanded(flex: n, child: Container(color: c)),
              ]),
      ),
    );
  }
}

/// One building in the list: name, owner, how full it is. Tap to open.
class BuildingRow extends StatelessWidget {
  const BuildingRow({super.key, required this.building, required this.counts, this.hits = const [], required this.onTap});
  final PropertyBuilding building;
  final BuildingCounts counts;

  /// Unit codes the search named.
  final List<String> hits;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final phone = isPhone(context);
    final c = counts;

    final name = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Flexible(
          child: Text(building.name,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700, color: scheme.onSurface)),
        ),
        if (building.archived) ...[
          const SizedBox(width: 8),
          StatusPill(label: 'No longer managed', color: b.textMuted),
        ],
      ]),
      Text(building.details, maxLines: phone ? 2 : 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
      if (hits.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            hits.length == 1 ? 'Unit ${hits.first} is here' : 'Units ${hits.take(3).join(', ')}${hits.length > 3 ? ' and ${hits.length - 3} more' : ''} are here',
            style: t.bodySmall?.copyWith(color: scheme.primary, fontWeight: FontWeight.w600),
          ),
        ),
    ]);

    final summary = c.live == 0 && c.outOfUse == 0
        ? Text('No units yet', style: t.bodySmall?.copyWith(color: b.textMuted))
        : Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text.rich(
              TextSpan(children: [
                TextSpan(text: '${c.let} of ${c.live} let', style: TextStyle(fontWeight: FontWeight.w700, color: scheme.onSurface)),
                if (c.vacant > 0) TextSpan(text: ' · ${c.vacant} vacant', style: TextStyle(color: b.warning, fontWeight: FontWeight.w600)),
              ]),
              style: t.bodySmall,
            ),
            const SizedBox(height: 6),
            OccupancyBar(counts: c),
          ]);

    final avatar = CircleAvatar(
      radius: 18,
      backgroundColor: building.archived ? b.surfaceAlt : b.primarySoft,
      child: Icon(Icons.apartment_rounded, color: building.archived ? b.textMuted : scheme.primary, size: 20),
    );

    return InkWell(
      key: Key('open-building-${building.id}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(b.radiusSm),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
        child: phone
            ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                avatar,
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [name, const SizedBox(height: 8), summary]),
                ),
                Icon(Icons.chevron_right, color: b.textMuted),
              ])
            : Row(children: [
                avatar,
                const SizedBox(width: 14),
                Expanded(child: name),
                const SizedBox(width: 16),
                SizedBox(width: 230, child: summary),
                const SizedBox(width: 12),
                Icon(Icons.chevron_right, color: b.textMuted),
              ]),
      ),
    );
  }
}

/// One building's page: what it is, buttons, and its units a page at a time.
class BuildingPage extends StatefulWidget {
  const BuildingPage({
    super.key,
    required this.building,
    required this.units,
    required this.actions,
    required this.onBack,
    this.isAdmin = true,
    this.initialQuery = '',
  });
  final PropertyBuilding building;
  final List<PropertyUnit> units;
  final PropertyActions actions;
  final VoidCallback onBack;
  final bool isAdmin;
  final String initialQuery;

  @override
  State<BuildingPage> createState() => _BuildingPageState();
}

class _BuildingPageState extends State<BuildingPage> {
  late final _search = TextEditingController(text: widget.initialQuery);
  UnitFilter _filter = UnitFilter.all;
  String? _floor;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String _filterLabel(UnitFilter f, BuildingCounts c) => switch (f) {
        UnitFilter.all => 'All ${c.live}',
        UnitFilter.let => 'Let ${c.let}',
        UnitFilter.vacant => 'Vacant ${c.vacant}',
        UnitFilter.other => 'Repair or not rented ${c.other}',
        UnitFilter.outOfUse => 'Out of use ${c.outOfUse}',
      };

  @override
  Widget build(BuildContext context) {
    final bld = widget.building;
    final a = widget.actions;
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final phone = isPhone(context);
    final c = BuildingCounts(widget.units);
    final floors = floorOrder(widget.units.where((u) => unitFilterOf(u.unit) != UnitFilter.outOfUse).toList())..remove('');
    if (_floor != null && !floors.contains(_floor)) _floor = null;
    if (_filter != UnitFilter.all && c.of(_filter) == 0) _filter = UnitFilter.all;
    final shown = unitsToShow(widget.units, filter: _filter, floor: _floor, query: _search.text);
    final groupByFloor = _floor == null && floors.length > 1;

    final actions = <Widget>[
      if (!bld.archived && a.addUnits != null)
        FilledButton.tonalIcon(
          key: Key('add-units-${bld.id}'),
          icon: const Icon(Icons.add, size: 18),
          label: const Text('Add units'),
          onPressed: () => a.addUnits!(bld),
        ),
      if (!bld.archived && a.uploadSheet != null)
        OutlinedButton.icon(
          key: Key('upload-units-${bld.id}'),
          icon: const Icon(Icons.upload_file_outlined, size: 18),
          label: const Text('Upload sheet'),
          onPressed: () => a.uploadSheet!(bld),
        ),
      if (widget.isAdmin)
        PopupMenuButton<String>(
          key: Key('building-menu-${bld.id}'),
          tooltip: 'More',
          onSelected: (v) => switch (v) {
            'edit' => a.editBuilding?.call(bld),
            'landlord' => a.editLandlord?.call(bld),
            'archive' => a.archive?.call(bld),
            'restore' => a.restore?.call(bld),
            _ => null,
          },
          itemBuilder: (_) => [
            if (a.editBuilding != null) const PopupMenuItem(value: 'edit', child: Text('Edit building')),
            if (bld.hasLandlord && a.editLandlord != null) const PopupMenuItem(value: 'landlord', child: Text('Edit landlord and paybill')),
            if (bld.archived && a.restore != null)
              const PopupMenuItem(value: 'restore', child: Text('Manage again'))
            else if (!bld.archived && a.archive != null)
              const PopupMenuItem(value: 'archive', child: Text('Stop managing this building')),
          ],
        ),
    ];

    final filters = {
      for (final f in UnitFilter.values)
        if (f == UnitFilter.all || c.of(f) > 0) f: _filterLabel(f, c),
    };

    return ListView(key: PageStorageKey('building-${bld.id}'), padding: pagePadding(context), children: [
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: const Key('back-to-buildings'),
          style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
          icon: const Icon(Icons.arrow_back, size: 18),
          label: const Text('All buildings'),
          onPressed: widget.onBack,
        ),
      ),
      const SizedBox(height: 6),
      Panel(
        padding: EdgeInsets.all(phone ? 14 : 18),
        color: bld.archived ? b.surfaceAlt : null,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 12,
            children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                CircleAvatar(
                  radius: 22,
                  backgroundColor: b.primarySoft,
                  child: Icon(Icons.apartment_rounded, color: scheme.primary, size: 24),
                ),
                const SizedBox(width: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: phone ? 250 : 480),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(bld.name, style: (phone ? t.titleLarge?.copyWith(fontSize: 19) : t.titleLarge)?.copyWith(fontWeight: FontWeight.w700)),
                    Text(bld.details, style: t.bodySmall),
                  ]),
                ),
              ]),
              Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: actions),
            ],
          ),
          if (bld.archived) ...[
            const SizedBox(height: 10),
            Align(alignment: Alignment.centerLeft, child: StatusPill(label: 'No longer managed', color: b.textMuted, icon: Icons.inventory_2_outlined)),
          ],
          if (c.live > 0) ...[
            const SizedBox(height: 14),
            Row(children: [
              Expanded(child: OccupancyBar(counts: c, height: 8)),
              const SizedBox(width: 12),
              Text('${(c.let * 100 / c.live).round()}% let', style: t.bodySmall?.copyWith(fontWeight: FontWeight.w700)),
            ]),
          ],
        ]),
      ),
      const SizedBox(height: 14),
      if (widget.units.isEmpty)
        Panel(
          child: EmptyState(
            icon: Icons.meeting_room_outlined,
            line: bld.archived
                ? 'This building has no units.'
                : 'No units yet. Use Add units for one or a range (B1 to B10), or Upload sheet for an Excel list.',
          ),
        )
      else ...[
        Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SizedBox(
            width: phone ? double.infinity : 300,
            child: TextField(
              key: const Key('units-search'),
              controller: _search,
              decoration: toolbarInput(context, icon: Icons.search, hint: 'Search unit, type or tenant'),
              onChanged: (_) => setState(() {}),
            ),
          ),
          ChipRow<UnitFilter>(options: filters, selected: _filter, onSelected: (f) => setState(() => _filter = f)),
        ]),
        if (floors.length > 1) ...[
          const SizedBox(height: 10),
          ChipRow<String?>(
            options: {null: 'All floors', for (final f in floors) f: f},
            selected: _floor,
            onSelected: (f) => setState(() => _floor = f),
          ),
        ],
        const SizedBox(height: 12),
        Panel(
          padding: EdgeInsets.symmetric(horizontal: phone ? 10 : 14, vertical: 6),
          child: shown.isEmpty
              ? const EmptyState(icon: Icons.search_off, line: 'No units match. Clear the search or pick another filter.')
              : PagedColumn<PropertyUnit>(
                  id: 'property-units',
                  items: shown,
                  noun: 'units',
                  signature: (bld.id, _search.text, _filter, _floor),
                  separator: const Divider(height: 1),
                  groupOf: groupByFloor ? (u) => floorLabel(u.unit.floor) : null,
                  groupHeader: (context, floor, continued) => _FloorHeading(
                    label: floor.isEmpty ? 'No floor set' : floor,
                    count: shown.where((x) => floorLabel(x.unit.floor) == floor).length,
                    continued: continued,
                  ),
                  itemBuilder: (context, u, _) => PropertyUnitRow(unit: u, actions: a, buildingArchived: bld.archived, floorShown: groupByFloor),
                ),
        ),
      ],
    ]);
  }
}

class _FloorHeading extends StatelessWidget {
  const _FloorHeading({required this.label, required this.count, this.continued = false});
  final String label;
  final int count;
  final bool continued;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return Container(
      margin: const EdgeInsets.only(top: 8, bottom: 2),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusSm)),
      child: Row(children: [
        Text(label, style: t.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(width: 8),
        Text(continued ? '$count units · continued' : '$count units', style: t.bodySmall?.copyWith(color: b.textMuted)),
      ]),
    );
  }
}

/// One unit: code, what it is, rent, tenant, status, edit and remove.
class PropertyUnitRow extends StatelessWidget {
  const PropertyUnitRow({super.key, required this.unit, required this.actions, this.buildingArchived = false, this.floorShown = false});
  final PropertyUnit unit;
  final PropertyActions actions;
  final bool buildingArchived;

  /// A floor heading above already names the floor.
  final bool floorShown;

  @override
  Widget build(BuildContext context) {
    final u = unit.unit;
    final b = context.brand;
    final archived = u.status == 'archived';
    final let = u.occupied;
    final floor = floorLabel(u.floor);
    final phone = isPhone(context);
    final pill = StatusPill(
      label: archived ? 'Out of use' : u.statusLabel,
      color: archived ? b.textMuted : (let ? b.success : (u.status == 'vacant' ? b.warning : b.textMuted)),
    );
    return ListRow(
      key: Key('unit-row-${u.code}'),
      leading: CodeBadge(u.code, width: phone ? 68 : 86),
      title: [
        if (u.label != u.code) u.label,
        if (unit.unitType != null) unit.unitType!,
        if (floor.isNotEmpty && !floorShown) floor,
        if (u.label == u.code && unit.unitType == null && floor.isEmpty) u.use == 'commercial' ? 'Commercial' : 'Unit',
      ].join(' · '),
      subtitle: [
        '${kes(u.baseRentCents)} / month',
        if (u.depositCents != null) 'deposit ${kes(u.depositCents!)}',
        if (u.tenantName != null) u.tenantName!,
      ].join(' · '),
      // On phones the row opens the edit form and the rest goes in a menu, so the name keeps its room.
      onTap: phone && !archived && actions.editUnit != null ? () => actions.editUnit!(unit) : null,
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        pill,
        if (phone)
          PopupMenuButton<String>(
            key: Key('unit-menu-${u.code}'),
            tooltip: 'More for ${u.code}',
            icon: const Icon(Icons.more_vert, size: 20),
            onSelected: (v) => switch (v) {
              'edit' => actions.editUnit?.call(unit),
              'remove' => actions.removeUnit?.call(unit),
              'restore' => actions.restoreUnit?.call(unit),
              _ => null,
            },
            itemBuilder: (_) => [
              if (!archived && actions.editUnit != null) const PopupMenuItem(value: 'edit', child: Text('Edit')),
              if (!archived && !let && actions.removeUnit != null) const PopupMenuItem(value: 'remove', child: Text('Remove')),
              if (archived && !buildingArchived && actions.restoreUnit != null) const PopupMenuItem(value: 'restore', child: Text('Use again')),
            ],
          )
        else ...[
          if (!archived && actions.editUnit != null)
            IconButton(
              tooltip: 'Edit ${u.code}',
              icon: const Icon(Icons.edit_outlined, size: 20),
              onPressed: () => actions.editUnit!(unit),
            ),
          if (!archived && !let && actions.removeUnit != null)
            IconButton(
              key: Key('remove-${u.code}'),
              tooltip: 'Remove ${u.code}',
              icon: const Icon(Icons.delete_outline, size: 20),
              onPressed: () => actions.removeUnit!(unit),
            )
          else if (!archived && actions.removeUnit != null)
            // Keeps the pills lined up down the list.
            const SizedBox(width: 40),
          if (archived && !buildingArchived && actions.restoreUnit != null)
            TextButton(onPressed: () => actions.restoreUnit!(unit), child: const Text('Use again')),
        ],
      ]),
    );
  }
}

/// Who pays the water company for the building, and what that does to the landlord's payout.
class WaterBillChoice extends StatelessWidget {
  const WaterBillChoice({super.key, required this.paidBy, required this.onChanged});
  final String paidBy;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Who pays the building\'s water bill?', style: t.titleSmall),
      const SizedBox(height: 6),
      SegmentedButton<String>(
        key: const Key('water-paid-by'),
        segments: const [
          ButtonSegment(value: 'landlord', label: Text('Landlord')),
          ButtonSegment(value: 'agency', label: Text('Agency')),
        ],
        selected: {paidBy},
        onSelectionChanged: (s) => onChanged(s.first),
      ),
      const SizedBox(height: 6),
      Text(
        paidBy == 'agency'
            ? 'The agency keeps what tenants pay for water. Water used while a unit is empty is taken off the landlord\'s payout, at the price above. Do not also enter the water bill as an expense.'
            : 'What tenants pay for water goes to the landlord. Water used while a unit is empty is shown on their statement; nothing is taken off for it.',
        style: t.bodySmall,
      ),
      const SizedBox(height: 4),
      Text('A change counts for every statement made from now on.', style: t.bodySmall),
    ]);
  }
}
