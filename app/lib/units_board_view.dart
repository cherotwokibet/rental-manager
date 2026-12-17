import 'package:flutter/material.dart';

import 'models.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// The colour of each ageing band, on the board and in the caretaker app.
Color ageingColor(Ageing a) => switch (a) {
      Ageing.credit => const Color(0xFF1D5FBF),
      Ageing.clear => const Color(0xFF28622A),
      Ageing.current => const Color(0xFF717171),
      Ageing.d1to30 => const Color(0xFFB7791F),
      Ageing.d31to60 => const Color(0xFFC2410C),
      Ageing.d60plus => const Color(0xFFB91C1C),
    };

/// Which units the board shows.
enum UnitFilter { all, arrears, over60, credit, notOccupied }

/// How the board orders units. [code] keeps them under their building;
/// the others make one list across all buildings (a worklist for collections).
enum UnitSort { code, owedMost, oldestDebt }

enum UnitView { cards, list }

/// Above this many buildings the board opens with every building folded to
/// its one-line summary, so a big portfolio reads as a list of buildings first.
const foldAbove = 6;

/// A building's line on the board: name, landlord and its units' totals.
class _Building {
  _Building(this.id, this.name, this.landlord);
  final String id, name, landlord;
  final units = <Unit>[];
  int get let => units.where((u) => u.occupied).length;
  int get owed => units.fold(0, (s, u) => s + (u.balance.totalCents > 0 ? u.balance.totalCents : 0));
  int get inArrears => units.where((u) => u.balance.totalCents > 0).length;
  String get label => landlord.isEmpty ? name : '$name · $landlord';
}

/// The board itself, given the units (so it can be previewed and tested without Firestore).
class UnitsBoardView extends StatefulWidget {
  final List<Unit> units;
  final ValueChanged<Unit> onOpen;
  final DateTime? now;
  const UnitsBoardView({super.key, required this.units, required this.onOpen, this.now});
  @override
  State<UnitsBoardView> createState() => _UnitsBoardViewState();
}

class _UnitsBoardViewState extends State<UnitsBoardView> {
  UnitFilter _filter = UnitFilter.all;
  UnitSort _sort = UnitSort.code;
  UnitView _view = UnitView.cards;
  String _query = '';
  String? _property;
  final _search = TextEditingController();

  /// Buildings the user opened or folded by hand; the rest follow [_foldByDefault].
  final _toggled = <String>{};
  bool? _allOpen;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  DateTime get _now => widget.now ?? DateTime.now();

  bool _matches(Unit u) {
    final q = _query.trim().toLowerCase();
    if (q.isNotEmpty &&
        !u.code.toLowerCase().contains(q) &&
        !(u.tenantName ?? '').toLowerCase().contains(q) &&
        !u.propertyName.toLowerCase().contains(q) &&
        !(u.landlordName ?? '').toLowerCase().contains(q)) {
      return false;
    }
    if (_property != null && u.propertyId != _property) return false;
    return switch (_filter) {
      UnitFilter.all => true,
      UnitFilter.arrears => u.balance.totalCents > 0,
      UnitFilter.over60 => u.balance.totalCents > 0 && u.balance.ageing(_now) == Ageing.d60plus,
      UnitFilter.credit => u.balance.totalCents < 0,
      UnitFilter.notOccupied => !u.occupied,
    };
  }

  bool _isOpen(String id, int buildingCount) {
    // Narrowed views (a search, one building) always show their units.
    if (_query.trim().isNotEmpty || _property != null || buildingCount <= 1) return true;
    final base = _allOpen ?? buildingCount <= foldAbove;
    return _toggled.contains(id) ? !base : base;
  }

  void _setFilter(UnitFilter f) => setState(() => _filter = _filter == f && f != UnitFilter.all ? UnitFilter.all : f);

  void _clear() => setState(() {
        _filter = UnitFilter.all;
        _query = '';
        _search.clear();
        _property = null;
      });

