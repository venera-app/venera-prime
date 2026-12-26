import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'chapter_navigation.dart';
import 'chapter_title_sort.dart';

class LatestChapterInfo {
  const LatestChapterInfo({
    this.id,
    this.title,
    this.addedIds = const [],
  });

  final String? id;
  final String? title;
  final List<String> addedIds;
}

bool _isGroupDescending(
  String comicId,
  String sourceKey,
  int groupStart1Based,
  List<MapEntry<String, String>> entries,
) {
  final order = ChapterReadingOrder.forComic(comicId, sourceKey);
  if (order == ChapterReadingOrder.source) return false;
  if (order == ChapterReadingOrder.reverse) return true;

  final learned = appdata.settings['detectedChapterReadingOrder'];
  if (learned is Map) {
    final value = learned['$comicId@$sourceKey@$groupStart1Based'];
    if (value is bool) return value;
  }

  if (entries.length >= 2) {
    final firstKey = ChapterTitleSortKey(entries.first.value);
    final lastKey = ChapterTitleSortKey(entries.last.value);
    if (firstKey.numbers.isNotEmpty && lastKey.numbers.isNotEmpty) {
      final compared = firstKey.compareTo(lastKey);
      if (compared > 0) return true;
      if (compared < 0) return false;
    }
  }
  return false;
}

MapEntry<String, String>? resolveLatestChapterInMap(
  String comicId,
  String sourceKey,
  Map<String, String> chapters, {
  int groupStart1Based = 1,
}) {
  if (chapters.isEmpty) return null;
  final entries = chapters.entries.toList();
  final descending = _isGroupDescending(
    comicId,
    sourceKey,
    groupStart1Based,
    entries,
  );
  return descending ? entries.first : entries.last;
}

LatestChapterInfo resolveLatestChapter(
  ComicDetails details, {
  Set<String>? previousChapterIds,
}) {
  final chapters = details.chapters;
  if (chapters == null || chapters.length == 0) {
    return const LatestChapterInfo();
  }

  final groups = chapters.isGrouped
      ? chapters.groups.map(chapters.getGroup).toList()
      : [chapters.allChapters];

  if (previousChapterIds != null) {
    final addedIds = <String>[];
    MapEntry<String, String>? newestAdded;
    ChapterTitleSortKey? newestAddedKey;
    var start = 1;
    for (final group in groups) {
      if (group.isEmpty) continue;
      final entries = group.entries.toList();
      final descending = _isGroupDescending(
        details.id,
        details.sourceKey,
        start,
        entries,
      );
      final groupAdded = entries
          .where((e) => !previousChapterIds.contains(e.key))
          .toList();
      for (final entry in groupAdded) {
        addedIds.add(entry.key);
      }
      if (groupAdded.isNotEmpty) {
        final candidate = descending ? groupAdded.first : groupAdded.last;
        final candidateKey = ChapterTitleSortKey(candidate.value);
        if (newestAdded == null) {
          newestAdded = candidate;
          newestAddedKey = candidateKey;
        } else if (newestAddedKey!.numbers.isNotEmpty &&
            candidateKey.numbers.isNotEmpty &&
            candidateKey.compareTo(newestAddedKey) > 0) {
          newestAdded = candidate;
          newestAddedKey = candidateKey;
        }
      }
      start += group.length;
    }
    if (newestAdded != null) {
      return LatestChapterInfo(
        id: newestAdded.key,
        title: newestAdded.value,
        addedIds: addedIds,
      );
    }
  }

  for (final group in groups) {
    if (group.isEmpty) continue;
    final latest = resolveLatestChapterInMap(
      details.id,
      details.sourceKey,
      group,
      groupStart1Based: 1,
    );
    if (latest != null) {
      return LatestChapterInfo(id: latest.key, title: latest.value);
    }
  }
  return const LatestChapterInfo();
}
