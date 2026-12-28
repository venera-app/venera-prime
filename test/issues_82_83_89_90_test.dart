import 'dart:async';
import 'dart:convert';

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
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/random_comic_picker.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/network/download.dart';
import 'package:venera/pages/local_comics_page.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/translations.dart';

class _TestComicSource implements ComicSource {
  _TestComicSource(
    this.key, {
    LoadComicFunc? loadComicInfo,
    LoadComicPagesFunc? loadComicPages,
  }) : _loadComicInfo = loadComicInfo,
       _loadComicPages = loadComicPages;

  @override
  final String key;

  final LoadComicFunc? _loadComicInfo;
  final LoadComicPagesFunc? _loadComicPages;

  @override
  LoadComicFunc? get loadComicInfo => _loadComicInfo;

  @override
  LoadComicPagesFunc? get loadComicPages => _loadComicPages;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Maps `android://saf-root/...` paths onto a real temp directory so SAF
/// staging flush & cancel cleanup can be exercised deterministically in tests.
final class _VirtualSafIOOverrides extends IOOverrides {
  _VirtualSafIOOverrides(this.safPrefix, this.backingRoot);

  final String safPrefix;
  final String backingRoot;

  String _map(String path) {
    if (path == safPrefix) return backingRoot;
    if (path.startsWith('$safPrefix/')) {
      return '$backingRoot/${path.substring(safPrefix.length + 1)}';
    }
    return path;
  }

  @override
  Directory createDirectory(String path) {
    final mapped = _map(path);
    if (mapped == path) return super.createDirectory(path);
    return _VirtualSafDirectory(path, super.createDirectory(mapped), this);
  }

  @override
  File createFile(String path) {
    final mapped = _map(path);
    if (mapped == path) return super.createFile(path);
    return _VirtualSafFile(path, super.createFile(mapped));
  }
}

class _VirtualSafDirectory implements Directory {
  _VirtualSafDirectory(this.path, this._actual, this._overrides);

  @override
  final String path;
  final Directory _actual;
  final _VirtualSafIOOverrides _overrides;

  @override
  Future<bool> exists() => _actual.exists();

  @override
  bool existsSync() => _actual.existsSync();