  @override
  Widget build(BuildContext context) {
    final now = _now;
    final all = [...widget.units]..sort(_byCode);
    final buildings = <String, _Building>{};
    for (final u in all) {
      buildings.putIfAbsent(u.propertyId, () => _Building(u.propertyId, u.propertyName, u.landlordName ?? '')).units.add(u);
    }
    final shown = all.where(_matches).toList();
    final grouped = _sort == UnitSort.code;
    if (!grouped) shown.sort(_sort == UnitSort.owedMost ? _byOwed : _byOldest);
    final groups = <String, _Building>{};
    for (final u in shown) {
      final b = buildings[u.propertyId]!;
      groups.putIfAbsent(u.propertyId, () => _Building(b.id, b.name, b.landlord)).units.add(u);
    }
    final pad = pagePadding(context);
    final phone = isPhone(context);
    final narrowed = _query.trim().isNotEmpty || _property != null;
    final canFold = grouped && !narrowed && groups.length > 1;
    final openCount = groups.keys.where((id) => _isOpen(id, groups.length)).length;

    final toolbar = _Toolbar(
      phone: phone,
      search: _search,
      onQuery: (v) => setState(() => _query = v),
      building: _property == null ? null : buildings[_property]?.label,
      onPickBuilding: () async {
        final picked = await _pickBuilding(context, buildings.values.toList(), _property);
        if (picked != null) setState(() => _property = picked.isEmpty ? null : picked);
      },
      filter: _filter,
      onFilter: _setFilter,
      sort: _sort,
      onSort: (s) => setState(() => _sort = s),
      view: _view,
      onView: (v) => setState(() => _view = v),
      count: '${shown.length} of ${all.length} units${groups.length > 1 ? ' in ${groups.length} buildings' : ''}',
      fold: canFold
          ? TextButton.icon(
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              icon: Icon(openCount == groups.length ? Icons.unfold_less : Icons.unfold_more, size: 18),
              label: Text(openCount == groups.length ? 'Fold all' : 'Open all'),
              onPressed: () => setState(() {
                _allOpen = openCount != groups.length;
                _toggled.clear();
              }),
            )
          : null,
    );

    Widget units(List<Unit> list, {required bool showBuilding}) => _view == UnitView.cards
        ? SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: pad.left),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: phone ? 200 : 230, mainAxisExtent: 104, mainAxisSpacing: 10, crossAxisSpacing: 10),
              itemCount: list.length,
              itemBuilder: (_, i) => UnitTile(unit: list[i], now: now, showBuilding: showBuilding, onTap: () => widget.onOpen(list[i])),
            ),
          )
        : SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: pad.left),
            sliver: _UnitList(units: list, now: now, phone: phone, showBuilding: showBuilding, onOpen: widget.onOpen),
          );

    return CustomScrollView(slivers: [
      SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(pad.left, pad.top, pad.right, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const PageHeader(title: 'Units and balances', subtitle: 'Every unit, its tenant and what they owe, from the ledger.'),
            _Summary(units: all, now: now, filter: _filter, onFilter: _setFilter),
          ]),
        ),
      ),
      // The search, filters and view stay in reach while scrolling a long board.
      if (phone)
        SliverToBoxAdapter(child: Padding(padding: EdgeInsets.fromLTRB(pad.left, 8, pad.right, 0), child: toolbar))
      else
        SliverPersistentHeader(pinned: true, delegate: _PinnedToolbar(toolbar, pad.left)),
      if (shown.isEmpty)
        SliverToBoxAdapter(
          child: FriendlyEmpty(
            icon: Icons.search_off,
            title: 'No units match',
            line: 'Try another search, or clear the filters to see every unit.',
            action: OutlinedButton(onPressed: _clear, child: const Text('Clear filters')),
          ),
        )
      else if (grouped)
        for (final g in groups.values) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(pad.left, 12, pad.right, 0),
              child: _BuildingHeader(
                building: g,
                whole: buildings[g.id]!,
                now: now,
                open: _isOpen(g.id, groups.length),
                canFold: canFold,
                onToggle: () => setState(() => _toggled.contains(g.id) ? _toggled.remove(g.id) : _toggled.add(g.id)),
              ),
            ),
          ),
          if (_isOpen(g.id, groups.length)) ...[
            const SliverToBoxAdapter(child: SizedBox(height: 10)),
            units(g.units, showBuilding: false),
            const SliverToBoxAdapter(child: SizedBox(height: 8)),
          ],
        ]
      else ...[
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(pad.left, 16, pad.right, 10),
            child: Text(_sort == UnitSort.owedMost ? 'All buildings, most owed first' : 'All buildings, oldest debt first',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          ),
        ),
        units(shown, showBuilding: groups.length > 1),
      ],
      SliverToBoxAdapter(child: SizedBox(height: pad.bottom + 16)),
    ]);
  }

  static int _byCode(Unit a, Unit b) {
    final c = a.propertyId.compareTo(b.propertyId);
    if (c != 0) return c;
    final na = int.tryParse(a.code.replaceAll(RegExp(r'\D'), ''));
    final nb = int.tryParse(b.code.replaceAll(RegExp(r'\D'), ''));
    final la = a.code.replaceAll(RegExp(r'\d'), ''), lb = b.code.replaceAll(RegExp(r'\d'), '');
    if (la != lb) return la.compareTo(lb);
    return (na ?? 0).compareTo(nb ?? 0);
  }

  static int _byOwed(Unit a, Unit b) {
    final c = b.balance.totalCents.compareTo(a.balance.totalCents);
    return c != 0 ? c : _byCode(a, b);
  }

  static int _byOldest(Unit a, Unit b) {
    // Units that owe come first, oldest unpaid month first; then by amount.
    final pa = a.balance.totalCents > 0 ? a.balance.oldestUnpaidPeriod : null;
    final pb = b.balance.totalCents > 0 ? b.balance.oldestUnpaidPeriod : null;
    if (pa != pb) {
      if (pa == null) return 1;
      if (pb == null) return -1;
      return pa.compareTo(pb);
    }
    return _byOwed(a, b);
  }
}

