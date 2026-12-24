import 'package:cloud_firestore/cloud_firestore.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'models.dart';
import 'ui/building_picker.dart';
import 'ui/pager.dart';
import 'ui/format.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'units_board_view.dart' show ageingColor, buildingsPerPage, foldAbove;

/// Same rules as functions/src/domain/vacancy.ts.
int? daysVacant(String? since, DateTime asOf) {
  if (since == null) return null;
  final d = asOf.difference(DateTime.parse(since)).inDays;
  return d < 0 ? 0 : d;
}

/// Whole shillings.
int rentLostCents(int baseRentCents, int? days) => days == null ? 0 : (baseRentCents * days / 3000).round() * 100;

/// Where a unit's advert stands on Realtor Platform (the unit's `listing`, kept by functions/src/listingApp.ts).
class AdvertState {
  const AdvertState({this.status, this.url, this.changeWaiting = false, this.reason, this.problem, this.photoProblem, this.takeDownDue = false, this.sentBack = false});
  static AdvertState? fromListing(Map<String, dynamic>? l) {
    if (l == null || l['provider'] != 'realtor-platform') return null;
    final app = Map<String, dynamic>.from(l['app'] as Map? ?? const {});
    final due = l['takeDownDue'] as Map?;
    return AdvertState(
      status: app['status'] as String?,
      url: app['url'] as String?,
      changeWaiting: app['editPending'] == true,
      reason: app['reason'] as String?,
      problem: (due?['problem'] ?? l['problem']) as String?,
      photoProblem: l['photoProblem'] as String?,
      takeDownDue: due != null,
      sentBack: l['live'] != true && app['status'] == 'draft' && '${l['withdrawnReason']}'.startsWith('sent back'),
    );
  }

  /// pending (a manager there has to approve it), live or expired; let, sold or draft once it is down.
  final String? status;
  final String? url;

  /// A change waits for a manager's approval there; the listing shows the old details until then.
  final bool changeWaiting;
  final String? reason, problem, photoProblem;

  /// The unit is let or off the market but Realtor Platform has not been told yet.
  final bool takeDownDue;

  /// Someone there sent it back instead of approving it.
  final bool sentBack;

  /// What the pill says, whether it needs attention, and the whole story. Null while all is well.
  (String, bool, String)? get note {
    if (takeDownDue) return ('Still showing', true, 'Not taken down yet: ${problem ?? 'Realtor Platform did not answer.'} It is tried again every hour.');
    if (problem != null) return ('Change not sent', true, '$problem It is tried again every hour.');
    if (sentBack) return ('Sent back', true, reason == null || reason!.isEmpty ? 'Sent back on Realtor Platform. Change the advert and send it again.' : 'Sent back on Realtor Platform: $reason');
    if (status == 'pending') return ('Waiting for approval', false, 'A manager on Realtor Platform has to approve it before it shows.');
    if (changeWaiting) return ('Change waiting', false, 'The listing is up. A manager on Realtor Platform has to approve the last change.');
    if (photoProblem != null) return ('Photo missing', true, 'The listing is up, but a photo was not added: $photoProblem');
    return null;
  }
}

/// An empty unit, one under repair, or one whose tenant has given notice.
class Vacancy {
  const Vacancy({required this.unit, this.vacantSince, this.advertised = false, this.advertisedAt, this.advert});
  Vacancy.fromDoc(DocumentSnapshot<Map<String, dynamic>> d)
      : unit = Unit.fromDoc(d),
        vacantSince = d.data()?['vacantSince'],
        advertised = (d.data()?['listing'] as Map?)?['live'] == true,
        advertisedAt = (d.data()?['listing'] as Map?)?['publishedAt'] as String?,
        advert = AdvertState.fromListing(d.data()?['listing'] as Map<String, dynamic>?);
  final Unit unit;

  /// YYYY-MM-DD the unit became empty.
  final String? vacantSince;
  final bool advertised;
  final String? advertisedAt;

  /// Null unless the unit is or was on Realtor Platform.
  final AdvertState? advert;

  String get code => unit.code;
  String get status => unit.status;
  bool get onNotice => status == 'notice';
  bool get empty => !onNotice;
  int? days(DateTime now) => onNotice ? null : daysVacant(vacantSince, now);
  int lostCents(DateTime now) => rentLostCents(unit.baseRentCents, days(now));
}

/// What the page does when a button is pressed. The live page talks to the
/// server; previews and tests leave them as they are.
class VacancyActions {
  const VacancyActions({this.open, this.let, this.advertise, this.editAdvert, this.openListing, this.takeDown, this.setStatus, this.canAdvertise = true});
  final void Function(Vacancy)? open;
  final Future<void> Function(Vacancy)? let, advertise, takeDown;

  /// Only with Realtor Platform connected: change the advert, see the listing.
  final Future<void> Function(Vacancy)? editAdvert, openListing;

