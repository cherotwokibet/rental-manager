import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';
import 'widgets.dart';

/// One building in [pickBuilding]'s list.
class BuildingChoice {
  const BuildingChoice({
    required this.id,
    required this.name,
    this.landlord = '',
    required this.detail,
    this.trailing,
    this.rank,
    this.unitCodes = const [],
  });
  final String id, name, landlord;

  /// Under the name, e.g. "36 units" or "4 empty".
  final String detail;

  /// On the right, e.g. what the building owes or has lost.
  final String? trailing;

  /// What the page's own order sorts by, biggest first (owed, rent lost,
  /// repairs). Null leaves that order out of the picker.
  final num? rank;

  /// Unit codes in the building, so typing "SC-307" finds Sunrise Court.
  final List<String> unitCodes;

  String get label => landlord.isEmpty ? name : '$name · $landlord';
}

/// How the picker lists buildings.
enum BuildingOrder { name, landlord, rank }

/// Rows per page in the picker. Below this the list is one page.
const pickerPageSize = 25;

/// Up to this many buildings the picker is a plain list: no order choice,
/// no recent section.
const pickerPlainUpTo = 10;

/// Buildings picked most recently, newest first, kept for the visit and
/// shared by every page's picker.
class RecentBuildings {
  static final _ids = <String>[];
  static const keep = 5;
  static List<String> get ids => List.unmodifiable(_ids);
  static void note(String id) {
    if (id.isEmpty) return;
    _ids
      ..remove(id)
      ..insert(0, id);
    if (_ids.length > keep) _ids.removeRange(keep, _ids.length);
  }

  static void clear() => _ids.clear();
}

/// The words of a search, lower case.
List<String> searchWords(String q) => q.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();

/// The unit code that made [b] match [words], when it matched on a unit and
/// not on its name or landlord.
String? matchedUnit(BuildingChoice b, List<String> words) {
  final text = '${b.name} ${b.landlord} ${b.detail}'.toLowerCase();
  for (final w in words) {
    if (text.contains(w)) continue;
    for (final c in b.unitCodes) {
      if (c.toLowerCase().contains(w)) return c;
    }
  }
  return null;
}

/// Buildings that hold every word of [q] in their name, landlord, detail or
/// a unit code, best first: names that start with the search, then names
/// that hold it, then the rest, each in [ordered]'s order.
List<BuildingChoice> searchBuildings(List<BuildingChoice> ordered, String q) {
  final words = searchWords(q);
  if (words.isEmpty) return ordered;
  bool has(BuildingChoice b, String w) =>
      '${b.name} ${b.landlord} ${b.detail}'.toLowerCase().contains(w) || b.unitCodes.any((c) => c.toLowerCase().contains(w));
  final hits = ordered.where((b) => words.every((w) => has(b, w))).toList();
  final whole = words.join(' ');
  int score(BuildingChoice b) {
    final n = b.name.toLowerCase();
    if (n.startsWith(whole)) return 0;
    if (n.split(RegExp(r'\s+')).any((p) => p.startsWith(words.first))) return 1;
    if (n.contains(whole)) return 2;
    if (words.every(n.contains)) return 3;
    return 4;
  }

  final scored = [for (final (i, b) in hits.indexed) (score(b), i, b)]..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
  return [for (final s in scored) s.$3];
}

/// [buildings] in [order]: A–Z by name, by landlord then name, or biggest
/// [BuildingChoice.rank] first.
List<BuildingChoice> orderBuildings(List<BuildingChoice> buildings, BuildingOrder order) {
  int byName(BuildingChoice a, BuildingChoice b) => a.name.toLowerCase().compareTo(b.name.toLowerCase());
  final list = [...buildings];
  switch (order) {
    case BuildingOrder.name:
      list.sort(byName);
    case BuildingOrder.landlord:
      list.sort((a, b) {
        if (a.landlord.isEmpty != b.landlord.isEmpty) return a.landlord.isEmpty ? 1 : -1;
        final l = a.landlord.toLowerCase().compareTo(b.landlord.toLowerCase());
        return l != 0 ? l : byName(a, b);
      });
    case BuildingOrder.rank:
      list.sort((a, b) {
        final r = (b.rank ?? 0).compareTo(a.rank ?? 0);
        return r != 0 ? r : byName(a, b);
      });
  }
  return list;
}