/// Totals across the portfolio. Tapping one filters the board to those units.
class _Summary extends StatelessWidget {
  final List<Unit> units;
  final DateTime now;
  final UnitFilter filter;
  final ValueChanged<UnitFilter> onFilter;
  const _Summary({required this.units, required this.now, required this.filter, required this.onFilter});

  @override
  Widget build(BuildContext context) {
    final occupied = units.where((u) => u.occupied).length;
    final rentable = units.where((u) => u.status != 'not_rented').length;
    final debtors = units.where((u) => u.balance.totalCents > 0).toList();
    final arrears = debtors.fold<int>(0, (s, u) => s + u.balance.totalCents);
    final credit = units.where((u) => u.balance.totalCents < 0).fold<int>(0, (s, u) => s + u.balance.totalCents);
    final over60 = debtors.where((u) => u.balance.ageing(now) == Ageing.d60plus).toList();
    final over60Sum = over60.fold<int>(0, (s, u) => s + u.balance.totalCents);
    return StatGrid(maxAcross: 5, children: [
      StatCard(
          icon: Icons.home_work_outlined,
          label: 'Occupancy',
          value: '${(occupied * 100 / (rentable == 0 ? 1 : rentable)).round()}%',
          caption: '$occupied of $rentable rentable units'),
      StatCard(
          icon: Icons.account_balance_wallet_outlined,
          label: 'Owed by tenants',
          value: kes(arrears),
          caption: '${debtors.length} tenants in arrears',
          tone: arrears > 0 ? StatTone.bad : StatTone.normal,
          onTap: () => onFilter(UnitFilter.arrears)),
      StatCard(
          icon: Icons.hourglass_bottom,
          label: 'Of which 60+ days',
          value: kes(over60Sum),
          caption: '${over60.length} oldest debts',
          tone: over60Sum > 0 ? StatTone.attention : StatTone.normal,
          onTap: () => onFilter(UnitFilter.over60)),
      StatCard(
          icon: Icons.savings_outlined,
          label: 'Tenants in credit',
          value: kes(-credit),
          caption: 'paid ahead',
          tone: StatTone.good,
          onTap: () => onFilter(UnitFilter.credit)),
      StatCard(
          icon: Icons.meeting_room_outlined,
          label: 'Vacant / not rented',
          value: '${units.length - occupied}',
          caption: 'of ${units.length} units',
          onTap: () => onFilter(UnitFilter.notOccupied)),
    ]);
  }
}

