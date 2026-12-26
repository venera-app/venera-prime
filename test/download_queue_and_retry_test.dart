import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/download_scheduler.dart';
import 'package:venera/network/download.dart';

class _TestSource implements ComicSource {
  @override
  final String key;

  _TestSource(this.key);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('selectDownloadsToStart', () {
    test('runs different sources in parallel and serializes same source', () {
      final result = selectDownloadsToStart(
        const [
          DownloadQueueEntry(sourceKey: 'a', isRunning: false, isBlocked: false),
          DownloadQueueEntry(sourceKey: 'a', isRunning: false, isBlocked: false),
          DownloadQueueEntry(sourceKey: 'b', isRunning: false, isBlocked: false),
          DownloadQueueEntry(sourceKey: 'c', isRunning: false, isBlocked: false),
        ],
        maxConcurrent: 5,
        globalPaused: false,
      );
      expect(result, [0, 2, 3]);
    });

    test('respects maxConcurrent, 0 unlimited, globalPaused, and blocked', () {
      final entries = const [
        DownloadQueueEntry(sourceKey: 'a', isRunning: true, isBlocked: false),
        DownloadQueueEntry(sourceKey: 'b', isRunning: false, isBlocked: true),
        DownloadQueueEntry(sourceKey: 'c', isRunning: false, isBlocked: false),
        DownloadQueueEntry(sourceKey: 'd', isRunning: false, isBlocked: false),
      ];
      expect(
        selectDownloadsToStart(entries, maxConcurrent: 2, globalPaused: false),
        [2],
      );
      expect(
        selectDownloadsToStart(entries, maxConcurrent: 1, globalPaused: false),
        isEmpty,
      );
      expect(
        selectDownloadsToStart(entries, maxConcurrent: 0, globalPaused: false),
        [2, 3],
      );
      expect(
        selectDownloadsToStart(entries, maxConcurrent: 0, globalPaused: true),
        isEmpty,
      );
    });
  });

  group('DownloadFailure & appendChapters', () {
    test('sanitizes URLs in serialized failures', () {
      final failure = DownloadFailure(
        kind: DownloadFailureKind.page,
        chapterId: 'ch1',
        chapterTitle: 'Chapter 1',
        pageIndex: 4,
        message: 'HTTP 403 for https://example.com/secret/token?abc=1',
      );
      final json = failure.toJson();
      expect(json['message'], isNot(contains('https://')));
      expect(json['message'], contains('<url>'));
      final restored = DownloadFailure.fromJson(json)!;
      expect(restored.kind, DownloadFailureKind.page);
      expect(restored.chapterId, 'ch1');
      expect(restored.pageIndex, 4);
      expect(restored.displayTarget, 'Chapter 1 · P5');
    });

    test('appends only new chapters and preserves manualPaused state', () async {
      final dir = await Directory.systemTemp.createTemp('append-task-');
      App.dataPath = dir.path;
      try {
        final source = _TestSource('append-test');
        ComicSourceManager().add(source);
        final comic = ComicDetails.fromJson({
          'sourceKey': source.key,
          'comicId': 'c1',
          'title': 'Append Test',
          'cover': '',
          'tags': <String, dynamic>{},
          'chapters': {
            '1': 'One',
            '2': 'Two',
            '3': 'Three',
          },
        });
        final task = ImagesDownloadTask(
          source: source,
          comicId: 'c1',
          comic: comic,
          chapters: const ['1'],
        );
        task.setManualPause(true);
        expect(task.appendChapters(const ['1', '3'], comicDetails: comic), 1);
        expect(task.chapters, ['1', '3']);
        final json = jsonDecode(jsonEncode(task.toJson()))
            as Map<String, dynamic>;
        expect(json['manualPaused'], isTrue);
        expect(json['plannedChapterIds'], ['1', '3']);
        final restored = ImagesDownloadTask.fromJson(json)!;
        expect(restored.isManuallyPaused, isTrue);
        expect(restored.plannedChapterIds, ['1', '3']);

        // Persist and restore error state and message cleanly.
        final erroredJson = Map<String, dynamic>.from(json)
          ..['isError'] = true
          ..['message'] = 'Error: network timeout';
        final restoredErr = ImagesDownloadTask.fromJson(erroredJson)!;
        expect(restoredErr.isError, isTrue);
        expect(restoredErr.message, 'Error: network timeout');
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

}
