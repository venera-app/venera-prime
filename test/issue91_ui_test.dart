import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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
import 'package:venera/pages/aggregated_search_page.dart';
import 'package:venera/pages/categories_page.dart';
import 'package:venera/pages/comic_details_page/comic_page.dart';
import 'package:venera/pages/explore_page.dart';
import 'package:venera/pages/favorites/favorites_page.dart';
import 'package:venera/pages/follow_updates_page.dart';
import 'package:venera/pages/local_comics_page.dart';
import 'package:venera/pages/read_later_page.dart';
import 'package:venera/pages/search_page.dart';
import 'package:venera/pages/search_result_page.dart';

import 'support/test_translations.dart';

const _kPng1x1 = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x60, 0x00, 0x00, 0x00,
  0x02, 0x00, 0x01, 0xE2, 0x21, 0xBC, 0x33, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
];

Future<void> _drainAppdataSaves(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 25));
  }
  await tester.pump(const Duration(seconds: 2));
}

ComicSource _customSource({
  required String name,
  required String key,
  List<ExplorePageData> explore = const [],
  CategoryData? category,
  FavoriteData? favorite,
  SearchPageData? search,
  LoadComicFunc? details,
}) => ComicSource(
  name,
  key,
  null,
  category,
  null,
  favorite,
  explore,
  search,
  null,
  details,
  null,
  null,
  null,
  null,
  '',
  '',
  '1',
  null,
  null,
  null,
  null,
  null,
  null,
  null,
  null,
  null,
  null,
  null,
  null,
  false,
  false,
  null,
  null,
);

Widget _exploreHost() => MaterialApp(
  home: NaviPane(
    observer: NaviObserver(),
    navigatorKey: GlobalKey<NavigatorState>(),
    initialPage: 2,
    paneItems: [
      for (final label in ['Home', 'Favorites', 'Explore'])
        PaneItemEntry(
          label: label,
          icon: Icons.explore,
          activeIcon: Icons.explore,
        ),
    ],
    paneActions: const [],
    pageBuilder: (_) => const ExplorePage(),
  ),
);

