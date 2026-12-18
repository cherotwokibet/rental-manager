// Pagination for long lists, the same everywhere in the office app.
//
// The rules, from data-table guidance (Material, SAP Fiori, Elastic UI):
// - Numbered pages, not infinite scroll: office staff work a list (chase
//   arrears, check a building) and need to find their place again.
// - Say where you are: "26–50 of 1,620".
// - Rows per page is the user's choice (25, 50, 100) and is remembered for
//   the rest of the visit, per list.
// - Any change to search, filters or sort goes back to page 1.
// - Card grids round the page to whole rows, so no page ends half a row short.
// - Moving page brings the top of the list back into view.
// - No pager at all when everything fits on one page.
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'theme.dart';
import 'widgets.dart';

/// The rows-per-page choices.
const pageSizes = [25, 50, 100];

/// One page of a list: which items, and where they sit in the whole.
class PageSlice<T> {
  const PageSlice(this.items, {required this.page, required this.pages, required this.start, required this.total, required this.size});
  final List<T> items;
  /// Zero-based page shown, after clamping.
  final int page;
  final int pages;
  /// Index of the first item shown in the whole list.
  final int start;
  final int total;
  final int size;
  int get end => start + items.length;
  bool get needsPager => pages > 1;
}

/// [size] rounded up to whole rows of [columns] (cards), at least one row.
int fitPageSize(int size, int columns) {
  if (columns <= 1) return size;
  return math.max(columns, (size / columns).ceil() * columns);
}

/// Page [page] of [items], clamped so a list that shrank (a live update, a
/// filter) never shows an empty page past the end.
PageSlice<T> slicePage<T>(List<T> items, {required int page, required int size}) {
  final pages = math.max(1, (items.length / size).ceil());
  final p = page.clamp(0, pages - 1);
  final start = p * size;
  return PageSlice(items.sublist(start, math.min(items.length, start + size)),
      page: p, pages: pages, start: start, total: items.length, size: size);
}

/// The page numbers to show, 0-based, with null for a gap: first, last, and
/// the pages next to the current one. 1 … 4 5 6 … 20.
List<int?> pageNumbers(int current, int pages, {int around = 1}) {
  if (pages <= 7) return [for (var i = 0; i < pages; i++) i];
  final keep = <int>{0, pages - 1};
  for (var i = current - around; i <= current + around; i++) {
    if (i >= 0 && i < pages) keep.add(i);
  }
  // Near an end, show a few more so the row keeps the same length.
  if (current <= 2) keep.addAll([1, 2, 3]);
  if (current >= pages - 3) keep.addAll([pages - 2, pages - 3, pages - 4]);
  final sorted = keep.toList()..sort();
  final out = <int?>[];
  for (final (i, n) in sorted.indexed) {
    if (i > 0 && n - sorted[i - 1] > 1) {
      // A gap of exactly one page shows the page instead of "…".
      if (n - sorted[i - 1] == 2) {
        out.add(n - 1);
      } else {
        out.add(null);
      }
    }
    out.add(n);
  }
  return out;
}

String _n(int n) => n.toString().replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]},');

/// Pages for one screen: a page per scope (the whole list, or each building),
/// one rows-per-page choice, and a reset to page 1 when what narrows the
/// list changes.
class Paging {
  Paging(this.id, {int? size}) : _size = size ?? _remembered[id] ?? pageSizes.first;

  /// Rows per page chosen on each list, kept for the visit.
  static final _remembered = <String, int>{};

  final String id;
  int _size;
  final _pages = <String, int>{};
  Object? _signature;

  int get size => _size;
  set size(int v) {
    _size = v;
    _remembered[id] = v;
    _pages.clear();
  }

  /// Call from build with everything that narrows or orders the list
  /// (search, filters, sort): when it changes, every scope goes back to page 1.
  void watch(Object? signature) {
    if (signature != _signature) {
      _signature = signature;
      _pages.clear();
    }
  }