class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.phone,
    required this.search,
    required this.onQuery,
    required this.building,
    required this.onPickBuilding,
    required this.filter,
    required this.onFilter,
    required this.sort,
    required this.onSort,
    required this.view,
    required this.onView,
    required this.count,
    this.fold,
  });
  final bool phone;
  final TextEditingController search;
  final ValueChanged<String> onQuery;
  final String? building;
  final VoidCallback onPickBuilding;
  final UnitFilter filter;
  final ValueChanged<UnitFilter> onFilter;
  final UnitSort sort;
  final ValueChanged<UnitSort> onSort;
  final UnitView view;
  final ValueChanged<UnitView> onView;
  final String count;
  final Widget? fold;

  static const filters = {
    UnitFilter.all: 'All',
    UnitFilter.arrears: 'In arrears',
    UnitFilter.over60: '60+ days',
    UnitFilter.credit: 'In credit',
    UnitFilter.notOccupied: 'Vacant / not rented',
  };

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final searchField = SizedBox(
      height: 46,
      child: TextField(
        controller: search,
        decoration: toolbarInput(context, icon: Icons.search, hint: 'Search unit, tenant, building or landlord'),
        onChanged: onQuery,
      ),
    );
    final buildingButton = SizedBox(
      height: 46,
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          foregroundColor: scheme.onSurface,
          side: BorderSide(color: building == null ? scheme.outlineVariant : scheme.primary),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(b.radiusMd)),
        ),
        icon: Icon(Icons.apartment_outlined, size: 20, color: building == null ? b.textMuted : scheme.primary),
        label: Row(children: [
          Expanded(child: Text(building ?? 'All buildings', overflow: TextOverflow.ellipsis, style: t.bodyMedium)),
          Icon(Icons.arrow_drop_down, color: b.textMuted),
        ]),
        onPressed: onPickBuilding,
      ),
    );
    final sortButton = PopupMenuButton<UnitSort>(
      tooltip: 'Sort units',
      initialValue: sort,
      onSelected: onSort,
      itemBuilder: (_) => const [
        PopupMenuItem(value: UnitSort.code, child: Text('By building and unit number')),
        PopupMenuItem(value: UnitSort.owedMost, child: Text('Most owed first')),
        PopupMenuItem(value: UnitSort.oldestDebt, child: Text('Oldest debt first')),
      ],
      child: Container(
        height: 46,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(b.radiusMd)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.sort, size: 20, color: sort == UnitSort.code ? b.textMuted : scheme.primary),
          // Phones show the icon only; the menu says which order is on.
          if (!phone) ...[
            const SizedBox(width: 8),
            Text(switch (sort) { UnitSort.code => 'Unit number', UnitSort.owedMost => 'Most owed', UnitSort.oldestDebt => 'Oldest debt' },
                style: t.bodyMedium),
            Icon(Icons.arrow_drop_down, color: b.textMuted),
          ],
        ]),
      ),
    );
    final viewToggle = SegmentedButton<UnitView>(
      showSelectedIcon: false,
      style: const ButtonStyle(visualDensity: VisualDensity.compact),
      segments: const [
        ButtonSegment(value: UnitView.cards, icon: Icon(Icons.grid_view_rounded, size: 18), tooltip: 'Cards'),
        ButtonSegment(value: UnitView.list, icon: Icon(Icons.view_list_rounded, size: 18), tooltip: 'List'),
      ],
      selected: {view},
      onSelectionChanged: (s) => onView(s.first),
    );
    final chips = ChipRow<UnitFilter>(options: filters, selected: filter, onSelected: onFilter);
    final countText = Text(count, style: t.labelMedium?.copyWith(fontWeight: FontWeight.w700, color: b.textMuted));

    final content = phone
        ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            searchField,
            const SizedBox(height: 10),
            Row(children: [Expanded(child: buildingButton), const SizedBox(width: 8), sortButton, const SizedBox(width: 8), viewToggle]),
            const SizedBox(height: 10),
            chips,
            const SizedBox(height: 6),
            Row(children: [Expanded(child: countText), ?fold]),
          ])
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(
              height: 46,
              child: Row(children: [
                Expanded(flex: 5, child: searchField),
                const SizedBox(width: 12),
                Expanded(flex: 4, child: buildingButton),
                const SizedBox(width: 12),
                sortButton,
                const SizedBox(width: 12),
                viewToggle,
              ]),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 40,
              child: Row(children: [
                Flexible(child: chips),
                const SizedBox(width: 12),
                countText,
                if (fold != null) ...[const SizedBox(width: 4), fold!],
              ]),
            ),
          ]);
    return Panel(padding: EdgeInsets.all(phone ? 12 : 14), child: content);
  }
}