  /// Off when there is nowhere to advertise, or this person may not: the button is not shown.
  final bool canAdvertise;

  /// Moves the unit to another status: vacant (ready to let / moved out), repair, not_rented, occupied (notice withdrawn).
  final Future<void> Function(Vacancy, String to)? setStatus;
}

enum VacancyFilter { all, empty, repair, notice, over30, advertised, notAdvertised }

/// [building] keeps units under their building; the others make one worklist across all buildings.
enum VacancySort { lost, longest, building, rent, moveOut }

enum VacancyView { cards, list }

const _filters = {
  VacancyFilter.all: 'All',
  VacancyFilter.empty: 'Empty now',
  VacancyFilter.repair: 'Under repair',
  VacancyFilter.notice: 'Notice given',
  VacancyFilter.over30: 'Empty 30+ days',
  VacancyFilter.advertised: 'Advertised',
  VacancyFilter.notAdvertised: 'Not advertised',
};

const _sorts = {
  VacancySort.lost: 'Most rent lost',
  VacancySort.longest: 'Longest empty',
  VacancySort.building: 'By building',
  VacancySort.rent: 'Highest rent',
  VacancySort.moveOut: 'Moving out soonest',
};

class _Building {
  _Building(this.id, this.name, this.landlord);
  final String id, name, landlord;
  final list = <Vacancy>[];
  int lost(DateTime now) => list.fold(0, (s, v) => s + v.lostCents(now));
  int get emptyCount => list.where((v) => v.empty).length;
  int get noticeCount => list.where((v) => v.onNotice).length;
  int get advertisedCount => list.where((v) => v.advertised).length;
  int get rentAtStake => list.where((v) => v.empty && v.status != 'not_rented').fold(0, (s, v) => s + v.unit.baseRentCents);
}

/// The vacancies page, given the vacancies (so it can be previewed and tested without Firestore).
class VacanciesView extends StatefulWidget {
  const VacanciesView({super.key, required this.vacancies, this.actions = const VacancyActions(), this.now, this.top, this.subtitle, this.headerActions = const []});
  final List<Vacancy> vacancies;
  final VacancyActions actions;
  final DateTime? now;

  /// Shown under the totals, e.g. leases ending soon.
  final Widget? top;

  /// Beside the page title, e.g. connecting Realtor Platform.
  final List<Widget> headerActions;
  final String? subtitle;
  @override
  State<VacanciesView> createState() => _VacanciesViewState();
}

class _VacanciesViewState extends State<VacanciesView> {
  VacancyFilter _filter = VacancyFilter.all;
  VacancySort _sort = VacancySort.lost;
  VacancyView _view = VacancyView.cards;
  String _query = '';
  String? _property;
  final _search = TextEditingController();
  final _toggled = <String>{};
  bool? _allOpen;
  final _paging = Paging('vacancies');
  final _anchors = <String, GlobalKey>{};

  /// Units with a change being saved: their buttons wait, so a second tap cannot send it twice.
  final _busy = <String>{};

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  DateTime get _now => widget.now ?? DateTime.now();

  Future<void> _run(Vacancy v, Future<void> Function()? f) async {
    if (f == null || _busy.contains(v.code)) return;
    setState(() => _busy.add(v.code));
    try {
      await f();
    } finally {
      if (mounted) setState(() => _busy.remove(v.code));
    }
  }

  bool _matches(Vacancy v) {
    final q = _query.trim().toLowerCase();
    final u = v.unit;
    if (q.isNotEmpty &&
        !u.code.toLowerCase().contains(q) &&
        !(u.tenantName ?? '').toLowerCase().contains(q) &&
        !u.propertyName.toLowerCase().contains(q) &&
        !(u.landlordName ?? '').toLowerCase().contains(q)) {
      return false;
    }
    if (_property != null && u.propertyId != _property) return false;
    return switch (_filter) {
      VacancyFilter.all => true,
      VacancyFilter.empty => v.empty,
      VacancyFilter.repair => v.status == 'repair',
      VacancyFilter.notice => v.onNotice,
      VacancyFilter.over30 => (v.days(_now) ?? 0) > 30,
      VacancyFilter.advertised => v.advertised,
      VacancyFilter.notAdvertised => !v.advertised && v.status != 'repair',
    };
  }

  bool _isOpen(String id, int buildingCount) {
    if (_query.trim().isNotEmpty || _property != null || buildingCount <= 1) return true;
    final base = _allOpen ?? buildingCount <= foldAbove;
    return _toggled.contains(id) ? !base : base;
  }

  void _setFilter(VacancyFilter f) => setState(() => _filter = _filter == f && f != VacancyFilter.all ? VacancyFilter.all : f);

  void _clear() => setState(() {
        _filter = VacancyFilter.all;
        _query = '';
        _search.clear();
        _property = null;
      });