/// Picks one building, built for hundreds of buildings: search by building,
/// landlord or unit code (Enter takes the top match), recent picks at the
/// top, A–Z, by landlord or the page's own order ([rankLabel], e.g. "Most
/// owed"), and pages of [pickerPageSize].
/// Returns the building's id, '' for all buildings, or null when dismissed.
Future<String?> pickBuilding(
  BuildContext context,
  List<BuildingChoice> buildings,
  String? current, {
  required String allDetail,
  String? rankLabel,
}) async {
  final body = BuildingPicker(buildings: buildings, current: current, allDetail: allDetail, rankLabel: rankLabel);
  final String? picked;
  if (isPhone(context)) {
    picked = await showAppSheet<String>(context, heightFactor: 0.85, builder: (_) => body);
  } else {
    picked = await showDialog<String>(
      context: context,
      builder: (_) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 580, maxHeight: 680), child: body),
      ),
    );
  }
  if (picked != null) RecentBuildings.note(picked);
  return picked;
}

/// The body of [pickBuilding]; public so tests and previews can show it.
class BuildingPicker extends StatefulWidget {
  const BuildingPicker({super.key, required this.buildings, required this.current, required this.allDetail, this.rankLabel});
  final List<BuildingChoice> buildings;
  final String? current;
  final String allDetail;
  final String? rankLabel;
  @override
  State<BuildingPicker> createState() => _BuildingPickerState();
}

class _BuildingPickerState extends State<BuildingPicker> {
  String _q = '';
  late BuildingOrder _order = _defaultOrder;
  int _page = 0;

  /// Which row the arrow keys are on: an index into [_choosable] (0 is All buildings).
  int _active = 0;
  final _activeKey = GlobalKey();
  final _scroll = ScrollController();

  bool get _big => widget.buildings.length > pickerPlainUpTo;
  bool get _hasRank => widget.rankLabel != null && widget.buildings.any((b) => b.rank != null);
  bool get _hasLandlords => widget.buildings.map((b) => b.landlord).where((l) => l.isNotEmpty).toSet().length > 1;
  static BuildingOrder _remembered = BuildingOrder.name;
  BuildingOrder get _defaultOrder {
    if (_remembered == BuildingOrder.rank && widget.rankLabel == null) return BuildingOrder.name;
    return _remembered;
  }