  @override
  Future<Directory> create({bool recursive = false}) async {
    await _actual.create(recursive: recursive);
    return this;
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _actual.delete(recursive: recursive);

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => _actual.list(recursive: recursive, followLinks: followLinks).map((e) {
    final relative = e.path.substring(_actual.path.length);
    final virtualPath = '$path$relative';
    if (e is Directory) {
      return _VirtualSafDirectory(virtualPath, e, _overrides);
    }
    if (e is File) {
      return _VirtualSafFile(virtualPath, e);
    }
    return e;
  });

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _VirtualSafFile implements File {
  _VirtualSafFile(this.path, this._actual);

  @override
  final String path;
  final File _actual;

  @override
  Future<bool> exists() => _actual.exists();

  @override
  bool existsSync() => _actual.existsSync();

  @override
  void createSync({bool recursive = false, bool exclusive = false}) =>
      _actual.createSync(recursive: recursive, exclusive: exclusive);

  @override
  void deleteSync({bool recursive = false}) =>
      _actual.deleteSync(recursive: recursive);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _actual.delete(recursive: recursive);

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) async {
    await _actual.writeAsBytes(bytes, mode: mode, flush: flush);
    return this;
  }

  @override
  Future<Uint8List> readAsBytes() => _actual.readAsBytes();

  @override
  Future<int> length() => _actual.length();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(AppTranslation.init);

  group('Issue #90: SAF staging cancel cleanup', () {
    test(
      'records staged files for existing comics and cleans them on cancel without removing pre-existing pages',
      () async {
        final temp = await Directory.systemTemp.createTemp('issue90-saf-');
        final safBacking = Directory('${temp.path}/saf_backing')..createSync();
        const safRoot = 'android://saf-root';
        const comicSafRoot = '$safRoot/comic_existing';
        final existingCh1 = Directory('${safBacking.path}/comic_existing/ch1')
          ..createSync(recursive: true);
        File('${existingCh1.path}/0.jpg').writeAsBytesSync([1, 2, 3, 4]);

        App.dataPath = temp.path;
        App.cachePath = '${temp.path}/cache';
        Directory(App.cachePath).createSync(recursive: true);
        File('${temp.path}/local_path').writeAsStringSync(safRoot);

        final manager = LocalManager();
        manager.close();

        final source = _TestComicSource('issue90-saf-source');
        ComicSourceManager().add(source);

        // Mock flutter_saf/metadata channel to inspect backing dir & copy files.
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('flutter_saf/metadata'),
              (call) async {
                if (call.method == 'fileSizes') {
                  final virtualDir = call.arguments as String;
                  final mapped = virtualDir.replaceFirst(
                    safRoot,
                    safBacking.path,
                  );
                  final dir = Directory(mapped);
                  final result = <String, int>{};
                  if (dir.existsSync()) {
                    for (final entity in dir.listSync()) {
                      if (entity is File) {
                        result[entity.name] = entity.lengthSync();
                      }
                    }
                  }
                  return result;
                }
                if (call.method == 'startCopyToSaf') {
                  final args = call.arguments as Map;
                  final src = Directory(args['src'] as String);
                  final dst = Directory(
                    (args['dst'] as String).replaceFirst(
                      safRoot,
                      safBacking.path,
                    ),
                  );
                  for (final entity in src.listSync(recursive: true)) {
                    if (entity is File) {
                      final rel = entity.path.substring(src.path.length + 1);
                      final target = File('${dst.path}/$rel');
                      target.parent.createSync(recursive: true);
                      target.writeAsBytesSync(entity.readAsBytesSync());
                    }
                  }
                  return 'op-saf-1';
                }
                if (call.method == 'copyStatus') {
                  return <String, dynamic>{
                    'scanning': false,
                    'totalFiles': 3,
                    'totalBytes': 12,
                    'completedFiles': 3,
                    'completedBytes': 12,
                    'done': true,
                    'cancelled': false,
                    'error': null,
                  };
                }
                return null;
              },
            );

        forceSafPathForTest = true;
        addTearDown(() async {
          forceSafPathForTest = false;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel('flutter_saf/metadata'),
                null,
              );
          manager.close();
          await temp.delete(recursive: true);
        });

        // Prepare staging batch: duplicate 0.jpg in ch1, new 1.jpg in ch1, new ch2/0.jpg.
        final batchDir = Directory('${temp.path}/staging_batch')..createSync();
        final ch1Dir = Directory('${batchDir.path}/ch1')..createSync();
        File('${ch1Dir.path}/0.jpg').writeAsBytesSync([9, 9, 9]);
        File('${ch1Dir.path}/1.jpg').writeAsBytesSync([5, 6, 7]);
        final ch2Dir = Directory('${batchDir.path}/ch2')..createSync();
        File('${ch2Dir.path}/0.jpg').writeAsBytesSync([8, 8, 8]);

        await IOOverrides.runWithIOOverrides(() async {
          await manager.init();
          final task = ImagesDownloadTask.fromJson({
            'type': 'ImagesDownloadTask',
            'source': source.key,
            'comicId': 'c90',
            'comic': {
              'sourceKey': source.key,
              'comicId': 'c90',
              'title': 'Existing Comic',
              'cover': '',
              'tags': <String, dynamic>{},
              'chapters': {'ch1': 'Ch 1', 'ch2': 'Ch 2'},
            },
            'chapters': ['ch1', 'ch2'],
            'path': comicSafRoot,
            'createdDirectory': false,
            'cover': 'file://$comicSafRoot/cover.jpg',
          })!;
          manager.downloadingTasks.add(task);

          await task.flushBatchDirToSafForTest(batchDir.path);

          final created = List<String>.from(task.toJson()['createdFiles']);
          final createdDirs = List<String>.from(
            task.toJson()['createdDirectories'],
          );
          expect(createdDirs, contains('$comicSafRoot/ch2'));
          expect(createdDirs, isNot(contains('$comicSafRoot/ch1')));
          expect(created, contains('$comicSafRoot/ch1/1.jpg'));
          expect(created, isNot(contains('$comicSafRoot/ch2/0.jpg')));
          expect(created, isNot(contains('$comicSafRoot/ch1/0.jpg')));

          expect(
            File('${safBacking.path}/comic_existing/ch1/1.jpg').existsSync(),
            isTrue,
          );
          expect(
            File('${safBacking.path}/comic_existing/ch2/0.jpg').existsSync(),
            isTrue,
          );

          final removed = Completer<void>();
          void listener() {
            if (!manager.downloadingTasks.contains(task) &&
                !removed.isCompleted) {
              removed.complete();
            }
          }

          manager.addListener(listener);
          try {
            task.cancel();
            await removed.future.timeout(const Duration(seconds: 5));
          } finally {
            manager.removeListener(listener);
          }
          await manager.saveCurrentDownloadingTasks();
        }, _VirtualSafIOOverrides(safRoot, safBacking.path));

        // Pre-existing page remains; newly flushed pages and empty ch2 dir are cleaned.
        expect(File('${existingCh1.path}/0.jpg').existsSync(), isTrue);
        expect(File('${existingCh1.path}/1.jpg').existsSync(), isFalse);
        expect(
          Directory('${safBacking.path}/comic_existing/ch2').existsSync(),
          isFalse,
        );
      },
    );
  });