  int _code(Vacancy a, Vacancy b) {
    final c = a.unit.propertyName.compareTo(b.unit.propertyName);
    if (c != 0) return c;
    final la = a.code.replaceAll(RegExp(r'\d'), ''), lb = b.code.replaceAll(RegExp(r'\d'), '');
    if (la != lb) return la.compareTo(lb);
    return (int.tryParse(a.code.replaceAll(RegExp(r'\D'), '')) ?? 0).compareTo(int.tryParse(b.code.replaceAll(RegExp(r'\D'), '')) ?? 0);
  }

  /// Empty units by days empty (longest first), then units on notice by move-out date (soonest first).
  int _longest(Vacancy a, Vacancy b) {
    if (a.onNotice != b.onNotice) return a.onNotice ? 1 : -1;
    if (a.onNotice) {
      final c = (a.unit.moveOutDate ?? '9999').compareTo(b.unit.moveOutDate ?? '9999');
      return c != 0 ? c : _code(a, b);
    }
    final c = (b.days(_now) ?? -1).compareTo(a.days(_now) ?? -1);
    return c != 0 ? c : _code(a, b);
  }

  int _compare(Vacancy a, Vacancy b) => switch (_sort) {
        VacancySort.lost => () {
            final c = b.lostCents(_now).compareTo(a.lostCents(_now));
            return c != 0 ? c : _longest(a, b);
          }(),
        VacancySort.longest || VacancySort.building => _longest(a, b),
        VacancySort.rent => () {
            final c = b.unit.baseRentCents.compareTo(a.unit.baseRentCents);
            return c != 0 ? c : _longest(a, b);
          }(),
        VacancySort.moveOut => a.onNotice != b.onNotice ? (a.onNotice ? -1 : 1) : _longest(a, b),
      };

  @override
  Widget build(BuildContext context) {
    final now = _now;
    final all = widget.vacancies;
    final buildings = <String, _Building>{};
    for (final v in all) {
      buildings.putIfAbsent(v.unit.propertyId, () => _Building(v.unit.propertyId, v.unit.propertyName, v.unit.landlordName ?? '')).list.add(v);
    }
    final shown = all.where(_matches).toList()..sort(_compare);
    final grouped = _sort == VacancySort.building;
    final groups = <String, _Building>{};
    for (final v in shown) {
      final b = buildings[v.unit.propertyId]!;
      groups.putIfAbsent(b.id, () => _Building(b.id, b.name, b.landlord)).list.add(v);
    }
    // Buildings losing the most rent come first.
    final groupList = groups.values.toList()
      ..sort((a, b) {
        final c = buildings[b.id]!.lost(now).compareTo(buildings[a.id]!.lost(now));
        return c != 0 ? c : a.name.compareTo(b.name);
      });
    final pad = pagePadding(context);
    final phone = isPhone(context);
    final narrowed = _query.trim().isNotEmpty || _property != null;
    final canFold = grouped && !narrowed && groups.length > 1;
    final openCount = groups.keys.where((id) => _isOpen(id, groups.length)).length;
    _paging.watch((_filter, _sort, _query.trim().toLowerCase(), _property, _view));
    final buildingPage = _paging.slice(groupList, scope: '#buildings', size: buildingsPerPage);

    final toolbar = _Toolbar(
      phone: phone,
      search: _search,
      onQuery: (v) => setState(() => _query = v),
      building: _property == null ? null : buildings[_property]?.name,
      onPickBuilding: () async {
        final picked = await pickBuilding(
          context,
          [
            for (final x in buildings.values)
              BuildingChoice(
                id: x.id,
                name: x.name,
                landlord: x.landlord,
                detail: [if (x.emptyCount > 0) '${x.emptyCount} empty', if (x.noticeCount > 0) '${x.noticeCount} on notice'].join(', '),
                trailing: x.lost(now) > 0 ? '${kes(x.lost(now))} lost' : null,
                rank: x.lost(now),
                unitCodes: [for (final v in x.list) v.code],
              ),
          ],
          _property,
          allDetail: '${buildings.length} buildings · ${all.length} units',
          rankLabel: 'Most rent lost',
        );
        if (picked != null) setState(() => _property = picked.isEmpty ? null : picked);
      },
      filter: _filter,
      onFilter: _setFilter,
      sort: _sort,
      onSort: (s) => setState(() => _sort = s),
      view: _view,
      onView: (v) => setState(() => _view = v),
      count: '${shown.length} of ${all.length}${groups.length > 1 ? ' in ${groups.length} buildings' : ''}',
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

    void move(String scope, void Function() change) {
      setState(change);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = _anchors[scope]?.currentContext;
        if (c != null) revealIfAbove(c, headroom: phone ? 12 : 72);
      });
    }