  @override
  void initState() {
    super.initState();
    // Open on the page that holds the building already picked.
    final i = orderBuildings(widget.buildings, _order).indexWhere((b) => b.id == widget.current);
    if (i >= 0) _page = i ~/ pickerPageSize;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _setOrder(BuildingOrder o) => setState(() {
    _order = o;
    _remembered = o;
    _page = 0;
    _active = 0;
  });

  void _pick(String? id) => Navigator.pop(context, id ?? '');

  // Rebuilt each build: the rows the keyboard can move through, in order.
  List<String?> _choosable = const [];

  KeyEventResult _onKey(FocusNode _, KeyEvent e, int pages) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowDown || k == LogicalKeyboardKey.arrowUp) {
      setState(() => _active = (_active + (k == LogicalKeyboardKey.arrowDown ? 1 : -1)).clamp(0, _choosable.length - 1));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = _activeKey.currentContext;
        if (c != null) {
          Scrollable.ensureVisible(
            c,
            alignmentPolicy: k == LogicalKeyboardKey.arrowDown
                ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
                : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
          );
        }
      });
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.pageDown || k == LogicalKeyboardKey.pageUp) {
      final to = (_page + (k == LogicalKeyboardKey.pageDown ? 1 : -1)).clamp(0, pages - 1);
      if (to != _page) _goPage(to);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      if (_choosable.isNotEmpty) _pick(_choosable[_active.clamp(0, _choosable.length - 1)]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _goPage(int p) {
    setState(() {
      _page = p;
      _active = 0;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final phone = isPhone(context);
    final words = searchWords(_q);
    final searching = words.isNotEmpty;
    final order = _order == BuildingOrder.rank && !_hasRank ? BuildingOrder.name : _order;
    final ordered = orderBuildings(widget.buildings, order);
    final found = searchBuildings(ordered, _q);
    final pages = (found.length / pickerPageSize).ceil().clamp(1, 1 << 30);
    final page = _page.clamp(0, pages - 1);
    final start = page * pickerPageSize;
    final shown = found.sublist(start.clamp(0, found.length), (start + pickerPageSize).clamp(0, found.length));
    final byId = {for (final x in widget.buildings) x.id: x};
    final recent = !_big || searching || page > 0
        ? const <BuildingChoice>[]
        : [
            for (final id in RecentBuildings.ids)
              if (byId[id] != null) byId[id]!,
          ].take(3).toList();
    final grouped = order == BuildingOrder.landlord && !searching;

    // Rows in order: headings (String) and buildings. 'All' is null.
    final rows = <Object?>[];
    if (!searching) rows.add(null);
    if (recent.isNotEmpty) {
      rows.add('Recent');
      rows.addAll(recent);
      rows.add(order == BuildingOrder.landlord ? '' : 'All ${widget.buildings.length} buildings');
    }
    String? lastLandlord;
    for (final (i, x) in shown.indexed) {
      if (grouped && (i == 0 || x.landlord != lastLandlord)) {
        final name = x.landlord.isEmpty ? 'No landlord set' : x.landlord;
        final total = widget.buildings.where((o) => o.landlord == x.landlord).length;
        final continued = i == 0 && start > 0 && found[start - 1].landlord == x.landlord;
        rows.add('$name · $total${continued ? ' (continued)' : ''}');
      }
      lastLandlord = x.landlord;
      rows.add(x);
    }
    rows.removeWhere((r) => r == '');
    _choosable = [
      for (final r in rows)
        if (r == null) null else if (r is BuildingChoice) r.id,
    ];
    if (_active >= _choosable.length) _active = _choosable.isEmpty ? 0 : _choosable.length - 1;

    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Text(
        text.toUpperCase(),
        style: t.labelSmall?.copyWith(color: b.textMuted, fontWeight: FontWeight.w700, letterSpacing: 0.6),
      ),
    );

    Widget tile(BuildingChoice? x, int choosableIndex) {
      final id = x?.id;
      final on = id == widget.current || (id == null && widget.current == null);
      final active = choosableIndex == _active && !phone;
      final unit = x == null ? null : matchedUnit(x, words);
      final subtitle = x == null
          ? widget.allDetail
          : [if (unit != null) 'Has unit $unit', if (!grouped) x.landlord, x.detail].where((s) => s.isNotEmpty).join(' · ');
      return Container(
        key: active ? _activeKey : null,
        margin: const EdgeInsets.symmetric(vertical: 1),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(b.radiusMd),
          border: Border.all(color: active ? scheme.primary.withValues(alpha: 0.55) : Colors.transparent),
        ),
        child: ListTile(
          key: Key('pick-${id ?? 'all'}'),
          selected: on,
          selectedTileColor: b.primarySoft,
          // Compact rows so a page of 25 shows about 9 at once.
          dense: true,
          visualDensity: const VisualDensity(vertical: -2),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(b.radiusMd)),
          leading: Icon(x == null ? Icons.domain : Icons.apartment_outlined, color: on ? scheme.primary : b.textMuted),
          title: x == null
              ? Text('All buildings', style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600))
              : Text.rich(
                  _highlight(x.name, words, t.bodyMedium?.copyWith(fontWeight: FontWeight.w600), scheme.primary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
          subtitle: subtitle.isEmpty ? null : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: x?.trailing == null
              ? (on ? Icon(Icons.check, color: scheme.primary, size: 20) : null)
              : Text(
                  x!.trailing!,
                  style: t.bodySmall?.copyWith(fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()]),
                ),
          onTap: () => _pick(id),
        ),
      );
    }

    final landlords = widget.buildings.map((x) => x.landlord).where((l) => l.isNotEmpty).toSet().length;
    final summary = searching
        ? (found.isEmpty ? 'No building matches' : '${found.length} of ${widget.buildings.length} buildings match')
        : '${widget.buildings.length} buildings${landlords > 1 ? ' · $landlords landlords' : ''}';

    // On a computer the list's scrollbar runs in its own lane under the X.
    final edge = EdgeInsets.only(right: phone ? 0 : PopupGeometry.gutter);
    return Padding(
      padding: EdgeInsets.fromLTRB(16, phone ? 0 : 16, phone ? 16 : PopupGeometry.closeInset, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('Choose a building', style: t.titleLarge)),
              if (!phone) const PopupCloseButton(),
            ],
          ),
          const SizedBox(height: 12),
          Padding(
            padding: edge,
            child: Focus(
              onKeyEvent: (n, e) => _onKey(n, e, pages),
              child: TextField(
                key: const Key('building-search'),
                autofocus: !phone,
                textInputAction: TextInputAction.go,
                decoration: toolbarInput(context, icon: Icons.search, hint: 'Building, landlord or unit'),
                onChanged: (v) => setState(() {
                  _q = v;
                  _page = 0;
                  // With a search the first row is the top match, so Enter takes it.
                  _active = 0;
                }),
                onSubmitted: (_) {
                  if (_choosable.isNotEmpty) _pick(_choosable[_active.clamp(0, _choosable.length - 1)]);
                },
              ),
            ),
          ),
          if (_big) ...[
            const SizedBox(height: 10),
            Padding(
              padding: edge,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      summary,
                      key: const Key('picker-summary'),
                      style: t.bodySmall?.copyWith(color: b.textMuted, fontWeight: FontWeight.w600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _OrderMenu(order: order, rankLabel: _hasRank ? widget.rankLabel : null, byLandlord: _hasLandlords, onOrder: _setOrder),
                ],
              ),
            ),
          ],
          const SizedBox(height: 6),
          Expanded(
            child: rows.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'No building, landlord or unit matches "${_q.trim()}".',
                        textAlign: TextAlign.center,
                        style: t.bodyMedium,
                      ),
                    ),
                  )
                : popupLane(
                    phone,
                    ListView.builder(
                      controller: _scroll,
                      itemCount: rows.length,
                      itemBuilder: (_, i) {
                        final r = rows[i];
                        if (r is String) return heading(r);
                        return tile(r as BuildingChoice?, rows.take(i).where((o) => o is! String).length);
                      },
                    ),
                  ),
          ),
          if (pages > 1) ...[
            Padding(padding: edge, child: const Divider(height: 1)),
            Padding(
              padding: edge,
              child: _PickerPager(page: page, pages: pages, start: start, shown: shown.length, total: found.length, onPage: _goPage),
            ),
          ],
          if (!phone && _big)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '↑ ↓ to move · Enter to open · PgUp PgDn for pages',
                style: t.labelSmall?.copyWith(color: b.textMuted),
                textAlign: TextAlign.center,
              ),
            ),
        ],
      ),
    );
  }
}