  group('Issue #90: comicInfo / cover / finalize failure recording', () {
    setUp(() {
      downloadRetryAttemptsForTest = 1;
      downloadRetryDelayForTest = (_) => Duration.zero;
    });

    tearDown(() {
      downloadRetryAttemptsForTest = 6;
      downloadRetryDelayForTest = null;
    });

    test('records comicInfo failure and clears it after retry succeeds', () async {
      final temp = await Directory.systemTemp.createTemp('issue90-info-');
      App.dataPath = temp.path;
      App.cachePath = '${temp.path}/cache';
      Directory('${temp.path}/cache/cache').createSync(recursive: true);
      final manager = LocalManager();
      manager.close();
      await manager.init();

      var shouldFail = true;
      final source = _TestComicSource(
        'issue90-info-src',
        loadComicInfo: (id) async {
          if (shouldFail) {
            return const Res.error('comic info unavailable');
          }
          return Res(
            ComicDetails.fromJson({
              'sourceKey': 'issue90-info-src',
              'comicId': id,
              'title': 'Loaded Comic',
              'cover': '',
              'tags': <String, dynamic>{},
            }),
          );
        },
        loadComicPages: (id, ep) async => const Res.error('stop after info'),
      );
      ComicSourceManager().add(source);

      try {
        final task = ImagesDownloadTask(
          source: source,
          comicId: 'c-info',
          comicTitle: 'Pending',
        );
        task.resume();
        await task.settled;

        expect(task.isError, isTrue);
        expect(task.failures, hasLength(1));
        expect(task.failures.single.kind, DownloadFailureKind.comicInfo);
        expect(task.failures.single.message, contains('comic info unavailable'));

        // Retry with comicInfo succeeding (cover fails next, comicInfo failure cleared).
        shouldFail = false;
        task.resume();
        await task.settled;

        expect(
          task.failures.where((f) => f.kind == DownloadFailureKind.comicInfo),
          isEmpty,
        );
        expect(
          task.failures.where((f) => f.kind == DownloadFailureKind.cover),
          hasLength(1),
        );
        await manager.saveCurrentDownloadingTasks();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      } finally {
        manager.close();
        await temp.delete(recursive: true);
      }
    });

    test('records finalize failure when completion verification fails', () async {
      final temp = await Directory.systemTemp.createTemp('issue90-fin-');
      final storage = Directory('${temp.path}/storage')..createSync();
      final comicDir = Directory('${storage.path}/comic')..createSync();
      App.dataPath = temp.path;
      App.cachePath = temp.path;
      File('${temp.path}/local_path').writeAsStringSync(storage.path);
      final manager = LocalManager();
      manager.close();
      await manager.init();

      final source = _TestComicSource(
        'issue90-fin-src',
        loadComicPages: (id, ep) async => const Res(<String>[]),
      );
      ComicSourceManager().add(source);

      try {
        final task = ImagesDownloadTask.fromJson({
          'type': 'ImagesDownloadTask',
          'source': source.key,
          'comicId': 'c-fin',
          'comic': {
            'sourceKey': source.key,
            'comicId': 'c-fin',
            'title': 'Empty Images',
            'cover': '',
            'tags': <String, dynamic>{},
          },
          'path': comicDir.path,
          'cover': 'file://${comicDir.path}/cover.jpg',
          'images': {'': <String>[]},
          'plannedChapterIds': [''],
          'totalCount': 0,
        })!;

        // Empty image list triggers _downloadCompletionError during finalize.
        task.resume();
        await task.settled;

        expect(task.isError, isTrue);
        expect(
          task.failures.any((f) => f.kind == DownloadFailureKind.finalize),
          isTrue,
        );
        await manager.saveCurrentDownloadingTasks();
      } finally {
        manager.close();
        await temp.delete(recursive: true);
      }
    });
  });

