// Numbered pages over a long, newest-first Firestore list (a tenant's earlier
// messages) without reading the messages before the page shown.
//
// Firestore has no "skip N" for apps, so a page is reached from a neighbour
// with query cursors: the next page starts after the last message shown, the
// previous one ends before the first message shown (limitToLast), the first is
// limit(size) and the last is limitToLast(the size of the last page). Each of
// those reads one page. A count() aggregation gives the total for "21–30 of
// 214" and the page numbers. Only a jump further than one page away (possible
// when there are 7 pages or fewer, all numbered) reads the pages in between.

/// How to reach a page from the one on screen.
enum PageJump { first, after, before, last, upTo }

class PageRequest {
  const PageRequest(this.jump, this.count);
  final PageJump jump;
  /// limit / limitToLast: the page size, the last page's size, or for [PageJump.upTo]
  /// every message up to the end of the wanted page (the page is the last [size] of them).
  final int count;

  @override
  bool operator ==(Object o) => o is PageRequest && o.jump == jump && o.count == count;
  @override
  int get hashCode => Object.hash(jump, count);
  @override
  String toString() => 'PageRequest($jump, $count)';
}

/// Number of pages for [total] items, at least one.
int pageCount(int total, int size) => total <= 0 ? 1 : (total + size - 1) ~/ size;

/// The query that shows page [to] (0-based) when page [from] is on screen.
/// [total] is null while the count is not known; [shown] is how many items page
/// [from] has on screen (0 while it loads).
PageRequest pageRequest({required int from, required int to, required int? total, required int size, required int shown}) {
  if (to <= 0) return PageRequest(PageJump.first, size);
  if (total != null) {
    final pages = pageCount(total, size);
    if (to >= pages - 1) return PageRequest(PageJump.last, total - (pages - 1) * size);
  }
  if (shown > 0 && to == from + 1) return PageRequest(PageJump.after, size);
  if (shown > 0 && to == from - 1) return PageRequest(PageJump.before, size);
  return PageRequest(PageJump.upTo, (to + 1) * size);
}
