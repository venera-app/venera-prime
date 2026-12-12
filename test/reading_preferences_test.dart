import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/chapter_trim.dart';
import 'package:venera/pages/aggregated_search_page.dart';

void main() {
  test('chapter trimming preserves original indexes and short chapters', () {
    final data = {
      ChapterTrim.key('a', '42'): [1, 3],
    };
    final trim = ChapterTrim.read(data, 'a', '42');
    final original = List.generate(12, (i) => '${i + 1}');
    final pages = trim.apply(original);
    expect(pages.visible, ['2', '3', '4', '5', '6', '7', '8', '9']);
    for (var i = 1; i <= 8; i++) {
      expect(pages.toVisible(i + pages.offset), i);
    }
    expect(pages.toVisible(1), 1);
    expect(pages.toVisible(12), 8);
    expect(trim.apply(original.take(4).toList()).visible.length, 4);
    expect(ChapterTrim.read(data, 'b', '42').apply(original).visible, original);
    expect(ChapterTrim.read(data, 'a', '43').apply(original).visible, original);
  });
  test(
    'aggregate selection preserves source order, explicit empty and new source opt-out',
    () {
      const enabled = ['b', 'a', 'new'];
      expect(aggregateSelection(enabled, null), enabled);
      expect(aggregateSelection(enabled, []), isEmpty);
      expect(aggregateSelection(enabled, ['a', 'gone', 'b', 'a']), ['b', 'a']);
    },
  );
}