class _PinnedToolbar extends SliverPersistentHeaderDelegate {
  _PinnedToolbar(this.child, this.side);
  final Widget child;
  final double side;
  static const height = 140.0;

  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) => Container(
        color: Theme.of(context).scaffoldBackgroundColor,
        padding: EdgeInsets.fromLTRB(side, 8, side, 8),
        alignment: Alignment.topCenter,
        child: child,
      );

  @override
  bool shouldRebuild(_PinnedToolbar old) => true;
}

/// A building's line: fold arrow, name and landlord, what is let and owed,
/// and a bar of its units by how late they are.
class _BuildingHeader extends StatelessWidget {
  const _BuildingHeader({
    required this.building,
    required this.whole,
    required this.now,
    required this.open,
    required this.canFold,
    required this.onToggle,
  });
  final _Building building, whole;
  final DateTime now;
  final bool open, canFold;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final phone = isPhone(context);
    final filtered = building.units.length != whole.units.length;
    final r = BorderRadius.circular(b.radiusMd);
    final owedText = whole.owed > 0 ? '${kes(whole.owed)} owed by ${whole.inArrears}' : 'Nothing owed';
    final facts = Text.rich(
      TextSpan(children: [
        TextSpan(text: '${whole.let} of ${whole.units.length} let'),
        const TextSpan(text: '  ·  '),
        TextSpan(
            text: owedText,
            style: TextStyle(color: whole.owed > 0 ? scheme.onSurface : b.success, fontWeight: FontWeight.w700)),
        if (filtered) TextSpan(text: '  ·  ${building.units.length} shown'),
      ]),
      style: t.bodySmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final bar = _AgeingBar(units: whole.units, now: now);
    final title = Text(building.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700));
    final landlord = building.landlord.isEmpty
        ? null
        : Text(building.landlord, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall?.copyWith(color: b.textMuted));
    final row = phone
        ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [Expanded(child: title), if (landlord != null) Flexible(child: landlord)]),
            const SizedBox(height: 4),
            facts,
            const SizedBox(height: 6),
            bar,
          ])
        : Row(children: [
            Expanded(
              flex: 5,
              child: Row(children: [
                Flexible(child: title),
                if (landlord != null) ...[const SizedBox(width: 10), Flexible(child: landlord)],
              ]),
            ),
            const SizedBox(width: 16),
            Expanded(flex: 4, child: Align(alignment: Alignment.centerRight, child: facts)),
            const SizedBox(width: 16),
            SizedBox(width: 160, child: bar),
          ]);
    return Material(
      color: open ? Colors.transparent : scheme.surface,
      borderRadius: r,
      child: InkWell(
        borderRadius: r,
        onTap: canFold ? onToggle : null,
        child: Ink(
          decoration: open ? null : BoxDecoration(borderRadius: r, border: Border.all(color: scheme.outlineVariant)),
          padding: EdgeInsets.symmetric(horizontal: open ? 2 : 12, vertical: open ? 6 : 12),
          child: Row(children: [
            if (canFold) ...[
              AnimatedRotation(
                turns: open ? 0.25 : 0,
                duration: const Duration(milliseconds: 150),
                child: Icon(Icons.chevron_right, color: b.textMuted),
              ),
              const SizedBox(width: 6),
            ] else ...[
              Icon(Icons.apartment_outlined, size: 18, color: b.textMuted),
              const SizedBox(width: 8),
            ],
            Expanded(child: row),
          ]),
        ),
      ),
    );
  }
}