  int pageOf(String scope) => _pages[scope] ?? 0;
  void go(String scope, int page) => _pages[scope] = page;

  PageSlice<T> slice<T>(List<T> items, {String scope = '', int columns = 1, int? size}) =>
      slicePage(items, page: pageOf(scope), size: fitPageSize(size ?? _size, columns));
}

/// "26–50 of 1,620", rows per page, and the page buttons. On phones: the
/// range and previous / next, which fit one line.
class PagerBar extends StatelessWidget {
  const PagerBar({
    super.key,
    required this.slice,
    required this.onPage,
    this.onSize,
    this.noun = 'items',
    this.columns = 1,
    this.dense = false,
  });
  final PageSlice<Object?> slice;
  final ValueChanged<int> onPage;
  /// Null hides the rows-per-page choice (a short list inside a building).
  final ValueChanged<int>? onSize;
  final String noun;
  final int columns;
  /// Smaller, for a pager inside a building or a panel.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final s = slice;
    final phone = isPhone(context);
    final range = Text(
      '${_n(s.start + 1)}–${_n(s.end)} of ${_n(s.total)} $noun',
      key: const Key('pager-range'),
      style: t.bodySmall?.copyWith(color: b.textMuted, fontWeight: FontWeight.w600),
    );

    Widget arrow(IconData icon, String tip, int? to, String key) => IconButton(
          key: Key('pager-$key'),
          tooltip: tip,
          visualDensity: VisualDensity.compact,
          iconSize: 20,
          onPressed: to == null ? null : () => onPage(to),
          icon: Icon(icon),
        );

    final prev = arrow(Icons.chevron_left, 'Previous page', s.page > 0 ? s.page - 1 : null, 'prev');
    final next = arrow(Icons.chevron_right, 'Next page', s.page < s.pages - 1 ? s.page + 1 : null, 'next');

    final perPage = onSize == null
        ? null
        : Row(mainAxisSize: MainAxisSize.min, children: [
            Text('Per page', style: t.bodySmall?.copyWith(color: b.textMuted)),
            const SizedBox(width: 6),
            PopupMenuButton<int>(
              key: const Key('pager-size'),
              tooltip: 'Rows per page',
              initialValue: s.size,
              onSelected: onSize,
              itemBuilder: (_) => [
                for (final n in pageSizes)
                  PopupMenuItem(key: Key('pager-size-$n'), value: n, child: Text('${fitPageSize(n, columns)}')),
              ],
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  border: Border.all(color: b.borderStrong),
                  borderRadius: BorderRadius.circular(b.radiusSm),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text('${s.size}', style: t.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
                  const Icon(Icons.arrow_drop_down, size: 18),
                ]),
              ),
            ),
          ]);

    if (phone || dense) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: dense ? 2 : 8),
        child: Row(children: [
          Expanded(child: range),
          if (!dense && perPage != null && !phone) ...[perPage, const SizedBox(width: 8)],
          prev,
          Text('${s.page + 1} / ${s.pages}', key: const Key('pager-position'), style: t.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
          next,
        ]),
      );
    }

    final scheme = Theme.of(context).colorScheme;
    Widget number(int? p) {
      if (p == null) {
        return SizedBox(width: 28, child: Center(child: Text('…', style: t.bodySmall?.copyWith(color: b.textMuted))));
      }
      final current = p == s.page;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: SizedBox(
          height: 32,
          child: TextButton(
            key: Key('pager-page-${p + 1}'),
            style: TextButton.styleFrom(
              minimumSize: const Size(32, 32),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              backgroundColor: current ? scheme.primary : null,
              foregroundColor: current ? scheme.onPrimary : scheme.onSurface,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(b.radiusSm)),
            ),
            onPressed: current ? null : () => onPage(p),
            child: Text('${p + 1}', style: TextStyle(fontWeight: current ? FontWeight.w700 : FontWeight.w500, color: current ? scheme.onPrimary : null)),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: 8,
        spacing: 16,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [range, if (perPage != null) ...[const SizedBox(width: 20), perPage]]),
          Row(mainAxisSize: MainAxisSize.min, children: [
            prev,
            for (final p in pageNumbers(s.page, s.pages)) number(p),
            next,
          ]),
        ],
      ),
    );
  }
}