  group('Issue #90: optional auto-resume on startup & local delete', () {
    test(
      'autoResumeDownloadsOnStartup defaults false and controls restoreDownloadingTasks',
      () async {
        expect(Settings.defaultData()['autoResumeDownloadsOnStartup'], isFalse);

        final temp = await Directory.systemTemp.createTemp('issue90-auto-');
        App.dataPath = temp.path;
        App.cachePath = temp.path;
        final manager = LocalManager();
        manager.close();
        await manager.init();

        var loadCalled = false;
        final source = _TestComicSource(
          'issue90-auto-src',
          loadComicInfo: (id) async {
            loadCalled = true;
            return const Res.error('probe');
          },
        );
        ComicSourceManager().add(source);
        downloadRetryAttemptsForTest = 1;
        downloadRetryDelayForTest = (_) => Duration.zero;

        try {
          final taskFile = File('${temp.path}/downloading_tasks.json');
          taskFile.writeAsStringSync(
            jsonEncode([
              ImagesDownloadTask(
                source: source,
                comicId: 'c-auto',
                comicTitle: 'Auto Resume Test',
              ).toJson(),
            ]),
          );

          // Default OFF: restore keeps tasks queued without starting them.
          appdata.settings['autoResumeDownloadsOnStartup'] = false;
          manager.downloadingTasks.clear();
          manager.restoreDownloadingTasks();
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(manager.downloadingTasks, hasLength(1));
          expect(loadCalled, isFalse);

          // Turned ON: restore schedules unfinished non-blocked tasks.
          appdata.settings['autoResumeDownloadsOnStartup'] = true;
          manager.downloadingTasks.clear();
          manager.restoreDownloadingTasks();
          await manager.downloadingTasks.single.settled;
          expect(loadCalled, isTrue);
        } finally {
          appdata.settings['autoResumeDownloadsOnStartup'] = false;
          downloadRetryAttemptsForTest = 6;
          downloadRetryDelayForTest = null;
          manager.close();
          await temp.delete(recursive: true);
        }
      },
    );
  });

  group('Issue #89: saveFile filename sanitization', () {
    test('sanitizes path separators, illegal chars, and long CJK titles', () {
      const repro =
          'HACKING GHOST~除了身体之外毫无价值的学校~/骇灵：高潮夺舍_EP1_P1.webp';
      final sanitized = sanitizeSaveFileName(repro);
      expect(sanitized, isNot(contains('/')));
      expect(sanitized, isNot(contains('\\')));
      expect(sanitized, isNot(contains('~')));
      expect(sanitized, isNot(contains('：')));
      expect(sanitized, endsWith('.webp'));
      expect(utf8.encode(sanitized).length, lessThanOrEqualTo(200));

      final longTitle = '${'漫画标题测试' * 60}_EP1_P1.png';
      final truncated = sanitizeSaveFileName(longTitle);
      expect(truncated, endsWith('.png'));
      expect(utf8.encode(truncated).length, lessThanOrEqualTo(200));

      expect(sanitizeSaveFileName('///...///.jpg'), 'file.jpg');
      expect(sanitizeSaveFileName('a:b*c?d"e<f>g|h.jpeg'), 'a_b_c_d_e_f_g_h.jpeg');
    });
  });