    Widget items(List<Vacancy> list, {required bool showBuilding, required String scope}) {
      VacancyItem item(Vacancy v) => VacancyItem(
            vacancy: v,
            now: now,
            showBuilding: showBuilding,
            busy: _busy.contains(v.code),
            actions: widget.actions,
            run: (f) => _run(v, f),
          );
      return SliverLayoutBuilder(builder: (context, c) {
        const spacing = 12.0;
        final width = c.crossAxisExtent - 2 * pad.left;
        final cols = _view == VacancyView.cards ? math.max(1, (width / (380 + spacing)).ceil()) : 1;
        final s = _paging.slice(list, scope: scope, columns: cols);
        return SliverMainAxisGroup(slivers: [
          SliverToBoxAdapter(child: SizedBox(key: _anchors.putIfAbsent(scope, GlobalKey.new), height: 0)),
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: pad.left),
            sliver: _view == VacancyView.cards
                ? SliverGrid.builder(
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 380, mainAxisExtent: 142, mainAxisSpacing: spacing, crossAxisSpacing: spacing),
                    itemCount: s.items.length,
                    itemBuilder: (_, i) => item(s.items[i]),
                  )
                : _VacancyList(list: s.items, phone: phone, showBuilding: showBuilding, item: item),
          ),
          if (s.needsPager || list.length > pageSizes.first)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(pad.left, 4, pad.right, 0),
                child: PagerBar(
                  key: Key('vacancies-pager-$scope'),
                  slice: s,
                  noun: 'vacancies',
                  columns: cols,
                  onPage: (p) => move(scope, () => _paging.go(scope, p)),
                  onSize: (n) => move(scope, () => _paging.size = n),
                ),
              ),
            ),
        ]);
      });
    }

    return CustomScrollView(slivers: [
      SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(pad.left, pad.top, pad.right, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            PageHeader(
              title: 'Vacancies',
              subtitle: widget.subtitle ?? 'Empty units, repairs and tenants on notice. Advertised units go on the agency listing app.',
              actions: widget.headerActions,
            ),
            _Summary(
              all: all,
              now: now,
              onFilter: _setFilter,
              onLost: () => setState(() {
                _sort = VacancySort.lost;
                _filter = VacancyFilter.all;
              }),
            ),
            if (widget.top != null) ...[const SizedBox(height: 16), widget.top!],
          ]),
        ),
      ),
      if (all.isNotEmpty)
        if (phone)
          SliverToBoxAdapter(child: Padding(padding: EdgeInsets.fromLTRB(pad.left, 8, pad.right, 0), child: toolbar))
        else
          SliverPersistentHeader(pinned: true, delegate: PinnedToolbar(toolbar, pad.left)),
      if (all.isEmpty)
        const SliverToBoxAdapter(
            child: FriendlyEmpty(icon: Icons.check_circle_outline, title: 'No vacancies', line: 'Every unit is let and nobody has given notice.'))
      else if (shown.isEmpty)
        SliverToBoxAdapter(
          child: FriendlyEmpty(
            icon: Icons.search_off,
            title: 'Nothing matches',
            line: 'Try another search, or clear the filters to see every vacancy.',
            action: OutlinedButton(onPressed: _clear, child: const Text('Clear filters')),
          ),
        )
      else if (grouped) ...[
        SliverToBoxAdapter(child: SizedBox(key: _anchors.putIfAbsent('#buildings', GlobalKey.new), height: 0)),
        for (final g in buildingPage.items) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(pad.left, 12, pad.right, 0),
              child: _BuildingHeader(
                shown: g,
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
            items(g.list, showBuilding: false, scope: g.id),
            const SliverToBoxAdapter(child: SizedBox(height: 8)),
          ],
        ],
        if (buildingPage.needsPager)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(pad.left, 12, pad.right, 0),
              child: PagerBar(
                key: const Key('vacancies-pager-buildings'),
                slice: buildingPage,
                noun: 'buildings',
                onPage: (p) => move('#buildings', () => _paging.go('#buildings', p)),
              ),
            ),
          ),
      ]
      else ...[
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(pad.left, 16, pad.right, 10),
            child: Text(
                switch (_sort) {
                  VacancySort.lost => 'Most rent lost first',
                  VacancySort.longest => 'Longest empty first, then tenants on notice',
                  VacancySort.rent => 'Highest rent first',
                  VacancySort.moveOut => 'Tenants moving out soonest first, then the longest empty',
                  VacancySort.building => '',
                },
                style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          ),
        ),
        items(shown, showBuilding: buildings.length > 1, scope: ''),
      ],
      SliverToBoxAdapter(child: SizedBox(height: pad.bottom + 16)),
    ]);
  }
}

/// Totals. Tapping one filters the page to those units.
class _Summary extends StatelessWidget {
  const _Summary({required this.all, required this.now, required this.onFilter, required this.onLost});
  final List<Vacancy> all;
  final DateTime now;
  final ValueChanged<VacancyFilter> onFilter;
  final VoidCallback onLost;