/// A thin bar of a building's units by state: paid up or ahead, due, late by age, empty.
class _AgeingBar extends StatelessWidget {
  const _AgeingBar({required this.units, required this.now});
  final List<Unit> units;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final b = context.brand;
    final counts = <Color, int>{};
    final labels = <Color, String>{};
    void add(Color c, String label) {
      counts[c] = (counts[c] ?? 0) + 1;
      labels[c] = label;
    }

    for (final u in units) {
      if (!u.occupied) {
        add(b.borderStrong, 'empty');
        continue;
      }
      final a = u.balance.ageing(now);
      if (a == Ageing.credit || a == Ageing.clear) {
        add(ageingColor(Ageing.clear), 'paid up');
      } else {
        add(ageingColor(a), a.label.toLowerCase());
      }
    }
    final order = [
      ageingColor(Ageing.clear),
      ageingColor(Ageing.current),
      ageingColor(Ageing.d1to30),
      ageingColor(Ageing.d31to60),
      ageingColor(Ageing.d60plus),
      b.borderStrong,
    ].where(counts.containsKey).toList();
    final tip = [for (final c in order) '${counts[c]} ${labels[c]}'].join(' · ');
    return Tooltip(
      message: tip,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(99),
        child: SizedBox(
          height: 8,
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final (i, c) in order.indexed) ...[
              if (i > 0) const SizedBox(width: 1.5),
              Expanded(flex: counts[c]!, child: ColoredBox(color: c)),
            ],
          ]),
        ),
      ),
    );
  }
}

/// What a unit's balance line says and in which colour. Only the oldest debts
/// are in red: on a board where most units owe, red everywhere stops meaning anything.
(String, Color) _balanceText(BuildContext context, Unit unit, Ageing a) {
  final owes = unit.balance.totalCents;
  final scheme = Theme.of(context).colorScheme;
  if (owes == 0) return ('Paid up', ageingColor(Ageing.clear));
  if (owes < 0) return ('${kes(-owes)} credit', ageingColor(Ageing.credit));
  return (kes(owes), a == Ageing.d60plus ? ageingColor(Ageing.d60plus) : scheme.onSurface);
}

class UnitTile extends StatelessWidget {
  final Unit unit;
  final DateTime now;
  final bool showBuilding;
  final VoidCallback onTap;
  const UnitTile({super.key, required this.unit, required this.now, required this.onTap, this.showBuilding = false});