  group('Issue #83: RandomComicFilter persistence', () {
    test('saves, restores, and falls back when folder no longer exists', () async {
      final temp = await Directory.systemTemp.createTemp('issue83-random-');
      App.dataPath = temp.path;
      appdata.implicitData.remove(RandomComicFilter.storageKey);

      try {
        const filter = RandomComicFilter(
          collection: RandomComicCollection.favorites,
          folder: 'Action',
          status: RandomComicStatus.inProgress,
        );
        filter.save();

        final restored = RandomComicFilter.load(const ['Action', 'Sci-Fi']);
        expect(restored.collection, RandomComicCollection.favorites);
        expect(restored.folder, 'Action');
        expect(restored.status, RandomComicStatus.inProgress);

        // Missing folder falls back cleanly to '' (All) without throwing.
        final fallback = RandomComicFilter.load(const ['Sci-Fi']);
        expect(fallback.collection, RandomComicCollection.favorites);
        expect(fallback.folder, '');
        expect(fallback.status, RandomComicStatus.inProgress);

        // Switching to non-favorites clears persisted folder.
        const localFilter = RandomComicFilter(
          collection: RandomComicCollection.local,
          folder: 'Action',
          status: RandomComicStatus.completed,
        );
        localFilter.save();
        final restoredLocal = RandomComicFilter.load(const ['Action', 'Sci-Fi']);
        expect(restoredLocal.collection, RandomComicCollection.local);
        expect(restoredLocal.folder, '');
        expect(restoredLocal.status, RandomComicStatus.completed);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      } finally {
        appdata.implicitData.remove(RandomComicFilter.storageKey);
        await temp.delete(recursive: true);
      }
    });
  });

  group('Issue #82: LocalComicsPage favorite status filter', () {
    testWidgets(
      'filters local comics by All / Favorited / Not favorited without mutating favorites',
      (tester) async {
        final temp = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue82-local-fav-'),
        ))!;
        final storage = Directory('${temp.path}/storage');
        final pngBytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLttAAAAABJRU5ErkJggg==',
        );
        await tester.runAsync(() async {
          storage.createSync(recursive: true);
          Directory('${temp.path}/cache').createSync(recursive: true);
          Directory('${storage.path}/fav_dir').createSync();
          Directory('${storage.path}/unfav_dir').createSync();
          File('${storage.path}/fav_dir/cover.png').writeAsBytesSync(pngBytes);
          File(
            '${storage.path}/unfav_dir/cover.png',
          ).writeAsBytesSync(pngBytes);
        });
        App.dataPath = temp.path;
        App.cachePath = '${temp.path}/cache';
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => temp.path,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          (call) async => call.method == 'isMaximized' ? false : null,
        );
        await tester.runAsync(
          () => File('${temp.path}/local_path').writeAsString(storage.path),
        );

        final local = LocalManager();
        final favorites = LocalFavoritesManager();
        await tester.runAsync(() async {
          local.close();
          favorites.close();
          await local.init();
          await favorites.init();
          if (!favorites.existsFolder('default')) {
            favorites.createFolder('default');
          }
          await local.add(
            LocalComic(
              id: 'fav-1',
              title: 'Favorited Comic',
              subtitle: '',
              tags: [],
              directory: 'fav_dir',
              chapters: null,
              cover: 'cover.png',
              comicType: ComicType.local,
              downloadedChapters: [],
              createdAt: DateTime(2026, 1, 1),
            ),
          );
          await local.add(
            LocalComic(
              id: 'unfav-1',
              title: 'Plain Comic',
              subtitle: '',
              tags: [],
              directory: 'unfav_dir',
              chapters: null,
              cover: 'cover.png',
              comicType: ComicType.local,
              downloadedChapters: [],
              createdAt: DateTime(2026, 1, 2),
            ),
          );
          favorites.addComic(
            'default',
            FavoriteItem(
              id: 'fav-1',
              name: 'Favorited Comic',
              coverPath: '',
              author: '',
              type: ComicType.local,
              tags: [],
            ),
          );
        });