  @override
  Widget build(BuildContext context) {
    final empty = all.where((v) => v.empty).toList();
    final notice = all.length - empty.length;
    final repair = empty.where((v) => v.status == 'repair').length;
    final over30 = empty.where((v) => (v.days(now) ?? 0) > 30).length;
    final lost = empty.fold<int>(0, (s, v) => s + v.lostCents(now));
    final atStake = empty.where((v) => v.status != 'not_rented').fold<int>(0, (s, v) => s + v.unit.baseRentCents);
    final live = all.where((v) => v.advertised).length;
    return StatGrid(maxAcross: 5, children: [
      StatCard(
          icon: Icons.meeting_room_outlined,
          label: 'Empty now',
          value: '${empty.length}',
          caption: '$repair under repair',
          onTap: () => onFilter(VacancyFilter.empty)),
      StatCard(
          icon: Icons.logout,
          label: 'Notice given',
          value: '$notice',
          caption: 'moving out soon',
          tone: notice > 0 ? StatTone.attention : StatTone.normal,
          onTap: () => onFilter(VacancyFilter.notice)),
      StatCard(
          icon: Icons.hourglass_bottom,
          label: 'Empty over 30 days',
          value: '$over30',
          caption: 'units',
          tone: over30 > 0 ? StatTone.attention : StatTone.normal,
          onTap: () => onFilter(VacancyFilter.over30)),
      StatCard(
          icon: Icons.trending_down,
          label: 'Rent lost so far',
          value: kes(lost),
          caption: 'losing ${kes(atStake)} a month',
          tone: lost > 0 ? StatTone.bad : StatTone.normal,
          onTap: onLost),
      StatCard(
          icon: Icons.campaign_outlined,
          label: 'Advertised',
          value: '$live',
          caption: 'of ${all.where((v) => v.status != 'repair').length} that can be',
          tone: StatTone.good,
          onTap: () => onFilter(VacancyFilter.advertised)),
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
  final VacancyFilter filter;
  final ValueChanged<VacancyFilter> onFilter;
  final VacancySort sort;
  final ValueChanged<VacancySort> onSort;
  final VacancyView view;
  final ValueChanged<VacancyView> onView;
  final String count;
  final Widget? fold;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final searchField = SizedBox(
      height: 46,
      child: TextField(
        controller: search,
        decoration: toolbarInput(context, icon: Icons.search, hint: 'Search unit, building, landlord or tenant'),
        onChanged: onQuery,
      ),
    );
    final buildingButton = BuildingButton(label: building ?? 'All buildings', picked: building != null, onPressed: onPickBuilding);
    final sortButton = PopupMenuButton<VacancySort>(
      tooltip: 'Sort',
      initialValue: sort,
      onSelected: onSort,
      itemBuilder: (_) => [for (final e in _sorts.entries) PopupMenuItem(value: e.key, child: Text(e.value))],
      child: Container(
        height: 46,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(border: Border.all(color: scheme.outlineVariant), borderRadius: BorderRadius.circular(b.radiusMd)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.sort, size: 20, color: scheme.primary),
          if (!phone) ...[
            const SizedBox(width: 8),
            Text(_sorts[sort]!, style: t.bodyMedium),
            Icon(Icons.arrow_drop_down, color: b.textMuted),
          ],
        ]),
      ),
    );
    final viewToggle = SegmentedButton<VacancyView>(
      showSelectedIcon: false,
      style: const ButtonStyle(visualDensity: VisualDensity.compact),
      segments: const [
        ButtonSegment(value: VacancyView.cards, icon: Icon(Icons.grid_view_rounded, size: 18), tooltip: 'Cards'),
        ButtonSegment(value: VacancyView.list, icon: Icon(Icons.view_list_rounded, size: 18), tooltip: 'List'),
      ],
      selected: {view},
      onSelectionChanged: (s) => onView(s.first),
    );
    final chips = ChipRow<VacancyFilter>(options: _filters, selected: filter, onSelected: onFilter);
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

/// A building's line: fold arrow, name and landlord, what is empty and what it has cost.
class _BuildingHeader extends StatelessWidget {
  const _BuildingHeader(
      {required this.shown, required this.whole, required this.now, required this.open, required this.canFold, required this.onToggle});
  final _Building shown, whole;
  final DateTime now;
  final bool open, canFold;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final phone = isPhone(context);
    final r = BorderRadius.circular(b.radiusMd);
    final lost = whole.lost(now);
    final facts = Text.rich(
      TextSpan(children: [
        TextSpan(text: [
          if (whole.emptyCount > 0) '${whole.emptyCount} empty',
          if (whole.noticeCount > 0) '${whole.noticeCount} on notice',
          if (whole.advertisedCount > 0) '${whole.advertisedCount} advertised',
          if (shown.list.length != whole.list.length) '${shown.list.length} shown',
        ].join('  ·  ')),
        if (lost > 0) ...[
          const TextSpan(text: '  ·  '),
          TextSpan(text: '${kes(lost)} lost', style: TextStyle(color: b.danger, fontWeight: FontWeight.w700)),
        ],
      ]),
      style: t.bodySmall?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final title = Text(shown.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700));
    final landlord = shown.landlord.isEmpty
        ? null
        : Text(shown.landlord, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall?.copyWith(color: b.textMuted));
    final row = phone
        ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [Expanded(child: title), if (landlord != null) Flexible(child: landlord)]),
            const SizedBox(height: 4),
            facts,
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
            Expanded(flex: 5, child: Align(alignment: Alignment.centerRight, child: facts)),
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
                  turns: open ? 0.25 : 0, duration: const Duration(milliseconds: 150), child: Icon(Icons.chevron_right, color: b.textMuted)),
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

/// What a vacancy's status pill says, and its colour.
(String, Color) _statusPill(BuildContext context, Vacancy v, DateTime now) {
  final b = context.brand;
  final days = v.days(now);
  return switch (v.status) {
    'notice' => ('On notice', b.warning),
    'repair' => ('Under repair', b.info),
    'not_rented' => ('Not for rent', b.textMuted),
    _ => (days != null ? 'Empty $days days' : 'Empty', emptyColor(context, days)),
  };
}

/// Only the longest vacancies are red: when most units have sat a month, red everywhere stops meaning anything.
Color emptyColor(BuildContext context, int? days) {
  final b = context.brand;
  if (days == null || days <= 30) return b.textMuted;
  return days > 60 ? b.danger : ageingColor(Ageing.d31to60);
}

/// "Empty since 1 Oct", "Moves out 31 Dec · in 14 days".
String _when(Vacancy v, DateTime now) {
  if (v.onNotice) {
    final m = v.unit.moveOutDate;
    if (m == null) return 'Move-out date not set';
    final d = DateTime.parse(m);
    final left = DateTime(d.year, d.month, d.day).difference(DateTime(now.year, now.month, now.day)).inDays;
    return 'Moves out ${friendlyDay(m)} · ${relativeDays(left)}';
  }
  if (v.vacantSince == null) return 'Empty · date not recorded';
  return 'Empty since ${friendlyDay(v.vacantSince!)}';
}

/// The main button for a vacancy, then the other moves in a menu.
class _Buttons extends StatelessWidget {
  const _Buttons({required this.v, required this.busy, required this.actions, required this.run, this.dense = false});
  final Vacancy v;
  final bool busy, dense;
  final VacancyActions actions;
  final void Function(Future<void> Function()?) run;

