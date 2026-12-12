import 'dart:convert';

class ChapterTrim {
  const ChapterTrim(this.start, this.end);
  final int start;
  final int end;
  static String key(String source, String comic) => jsonEncode([source, comic]);
  factory ChapterTrim.read(Object? data, String source, String comic) {
    final pair = data is Map ? data[key(source, comic)] : null;
    if (pair case [int a, int b] when a >= 0 && b >= 0) {
      return ChapterTrim(a, b);
    }
    return const ChapterTrim(0, 0);
  }
  ChapterPages apply(List<String> original) {
    if ((start == 0 && end == 0) || start + end >= original.length) {
      return ChapterPages(original, original, 0);
    }
    return ChapterPages(
      original,
      original.sublist(start, original.length - end),
      start,
    );
  }
}

class ChapterPages {
  const ChapterPages(this.original, this.visible, this.offset);
  final List<String> original;
  final List<String> visible;
  final int offset;
  int toVisible(int page) =>
      visible.isEmpty ? 1 : (page - offset).clamp(1, visible.length);
}