/// [text] with each of [words] in the brand colour, bold.
TextSpan _highlight(String text, List<String> words, TextStyle? style, Color hit) {
  if (words.isEmpty) return TextSpan(text: text, style: style);
  final lower = text.toLowerCase();
  final marks = List<bool>.filled(text.length, false);
  for (final w in words) {
    var at = lower.indexOf(w);
    while (at >= 0) {
      for (var i = at; i < at + w.length; i++) {
        marks[i] = true;
      }
      at = lower.indexOf(w, at + w.length);
    }
  }
  final spans = <TextSpan>[];
  var i = 0;
  while (i < text.length) {
    final m = marks[i];
    var j = i;
    while (j < text.length && marks[j] == m) {
      j++;
    }
    spans.add(
      TextSpan(
        text: text.substring(i, j),
        style: m ? TextStyle(color: hit, fontWeight: FontWeight.w800, decoration: TextDecoration.underline, decorationColor: hit) : null,
      ),
    );
    i = j;
  }
  return TextSpan(style: style, children: spans);
}

/// "Sort: A–Z ▾" beside the count.
class _OrderMenu extends StatelessWidget {
  const _OrderMenu({required this.order, required this.rankLabel, required this.byLandlord, required this.onOrder});
  final BuildingOrder order;
  final String? rankLabel;
  final bool byLandlord;
  final ValueChanged<BuildingOrder> onOrder;