  @override
  Widget build(BuildContext context) {
    final b = context.brand;
    final t = Theme.of(context).textTheme;
    final status = v.status;
    final density = dense ? VisualDensity.compact : VisualDensity.standard;
    Future<void> Function()? set(String to) => actions.setStatus == null ? null : () => actions.setStatus!(v, to);
    final primary = switch (status) {
      'vacant' => FilledButton.icon(
          style: FilledButton.styleFrom(visualDensity: density),
          icon: const Icon(Icons.key_outlined, size: 18),
          label: const Text('Let unit'),
          onPressed: busy ? null : () => run(actions.let == null ? null : () => actions.let!(v))),
      'repair' => OutlinedButton.icon(
          style: OutlinedButton.styleFrom(visualDensity: density),
          icon: const Icon(Icons.check_circle_outline, size: 18),
          label: const Text('Ready to let'),
          onPressed: busy ? null : () => run(set('vacant'))),
      'not_rented' => OutlinedButton.icon(
          style: OutlinedButton.styleFrom(visualDensity: density),
          icon: const Icon(Icons.check_circle_outline, size: 18),
          label: const Text('Ready to let'),
          onPressed: busy ? null : () => run(set('vacant'))),
      _ => null,
    };
    // Advertising comes second: before a unit empties (notice) or while it waits for a tenant.
    final canAdvertise = actions.canAdvertise && (status == 'vacant' || status == 'notice');
    final note = v.advert?.note;
    final edit = actions.editAdvert;
    final Widget? advert = v.advertised
        ? Tooltip(
            message: note?.$3 ?? (v.advertisedAt == null ? 'On the listing app' : 'On the listing app since ${friendlyDay(v.advertisedAt!)}'),
            // A phone shows no tooltip, so tapping opens the advert, which says the same at the top.
            child: InkWell(
              key: Key('advert-${v.code}'),
              borderRadius: BorderRadius.circular(999),
              onTap: busy || edit == null || !canAdvertise ? null : () => run(() => edit(v)),
              child: StatusPill(
                  label: note?.$1 ?? 'Advertised',
                  color: note == null ? b.success : (note.$2 ? b.warning : b.info),
                  icon: note?.$2 == true ? Icons.error_outline : Icons.campaign_outlined),
            ))
        : canAdvertise && v.advert?.sentBack == true
            ? OutlinedButton.icon(
                style: OutlinedButton.styleFrom(visualDensity: density, foregroundColor: b.warning),
                icon: const Icon(Icons.undo, size: 18),
                label: const Text('Sent back'),
                onPressed: busy ? null : () => run(actions.advertise == null ? null : () => actions.advertise!(v)))
        : canAdvertise
            ? OutlinedButton.icon(
                style: OutlinedButton.styleFrom(visualDensity: density),
                icon: const Icon(Icons.campaign_outlined, size: 18),
                label: const Text('Advertise'),
                onPressed: busy ? null : () => run(actions.advertise == null ? null : () => actions.advertise!(v)))
            : null;
    final menu = <(String, IconData, Future<void> Function()?)>[
      if (v.advertised && v.advert?.url != null && actions.openListing != null) ('See the listing', Icons.open_in_new, () => actions.openListing!(v)),
      if (v.advertised && edit != null && canAdvertise) ('Change the advert', Icons.edit_outlined, () => edit(v)),
      if (v.advertised && actions.canAdvertise) ('Take down advert', Icons.unpublished_outlined, actions.takeDown == null ? null : () => actions.takeDown!(v)),
      if (status == 'notice') ('Notice withdrawn', Icons.undo, set('occupied')),
      if (status == 'notice') ('Moved out', Icons.logout, set('vacant')),
      if (status == 'vacant' || status == 'not_rented') ('Under repair', Icons.handyman_outlined, set('repair')),
      if (status == 'vacant' || status == 'repair') ('Not for rent', Icons.block, set('not_rented')),
    ];
    return Row(children: [
      // Narrow cards shrink the buttons a little rather than cut them off.
      Expanded(
        child: Align(
          alignment: Alignment.centerLeft,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (primary != null) ...[primary, const SizedBox(width: 8)],
              ?advert,
            ]),
          ),
        ),
      ),
      if (busy)
        const Padding(padding: EdgeInsets.all(12), child: SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)))
      else if (menu.isNotEmpty)
        PopupMenuButton<int>(
          tooltip: 'More',
          icon: const Icon(Icons.more_vert),
          onSelected: (i) => run(menu[i].$3),
          itemBuilder: (_) => [
            for (final (i, m) in menu.indexed)
              PopupMenuItem(value: i, child: Row(children: [Icon(m.$2, size: 18), const SizedBox(width: 10), Text(m.$1, style: t.bodyMedium)])),
          ],
        ),
    ]);
  }
}