/// A list in a panel or page that shows one page at a time with a pager
/// under it. For simple lists (messages, expenses, invoices); the big boards
/// use [Paging] directly because they page inside buildings.
class PagedColumn<T> extends StatefulWidget {
  const PagedColumn({
    super.key,
    required this.id,
    required this.items,
    required this.itemBuilder,
    this.noun = 'items',
    this.separator,
    this.signature,
    this.crossAxisAlignment = CrossAxisAlignment.stretch,
    this.groupOf,
    this.groupHeader,
  });
  /// Names the list, so its rows-per-page is remembered.
  final String id;
  final List<T> items;
  final Widget Function(BuildContext context, T item, int index) itemBuilder;
  final String noun;
  /// Between rows, e.g. a Divider.
  final Widget? separator;
  /// Anything that narrows the list (a search, a tab): a change goes back to page 1.
  final Object? signature;
  final CrossAxisAlignment crossAxisAlignment;

  /// Optional grouping (a floor): a heading goes where a group starts, and
  /// again at the top of a page that opens mid-group ([continued] true).
  final String Function(T item)? groupOf;
  final Widget Function(BuildContext context, String group, bool continued)? groupHeader;

  @override
  State<PagedColumn<T>> createState() => _PagedColumnState<T>();
}

class _PagedColumnState<T> extends State<PagedColumn<T>> {
  late final _paging = Paging(widget.id);
  final _top = GlobalKey();

  void _afterMove() => WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = _top.currentContext;
        if (c != null) revealIfAbove(c);
      });

  Widget? _heading(PageSlice<T> s, int i) {
    final of = widget.groupOf, header = widget.groupHeader;
    if (of == null || header == null) return null;
    final g = of(s.items[i]);
    if (i > 0 && of(s.items[i - 1]) == g) return null;
    final continued = i == 0 && s.start > 0 && of(widget.items[s.start - 1]) == g;
    return header(context, g, continued);
  }

  @override
  Widget build(BuildContext context) {
    _paging.watch(widget.signature);
    final s = _paging.slice(widget.items);
    return Column(key: _top, crossAxisAlignment: widget.crossAxisAlignment, mainAxisSize: MainAxisSize.min, children: [
      for (final (i, item) in s.items.indexed) ...[
        if (_heading(s, i) case final h?) h
        else if (i > 0 && widget.separator != null) widget.separator!,
        widget.itemBuilder(context, item, s.start + i),
      ],
      if (s.needsPager || widget.items.length > pageSizes.first) ...[
        const Divider(height: 1),
        PagerBar(
          slice: s,
          noun: widget.noun,
          onPage: (p) {
            setState(() => _paging.go('', p));
            _afterMove();
          },
          onSize: (n) {
            setState(() => _paging.size = n);
            _afterMove();
          },
        ),
      ],
    ]);
  }
}

/// After a page change from a pager at the bottom, bring the top of the list
/// back into view, but only if it scrolled off the top (a pager at the top
/// should not make the page jump).
void revealIfAbove(BuildContext context, {double headroom = 72}) {
  final box = context.findRenderObject() as RenderBox?;
  final scrollable = Scrollable.maybeOf(context);
  if (box == null || !box.attached || scrollable == null) return;
  final viewport = scrollable.context.findRenderObject() as RenderBox?;
  if (viewport == null) return;
  final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
  if (top >= 0) return;
  final pos = scrollable.position;
  final to = (pos.pixels + top - headroom).clamp(pos.minScrollExtent, pos.maxScrollExtent);
  pos.animateTo(to, duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);
}
