import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/init.dart';
import 'package:venera/network/download.dart';
import 'package:venera/pages/comic_details_page/comic_page.dart';
import 'package:venera/pages/reader/reader.dart';
import 'package:venera/pages/settings/settings_page.dart';
import 'package:venera/utils/data_sync.dart';
import 'package:venera/utils/translations.dart';

class _TestSource implements ComicSource {
  _TestSource(
    this.key, {
    LoadComicFunc? loadComicInfo,
    LoadComicPagesFunc? loadComicPages,
    CommentsLoader? commentsLoader,
    ChapterCommentsLoader? chapterCommentsLoader,
  }) : _loadComicInfo = loadComicInfo,
       _loadComicPages = loadComicPages,
       _commentsLoader = commentsLoader,
       _chapterCommentsLoader = chapterCommentsLoader;

  @override
  final String key;

  final LoadComicFunc? _loadComicInfo;
  final LoadComicPagesFunc? _loadComicPages;
  final CommentsLoader? _commentsLoader;
  final ChapterCommentsLoader? _chapterCommentsLoader;

  @override
  String get name => key;

  @override
  bool get enableTagsTranslate => false;

  @override
  bool get isLogged => false;

  @override
  Null get loadComicThumbnail => null;

  @override
  Map<String, Map<String, String>>? get translations => null;

  @override
  LoadComicFunc? get loadComicInfo => _loadComicInfo;

  @override
  LoadComicPagesFunc? get loadComicPages => _loadComicPages;

  @override
  CommentsLoader? get commentsLoader => _commentsLoader;

  @override
  ChapterCommentsLoader? get chapterCommentsLoader => _chapterCommentsLoader;

  @override
  SendCommentFunc? get sendCommentFunc => null;

  @override
  SendChapterCommentFunc? get sendChapterCommentFunc => null;

  @override
  LikeOrUnlikeComicFunc? get likeOrUnlikeComic => null;

  @override
  LikeCommentFunc? get likeCommentFunc => null;

  @override
  VoteCommentFunc? get voteCommentFunc => null;

  @override
  FavoriteData? get favoriteData => null;

  @override
  ArchiveDownloader? get archiveDownloader => null;

  @override
  Map<String, dynamic> get data => const {};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NullMessageErrorRes<T> extends Res<T> {
  const _NullMessageErrorRes() : super(null);

  @override
  bool get error => true;
}

class _BatchRecordingDataSync with ChangeNotifier implements DataSync {
  int activeBatches = 0;
  int completedBatches = 0;

  @override
  Future<T> batchAutomaticUploads<T>(Future<T> Function() action) async {
    activeBatches++;
    try {
      return await action();
    } finally {
      activeBatches--;
      completedBatches++;
    }
  }