void main() {
  setUp(() async {
    await ensureTestTranslations();
    ComicSourceManager().resetInitializationStateForTesting();
    resetComicSourcesInitializationForTesting();
  });

  tearDown(() {
    ComicSourceManager().resetInitializationStateForTesting();
    resetComicSourcesInitializationForTesting();
  });

  group('CategoriesPage cold-start readiness', () {
    testWidgets(
      'shows quiet loading instead of No Category Pages while initializing and auto-recovers',
      (tester) async {
        final previous = appdata.settings['categories'];
        final manager = ComicSourceManager();
        final source = _customSource(
          name: 'Cat Source',
          key: 'cat-source',
          category: CategoryData(
            title: 'Fixture Categories',
            key: 'cat-key',
            enableRankingPage: false,
            categories: [
              FixedCategoryPart('Genres', [
                CategoryItem('Action', PageJumpTarget('cat-source', 'search', null)),
              ]),
            ],
          ),
        );
        appdata.settings['categories'] = ['cat-key'];
        manager.resetInitializationStateForTesting(isInitializing: true);
        addTearDown(() {
          appdata.settings['categories'] = previous;
          manager.remove(source.key);
          manager.resetInitializationStateForTesting();
        });

        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: CategoriesPage())),
        );
        await tester.pump();

        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.textContaining('No Category Pages'), findsNothing);
        expect(find.textContaining('Please add some sources'), findsNothing);

        await tester.pump(DelayedProgressIndicator.defaultDelay);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        manager.add(source);
        manager.markInitialized();
        await tester.pumpAndSettle();

        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.textContaining('No Category Pages'), findsNothing);
        expect(find.text('Fixture Categories'), findsOneWidget);
        expect(find.text('Action'), findsOneWidget);

        // Unmount and confirm listener disposal is safe.
        await tester.pumpWidget(const SizedBox());
        manager.notifyStateChange();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'transitions from loading to empty state when initialization finishes with no categories',
      (tester) async {
        final previous = appdata.settings['categories'];
        final manager = ComicSourceManager();
        appdata.settings['categories'] = <String>[];
        manager.resetInitializationStateForTesting(isInitializing: true);
        addTearDown(() {
          appdata.settings['categories'] = previous;
          manager.resetInitializationStateForTesting();
        });

        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: CategoriesPage())),
        );
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.textContaining('No Category Pages'), findsNothing);

        await tester.pump(DelayedProgressIndicator.defaultDelay);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        manager.markInitialized();
        await tester.pumpAndSettle();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.textContaining('No Category Pages'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );
  });

  group('ExplorePage cold-start readiness & storeState guard', () {
    testWidgets(
      'does not flash No Explore Pages while initializing and auto-recovers',
      (tester) async {
        final previous = appdata.settings['explore_pages'];
        final manager = ComicSourceManager();
        final source = _customSource(
          name: 'Explore Source',
          key: 'explore-source',
          explore: [
            ExplorePageData(
              'Startup catalog',
              ExplorePageType.singlePageWithMultiPart,
              null,
              null,
              () async => Res([ExplorePagePart('Catalog Ready', const [], null)]),
              null,
            ),
          ],
        );
        appdata.settings['explore_pages'] = ['Startup catalog'];
        manager.resetInitializationStateForTesting(isInitializing: true);
        addTearDown(() {
          appdata.settings['explore_pages'] = previous;
          manager.remove(source.key);
          manager.resetInitializationStateForTesting();
        });

        await tester.pumpWidget(_exploreHost());
        await tester.pump();
        final exploreStateBefore = tester.state(find.byType(ExplorePage));

        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.textContaining('No Explore Pages'), findsNothing);
        expect(find.textContaining('Please add some sources'), findsNothing);
        // Desktop/tablet width must snap straight to the left rail on frame 0
        // without flashing the mobile top bar / bottom navigation bar.
        final naviState = tester.state<NaviPaneState>(find.byType(NaviPane));
        expect(naviState.controller.value, greaterThanOrEqualTo(2.0));

        await tester.pump(DelayedProgressIndicator.defaultDelay);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(tester.state(find.byType(ExplorePage)), same(exploreStateBefore));

        manager.add(source);
        manager.markInitialized();
        await tester.pumpAndSettle();

        expect(find.textContaining('No Explore Pages'), findsNothing);
        expect(find.text('Catalog Ready'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'storeState is safe when multi-part explore load completes after dispose',
      (tester) async {
        final previous = appdata.settings['explore_pages'];
        final manager = ComicSourceManager();
        final pending = Completer<Res<List<ExplorePagePart>>>();
        final source = _customSource(
          name: 'Slow Explore',
          key: 'slow-explore',
          explore: [
            ExplorePageData(
              'Slow catalog',
              ExplorePageType.singlePageWithMultiPart,
              null,
              null,
              () => pending.future,
              null,
            ),
          ],
        );
        appdata.settings['explore_pages'] = ['Slow catalog'];
        manager.add(source);
        addTearDown(() {
          appdata.settings['explore_pages'] = previous;
          manager.remove(source.key);
        });

        await tester.pumpWidget(_exploreHost());
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        // Dispose before async load finishes.
        await tester.pumpWidget(const SizedBox());
        pending.complete(Res([ExplorePagePart('Late part', const [], null)]));
        await tester.pump();

        expect(tester.takeException(), isNull);
      },
    );
  });

  group('FavoritesPage cold-start preservation', () {
    testWidgets(
      'preserves saved network folder while initializing instead of resetting to null',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue91-fav-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          (call) async => call.method == 'isMaximized' ? false : null,
        );
        final prevFavorites = appdata.settings['favorites'];
        final prevFolder = appdata.implicitData['favoriteFolder'];
        final localFavs = LocalFavoritesManager();
        localFavs.close();
        await tester.runAsync(() => localFavs.init());

        final manager = ComicSourceManager();
        final source = _customSource(
          name: 'Cloud Source',
          key: 'cloud-fav-key',
          favorite: FavoriteData(
            key: 'cloud-fav-key',
            title: 'Cloud Favorites',
            multiFolder: false,
            loadComic: (page, [folder]) async => const Res(<Comic>[], subData: 1),
            loadNext: null,
          ),
        );
        appdata.settings['favorites'] = ['cloud-fav-key'];
        appdata.implicitData['favoriteFolder'] = {
          'name': 'cloud-fav-key',
          'isNetwork': true,
        };
        manager.resetInitializationStateForTesting(isInitializing: true);

        addTearDown(() async {
          appdata.settings['favorites'] = prevFavorites;
          if (prevFolder == null) {
            appdata.implicitData.remove('favoriteFolder');
          } else {
            appdata.implicitData['favoriteFolder'] = prevFolder;
          }
          manager.remove(source.key);
          manager.resetInitializationStateForTesting();
          localFavs.close();
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: const Scaffold(body: FavoritesPage()),
          ),
        );
        await tester.pump();

        // Must stay on quiet loading, NOT fall back to Overview or wipe folder.
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byType(NetworkFavoritePage), findsNothing);
        expect(find.byKey(const Key('favorites-overview-menu')), findsNothing);

        await tester.pump(DelayedProgressIndicator.defaultDelay);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        // Once sources finish loading, saved network folder recovers automatically.
        manager.add(source);
        manager.markInitialized();
        await tester.pumpAndSettle();

        expect(find.byType(NetworkFavoritePage), findsOneWidget);
        expect(find.text('Cloud Favorites'), findsWidgets);

        await tester.pumpWidget(const SizedBox());
        manager.notifyStateChange();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'overview does not flash No folders available while initializing and populates once ready',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue91-fav-overview-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        );
        final prevFavorites = appdata.settings['favorites'];
        final prevFolder = appdata.implicitData['favoriteFolder'];
        final localFavs = LocalFavoritesManager();
        localFavs.close();
        await tester.runAsync(() => localFavs.init());

        final manager = ComicSourceManager();
        final source = _customSource(
          name: 'Overview Cloud',
          key: 'overview-cloud',
          favorite: FavoriteData(
            key: 'overview-cloud',
            title: 'Overview Cloud Fav',
            multiFolder: false,
            loadComic: (page, [folder]) async => const Res(<Comic>[], subData: 1),
            loadNext: null,
          ),
        );
        appdata.settings['favorites'] = ['overview-cloud'];
        appdata.implicitData.remove('favoriteFolder');
        manager.resetInitializationStateForTesting(isInitializing: true);

        addTearDown(() async {
          appdata.settings['favorites'] = prevFavorites;
          if (prevFolder == null) {
            appdata.implicitData.remove('favoriteFolder');
          } else {
            appdata.implicitData['favoriteFolder'] = prevFolder;
          }
          manager.remove(source.key);
          manager.resetInitializationStateForTesting();
          localFavs.close();
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: const Scaffold(body: FavoritesPage()),
          ),
        );
        await tester.pump();

        expect(find.text('No folders available'), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);

        await tester.pump(DelayedProgressIndicator.defaultDelay);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        manager.add(source);
        manager.markInitialized();
        await tester.pumpAndSettle();

        expect(find.text('Overview Cloud Fav'), findsWidgets);
        await tester.pumpWidget(const SizedBox());
      },
    );
  });

  group('SearchPage & AggregatedSearchPage cold-start readiness', () {
    testWidgets(
      'SearchPage keeps input usable while initializing and populates sources when ready',
      (tester) async {
        final prevSearchSources = appdata.settings['searchSources'];
        final prevDefaultTarget = appdata.settings['defaultSearchTarget'];
        final manager = ComicSourceManager();
        final source = _customSource(
          name: 'Search Fixture',
          key: 'search-fixture',
          search: SearchPageData(
            const [],
            (keyword, page, options) async => const Res(<Comic>[], subData: 1),
            null,
          ),
        );
        appdata.settings['searchSources'] = ['search-fixture'];
        appdata.settings['defaultSearchTarget'] = 'search-fixture';
        manager.resetInitializationStateForTesting(isInitializing: true);
        addTearDown(() {
          appdata.settings['searchSources'] = prevSearchSources;
          appdata.settings['defaultSearchTarget'] = prevDefaultTarget;
          manager.remove(source.key);
          manager.resetInitializationStateForTesting();
        });

        await tester.pumpWidget(const MaterialApp(home: SearchPage()));
        await tester.pump();

        // Must NOT flash No Search Sources, and search bar must accept input immediately.
        expect(find.textContaining('No Search Sources'), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byType(TextField), findsOneWidget);
        await tester.pump(DelayedProgressIndicator.defaultDelay);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'naruto');
        await tester.pump();

        manager.add(source);
        manager.markInitialized();
        await tester.pumpAndSettle();

        expect(find.text('Search Fixture'), findsOneWidget);
        expect(find.text('naruto'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'AggregatedSearchPage shows loading instead of empty message while initializing',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue91-agg-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        final prevSearchSources = appdata.settings['searchSources'];
        final manager = ComicSourceManager();
        final source = _customSource(
          name: 'Agg Source',
          key: 'agg-source',
          search: SearchPageData(
            const [],
            (keyword, page, options) async => const Res(<Comic>[], subData: 1),
            null,
          ),
        );
        appdata.settings['searchSources'] = ['agg-source'];
        manager.resetInitializationStateForTesting(isInitializing: true);
        addTearDown(() async {
          appdata.settings['searchSources'] = prevSearchSources;
          manager.remove(source.key);
          manager.resetInitializationStateForTesting();
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: AggregatedSearchPage(keyword: 'test')),
          ),
        );
        await tester.pump();

        expect(
          find.text('Select at least one search source'),
          findsNothing,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);

        await tester.pump(DelayedProgressIndicator.defaultDelay);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        manager.add(source);
        manager.markInitialized();
        await tester.pumpAndSettle();

        expect(find.text('Agg Source'), findsOneWidget);
        // Let rememberSearch's initial disk write complete inside FakeAsync
        // before unmounting so dispose()'s flushSearchProgress() finishes cleanly.
        await _drainAppdataSaves(tester);
        await tester.pumpWidget(const SizedBox());
        await _drainAppdataSaves(tester);
      },
    );
  });

  group('ComicPage & ReadLaterPage cold-start readiness', () {
    testWidgets(
      'ComicPage awaits ensureComicSourcesInitialized before failing on cold start',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue91-comic-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        CacheManager.instance?.close();
        CacheManager.instance = null;
        final localFavs = LocalFavoritesManager();
        localFavs.close();
        await tester.runAsync(() => localFavs.init());
        final history = HistoryManager();
        history.close();
        await tester.runAsync(() => history.init());
        final localMgr = LocalManager();
        await tester.runAsync(() => localMgr.init());

        final manager = ComicSourceManager();
        final ready = Completer<void>();
        const coverUrl = 'https://example.invalid/cold-cover.png';
        await tester.runAsync(
          () => CacheManager().writeCache(
            '$coverUrl@cold-comic-source@42',
            _kPng1x1,
          ),
        );
        final source = _customSource(
          name: 'Cold Comic Source',
          key: 'cold-comic-source',
          details: (id) async => Res(
            ComicDetails.fromJson({
              'title': 'Cold Start Comic $id',
              'cover': coverUrl,
              'tags': <String, List<String>>{},
              'comicId': id,
              'sourceKey': 'cold-comic-source',
              'chapters': const {'ep1': 'Chapter 1'},
            }),
          ),
        );

        resetComicSourcesInitializationForTesting(
          startPending: true,
          initializer: () async {
            await ready.future;
            manager.add(source);
            manager.markInitialized();
          },
        );

        addTearDown(() async {
          resetComicSourcesInitializationForTesting();
          manager.remove(source.key);
          manager.resetInitializationStateForTesting();
          localFavs.close();
          history.close();
          CacheManager.instance?.close();
          CacheManager.instance = null;
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(
          const MaterialApp(
            home: ComicPage(id: '42', sourceKey: 'cold-comic-source'),
          ),
        );
        await tester.pump();

        expect(find.textContaining('Comic source not found'), findsNothing);

        ready.complete();
        await tester.pumpAndSettle();

        expect(find.text('Cold Start Comic 42'), findsWidgets);
        expect(find.text('Cold Comic Source'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'ComicPage resolves Unknown:<int> placeholder sourceKey after initialization',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue91-comic-unknown-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        CacheManager.instance?.close();
        CacheManager.instance = null;
        final localFavs = LocalFavoritesManager();
        localFavs.close();
        await tester.runAsync(() => localFavs.init());
        final history = HistoryManager();
        history.close();
        await tester.runAsync(() => history.init());
        final localMgr = LocalManager();
        await tester.runAsync(() => localMgr.init());

        final manager = ComicSourceManager();
        final ready = Completer<void>();
        const sourceKey = 'unknown-placeholder-source';
        final originalType = ComicType.fromKey(sourceKey);
        const coverUrl = 'https://example.invalid/unknown-cover.png';
        await tester.runAsync(
          () => CacheManager().writeCache(
            '$coverUrl@$sourceKey@77',
            _kPng1x1,
          ),
        );
        final source = _customSource(
          name: 'Placeholder Source',
          key: sourceKey,
          details: (id) async => Res(
            ComicDetails.fromJson({
              'title': 'Resolved Comic $id',
              'cover': coverUrl,
              'tags': <String, List<String>>{},
              'comicId': id,
              'sourceKey': sourceKey,
              'chapters': const {'ep1': 'Chapter 1'},
            }),
          ),
        );

        resetComicSourcesInitializationForTesting(
          startPending: true,
          initializer: () async {
            await ready.future;
            manager.add(source);
            manager.markInitialized();
          },
        );

        addTearDown(() async {
          resetComicSourcesInitializationForTesting();
          manager.remove(source.key);
          manager.resetInitializationStateForTesting();
          localFavs.close();
          history.close();
          CacheManager.instance?.close();
          CacheManager.instance = null;
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(
          MaterialApp(
            home: ComicPage(
              id: '77',
              sourceKey: 'Unknown:${originalType.value}',
            ),
          ),
        );
        await tester.pump();
        expect(find.textContaining('Comic source not found'), findsNothing);

        ready.complete();
        await tester.pumpAndSettle();

        expect(find.text('Resolved Comic 77'), findsWidgets);
        expect(find.text('Placeholder Source'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'ComicPage surfaces initialization errors cleanly instead of hanging',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue91-comic-err-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        CacheManager.instance?.close();
        CacheManager.instance = null;
        final localFavs = LocalFavoritesManager();
        localFavs.close();
        await tester.runAsync(() => localFavs.init());
        final history = HistoryManager();
        history.close();
        await tester.runAsync(() => history.init());
        final localMgr = LocalManager();
        await tester.runAsync(() => localMgr.init());

        resetComicSourcesInitializationForTesting(
          startPending: true,
          initializer: () async {
            ComicSourceManager().markInitializationFailed();
            throw StateError('init boom');
          },
        );

        addTearDown(() async {
          resetComicSourcesInitializationForTesting();
          ComicSourceManager().resetInitializationStateForTesting();
          localFavs.close();
          history.close();
          CacheManager.instance?.close();
          CacheManager.instance = null;
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(
          const MaterialApp(
            home: ComicPage(id: '99', sourceKey: 'failing-source'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(NetworkError), findsOneWidget);
        expect(find.textContaining('init boom'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'ReadLaterPage avoids Unavailable badge flash while initializing and recovers',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue91-readlater-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        CacheManager.instance?.close();
        CacheManager.instance = null;
        final readLater = ReadLaterManager();
        readLater.close();
        await tester.runAsync(() => readLater.init());
        final localFavs = LocalFavoritesManager();
        localFavs.close();
        await tester.runAsync(() => localFavs.init());
        final history = HistoryManager();
        history.close();
        await tester.runAsync(() => history.init());
        final localMgr = LocalManager();
        await tester.runAsync(() => localMgr.init());

        const coverUrl = 'https://example.invalid/rl-cover.png';
        await tester.runAsync(
          () => CacheManager().writeCache(
            '$coverUrl@readlater-src@rl-1',
            _kPng1x1,
          ),
        );

        final manager = ComicSourceManager();
        final source = _customSource(
          name: 'ReadLater Source',
          key: 'readlater-src',
        );
        readLater.add(
          const Comic(
            'Saved Comic',
            coverUrl,
            'rl-1',
            null,
            null,
            '',
            'readlater-src',
            null,
            null,
          ),
        );
        manager.resetInitializationStateForTesting(isInitializing: true);

        addTearDown(() async {
          manager.remove(source.key);
          manager.resetInitializationStateForTesting();
          readLater.close();
          localFavs.close();
          history.close();
          CacheManager.instance?.close();
          CacheManager.instance = null;
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(const MaterialApp(home: ReadLaterPage()));
        await tester.pump();

        expect(find.text('Saved Comic'), findsOneWidget);
        expect(find.text('Unavailable'), findsNothing);
        expect(tester.widget<ComicTile>(find.byType(ComicTile)).badge, isNull);

        manager.add(source);
        manager.markInitialized();
        await tester.pumpAndSettle();

        expect(
          tester.widget<ComicTile>(find.byType(ComicTile)).badge,
          'ReadLater Source',
        );
        await tester.pumpWidget(const SizedBox());
      },
    );
  });

  group('hasInitializationError retryable UI', () {
    testWidgets(
      'CategoriesPage shows retryable init error and recovers on retry',
      (tester) async {
        final previous = appdata.settings['categories'];
        final manager = ComicSourceManager();
        final source = _customSource(
          name: 'Retry Cat Source',
          key: 'retry-cat-source',
          category: CategoryData(
            title: 'Recovered Categories',
            key: 'retry-cat-key',
            enableRankingPage: false,
            categories: [
              FixedCategoryPart('Tags', [
                CategoryItem(
                  'Sci-Fi',
                  PageJumpTarget('retry-cat-source', 'search', null),
                ),
              ]),
            ],
          ),
        );
        appdata.settings['categories'] = ['retry-cat-key'];
        var attempts = 0;
        resetComicSourcesInitializationForTesting(
          startWithError: true,
          initializer: () async {
            attempts++;
            manager.add(source);
            manager.markInitialized();
          },
        );
        addTearDown(() {
          appdata.settings['categories'] = previous;
          manager.remove(source.key);
        });

        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: CategoriesPage())),
        );
        await tester.pumpAndSettle();

        expect(find.text('Initialize comic sources: Failed'), findsOneWidget);
        expect(find.textContaining('No Category Pages'), findsNothing);

        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();

        expect(attempts, 1);
        expect(find.text('Recovered Categories'), findsOneWidget);
        expect(find.text('Sci-Fi'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'ExplorePage shows retryable init error and recovers on retry',
      (tester) async {
        final previous = appdata.settings['explore_pages'];
        final manager = ComicSourceManager();
        final source = _customSource(
          name: 'Retry Explore',
          key: 'retry-explore',
          explore: [
            ExplorePageData(
              'Retry Catalog',
              ExplorePageType.singlePageWithMultiPart,
              null,
              null,
              () async => Res([ExplorePagePart('Recovered Explore', const [], null)]),
              null,
            ),
          ],
        );
        appdata.settings['explore_pages'] = ['Retry Catalog'];
        resetComicSourcesInitializationForTesting(
          startWithError: true,
          initializer: () async {
            manager.add(source);
            manager.markInitialized();
          },
        );
        addTearDown(() {
          appdata.settings['explore_pages'] = previous;
          manager.remove(source.key);
        });

        await tester.pumpWidget(_exploreHost());
        await tester.pumpAndSettle();

        expect(find.text('Initialize comic sources: Failed'), findsOneWidget);
        expect(find.textContaining('No Explore Pages'), findsNothing);

        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();

        expect(find.text('Recovered Explore'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'SearchPage and AggregatedSearchPage show retryable init error and recover',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue91-search-err-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        final prevSearchSources = appdata.settings['searchSources'];
        final manager = ComicSourceManager();
        final source = _customSource(
          name: 'Recovered Search',
          key: 'recovered-search',
          search: SearchPageData(
            const [],
            (keyword, page, options) async => const Res(<Comic>[], subData: 1),
            null,
          ),
        );
        appdata.settings['searchSources'] = ['recovered-search'];
        resetComicSourcesInitializationForTesting(
          startWithError: true,
          initializer: () async {
            manager.add(source);
            manager.markInitialized();
          },
        );
        addTearDown(() async {
          appdata.settings['searchSources'] = prevSearchSources;
          manager.remove(source.key);
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(const MaterialApp(home: SearchPage()));
        await tester.pumpAndSettle();

        expect(find.text('Initialize comic sources: Failed'), findsOneWidget);
        expect(find.textContaining('No Search Sources'), findsNothing);
        expect(find.byType(TextField), findsOneWidget);

        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(find.text('Recovered Search'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());

        // Reset back to error state and test AggregatedSearchPage.
        manager.remove(source.key);
        resetComicSourcesInitializationForTesting(
          startWithError: true,
          initializer: () async {
            manager.add(source);
            manager.markInitialized();
          },
        );

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: AggregatedSearchPage(keyword: 'retry-test')),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Initialize comic sources: Failed'), findsOneWidget);
        expect(find.text('Select at least one search source'), findsNothing);

        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(find.text('Recovered Search'), findsOneWidget);

        await _drainAppdataSaves(tester);
        await tester.pumpWidget(const SizedBox());
        await _drainAppdataSaves(tester);
      },
    );

    testWidgets(
      'FavoritesPage and FavoritesOverview show retryable init error and recover',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue91-fav-err-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        );
        final prevFavorites = appdata.settings['favorites'];
        final prevFolder = appdata.implicitData['favoriteFolder'];
        final localFavs = LocalFavoritesManager();
        localFavs.close();
        await tester.runAsync(() => localFavs.init());

        final manager = ComicSourceManager();
        final source = _customSource(
          name: 'Retry Cloud',
          key: 'retry-cloud',
          favorite: FavoriteData(
            key: 'retry-cloud',
            title: 'Retry Cloud Fav',
            multiFolder: false,
            loadComic: (page, [folder]) async => const Res(<Comic>[], subData: 1),
            loadNext: null,
          ),
        );
        appdata.settings['favorites'] = ['retry-cloud'];
        appdata.implicitData['favoriteFolder'] = {
          'name': 'retry-cloud',
          'isNetwork': true,
        };
        resetComicSourcesInitializationForTesting(
          startWithError: true,
          initializer: () async {
            manager.add(source);
            manager.markInitialized();
          },
        );

        addTearDown(() async {
          appdata.settings['favorites'] = prevFavorites;
          if (prevFolder == null) {
            appdata.implicitData.remove('favoriteFolder');
          } else {
            appdata.implicitData['favoriteFolder'] = prevFolder;
          }
          manager.remove(source.key);
          localFavs.close();
          await tester.runAsync(() => root.delete(recursive: true));
        });

        // 1) Saved network folder shows init failure message (not "Comic source not found") and recovers on retry.
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: const Scaffold(body: FavoritesPage()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Initialize comic sources: Failed'), findsOneWidget);
        expect(find.text('Comic source not found'), findsNothing);

        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();

        expect(find.byType(NetworkFavoritePage), findsOneWidget);
        expect(find.text('Retry Cloud Fav'), findsWidgets);
        await tester.pumpWidget(const SizedBox());

        // 2) Overview shows retryable init error instead of "No folders available" and recovers.
        manager.remove(source.key);
        appdata.implicitData.remove('favoriteFolder');
        resetComicSourcesInitializationForTesting(
          startWithError: true,
          initializer: () async {
            manager.add(source);
            manager.markInitialized();
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: const Scaffold(body: FavoritesPage()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Initialize comic sources: Failed'), findsOneWidget);
        expect(find.text('No folders available'), findsNothing);

        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();

        expect(find.text('Retry Cloud Fav'), findsWidgets);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'FollowUpdatesService retries on hasInitializationError and aborts cleanly without leaking lock',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue91-follow-err-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        final prevFolder = appdata.settings['followUpdatesFolder'];
        final localFavs = LocalFavoritesManager();
        localFavs.close();
        await tester.runAsync(() => localFavs.init());
        localFavs.createFolder('Tracked');
        appdata.settings['followUpdatesFolder'] = 'Tracked';

        var attempts = 0;
        resetComicSourcesInitializationForTesting(
          startWithError: true,
          initializer: () async {
            attempts++;
            ComicSourceManager().markInitializationFailed();
            throw StateError('transient init error');
          },
        );
        addTearDown(() async {
          appdata.settings['followUpdatesFolder'] = prevFolder;
          localFavs.close();
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.runAsync(() => FollowUpdatesService.runCheckForTesting());
        expect(attempts, 1);

        // Second call must NOT be deadlocked by a leaked _isChecking flag.
        await tester.runAsync(() => FollowUpdatesService.runCheckForTesting());
        expect(attempts, 2);
      },
    );

    testWidgets(
      'SearchPage submitting search while hasInitializationError retries init and opens results',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue91-search-submit-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        final prevSearchSources = appdata.settings['searchSources'];
        final manager = ComicSourceManager();
        final source = _customSource(
          name: 'Submit Retry Source',
          key: 'submit-retry-source',
          search: SearchPageData(
            const [],
            (keyword, page, options) async => const Res(<Comic>[], subData: 1),
            null,
          ),
        );
        appdata.settings['searchSources'] = ['submit-retry-source'];
        var attempts = 0;
        resetComicSourcesInitializationForTesting(
          startWithError: true,
          initializer: () async {
            attempts++;
            manager.add(source);
            manager.markInitialized();
          },
        );
        addTearDown(() async {
          appdata.settings['searchSources'] = prevSearchSources;
          manager.remove(source.key);
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(const MaterialApp(home: SearchPage()));
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), 'bleach');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();

        expect(attempts, 1);
        expect(find.byType(SearchResultPage), findsOneWidget);
        await _drainAppdataSaves(tester);
        await tester.pumpWidget(const SizedBox());
        await _drainAppdataSaves(tester);
      },
    );

    testWidgets(
      'LocalComicsPage suppresses raw Unknown:<int> label until comic source loads',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue91-local-unknown-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        CacheManager.instance?.close();
        CacheManager.instance = null;
        final localFavs = LocalFavoritesManager();
        localFavs.close();
        await tester.runAsync(() => localFavs.init());
        final history = HistoryManager();
        history.close();
        await tester.runAsync(() => history.init());
        final localMgr = LocalManager();
        localMgr.close();
        await tester.runAsync(() => localMgr.init());

        const sourceKey = 'local-unknown-src';
        final type = ComicType.fromKey(sourceKey);
        final comicDir = Directory('${localMgr.path}/comic-unknown-1');
        await tester.runAsync(() async {
          await comicDir.create(recursive: true);
          await File('${comicDir.path}/cover.png').writeAsBytes(_kPng1x1);
        });
        final comic = LocalComic(
          id: 'lc-1',
          title: 'Offline Book',
          subtitle: '',
          tags: const [],
          directory: 'comic-unknown-1',
          chapters: null,
          cover: 'cover.png',
          comicType: type,
          downloadedChapters: const [],
          createdAt: DateTime(2026),
        );
        await tester.runAsync(() => localMgr.add(comic));

        final manager = ComicSourceManager();
        final source = _customSource(
          name: 'Resolved Local Source',
          key: sourceKey,
        );
        manager.resetInitializationStateForTesting(hasInitializationError: true);

        addTearDown(() async {
          manager.remove(source.key);
          manager.resetInitializationStateForTesting();
          localMgr.close();
          localFavs.close();
          history.close();
          CacheManager.instance?.close();
          CacheManager.instance = null;
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(const MaterialApp(home: LocalComicsPage()));
        await tester.pumpAndSettle();

        expect(find.text('Offline Book'), findsOneWidget);
        expect(find.textContaining('Unknown:'), findsNothing);

        manager.add(source);
        manager.markInitialized();
        await tester.pumpAndSettle();

        expect(find.textContaining('Resolved Local Source'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );
  });

  group('DelayedProgressIndicator & layout stability (#91 review)', () {
    testWidgets(
      'stays hidden before delay, reveals after delay, and cancels timer on dispose',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: DelayedProgressIndicator()),
          ),
        );
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsNothing);

        await tester.pump(const Duration(milliseconds: 150));
        expect(find.byType(CircularProgressIndicator), findsNothing);

        await tester.pump(
          DelayedProgressIndicator.defaultDelay -
              const Duration(milliseconds: 150),
        );
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        // Unmount before delay elapses must not leave pending timers.
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: DelayedProgressIndicator()),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpWidget(const SizedBox());
        await tester.pump(
          DelayedProgressIndicator.defaultDelay +
              const Duration(milliseconds: 50),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'SearchPage skips initial options animation and renders options on first ready frame',
      (tester) async {
        final prevSearchSources = appdata.settings['searchSources'];
        final prevDefaultTarget = appdata.settings['defaultSearchTarget'];
        final manager = ComicSourceManager();
        final source = _customSource(
          name: 'Steady Source',
          key: 'steady-source',
          search: SearchPageData(
            [
              SearchOptions(
                LinkedHashMap.of({'a': 'Alpha', 'b': 'Beta'}),
                'Sort',
                'select',
                'a',
              ),
            ],
            (keyword, page, options) async => const Res(<Comic>[], subData: 1),
            null,
          ),
        );
        appdata.settings['searchSources'] = ['steady-source'];
        appdata.settings['defaultSearchTarget'] = 'steady-source';
        manager.resetInitializationStateForTesting(isInitializing: true);
        addTearDown(() {
          appdata.settings['searchSources'] = prevSearchSources;
          appdata.settings['defaultSearchTarget'] = prevDefaultTarget;
          manager.remove(source.key);
          manager.resetInitializationStateForTesting();
        });

        await tester.pumpWidget(const MaterialApp(home: SearchPage()));
        await tester.pump();
        final historyBefore = tester.getTopLeft(find.text('Search History'));
        expect(find.byType(CircularProgressIndicator), findsNothing);

        manager.add(source);
        manager.markInitialized();
        await tester.pump();
        final historyAfter = tester.getTopLeft(find.text('Search History'));

        expect(find.text('Steady Source'), findsOneWidget);
        // Options appear on the first ready frame (no 200ms expand animation).
        expect(find.text('Sort'), findsOneWidget);
        expect(find.text('Alpha'), findsOneWidget);
        expect(historyAfter.dy, greaterThanOrEqualTo(historyBefore.dy));
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'SearchPage reserves empty height matching buildEmpty when no sources are configured',
      (tester) async {
        final prevSearchSources = appdata.settings['searchSources'];
        final manager = ComicSourceManager();
        appdata.settings['searchSources'] = <String>[];
        manager.resetInitializationStateForTesting(isInitializing: true);
        addTearDown(() {
          appdata.settings['searchSources'] = prevSearchSources;
          manager.resetInitializationStateForTesting();
        });

        await tester.pumpWidget(const MaterialApp(home: SearchPage()));
        try {
          await tester.pump();
          final historyBefore = tester.getTopLeft(find.text('Search History'));

          manager.markInitialized();
          await tester.pump();
          final historyAfter = tester.getTopLeft(find.text('Search History'));

          expect(find.textContaining('No Search Sources'), findsOneWidget);
          expect(historyAfter.dy, historyBefore.dy);
        } finally {
          await tester.pumpWidget(const SizedBox());
        }
      },
    );

    testWidgets(
      'FavoritesOverview reserves network section height while initializing',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('issue91-overview-height-'),
        ))!;
        App.dataPath = root.path;
        App.cachePath = root.path;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        );
        final prevFavorites = appdata.settings['favorites'];
        final prevFolder = appdata.implicitData['favoriteFolder'];
        final localFavs = LocalFavoritesManager();
        localFavs.close();
        await tester.runAsync(() => localFavs.init());

        final manager = ComicSourceManager();
        final sources = [
          for (var i = 0; i < 4; i++)
            _customSource(
              name: 'Net $i',
              key: 'net-$i',
              favorite: FavoriteData(
                key: 'net-$i',
                title: 'Net Fav $i',
                multiFolder: false,
                loadComic: (page, [folder]) async =>
                    const Res(<Comic>[], subData: 1),
                loadNext: null,
              ),
            ),
        ];
        appdata.settings['favorites'] = [for (var i = 0; i < 4; i++) 'net-$i'];
        appdata.implicitData.remove('favoriteFolder');
        manager.resetInitializationStateForTesting(isInitializing: true);

        addTearDown(() async {
          appdata.settings['favorites'] = prevFavorites;
          if (prevFolder == null) {
            appdata.implicitData.remove('favoriteFolder');
          } else {
            appdata.implicitData['favoriteFolder'] = prevFolder;
          }
          for (final s in sources) {
            manager.remove(s.key);
          }
          manager.resetInitializationStateForTesting();
          localFavs.close();
          await tester.runAsync(() => root.delete(recursive: true));
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: const Scaffold(body: FavoritesPage()),
          ),
        );
        await tester.pump();
        final loadingIndicator = tester.getRect(
          find.byType(DelayedProgressIndicator),
        );

        for (final s in sources) {
          manager.add(s);
        }
        manager.markInitialized();
        await tester.pumpAndSettle();

        final firstFav = tester.getRect(find.text('Net Fav 0').last);
        final lastFav = tester.getRect(find.text('Net Fav 3').last);
        final loadedHeight = lastFav.bottom - firstFav.top;
        expect(loadingIndicator.height, greaterThanOrEqualTo(loadedHeight));
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