/// One vacancy as a card: unit, where it is, how long it has been empty, what it costs, what to do.
class VacancyItem extends StatelessWidget {
  const VacancyItem({
    super.key,
    required this.vacancy,
    required this.now,
    required this.showBuilding,
    required this.busy,
    required this.actions,
    required this.run,
  });
  final Vacancy vacancy;
  final DateTime now;
  final bool showBuilding, busy;
  final VacancyActions actions;
  final void Function(Future<void> Function()?) run;

  @override
  Widget build(BuildContext context) {
    final v = vacancy;
    final u = v.unit;
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final r = BorderRadius.circular(b.radiusMd);
    final (pill, pillColor) = _statusPill(context, v, now);
    final lost = v.lostCents(now);
    final where = [if (showBuilding) u.propertyName, u.floor, if (!showBuilding) u.use].whereType<String>().where((s) => s.isNotEmpty).join(' · ');
    return Material(
      color: scheme.surface,
      borderRadius: r,
      child: InkWell(
        borderRadius: r,
        onTap: actions.open == null ? null : () => actions.open!(v),
        child: Ink(
          decoration: BoxDecoration(borderRadius: r, border: Border.all(color: scheme.outlineVariant)),
          child: ClipRRect(
            borderRadius: r,
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(width: 4, color: pillColor),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 6, 8),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Row(children: [
                        Text(u.code, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Align(
                              alignment: Alignment.centerLeft,
                              child: FittedBox(fit: BoxFit.scaleDown, child: StatusPill(label: pill, color: pillColor))),
                        ),
                        const SizedBox(width: 8),
                        Text(kes(u.baseRentCents),
                            style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()])),
                        Text(' /mo', style: t.bodySmall),
                      ]),
                    ),
                    const SizedBox(height: 4),
                    Text(where, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Row(children: [
                        Expanded(
                          child: Text(
                              v.onNotice && u.tenantName != null ? '${_when(v, now)} · ${u.tenantName}' : _when(v, now),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.bodySmall),
                        ),
                        if (lost > 0)
                          Text.rich(
                              TextSpan(children: [
                                TextSpan(text: kes(lost), style: TextStyle(color: emptyColor(context, v.days(now)) == b.danger ? b.danger : scheme.onSurface)),
                                TextSpan(text: ' lost', style: TextStyle(color: b.textMuted, fontWeight: FontWeight.w500)),
                              ]),
                              style: t.bodySmall?.copyWith(fontWeight: FontWeight.w800, fontFeatures: const [FontFeature.tabularFigures()])),
                      ]),
                    ),
                    const Spacer(),
                    _Buttons(v: v, busy: busy, actions: actions, run: run, dense: true),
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

/// The list view: one row per vacancy, numbers lined up. Rows are built as they scroll into view.
class _VacancyList extends StatelessWidget {
  const _VacancyList({required this.list, required this.phone, required this.showBuilding, required this.item});
  final List<Vacancy> list;
  final bool phone, showBuilding;
  final VacancyItem Function(Vacancy) item;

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
            border: Border.fromBorderSide(border),
            borderRadius: BorderRadius.only(topLeft: radius, topRight: radius),
          ),
          child: Row(children: [
            SizedBox(width: 96, child: Text('UNIT', style: head)),
            if (showBuilding) Expanded(flex: 3, child: Text('BUILDING', style: head)),
            SizedBox(width: 130, child: Text('STATUS', style: head)),
            Expanded(flex: 4, child: Text('SINCE / MOVES OUT', style: head)),
            SizedBox(width: 100, child: Text('RENT / MONTH', textAlign: TextAlign.right, style: head)),
            SizedBox(width: 110, child: Text('RENT LOST', textAlign: TextAlign.right, style: head)),
            const SizedBox(width: 16),
            SizedBox(width: 290, child: Text('ACTIONS', style: head)),
          ]),
        );

