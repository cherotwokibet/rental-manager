import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/message_pages.dart';

void main() {
  PageRequest go(int from, int to, {int? total = 214, int shown = 10}) =>
      pageRequest(from: from, to: to, total: total, size: 10, shown: shown);

  test('pages of ten', () {
    expect(pageCount(0, 10), 1);
    expect(pageCount(10, 10), 1);
    expect(pageCount(11, 10), 2);
    expect(pageCount(214, 10), 22);
  });

  test('each move to a neighbour, the first or the last page reads one page', () {
    expect(go(3, 0), const PageRequest(PageJump.first, 10));
    expect(go(3, 4), const PageRequest(PageJump.after, 10));
    expect(go(3, 2), const PageRequest(PageJump.before, 10));
    // 214 messages: the last page holds 4.
    expect(go(0, 21), const PageRequest(PageJump.last, 4));
    expect(go(20, 21), const PageRequest(PageJump.last, 4));
    expect(go(0, 2, total: 30), const PageRequest(PageJump.last, 10));
  });

  test('a longer jump reads up to the end of the wanted page', () {
    expect(go(0, 3, total: 60), const PageRequest(PageJump.upTo, 40));
    // While the page on screen is still loading there is no cursor to move from.
    expect(go(3, 4, shown: 0), const PageRequest(PageJump.upTo, 50));
  });

  test('without a count, Next still works from the page on screen', () {
    expect(go(5, 6, total: null), const PageRequest(PageJump.after, 10));
  });
}