  @override
  void onDataChanged() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FailingListDir implements Directory {
  _FailingListDir(this._actual);

  final Directory _actual;

  @override
  String get path => _actual.path;

  @override
  Future<bool> exists() => _actual.exists();

  @override
  bool existsSync() => _actual.existsSync();

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => Stream<FileSystemEntity>.error(
    FileSystemException('Simulated SAF/IO read error', path),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FailingListOverrides extends IOOverrides {
  _FailingListOverrides(this.failingPath);

  final String failingPath;

  @override
  Directory createDirectory(String path) {
    final actual = super.createDirectory(path);
    return path == failingPath ? _FailingListDir(actual) : actual;
  }
}

final class _DisappearingDir implements Directory {
  _DisappearingDir(this._actual, this._onExists);

  final Directory _actual;
  final bool Function() _onExists;

  @override
  String get path => _actual.path;

  @override
  Future<bool> exists() async => _onExists();

  @override
  bool existsSync() => _onExists();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _DisappearingDirOverrides extends IOOverrides {
  _DisappearingDirOverrides(this.targetPath);

  final String targetPath;
  int existsCalls = 0;

  @override
  Directory createDirectory(String path) {
    final actual = super.createDirectory(path);
    if (path != targetPath) return actual;
    return _DisappearingDir(actual, () {
      existsCalls++;
      // First exists() check in switchToExistingLibrary succeeds; subsequent
      // exists() inside _scanLibraryDirectory returns false (TOCTOU vanish).
      return existsCalls == 1;
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(AppTranslation.init);

  // Run pure async unit tests before widget tests so FakeAsync never wraps
  // real-clock singleton state.
  group('Issue #90 Item 3: Download retry respects scheduler concurrency', () {
    test(
      'retryAllErroredDownloads clears error state without per-task startTaskManually and schedules via maxConcurrentDownloads',
      () async {
        final temp = await Directory.systemTemp.createTemp('issue90-retry-');
        App.dataPath = temp.path;
        App.cachePath = '${temp.path}/cache';
        Directory(App.cachePath).createSync(recursive: true);

        final manager = LocalManager();
        manager.close();
        await manager.init();

        final prevMaxConcurrent = appdata.settings['maxConcurrentDownloads'];
        final prevRetryAttempts = downloadRetryAttemptsForTest;
        final prevRetryDelay = downloadRetryDelayForTest;
        downloadRetryAttemptsForTest = 1;
        downloadRetryDelayForTest = (_) => Duration.zero;

        final gates = <String, Completer<Res<ComicDetails>>>{};
        final started = <String>[];

        ComicSource makeBlockingSource(String key) => _TestSource(
          key,
          loadComicInfo: (id) {
            started.add('$key:$id');
            return (gates['$key:$id'] ??= Completer<Res<ComicDetails>>())
                .future;
          },
        );

        final srcA = makeBlockingSource('issue90-retry-src-a');
        final srcB = makeBlockingSource('issue90-retry-src-b');
        ComicSourceManager().add(srcA);
        ComicSourceManager().add(srcB);

        ImagesDownloadTask makeErroredTask(ComicSource src, String comicId) {
          return ImagesDownloadTask.fromJson({
            'type': 'ImagesDownloadTask',
            'source': src.key,
            'comicId': comicId,
            'comicTitle': 'Comic $comicId',
            'isError': true,
            'message': 'Error: timeout',
            'failures': [
              {
                'kind': 'comicInfo',
                'message': 'timeout',
              },
            ],
          })!;
        }

        final taskA1 = makeErroredTask(srcA, 'a1');
        final taskA2 = makeErroredTask(srcA, 'a2');
        final taskB1 = makeErroredTask(srcB, 'b1');

        try {
          // Case 1: maxConcurrentDownloads = 1 -> only 1 task starts.
          appdata.settings['maxConcurrentDownloads'] = 1;
          manager.downloadingTasks
            ..clear()
            ..addAll([taskA1, taskA2, taskB1]);

          manager.retryAllErroredDownloads();
          await Future<void>.delayed(const Duration(milliseconds: 50));

          expect(taskA1.isError, isFalse);
          expect(taskA2.isError, isFalse);
          expect(taskB1.isError, isFalse);
          expect(taskA1.failures, isEmpty);
          expect(taskA2.failures, isEmpty);
          expect(taskB1.failures, isEmpty);
          expect(taskA1.isRunning, isTrue);
          expect(taskA2.isRunning, isFalse);
          expect(taskB1.isRunning, isFalse);
          expect(started, ['issue90-retry-src-a:a1']);

          // Reset tasks to errored state for Case 2: maxConcurrentDownloads = 2.
          // Same-source tasks (a1 & a2) must serialize without pausing a1;
          // different-source task (b1) runs concurrently with a1.
          manager.pauseAllDownloads();
          for (final c in gates.values) {
            if (!c.isCompleted) c.complete(const Res.error('stopped'));
          }
          await taskA1.settled;
          started.clear();
          gates.clear();

          final taskA1b = makeErroredTask(srcA, 'a1b');
          final taskA2b = makeErroredTask(srcA, 'a2b');
          final taskB1b = makeErroredTask(srcB, 'b1b');
          appdata.settings['maxConcurrentDownloads'] = 2;
          manager.downloadingTasks
            ..clear()
            ..addAll([taskA1b, taskA2b, taskB1b]);

          manager.retryAllErroredDownloads();
          await Future<void>.delayed(const Duration(milliseconds: 50));

          expect(taskA1b.isRunning, isTrue);
          expect(taskA2b.isRunning, isFalse);
          expect(taskB1b.isRunning, isTrue);
          expect(
            started,
            unorderedEquals([
              'issue90-retry-src-a:a1b',
              'issue90-retry-src-b:b1b',
            ]),
          );

          // Single-task retryAllFailures() preserves manual immediate start.
          taskA2b.retryAllFailures();
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(taskA2b.isRunning, isTrue);
          expect(taskA1b.isRunning, isFalse);

          manager.pauseAllDownloads();
          for (final t in [taskA1b, taskA2b, taskB1b]) {
            t.pause();
          }
          for (final c in gates.values) {
            if (!c.isCompleted) c.complete(const Res.error('stopped'));
          }
          for (final t in [taskA1b, taskA2b, taskB1b]) {
            await t.settled;
          }
          manager.downloadingTasks.clear();
        } finally {
          for (final c in gates.values) {
            if (!c.isCompleted) c.complete(const Res.error('cleanup'));
          }
          appdata.settings['maxConcurrentDownloads'] = prevMaxConcurrent;
          downloadRetryAttemptsForTest = prevRetryAttempts;
          downloadRetryDelayForTest = prevRetryDelay;
          manager.downloadingTasks.clear();
          await manager.saveCurrentDownloadingTasks();
          manager.close();
          await temp.delete(recursive: true);
        }
      },
    );

    test(
      'retryAllErroredDownloads cleans page error markers before resuming via scheduler',
      () async {
        final temp = await Directory.systemTemp.createTemp('issue90-markers-');
        App.dataPath = temp.path;
        App.cachePath = '${temp.path}/cache';
        Directory(App.cachePath).createSync(recursive: true);

        final manager = LocalManager();
        manager.close();
        await manager.init();

        final prevMaxConcurrent = appdata.settings['maxConcurrentDownloads'];
        final prevRetryAttempts = downloadRetryAttemptsForTest;
        final prevRetryDelay = downloadRetryDelayForTest;
        appdata.settings['maxConcurrentDownloads'] = 1;
        downloadRetryAttemptsForTest = 1;
        downloadRetryDelayForTest = (_) => Duration.zero;

        final gates = <String, Completer<Res<ComicDetails>>>{};
        final src = _TestSource(
          'issue90-marker-src',
          loadComicInfo: (id) =>
              (gates[id] ??= Completer<Res<ComicDetails>>()).future,
        );
        ComicSourceManager().add(src);

        final comicDir1 = Directory('${manager.path}/marker_c1')
          ..createSync(recursive: true);
        final comicDir2 = Directory('${manager.path}/marker_c2')
          ..createSync(recursive: true);
        final errMarker1 = File('${comicDir1.path}/.0.error.txt')
          ..writeAsStringSync('failed');
        final placeholder1 = File('${comicDir1.path}/0.png')
          ..writeAsBytesSync([1]);
        final errMarker2 = File('${comicDir2.path}/.0.error.txt')
          ..writeAsStringSync('failed');
        final placeholder2 = File('${comicDir2.path}/0.png')
          ..writeAsBytesSync([1]);

        final task1 = ImagesDownloadTask.fromJson({
          'type': 'ImagesDownloadTask',
          'source': src.key,
          'comicId': 'm1',
          'comicTitle': 'Marker 1',
          'path': comicDir1.path,
          'isError': true,
          'failures': [
            {
              'kind': 'page',
              'chapterId': '',
              'pageIndex': 0,
              'message': 'boom',
            },
          ],
        })!;
        final task2 = ImagesDownloadTask.fromJson({
          'type': 'ImagesDownloadTask',
          'source': src.key,
          'comicId': 'm2',
          'comicTitle': 'Marker 2',
          'path': comicDir2.path,
          'isError': true,
          'failures': [
            {
              'kind': 'page',
              'chapterId': '',
              'pageIndex': 0,
              'message': 'boom',
            },
          ],
        })!;

        try {
          manager.downloadingTasks
            ..clear()
            ..addAll([task1, task2]);
          manager.isDownloadQueuePaused = false;

          var scheduleNotifications = 0;
          void countSchedule() => scheduleNotifications++;
          manager.addListener(countSchedule);
          try {
            await manager.retryAllErroredDownloads();
          } finally {
            manager.removeListener(countSchedule);
          }

          expect(errMarker1.existsSync(), isFalse);
          expect(placeholder1.existsSync(), isFalse);
          expect(errMarker2.existsSync(), isFalse);
          expect(placeholder2.existsSync(), isFalse);
          // scheduleDownloads() must fire strictly once after all parallel
          // marker cleanups finish (not once per task).
          expect(scheduleNotifications, 1);
          // Same-source + maxConcurrent=1: never both running concurrently.
          expect(task1.isRunning && task2.isRunning, isFalse);

          manager.pauseAllDownloads();
          for (final t in [task1, task2]) {
            t.pause();
          }
          for (final c in gates.values) {
            if (!c.isCompleted) c.complete(const Res.error('stopped'));
          }
          for (final t in [task1, task2]) {
            await t.settled;
          }
        } finally {
          for (final c in gates.values) {
            if (!c.isCompleted) c.complete(const Res.error('cleanup'));
          }
          appdata.settings['maxConcurrentDownloads'] = prevMaxConcurrent;
          downloadRetryAttemptsForTest = prevRetryAttempts;
          downloadRetryDelayForTest = prevRetryDelay;
          manager.downloadingTasks.clear();
          await manager.saveCurrentDownloadingTasks();
          manager.close();
          await temp.delete(recursive: true);
        }
      },
    );
  });

  group('Issue #90 Item 5: switchToExistingLibrary reconciles stale local.db', () {
    test(
      'clears stale old-library rows, prevents dir-name collisions, preserves old disk files and external comics',
      () async {
        final root = await Directory.systemTemp.createTemp('issue90-switch-');
        final oldDir = await Directory('${root.path}/old_lib').create();
        final newDir = await Directory('${root.path}/new_lib').create();
        final extDir = await Directory('${root.path}/external/ext_comic')
            .create(recursive: true);

        // Old library disk files (must NEVER be deleted by switchToExistingLibrary).
        final oldOnlyCover = File('${oldDir.path}/old_only/cover.jpg')
          ..createSync(recursive: true)
          ..writeAsBytesSync([1, 2, 3]);
        File('${oldDir.path}/shared_dir/cover.jpg')
          ..createSync(recursive: true)
          ..writeAsBytesSync([4, 5, 6]);

        // External comic outside LocalManager.path.
        File('${extDir.path}/cover.jpg').writeAsBytesSync([7, 8, 9]);

        // New library disk files, including a directory with the SAME name
        // ("shared_dir") as a comic in the old library!
        File('${newDir.path}/shared_dir/cover.jpg')
          ..createSync(recursive: true)
          ..writeAsBytesSync([10, 11, 12]);
        File('${newDir.path}/shared_dir/01.jpg')
          ..createSync(recursive: true)
          ..writeAsBytesSync([10, 11, 12]);
        File('${newDir.path}/shared_dir/metadata.json').writeAsStringSync(
          jsonEncode({'title': 'New Shared Comic'}),
        );
        File('${newDir.path}/new_only/01.jpg')
          ..createSync(recursive: true)
          ..writeAsBytesSync([13, 14, 15]);

        App.dataPath = root.path;
        File('${root.path}/local_path').writeAsStringSync(oldDir.path);
        final manager = LocalManager()..close();
        try {
          await manager.init();

          final oldSourceType = ComicType('old-source'.hashCode);
          await manager.add(
            LocalComic(
              id: 'old-1',
              title: 'Old Only Comic',
              subtitle: '',
              tags: const [],
              directory: 'old_only',
              chapters: null,
              cover: 'cover.jpg',
              comicType: oldSourceType,
              downloadedChapters: const [],
              createdAt: DateTime(2026, 1, 1),
            ),
          );
          await manager.add(
            LocalComic(
              id: 'old-shared',
              title: 'Old Shared Comic',
              subtitle: 'old-author',
              tags: const ['old'],
              directory: 'shared_dir',
              chapters: null,
              cover: 'cover.jpg',
              comicType: oldSourceType,
              downloadedChapters: const [],
              createdAt: DateTime(2026, 1, 2),
            ),
          );
          await manager.add(
            LocalComic(
              id: '99',
              title: 'External Comic',
              subtitle: '',
              tags: const [],
              directory: extDir.path,
              chapters: null,
              cover: 'cover.jpg',
              comicType: ComicType.local,
              downloadedChapters: const [],
              createdAt: DateTime(2026, 1, 3),
              managedByApp: false,
            ),
          );
          manager.library.createFolder('MyFolder');
          final folderId = manager.library.folders.single.id;
          manager.library.move([('old-1', oldSourceType.value)], folderId);

          final err = await manager.switchToExistingLibrary(newDir.path);
          expect(err, isNull);
          expect(manager.path, newDir.path);

          // Old disk files remain untouched.
          expect(oldOnlyCover.existsSync(), isTrue);

          final comics = manager.getComics(LocalSortType.timeDesc);
          // Stale ghost entry from old library is gone, along with placement.
          expect(manager.find('old-1', oldSourceType), isNull);
          expect(
            manager.library.placements.containsKey(
              ('old-1', oldSourceType.value),
            ),
            isFalse,
          );
          // No dir-name collision with old library's "shared_dir".
          expect(manager.find('old-shared', oldSourceType), isNull);
          final shared = comics.where((c) => c.directory == 'shared_dir');
          expect(shared, hasLength(1));
          expect(shared.single.title, 'New Shared Comic');
          expect(shared.single.comicType, ComicType.local);
          // New library's comic was discovered.
          expect(comics.any((c) => c.directory == 'new_only'), isTrue);
          // External absolute-path comic was preserved.
          expect(manager.find('99', ComicType.local), isNotNull);

          // Standard refresh still reports missing without auto-deleting.
          Directory('${newDir.path}/new_only').deleteSync(recursive: true);
          final r1 = await manager.refresh();
          expect(r1.missing, 1);
          expect(
            manager.getComics(LocalSortType.timeDesc).any(
              (c) => c.directory == 'new_only',
            ),
            isTrue,
          );
        } finally {
          manager.close();
          await root.delete(recursive: true);
        }
      },
    );

    test(
      'leaves old path and local.db intact when target library scan fails',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'issue90-switch-fail-',
        );
        final oldDir = await Directory('${root.path}/old_lib').create();
        final badDir = await Directory('${root.path}/bad_lib').create();
        File('${oldDir.path}/keep_me/01.jpg')
          ..createSync(recursive: true)
          ..writeAsBytesSync([1, 2, 3]);

        App.dataPath = root.path;
        File('${root.path}/local_path').writeAsStringSync(oldDir.path);
        final manager = LocalManager()..close();
        try {
          await manager.init();
          final oldSourceType = ComicType('old-fail-src'.hashCode);
          await manager.add(
            LocalComic(
              id: 'keep-1',
              title: 'Keep Me',
              subtitle: '',
              tags: const [],
              directory: 'keep_me',
              chapters: null,
              cover: '01.jpg',
              comicType: oldSourceType,
              downloadedChapters: const [],
              createdAt: DateTime(2026, 1, 1),
            ),
          );
          manager.library.createFolder('Saved');
          final folderId = manager.library.folders.single.id;
          manager.library.move([('keep-1', oldSourceType.value)], folderId);

          final err = await IOOverrides.runWithIOOverrides(
            () => manager.switchToExistingLibrary(badDir.path),
            _FailingListOverrides(badDir.path),
          );
          expect(err, isNotNull);
          expect(manager.path, oldDir.path);
          expect(
            File('${root.path}/local_path').readAsStringSync().trim(),
            oldDir.path,
          );
          expect(manager.find('keep-1', oldSourceType), isNotNull);
          expect(
            manager.library.placements.containsKey(
              ('keep-1', oldSourceType.value),
            ),
            isTrue,
          );
        } finally {
          manager.close();
          await root.delete(recursive: true);
        }
      },
    );

    test(
      'leaves old path and local.db intact when target directory disappears before scan (scanned.canceled)',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'issue90-switch-vanish-',
        );
        final oldDir = await Directory('${root.path}/old_lib').create();
        final vanishDir = await Directory('${root.path}/vanish_lib').create();
        File('${oldDir.path}/keep_me/01.jpg')
          ..createSync(recursive: true)
          ..writeAsBytesSync([1, 2, 3]);

        App.dataPath = root.path;
        File('${root.path}/local_path').writeAsStringSync(oldDir.path);
        final manager = LocalManager()..close();
        try {
          await manager.init();
          final oldSourceType = ComicType('old-vanish-src'.hashCode);
          await manager.add(
            LocalComic(
              id: 'keep-2',
              title: 'Keep On Vanish',
              subtitle: '',
              tags: const [],
              directory: 'keep_me',
              chapters: null,
              cover: '01.jpg',
              comicType: oldSourceType,
              downloadedChapters: const [],
              createdAt: DateTime(2026, 1, 1),
            ),
          );
          manager.library.createFolder('SavedVanish');
          final folderId = manager.library.folders.single.id;
          manager.library.move([('keep-2', oldSourceType.value)], folderId);

          final overrides = _DisappearingDirOverrides(vanishDir.path);
          final err = await IOOverrides.runWithIOOverrides(
            () => manager.switchToExistingLibrary(vanishDir.path),
            overrides,
          );
          expect(err, 'Directory does not exist');
          expect(overrides.existsCalls, greaterThanOrEqualTo(2));
          expect(manager.path, oldDir.path);
          expect(
            File('${root.path}/local_path').readAsStringSync().trim(),
            oldDir.path,
          );
          expect(manager.find('keep-2', oldSourceType), isNotNull);
          expect(
            manager.library.placements.containsKey(
              ('keep-2', oldSourceType.value),
            ),
            isTrue,
          );
        } finally {
          manager.close();
          await root.delete(recursive: true);
        }
      },
    );
  });

  group('Issue #90 Item 4: Localization & comments error fallback', () {
    test('assets/translation.json defines required zh_CN and zh_TW keys', () {
      final raw = File('assets/translation.json').readAsStringSync();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      const requiredKeys = [
        'No Image',
        'Unknown',
        'Unknown Error',
        'Error',
        'Finish or cancel unfinished downloads first.',
        'Failed to open folder',
      ];
      for (final locale in ['zh_CN', 'zh_TW']) {
        final map = decoded[locale] as Map<String, dynamic>;
        for (final key in requiredKeys) {
          expect(
            map[key],
            isA<String>().having((s) => s.trim(), 'non-empty', isNotEmpty),
            reason: 'Missing "$key" in $locale',
          );
        }
      }
    });

    testWidgets(
      'CommentsPage and ChapterCommentsPage localize Unknown Error on loadMore failure',
      (tester) async {
        final prevLanguage = appdata.settings['language'];
        appdata.settings['language'] = 'zh-CN';
        addTearDown(() => appdata.settings['language'] = prevLanguage);

        final source = _TestSource(
          'issue90-comments-src',
          commentsLoader: (id, subId, page, replyTo) async {
            if (page == 1) {
              return Res(
                [Comment.fromJson({'userName': 'u1', 'content': 'first'})],
                subData: 2,
              );
            }
            return const _NullMessageErrorRes<List<Comment>>();
          },
          chapterCommentsLoader: (id, epId, page, replyTo) async {
            if (page == 1) {
              return Res(
                [
                  Comment.fromJson({
                    'userName': 'u2',
                    'content': 'chapter first',
                  }),
                ],
                subData: 2,
              );
            }
            return const _NullMessageErrorRes<List<Comment>>();
          },
        );
        final details = ComicDetails.fromJson({
          'sourceKey': source.key,
          'comicId': 'c1',
          'title': 'Comments Comic',
          'cover': '',
          'tags': <String, dynamic>{},
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            builder: (context, child) => OverlayWidget(child!),
            home: CommentsPage(data: details, source: source),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('未知错误'), findsOneWidget);
        await tester.pump(const Duration(seconds: 4));

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            builder: (context, child) => OverlayWidget(child!),
            home: ChapterCommentsPage(
              comicId: 'c1',
              epId: 'ep1',
              source: source,
              comicTitle: 'Comments Comic',
              chapterTitle: 'Ep 1',
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('未知错误'), findsOneWidget);
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  });

  group('Issue #90 Item 1: Reader gesture null guard', () {
    testWidgets(
      'tapping reader while still loading (_imageViewController == null) does not throw',
      (tester) async {
        final temp = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue90-gesture-'),
        ))!;
        final previousSync = DataSync.instance;
        DataSync.instance = _BatchRecordingDataSync();
        App.dataPath = temp.path;
        App.cachePath = '${temp.path}/cache';
        Directory(App.cachePath).createSync(recursive: true);

        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => temp.path,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          (call) async => call.method == 'isMaximized' ? false : null,
        );

        final loadPagesGate = Completer<Res<List<String>>>();
        final source = _TestSource(
          'issue90-gesture-src',
          loadComicPages: (id, ep) => loadPagesGate.future,
        );
        ComicSourceManager().add(source);
        await tester.runAsync(() async {
          LocalManager().close();
          LocalFavoritesManager().close();
          HistoryManager().close();
          await LocalManager().init();
          await LocalFavoritesManager().init();
          await HistoryManager().init();
        });

        final prevDoubleTap = appdata.settings['enableDoubleTapToZoom'];
        appdata.settings['enableDoubleTapToZoom'] = false;

        addTearDown(() async {
          if (!loadPagesGate.isCompleted) {
            loadPagesGate.complete(const Res.error('disposed'));
          }
          appdata.settings['enableDoubleTapToZoom'] = prevDoubleTap;
          DataSync.instance = previousSync;
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('window_manager'),
            null,
          );
          LocalManager().close();
          LocalFavoritesManager().close();
          HistoryManager().close();
          await tester.runAsync(() => temp.delete(recursive: true));
        });

        final type = ComicType.fromKey(source.key);
        final chapters = ComicChapters({'ep1': 'Chapter 1'});
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            builder: (context, child) => Material(child: WindowFrame(child!)),
            home: Reader(
              type: type,
              cid: 'c-loading',
              name: 'Loading Comic',
              chapters: chapters,
              initialChapter: 1,
              history: History.fromModel(
                model: ComicDetails.fromJson({
                  'sourceKey': source.key,
                  'comicId': 'c-loading',
                  'title': 'Loading Comic',
                  'cover': '',
                  'tags': <String, dynamic>{},
                }),
                ep: 1,
                page: 1,
              ),
              author: '',
              tags: const [],
            ),
          ),
        );
        await tester.pump();

        final dynamic readerState = tester.state(find.byType(Reader));
        expect(readerState.isLoading, isTrue);

        // Tap center of viewport while reader is still loading.
        await tester.tapAt(const Offset(400, 300));
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);

        // Tap again to close toolbar without throwing.
        await tester.tapAt(const Offset(400, 300));
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(milliseconds: 300));
      },
    );
  });

  group('Issue #90 Item 6: openFavPanel does not hold WebDAV batch across sidebar', () {
    testWidgets(
      'releases DataSync batch before showSideBar finishes while favorite sidebar stays open',
      (tester) async {
        final temp = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue90-fav-batch-'),
        ))!;
        final previousSync = DataSync.instance;
        final syncProbe = _BatchRecordingDataSync();
        DataSync.instance = syncProbe;

        App.dataPath = temp.path;
        App.cachePath = '${temp.path}/cache';
        Directory(App.cachePath).createSync(recursive: true);
        final coverFile = File('${temp.path}/cover.png')
          ..writeAsBytesSync(
            base64Decode(
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLttAAAAABJRU5ErkJggg==',
            ),
          );

        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => temp.path,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          (call) async => call.method == 'isMaximized' ? false : null,
        );

        final prevFavAction = appdata.settings['favoriteButtonAction'];
        appdata.settings['favoriteButtonAction'] = 'openPanelWithDefault';

        final source = _TestSource(
          'issue90-fav-batch-src',
          loadComicInfo: (id) async => Res(
            ComicDetails.fromJson({
              'sourceKey': 'issue90-fav-batch-src',
              'comicId': id,
              'title': 'Batch Comic',
              'cover': 'file://${coverFile.path}',
              'tags': <String, dynamic>{},
            }),
          ),
        );
        ComicSourceManager().add(source);

        await tester.runAsync(() async {
          LocalManager().close();
          LocalFavoritesManager().close();
          HistoryManager().close();
          await LocalManager().init();
          await LocalFavoritesManager().init();
          await HistoryManager().init();
          LocalFavoritesManager().ensureDefaultFolders(save: false);
        });

        addTearDown(() async {
          appdata.settings['favoriteButtonAction'] = prevFavAction;
          DataSync.instance = previousSync;
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('window_manager'),
            null,
          );
          LocalManager().close();
          LocalFavoritesManager().close();
          HistoryManager().close();
          await tester.runAsync(() => temp.delete(recursive: true));
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            builder: (context, child) => WindowFrame(child!),
            home: ComicPage(
              key: UniqueKey(),
              id: 'fav-batch-1',
              sourceKey: source.key,
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        final favBtn = find.text('Favorite'.tl);
        expect(favBtn, findsOneWidget);

        await tester.tap(favBtn);
        await tester.pumpAndSettle();

        // Sidebar is still open, comic was added to default folder, AND the
        // DataSync batch lock has ALREADY completed (activeBatches == 0).
        expect(find.byType(CheckboxListTile), findsWidgets);
        expect(
          LocalFavoritesManager().isExist(
            'fav-batch-1',
            ComicType.fromKey(source.key),
          ),
          isTrue,
        );
        expect(syncProbe.completedBatches, 1);
        expect(syncProbe.activeBatches, 0);

        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  });

  group('Issue #90 Item 7: Debug staging cleanup protects unfinished tasks', () {
    testWidgets(
      'refuses to delete saf_download_staging when paused/errored/queued tasks exist, deletes when queue is empty',
      (tester) async {
        final temp = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue90-staging-debug-'),
        ))!;
        App.dataPath = temp.path;
        App.cachePath = '${temp.path}/cache';
        Directory(App.cachePath).createSync(recursive: true);

        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => temp.path,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          (call) async => call.method == 'isMaximized' ? false : null,
        );

        final source = _TestSource('issue90-staging-src');
        ComicSourceManager().add(source);

        final manager = LocalManager();
        await tester.runAsync(() async {
          manager.close();
          await manager.init();
        });

        final stagingDir = Directory(
          '${App.cachePath}/saf_download_staging/task_1/active',
        )..createSync(recursive: true);
        final stagedFile = File('${stagingDir.path}/0.jpg')
          ..writeAsBytesSync([1, 2, 3, 4]);

        addTearDown(() async {
          manager.downloadingTasks.clear();
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('window_manager'),
            null,
          );
          manager.close();
          await tester.runAsync(() => temp.delete(recursive: true));
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            builder: (context, child) => OverlayWidget(child!),
            home: const Scaffold(body: DebugPage()),
          ),
        );
        await tester.pump();

        final cleanBtn = find.text('Clean staging cache'.tl);
        await tester.scrollUntilVisible(
          cleanBtn,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(cleanBtn);
        await tester.pump();

        // 1) Paused (not running) task must protect staging files.
        final pausedTask = ImagesDownloadTask.fromJson({
          'type': 'ImagesDownloadTask',
          'source': source.key,
          'comicId': 'p1',
          'comicTitle': 'Paused Task',
          'manualPaused': true,
        })!;
        expect(pausedTask.isRunning, isFalse);
        manager.downloadingTasks
          ..clear()
          ..add(pausedTask);

        await tester.tap(cleanBtn);
        await tester.pump(const Duration(milliseconds: 100));
        expect(stagedFile.existsSync(), isTrue);
        expect(
          find.text('Finish or cancel unfinished downloads first.'.tl),
          findsOneWidget,
        );
        await tester.pump(const Duration(seconds: 4));

        // 2) Errored (not running) task must also protect staging files.
        final erroredTask = ImagesDownloadTask.fromJson({
          'type': 'ImagesDownloadTask',
          'source': source.key,
          'comicId': 'e1',
          'comicTitle': 'Errored Task',
          'isError': true,
        })!;
        expect(erroredTask.isRunning, isFalse);
        manager.downloadingTasks
          ..clear()
          ..add(erroredTask);

        await tester.tap(cleanBtn);
        await tester.pump(const Duration(milliseconds: 100));
        expect(stagedFile.existsSync(), isTrue);
        await tester.pump(const Duration(seconds: 4));

        // 3) Once queue is empty, staging cache is deleted cleanly.
        manager.downloadingTasks.clear();
        await tester.tap(cleanBtn);
        for (var i = 0; i < 3; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
        }
        expect(
          Directory('${App.cachePath}/saf_download_staging').existsSync(),
          isFalse,
        );
        expect(find.text('Staging cache cleared.'.tl), findsOneWidget);
        expect(find.text('0 files / 0 B'), findsOneWidget);
        await tester.pump(const Duration(seconds: 4));

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      'awaits comic source initialization before cleaning staging and aborts on init error',
      (tester) async {
        final temp = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue90-staging-cold-'),
        ))!;
        App.dataPath = temp.path;
        App.cachePath = '${temp.path}/cache';
        Directory(App.cachePath).createSync(recursive: true);

        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => temp.path,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          (call) async => call.method == 'isMaximized' ? false : null,
        );

        final source = _TestSource('issue90-staging-cold-src');
        ComicSourceManager().add(source);

        final manager = LocalManager();
        await tester.runAsync(() async {
          manager.close();
          await manager.init();
        });

        final stagingDir = Directory(
          '${App.cachePath}/saf_download_staging/cold_task/active',
        )..createSync(recursive: true);
        final stagedFile = File('${stagingDir.path}/0.jpg')
          ..writeAsBytesSync([9, 8, 7]);

        addTearDown(() async {
          resetComicSourcesInitializationForTesting();
          manager.downloadingTasks.clear();
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('window_manager'),
            null,
          );
          manager.close();
          await tester.runAsync(() => temp.delete(recursive: true));
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            builder: (context, child) => OverlayWidget(child!),
            home: const Scaffold(body: DebugPage()),
          ),
        );
        await tester.pump();

        final cleanBtn = find.text('Clean staging cache'.tl);
        await tester.scrollUntilVisible(
          cleanBtn,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(cleanBtn);
        await tester.pump();

        // 1) Cold-start initialization fails -> must abort safely and keep staging.
        manager.downloadingTasks.clear();
        resetComicSourcesInitializationForTesting(
          startPending: true,
          initializer: () async {
            ComicSourceManager().markInitializationFailed();
            throw StateError('init boom');
          },
        );
        await tester.tap(cleanBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(stagedFile.existsSync(), isTrue);
        expect(
          find.text("${'Initialize comic sources'.tl}: ${'Failed'.tl}"),
          findsOneWidget,
        );
        await tester.pump(const Duration(seconds: 4));

        // 2) Cold-start initialization succeeds and restores a paused task ->
        // must await init, detect the restored task, and keep staging.
        manager.downloadingTasks.clear();
        final initGate = Completer<void>();
        resetComicSourcesInitializationForTesting(
          startPending: true,
          initializer: () async {
            await initGate.future;
            manager.downloadingTasks.add(
              ImagesDownloadTask.fromJson({
                'type': 'ImagesDownloadTask',
                'source': source.key,
                'comicId': 'cold-1',
                'comicTitle': 'Cold Paused Task',
                'manualPaused': true,
              })!,
            );
            ComicSourceManager().markInitialized();
          },
        );

        await tester.tap(cleanBtn);
        await tester.pump();
        // Still waiting on initialization -> staging untouched.
        expect(stagedFile.existsSync(), isTrue);

        initGate.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(stagedFile.existsSync(), isTrue);
        expect(
          find.text('Finish or cancel unfinished downloads first.'.tl),
          findsOneWidget,
        );
        await tester.pump(const Duration(seconds: 4));

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  });
}