        addTearDown(() async {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('window_manager'),
            null,
          );
          local.close();
          favorites.close();
          await tester.runAsync(() => temp.delete(recursive: true));
        });

        Future<void> pumpLocalComicsPage() async {
          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: App.rootNavigatorKey,
              builder: (context, child) => WindowFrame(child!),
              home: const LocalComicsPage(),
            ),
          );
          await tester.pumpAndSettle();
        }

        final toggleFinder = find.byKey(
          const ValueKey('local-fav-filter-toggle'),
        );

        void expectToggleArrow(IconData icon) {
          expect(
            find.descendant(of: toggleFinder, matching: find.byIcon(icon)),
            findsOneWidget,
          );
        }

        void expectCheckOn(String keyName, {bool expected = true}) {
          expect(
            find.descendant(
              of: find.byKey(ValueKey(keyName)),
              matching: find.byIcon(Icons.check),
            ),
            expected ? findsOneWidget : findsNothing,
          );
        }

        Future<void> openFavoriteFilterMenu() async {
          await tester.tap(find.byType(MenuButton).first);
          await tester.pumpAndSettle();
          final sortFoldersY = tester.getTopLeft(find.text('Sort folders')).dy;
          final favMenuFinder = find.byKey(
            const ValueKey('local-fav-filter-menu'),
          );
          expect(favMenuFinder, findsOneWidget);
          expect(tester.getTopLeft(favMenuFinder).dy, greaterThan(sortFoldersY));
          await tester.tap(favMenuFinder);
          await tester.pumpAndSettle();
        }

        await pumpLocalComicsPage();

        // Persistent favorite filter row is collapsed by default; arrow sits next to Uncategorized and points down.
        expect(toggleFinder, findsOneWidget);
        expectToggleArrow(Icons.keyboard_arrow_down);
        final uncategorizedRight = tester.getTopRight(find.text('Uncategorized')).dx;
        final toggleLeft = tester.getTopLeft(toggleFinder).dx;
        expect(toggleLeft - uncategorizedRight, lessThan(80));
        expect(find.byKey(const ValueKey('local-fav-chip-all')), findsNothing);
        expect(find.byKey(const ValueKey('local-fav-filter-all')), findsNothing);
        expect(
          find.byKey(const ValueKey('local-fav-filter-favorited')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('local-fav-filter-not-favorited')),
          findsNothing,
        );

        // Expand inline filter row via arrow: flips up, no heart icon, stays synced with menu.
        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();
        expectToggleArrow(Icons.keyboard_arrow_up);
        expect(find.byIcon(Icons.favorite_outline), findsNothing);
        expect(find.byKey(const ValueKey('local-fav-chip-all')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('local-fav-chip-favorited')));
        await tester.pumpAndSettle();
        expect(find.text('Favorited Comic'), findsOneWidget);
        expect(find.text('Plain Comic'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('local-fav-chip-all')));
        await tester.pumpAndSettle();
        expect(find.text('Favorited Comic'), findsOneWidget);
        expect(find.text('Plain Comic'), findsOneWidget);

        // Collapse again via arrow.
        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();
        expectToggleArrow(Icons.keyboard_arrow_down);
        expect(find.byKey(const ValueKey('local-fav-chip-all')), findsNothing);

        // Default: All shows both comics and is checked in submenu.
        expect(find.text('Favorited Comic'), findsOneWidget);
        expect(find.text('Plain Comic'), findsOneWidget);

        await openFavoriteFilterMenu();
        expectCheckOn('local-fav-filter-all');
        expectCheckOn('local-fav-filter-favorited', expected: false);

        // System back from submenu returns to parent menu.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Sort folders'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('local-fav-filter-menu')));
        await tester.pumpAndSettle();

        // Favorited: shows only Favorited Comic and moves checkmark.
        await tester.tap(
          find.byKey(const ValueKey('local-fav-filter-favorited')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Favorited Comic'), findsOneWidget);
        expect(find.text('Plain Comic'), findsNothing);

        await openFavoriteFilterMenu();
        expectCheckOn('local-fav-filter-favorited');

        // Not favorited: shows only Plain Comic.
        await tester.tap(
          find.byKey(const ValueKey('local-fav-filter-not-favorited')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Favorited Comic'), findsNothing);
        expect(find.text('Plain Comic'), findsOneWidget);

        // Favorite data remains untouched.
        expect(favorites.isExist('fav-1', ComicType.local), isTrue);
        expect(favorites.isExist('unfav-1', ComicType.local), isFalse);

        // Leaving and re-entering the page resets filter back to All and collapsed.
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await pumpLocalComicsPage();
        expect(find.text('Favorited Comic'), findsOneWidget);
        expect(find.text('Plain Comic'), findsOneWidget);
        expectToggleArrow(Icons.keyboard_arrow_down);
        expect(find.byKey(const ValueKey('local-fav-chip-all')), findsNothing);

        await openFavoriteFilterMenu();
        expectCheckOn('local-fav-filter-all');
        await tester.tap(find.byKey(const ValueKey('local-fav-filter-all')));
        await tester.pumpAndSettle();
        expect(find.text('Favorited Comic'), findsOneWidget);
        expect(find.text('Plain Comic'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  });
}