  @override
  Widget build(BuildContext context) {
    final a = unit.balance.ageing(now);
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final color = unit.occupied ? ageingColor(a) : b.borderStrong;
    final t = Theme.of(context).textTheme;
    final r = BorderRadius.circular(b.radiusMd);
    final (text, textColor) = _balanceText(context, unit, a);
    final who = unit.tenantName ?? (unit.occupied ? '' : 'No tenant');
    return Material(
      color: unit.occupied ? scheme.surface : b.surfaceAlt,
      borderRadius: r,
      child: InkWell(
        borderRadius: r,
        onTap: onTap,
        child: Ink(
          decoration: BoxDecoration(borderRadius: r, border: Border.all(color: scheme.outlineVariant)),
          child: ClipRRect(
            borderRadius: r,
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(width: 4, color: color),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Text(unit.code, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: FittedBox(fit: BoxFit.scaleDown, child: _pill(context, unit, a)),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 2),
                    Text(showBuilding ? [who, unit.propertyName].where((s) => s.isNotEmpty).join(' · ') : who,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
                    const Spacer(),
                    if (unit.occupied)
                      Text(text,
                          style: t.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800, color: textColor, fontFeatures: const [FontFeature.tabularFigures()]))
                    else
                      Text('${kes(unit.baseRentCents)} / month', style: t.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
                  ]),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

Widget _pill(BuildContext context, Unit unit, Ageing a) {
  final b = context.brand;
  if (unit.status == 'notice') return StatusPill(label: 'Notice', color: b.warning);
  if (!unit.occupied) return StatusPill(label: unit.statusLabel, color: b.textMuted);
  if (unit.balance.totalCents > 0) return StatusPill(label: a.label, color: ageingColor(a));
  if (unit.balance.totalCents < 0) return StatusPill(label: 'In credit', color: ageingColor(Ageing.credit));
  return const SizedBox.shrink();
}

/// The list view: one row per unit, amounts lined up on the right. Rows are
/// built as they scroll into view, so a few thousand units stay smooth.
class _UnitList extends StatelessWidget {
  const _UnitList({required this.units, required this.now, required this.phone, required this.showBuilding, required this.onOpen});
  final List<Unit> units;
  final DateTime now;
  final bool phone, showBuilding;
  final ValueChanged<Unit> onOpen;

  @override
  Widget build(BuildContext context) {
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final border = BorderSide(color: scheme.outlineVariant);
    final radius = Radius.circular(b.radiusMd);
    final head = t.labelSmall?.copyWith(color: b.textMuted, fontWeight: FontWeight.w700, letterSpacing: 0.5);
    const nums = [FontFeature.tabularFigures()];

    Widget header() => Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: b.surfaceAlt,
            border: Border(top: border, left: border, right: border, bottom: border),
            borderRadius: BorderRadius.only(topLeft: radius, topRight: radius),
          ),
          child: Row(children: [
            SizedBox(width: 96, child: Text('UNIT', style: head)),
            Expanded(flex: 4, child: Text('TENANT', style: head)),
            if (showBuilding) Expanded(flex: 3, child: Text('BUILDING', style: head)),
            SizedBox(width: 120, child: Text('STATUS', style: head)),
            SizedBox(width: 120, child: Text('RENT / MONTH', textAlign: TextAlign.right, style: head)),
            SizedBox(width: 150, child: Text('BALANCE', textAlign: TextAlign.right, style: head)),
          ]),
        );

    Widget row(int i) {
      final u = units[i];
      final a = u.balance.ageing(now);
      final (text, color) = _balanceText(context, u, a);
      final last = i == units.length - 1;
      final shape = BoxDecoration(
        color: u.occupied ? scheme.surface : b.surfaceAlt,
        border: Border(left: border, right: border, bottom: border, top: phone && i == 0 ? border : BorderSide.none),
        borderRadius: BorderRadius.only(
          topLeft: phone && i == 0 ? radius : Radius.zero,
          topRight: phone && i == 0 ? radius : Radius.zero,
          bottomLeft: last ? radius : Radius.zero,
          bottomRight: last ? radius : Radius.zero,
        ),
      );
      final dot = Container(width: 4, height: phone ? 36 : 22, decoration: BoxDecoration(color: u.occupied ? ageingColor(a) : b.borderStrong, borderRadius: BorderRadius.circular(2)));
      final who = u.tenantName ?? (u.occupied ? '' : 'No tenant');
      final balance = u.occupied
          ? Text(text, style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w800, color: color, fontFeatures: nums))
          : Text('—', style: t.bodyMedium?.copyWith(color: b.textMuted));
      final child = phone
          ? Row(children: [
              dot,
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(u.code, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                  Text(showBuilding ? [who, u.propertyName].where((s) => s.isNotEmpty).join(' · ') : who,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
                ]),
              ),
              const SizedBox(width: 8),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                u.occupied ? balance : Text('${kes(u.baseRentCents)} / mo', style: t.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                _pill(context, u, a),
              ]),
            ])
          : Row(children: [
              SizedBox(
                width: 96,
                child: Row(children: [dot, const SizedBox(width: 10), Text(u.code, style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w800))]),
              ),
              Expanded(flex: 4, child: Text(who, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyMedium)),
              if (showBuilding)
                Expanded(flex: 3, child: Text(u.propertyName, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall)),
              SizedBox(width: 120, child: Align(alignment: Alignment.centerLeft, child: _pill(context, u, a))),
              SizedBox(
                  width: 120,
                  child: Text(kes(u.baseRentCents), textAlign: TextAlign.right, style: t.bodySmall?.copyWith(fontFeatures: nums))),
              SizedBox(width: 150, child: Align(alignment: Alignment.centerRight, child: balance)),
            ]);
      return Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => onOpen(u),
          child: Ink(
            decoration: shape,
            padding: EdgeInsets.symmetric(horizontal: phone ? 12 : 16, vertical: phone ? 10 : 11),
            child: child,
          ),
        ),
      );
    }

    final offset = phone ? 0 : 1;
    return SliverList.builder(
      itemCount: units.length + offset,
      itemBuilder: (_, i) => !phone && i == 0 ? header() : row(i - offset),
    );
  }
}