    Widget row(int i) {
      final it = item(list[i]);
      final v = it.vacancy, u = v.unit, now = it.now;
      final (pill, color) = _statusPill(context, v, now);
      final lost = v.lostCents(now);
      final last = i == list.length - 1;
      final shape = BoxDecoration(
        color: scheme.surface,
        border: Border(left: border, right: border, bottom: border, top: phone && i == 0 ? border : BorderSide.none),
        borderRadius: BorderRadius.only(
          topLeft: phone && i == 0 ? radius : Radius.zero,
          topRight: phone && i == 0 ? radius : Radius.zero,
          bottomLeft: last ? radius : Radius.zero,
          bottomRight: last ? radius : Radius.zero,
        ),
      );
      final dot = Container(width: 4, height: phone ? 36 : 22, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)));
      final buttons = _Buttons(v: v, busy: it.busy, actions: it.actions, run: it.run, dense: true);
      final lostText = Text(lost > 0 ? kes(lost) : '—',
          textAlign: TextAlign.right,
          style: t.bodyMedium?.copyWith(
              fontWeight: FontWeight.w700,
              color: lost == 0 ? b.textMuted : (emptyColor(context, v.days(now)) == b.danger ? b.danger : scheme.onSurface),
              fontFeatures: nums));
      final child = phone
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                dot,
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Text(u.code, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                      const SizedBox(width: 8),
                      Flexible(child: StatusPill(label: pill, color: color)),
                    ]),
                    Text([if (showBuilding) u.propertyName, _when(v, now)].join(' · '),
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
                  ]),
                ),
                const SizedBox(width: 8),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  if (lost > 0) lostText,
                  Text('${kes(u.baseRentCents)} /mo', style: t.bodySmall),
                ]),
              ]),
              const SizedBox(height: 6),
              buttons,
            ])
          : Row(children: [
              SizedBox(
                width: 96,
                child: Row(children: [dot, const SizedBox(width: 10), Text(u.code, style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w800))]),
              ),
              if (showBuilding)
                Expanded(flex: 3, child: Text(u.propertyName, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall)),
              SizedBox(
                  width: 130,
                  child: Align(
                      alignment: Alignment.centerLeft,
                      child: FittedBox(fit: BoxFit.scaleDown, child: StatusPill(label: pill, color: color)))),
              Expanded(
                  flex: 4,
                  child: Text(v.onNotice && u.tenantName != null ? '${_when(v, now)} · ${u.tenantName}' : _when(v, now),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall)),
              SizedBox(width: 100, child: Text(kes(u.baseRentCents), textAlign: TextAlign.right, style: t.bodySmall?.copyWith(fontFeatures: nums))),
              SizedBox(width: 110, child: lostText),
              const SizedBox(width: 16),
              SizedBox(width: 290, child: buttons),
            ]);
      return Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: it.actions.open == null ? null : () => it.actions.open!(v),
          child: Ink(
            decoration: shape,
            padding: EdgeInsets.symmetric(horizontal: phone ? 12 : 16, vertical: phone ? 10 : 6),
            child: child,
          ),
        ),
      );
    }

    final offset = phone ? 0 : 1;
    return SliverList.builder(itemCount: list.length + offset, itemBuilder: (_, i) => !phone && i == 0 ? header() : row(i - offset));
  }
}