  String _label(BuildingOrder o) => switch (o) {
    BuildingOrder.name => 'A–Z',
    BuildingOrder.landlord => 'By landlord',
    BuildingOrder.rank => rankLabel ?? 'A–Z',
  };

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final options = [BuildingOrder.name, if (byLandlord) BuildingOrder.landlord, if (rankLabel != null) BuildingOrder.rank];
    if (options.length < 2) return const SizedBox.shrink();
    return PopupMenuButton<BuildingOrder>(
      key: const Key('picker-order'),
      tooltip: 'Order',
      initialValue: order,
      onSelected: onOrder,
      itemBuilder: (_) => [for (final o in options) PopupMenuItem(key: Key('order-${o.name}'), value: o, child: Text(_label(o)))],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          border: Border.all(color: b.borderStrong),
          borderRadius: BorderRadius.circular(b.radiusSm),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sort, size: 16, color: b.textMuted),
            const SizedBox(width: 6),
            Text(_label(order), style: t.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
            const Icon(Icons.arrow_drop_down, size: 18),
          ],
        ),
      ),
    );
  }
}

/// "26–50 of 340" and previous / next, under the picker's list.
class _PickerPager extends StatelessWidget {
  const _PickerPager({
    required this.page,
    required this.pages,
    required this.start,
    required this.shown,
    required this.total,
    required this.onPage,
  });
  final int page, pages, start, shown, total;
  final ValueChanged<int> onPage;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${start + 1}–${start + shown} of $total',
              key: const Key('picker-range'),
              style: t.bodySmall?.copyWith(color: b.textMuted, fontWeight: FontWeight.w600),
            ),
          ),
          IconButton(
            key: const Key('picker-prev'),
            tooltip: 'Previous page',
            visualDensity: VisualDensity.compact,
            onPressed: page > 0 ? () => onPage(page - 1) : null,
            icon: const Icon(Icons.chevron_left),
          ),
          Text('${page + 1} / $pages', style: t.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
          IconButton(
            key: const Key('picker-next'),
            tooltip: 'Next page',
            visualDensity: VisualDensity.compact,
            onPressed: page < pages - 1 ? () => onPage(page + 1) : null,
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
    );
  }
}

/// Keeps a page's toolbar (search, filters, sort) pinned at the top while a long list scrolls under it.
class PinnedToolbar extends SliverPersistentHeaderDelegate {
  PinnedToolbar(this.child, this.side, {this.height = 140});
  final Widget child;
  final double side, height;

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
  bool shouldRebuild(PinnedToolbar old) => true;
}

/// Height of a toolbar control (search, building, sort), so a row of them lines up.
const toolbarHeight = 46.0;

/// The "All buildings" control in a toolbar: looks like the search box beside
/// it and opens [pickBuilding]. Outlined in the brand colour once a building is picked.
class BuildingButton extends StatelessWidget {
  const BuildingButton({super.key, required this.label, required this.onPressed, this.picked = false});
  final String label;
  final bool picked;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final b = context.brand;
    return SizedBox(
      height: toolbarHeight,
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          foregroundColor: scheme.onSurface,
          side: BorderSide(color: picked ? scheme.primary : scheme.outlineVariant),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(b.radiusMd)),
        ),
        icon: Icon(Icons.apartment_outlined, size: 20, color: picked ? scheme.primary : b.textMuted),
        label: Row(
          children: [
            Expanded(
              child: Text(label, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodyMedium),
            ),
            Icon(Icons.arrow_drop_down, color: b.textMuted),
          ],
        ),
        onPressed: onPressed,
      ),
    );
  }
}