/// Picks one building, with a search, so it still works with hundreds of buildings.
/// Returns the building's id, '' for all buildings, or null when dismissed.
Future<String?> _pickBuilding(BuildContext context, List<_Building> buildings, String? current) {
  final sorted = [...buildings]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  final body = _BuildingPicker(buildings: sorted, current: current);
  if (isPhone(context)) {
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => SizedBox(height: MediaQuery.sizeOf(context).height * 0.8, child: body),
    );
  }
  return showDialog<String>(
    context: context,
    builder: (_) => Dialog(
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560, maxHeight: 620), child: body),
    ),
  );
}

class _BuildingPicker extends StatefulWidget {
  const _BuildingPicker({required this.buildings, required this.current});
  final List<_Building> buildings;
  final String? current;
  @override
  State<_BuildingPicker> createState() => _BuildingPickerState();
}

class _BuildingPickerState extends State<_BuildingPicker> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final q = _q.trim().toLowerCase();
    final list = widget.buildings.where((x) => q.isEmpty || x.label.toLowerCase().contains(q)).toList();
    Widget tile({required String? id, required String title, String? subtitle, String? trailing}) {
      final on = id == widget.current;
      return ListTile(
        selected: on,
        selectedTileColor: b.primarySoft,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(b.radiusMd)),
        leading: Icon(id == null ? Icons.domain : Icons.apartment_outlined, color: on ? scheme.primary : b.textMuted),
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
        subtitle: subtitle == null ? null : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: trailing == null
            ? null
            : Text(trailing, style: t.bodySmall?.copyWith(fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()])),
        onTap: () => Navigator.pop(context, id ?? ''),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Choose a building', style: t.titleLarge),
        const SizedBox(height: 12),
        TextField(
          autofocus: !isPhone(context),
          decoration: toolbarInput(context, icon: Icons.search, hint: 'Building or landlord'),
          onChanged: (v) => setState(() => _q = v),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView.builder(
            itemCount: list.length + 1,
            itemBuilder: (_, i) {
              if (i == 0) {
                final units = widget.buildings.fold<int>(0, (s, x) => s + x.units.length);
                return tile(id: null, title: 'All buildings', subtitle: '${widget.buildings.length} buildings · $units units');
              }
              final x = list[i - 1];
              return tile(
                id: x.id,
                title: x.name,
                subtitle: [x.landlord, '${x.units.length} units'].where((s) => s.isNotEmpty).join(' · '),
                trailing: x.owed > 0 ? kes(x.owed) : null,
              );
            },
          ),
        ),
      ]),
    );
  }
}
