import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/read_later.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/init.dart';
import 'package:venera/pages/favorites/favorites_page.dart';
import 'package:venera/utils/data_sync.dart';
import 'package:venera/utils/handle_text_share.dart';

import 'support/source_fixture.dart';
import 'support/test_translations.dart';

class _SpyDataSync extends Fake implements DataSync {
  int dataChangedCount = 0;
  int batchCount = 0;

  @override
  void onDataChanged() {
    dataChangedCount++;
  }

  @override
  Future<T> batchAutomaticUploads<T>(Future<T> Function() action) async {
    batchCount++;
    return action();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await ensureTestTranslations();
    resetComicSourcesInitializationForTesting();
  });

  tearDown(() {
    resetComicSourcesInitializationForTesting();
  });

  group('ComicSourceManager readiness & ensureComicSourcesInitialized', () {
    test(
      'readiness state transitions notify listeners without triggering DataSync',
      () {
        final previousSync = DataSync.instance;
        final spy = _SpyDataSync();
        DataSync.instance = spy;
        final manager = ComicSourceManager();
        var notifications = 0;
        void listener() => notifications++;
        manager.addListener(listener);
        addTearDown(() {
          manager.removeListener(listener);
          DataSync.instance = previousSync;
        });

        // Standalone tests start ready by default.
        expect(manager.isReady, isTrue);
        expect(manager.isInitializing, isFalse);
        expect(manager.hasInitializationError, isFalse);

        manager.markInitializing();
        expect(manager.isReady, isFalse);
        expect(manager.isInitializing, isTrue);
        expect(manager.hasInitializationError, isFalse);
        expect(notifications, 1);

        // Repeated markInitializing does not spam listeners.
        manager.markInitializing();
        expect(notifications, 1);

        manager.markInitializationFailed();
        expect(manager.isReady, isFalse);
        expect(manager.isInitializing, isFalse);
        expect(manager.hasInitializationError, isTrue);
        expect(notifications, 2);

        // Even with 0 sources, markInitialized transitions to ready & notifies.
        manager.markInitialized();
        expect(manager.isReady, isTrue);
        expect(manager.isInitializing, isFalse);
        expect(manager.hasInitializationError, isFalse);
        expect(notifications, 3);
        expect(spy.dataChangedCount, 0);
      },
    );

    test(
      'ensureComicSourcesInitialized deduplicates concurrent calls, runs without 500ms sleep, and retries after error',
      () async {
        final manager = ComicSourceManager();
        final gate = Completer<void>();
        var runs = 0;
        var shouldFail = true;

        resetComicSourcesInitializationForTesting(
          initializer: () async {
            runs++;
            if (runs == 1) {
              await gate.future;
            }
            if (shouldFail) {
              throw StateError('Simulated source runtime failure');
            }
          },
          startPending: true,
        );

        expect(manager.isReady, isFalse);
        expect(manager.isInitializing, isTrue);

        final watch = Stopwatch()..start();
        final first = ensureComicSourcesInitialized();
        final second = ensureComicSourcesInitialized();
        final third = ensureComicSourcesInitialized();
        expect(runs, 1);

        gate.complete();
        await expectLater(first, throwsStateError);
        await expectLater(second, throwsStateError);
        await expectLater(third, throwsStateError);
        watch.stop();

        expect(watch.elapsedMilliseconds, lessThan(400));
        expect(runs, 1);
        expect(manager.isReady, isFalse);
        expect(manager.isInitializing, isFalse);
        expect(manager.hasInitializationError, isTrue);

        // Retry succeeds and caches completion.
        shouldFail = false;
        await ensureComicSourcesInitialized();
        expect(runs, 2);
        expect(manager.isReady, isTrue);
        expect(manager.isInitializing, isFalse);
        expect(manager.hasInitializationError, isFalse);

        // Subsequent calls fast-path without re-running initializer.
        await ensureComicSourcesInitialized();
        expect(runs, 2);
      },
    );

    testWidgets(
      'startup source initialization waits for the first frame and ensure cannot bypass it',
      (tester) async {
        final manager = ComicSourceManager();
        var runs = 0;
        resetComicSourcesInitializationForTesting(
          initializer: () async {
            runs++;
          },
        );

        final scheduled = scheduleStartupComicSourcesInitializationForTesting();
        final ensured = ensureComicSourcesInitialized();

        // Time passing without a frame must not start the initializer. The old
        // 50ms fallback timer would have released the gate here.
        await tester.binding.delayed(const Duration(milliseconds: 100));
        expect(runs, 0);
        expect(manager.isInitializing, isTrue);

        // The first frame's post-frame callback releases the gate.
        await tester.pumpWidget(const SizedBox());
        await scheduled;
        await ensured;
        expect(runs, 1);
        expect(manager.isReady, isTrue);
      },
    );
  });

  group('LocalFavoritesManager.removeInvalid data safety', () {
    late Directory root;
    DataSync? previousSync;

    setUp(() async {
      previousSync = DataSync.instance;
      DataSync.instance = _SpyDataSync();
      root = await Directory.systemTemp.createTemp('issue91-fav-');
      App.dataPath = root.path;
      App.cachePath = root.path;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => root.path,
          );
      LocalFavoritesManager().close();
      await LocalFavoritesManager().init();
    });

    tearDown(() async {
      LocalFavoritesManager().close();
      ComicSourceManager().remove('availability-fixture');
      DataSync.instance = previousSync;
      if (root.existsSync()) {
        await root.delete(recursive: true);
      }
    });

    test(
      'retries on initialization error and aborts with zero deletions if retry still fails',
      () async {
        final favorites = LocalFavoritesManager();
        favorites.createFolder('NetFavs');
        final type = ComicType.fromKey('availability-fixture');
        favorites.addComic(
          'NetFavs',
          FavoriteItem(
            id: 'c1',
            name: 'Comic 1',
            coverPath: '',
            author: '',
            type: type,
            tags: const [],
          ),
        );

        var attempts = 0;
        resetComicSourcesInitializationForTesting(
          initializer: () async {
            attempts++;
            throw StateError('still failing');
          },
          startWithError: true,
        );

        final removed = await favorites.removeInvalid();
        expect(attempts, 1);
        expect(removed, 0);
        expect(ComicSourceManager().hasInitializationError, isTrue);
        expect(favorites.getFolderComics('NetFavs'), hasLength(1));
      },
    );

    test(
      'retries after transient initialization error and cleans only missing-source favorites once recovered',
      () async {
        final favorites = LocalFavoritesManager();
        favorites.createFolder('Recoverable');
        final validType = ComicType.fromKey('availability-fixture');
        final missingType = ComicType.fromKey('definitely-missing-source');
        favorites.addComic(
          'Recoverable',
          FavoriteItem(
            id: 'keep-1',
            name: 'Keep Me',
            coverPath: '',
            author: '',
            type: validType,
            tags: const [],
          ),
        );
        favorites.addComic(
          'Recoverable',
          FavoriteItem(
            id: 'drop-1',
            name: 'Drop Me',
            coverPath: '',
            author: '',
            type: missingType,
            tags: const [],
          ),
        );

        var attempts = 0;
        resetComicSourcesInitializationForTesting(
          initializer: () async {
            attempts++;
            ComicSourceManager().add(sourceFixture());
          },
          startWithError: true,
        );

        expect(ComicSourceManager().hasInitializationError, isTrue);
        final removed = await favorites.removeInvalid();
        expect(attempts, 1);
        expect(ComicSourceManager().isReady, isTrue);
        expect(ComicSourceManager().hasInitializationError, isFalse);
        expect(removed, 1);
        expect(
          favorites.getFolderComics('Recoverable').map((c) => c.id),
          ['keep-1'],
        );
      },
    );

    test(
      'awaits in-flight initialization and aborts with zero deletions if init fails',
      () async {
        final favorites = LocalFavoritesManager();
        favorites.createFolder('NetFavs');
        final type = ComicType.fromKey('availability-fixture');
        favorites.addComic(
          'NetFavs',
          FavoriteItem(
            id: 'c1',
            name: 'Comic 1',
            coverPath: '',
            author: '',
            type: type,
            tags: const [],
          ),
        );

        final gate = Completer<void>();
        resetComicSourcesInitializationForTesting(
          initializer: () async {
            await gate.future;
            throw StateError('init boom');
          },
          startPending: true,
        );

        final future = favorites.removeInvalid();
        await Future<void>.delayed(Duration.zero);
        // Must still be waiting; favorite must not be deleted yet.
        expect(favorites.getFolderComics('NetFavs'), hasLength(1));

        gate.complete();
        expect(await future, 0);
        expect(favorites.getFolderComics('NetFavs'), hasLength(1));
      },
    );

    test(
      'awaits initialization, preserves loaded-source favorites, and deletes only missing-source items',
      () async {
        final favorites = LocalFavoritesManager();
        favorites.createFolder('Mixed');
        final validType = ComicType.fromKey('availability-fixture');
        final missingType = ComicType.fromKey('definitely-missing-source');
        favorites.addComic(
          'Mixed',
          FavoriteItem(
            id: 'keep-1',
            name: 'Keep Me',
            coverPath: '',
            author: '',
            type: validType,
            tags: const [],
          ),
        );
        favorites.addComic(
          'Mixed',
          FavoriteItem(
            id: 'drop-1',
            name: 'Drop Me',
            coverPath: '',
            author: '',
            type: missingType,
            tags: const [],
          ),
        );

        final gate = Completer<void>();
        resetComicSourcesInitializationForTesting(
          initializer: () async {
            await gate.future;
            ComicSourceManager().add(sourceFixture());
          },
          startPending: true,
        );

        final future = favorites.removeInvalid();
        await Future<void>.delayed(Duration.zero);
        // Nothing deleted before sources finish loading.
        expect(favorites.getFolderComics('Mixed'), hasLength(2));

        gate.complete();
        final removed = await future;
        expect(removed, 1);
        final remaining = favorites.getFolderComics('Mixed');
        expect(remaining.map((c) => c.id), ['keep-1']);
      },
    );
  });

  group('Unknown:<int> ComicType round-trip in addFavorite & ReadLaterManager', () {
    test('comicTypeFromSourceKey & favoriteItemFromComic preserve Unknown:<int> and ReadLaterComic types', () {
      final source = sourceFixture();
      final originalType = ComicType.fromKey(source.key);
      final unknownKey = '$unknownComicSourceKeyPrefix${originalType.value}';

      expect(isUnknownSourceKey(unknownKey), isTrue);
      expect(isUnknownSourceKey(source.key), isFalse);
      expect(comicTypeFromSourceKey('local'), ComicType.local);
      expect(comicTypeFromSourceKey(unknownKey), originalType);
      expect(comicTypeFromSourceKey('Unknown:-42'), const ComicType(-42));

      final placeholderComic = Comic(
        'Cold Start Comic',
        'https://example.invalid/cover.jpg',
        'comic-91',
        'Author',
        const ['tag'],
        '',
        unknownKey,
        null,
        null,
      );

      final item = favoriteItemFromComic(placeholderComic);
      expect(item.type, originalType);
      expect(
        item.type.value,
        isNot(unknownKey.hashCode),
        reason: 'Must not hash placeholder Unknown:<int> string',
      );

      final readLaterComic = ReadLaterComic(
        id: 'rl-fav-1',
        title: 'Read Later Comic',
        subtitle: 'Author',
        tags: const ['tag'],
        cover: 'https://example.invalid/cover.jpg',
        description: '',
        sourceKey: unknownKey,
        type: originalType,
      );
      final readLaterFav = favoriteItemFromComic(readLaterComic);
      expect(readLaterFav.type, originalType);

      // Once source loads, FavoriteItem resolves back to real sourceKey & ComicSource.
      ComicSourceManager().add(source);
      addTearDown(() => ComicSourceManager().remove(source.key));
      expect(item.sourceKey, source.key);
      expect(item.type.comicSource, same(source));
      expect(readLaterFav.sourceKey, source.key);
      expect(readLaterFav.type.comicSource, same(source));
    });

    test(
      'ReadLaterManager preserves type and heals Unknown:<int> source_key once source loads',
      () async {
        final root = await Directory.systemTemp.createTemp('issue91-rl-');
        App.dataPath = root.path;
        final manager = ReadLaterManager();
        manager.close();
        final source = sourceFixture();
        final originalType = ComicType.fromKey(source.key);
        final unknownKey = 'Unknown:${originalType.value}';

        addTearDown(() async {
          manager.close();
          ComicSourceManager().remove(source.key);
          if (root.existsSync()) {
            await root.delete(recursive: true);
          }
        });

        await manager.init();

        // 1. Add before source is loaded (placeholder sourceKey).
        final beforeLoadComic = Comic(
          'Pending Source Comic',
          'cover',
          'rl-1',
          'Author',
          const ['a'],
          'desc',
          unknownKey,
          null,
          null,
        );
        expect(manager.add(beforeLoadComic), isTrue);
        expect(manager.contains('rl-1', originalType), isTrue);

        // 2. Also insert a legacy/pre-existing DB row with Unknown:<int>.
        final rawDb = sqlite3.open('${root.path}/read_later.db');
        rawDb.execute(
          '''INSERT INTO read_later
             (id, comic_type, source_key, title, subtitle, description, tags, cover, added_at)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);''',
          [
            'rl-legacy',
            originalType.value,
            unknownKey,
            'Legacy Unknown Row',
            '',
            '',
            '[]',
            'cover',
            1,
          ],
        );
        rawDb.dispose();

        // Snapshot before source loads.
        final beforeItems = manager.getAll();
        expect(beforeItems, hasLength(2));
        expect(beforeItems.first.type, originalType);
        expect(beforeItems.first.sourceKey, unknownKey);

        // 3. Load source: both already-constructed items and getAll() resolve real key,
        //    and getAll() heals the persisted SQLite source_key column.
        ComicSourceManager().add(source);
        expect(beforeItems.first.sourceKey, source.key);

        final afterItems = manager.getAll();
        expect(afterItems.every((c) => c.sourceKey == source.key), isTrue);

        final verifyDb = sqlite3.open('${root.path}/read_later.db');
        try {
          final keys = verifyDb
              .select('SELECT source_key FROM read_later;')
              .map((row) => row['source_key'] as String)
              .toList();
          expect(keys, [source.key, source.key]);
        } finally {
          verifyDb.dispose();
        }

        // 4. restore() also writes the resolved real sourceKey.
        manager.clear();
        manager.restore([
          ReadLaterComic(
            id: 'rl-restored',
            title: 'Restored',
            subtitle: '',
            tags: const [],
            cover: 'cover',
            description: '',
            sourceKey: unknownKey,
            type: originalType,
          ),
        ]);
        expect(manager.getAll().single.sourceKey, source.key);
      },
    );
  });

  group('handle_text_share', () {
    test(
      'handleSharedText awaits comic source initialization before navigating and handles failure safely',
      () async {
        final gate = Completer<void>();
        final navigated = <String>[];
        resetComicSourcesInitializationForTesting(
          initializer: () => gate.future,
          startPending: true,
        );

        final pending = handleSharedText(
          'shared keyword',
          navigate: navigated.add,
        );
        await Future<void>.delayed(Duration.zero);
        expect(navigated, isEmpty);

        gate.complete();
        expect(await pending, isTrue);
        expect(navigated, ['shared keyword']);

        // Failure case returns false without throwing.
        resetComicSourcesInitializationForTesting(
          initializer: () async => throw StateError('init failed'),
          startPending: true,
        );
        expect(
          await handleSharedText('blocked', navigate: navigated.add),
          isFalse,
        );
        expect(navigated, ['shared keyword']);
      },
    );
  });

  group('comic.dart comic type resolution', () {
    test(
      'network-downloaded LocalComic keeps its download source type',
      () {
        final source = sourceFixture();
        final type = ComicType.fromKey(source.key);
        final downloaded = LocalComic(
          id: 'downloaded-1',
          title: 'Downloaded Comic',
          subtitle: 'Author',
          tags: const [],
          directory: 'downloaded-1',
          chapters: null,
          cover: 'cover.jpg',
          comicType: type,
          downloadedChapters: const [],
          createdAt: DateTime(2026),
        );
        final localLibrary = LocalComic(
          id: 'local-1',
          title: 'Local Comic',
          subtitle: 'Author',
          tags: const [],
          directory: 'local-1',
          chapters: null,
          cover: 'cover.jpg',
          comicType: ComicType.local,
          downloadedChapters: const [],
          createdAt: DateTime(2026),
        );

        expect(comicTypeForComic(downloaded), type);
        expect(favoriteItemFromComic(downloaded).type, type);
        expect(comicTypeForComic(localLibrary), ComicType.local);
        expect(favoriteItemFromComic(localLibrary).type, ComicType.local);
      },
    );
  });

  group('comic.dart ComicTile & ComicList.storeState guards', () {
    testWidgets(
      'ComicTile resolves Unknown:<int> badges during init and updates safely when source loads',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue91-tile-'),
        ))!;
        final prevFavSetting = appdata.settings['showFavoriteStatusOnTile'];
        final prevHistSetting = appdata.settings['showHistoryStatusOnTile'];
        final prevDisplayMode = appdata.settings['comicDisplayMode'];
        App.dataPath = root.path;
        App.cachePath = root.path;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        );
        await tester.runAsync(() async {
          LocalFavoritesManager().close();
          HistoryManager().close();
          await LocalFavoritesManager().init();
          await HistoryManager().init();
        });

        final source = sourceFixture();
        final type = ComicType.fromKey(source.key);
        final unknownKey = 'Unknown:${type.value}';
        const coverUrl = 'https://example.invalid/tile-cover.png';
        final png1x1 = <int>[
          0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d,
          0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
          0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4, 0x89, 0x00, 0x00, 0x00,
          0x0a, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9c, 0x63, 0x00, 0x01, 0x00, 0x00,
          0x05, 0x00, 0x01, 0x0d, 0x0a, 0x2d, 0xb4, 0x00, 0x00, 0x00, 0x00, 0x49,
          0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
        ];
        await tester.runAsync(() async {
          await CacheManager().writeCache('$coverUrl@$unknownKey@tile-1', png1x1);
          await CacheManager().writeCache(
            '$coverUrl@${source.key}@tile-1',
            png1x1,
          );
        });
        final comic = Comic(
          'Badge Comic',
          coverUrl,
          'tile-1',
          'Author',
          const [],
          '',
          unknownKey,
          null,
          null,
        );

        addTearDown(() async {
          appdata.settings['showFavoriteStatusOnTile'] = prevFavSetting;
          appdata.settings['showHistoryStatusOnTile'] = prevHistSetting;
          appdata.settings['comicDisplayMode'] = prevDisplayMode;
          ComicSourceManager().remove(source.key);
          LocalFavoritesManager().close();
          HistoryManager().close();
          await tester.runAsync(() async {
            if (root.existsSync()) await root.delete(recursive: true);
          });
        });

        appdata.settings['showFavoriteStatusOnTile'] = true;
        appdata.settings['showHistoryStatusOnTile'] = true;
        appdata.settings['comicDisplayMode'] = 'brief';

        LocalFavoritesManager().createFolder('Default');
        LocalFavoritesManager().addComic('Default', favoriteItemFromComic(comic));
        HistoryManager().addHistory(
          History.fromMap({
            'id': comic.id,
            'title': comic.title,
            'subtitle': '',
            'cover': '',
            'type': type.value,
            'time': DateTime.now().millisecondsSinceEpoch,
            'ep': 1,
            'page': 3,
            'maxPage': 10,
          }),
        );

        ComicSourceManager().markInitializing();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 160,
                height: 240,
                child: ComicTile(comic: comic),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(comicTypeForComic(comic), type);
        expect(
          comicTypeForComic(
            const Comic(
              'Local Comic',
              '',
              'local-1',
              '',
              [],
              '',
              'local',
              null,
              null,
            ),
          ),
          ComicType.local,
        );
        expect(find.byIcon(Icons.bookmark_rounded), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Sources finish loading: tile rebuilds cleanly without crashing.
        ComicSourceManager().add(source);
        ComicSourceManager().markInitialized();
        await tester.pump();
        expect(find.byIcon(Icons.bookmark_rounded), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 2));
      },
    );

    testWidgets(
      'ComicList.storeState does not throw when loadPage completes after dispose',
      (tester) async {
        final completer = Completer<Res<List<Comic>>>();
        final bucket = PageStorageBucket();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PageStorage(
                bucket: bucket,
                child: ComicList(
                  enablePageStorage: true,
                  loadPage: (_) => completer.future,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // Dispose ComicList while _loadPage is still in flight.
        await tester.pumpWidget(const MaterialApp(home: SizedBox()));
        await tester.pump();

        // Completing loadPage triggers finally { _loading[page] = false; storeState(); }.
        completer.complete(const Res(<Comic>[]));
        await tester.pump();

        expect(tester.takeException(), isNull);
      },
    );
  });
}
