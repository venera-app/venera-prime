import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorite_settings.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/follow_updates.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/read_later.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/pages/comic_details_page/comic_page.dart';
import 'package:venera/pages/follow_updates_page.dart';
import 'package:venera/pages/settings/settings_page.dart';
import 'package:venera/utils/latest_chapter.dart';
import 'package:venera/utils/translations.dart';

import 'support/test_translations.dart';

class _TestComicSource implements ComicSource {
  _TestComicSource(this.key);

  @override
  final String key;

  @override
  String get name => '拷贝漫画';

  @override
  bool get enableTagsTranslate => false;

  @override
  bool get isLogged => false;

  @override
  FavoriteData? get favoriteData => null;

  @override
  CommentsLoader? get commentsLoader => null;

  @override
  Null get loadComicThumbnail => null;

  @override
  Map<String, Map<String, String>>? get translations => null;

  String updateTime = '2026-12-26';
  Map<String, dynamic> chapters = {
    'c1': '第1话',
    'c2': '第2话',
  };
  Map<String, List<String>> tags = {
    '状态': ['连载中'],
  };
  String cover = '';

  @override
  LoadComicFunc get loadComicInfo => (id) async {
    return Res(
      ComicDetails.fromJson({
        'title': 'Test Comic',
        'cover': cover,
        'tags': tags,
        'sourceKey': key,
        'comicId': id,
        'updateTime': updateTime,
        'chapters': chapters,
      }),
    );
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(AppTranslation.init);

  late Directory root;
  late Map<String, dynamic> snapshot;
  late _TestComicSource source;
  var seq = 0;

  Future<void> setupEnv(WidgetTester tester) async {
    snapshot = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(appdata.toJson())),
    );
    root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('prime-fav-enhancements-'),
    ))!;
    App.dataPath = root.path;
    App.cachePath = '${root.path}/cache';
    Directory(App.cachePath).createSync();
    final localDir = Directory('${root.path}/local')..createSync();
    File('${root.path}/local_path').writeAsStringSync(localDir.path);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => root.path,
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      (call) async => call.method == 'isMaximized' ? false : null,
    );
    appdata.settings['webdav'] = [];
    appdata.settings['language'] = 'zh-CN';
    appdata.settings['defaultFavoriteFolder'] = null;
    appdata.settings['quickFavorite'] = null;
    appdata.settings['followUpdatesFolder'] = null;
    appdata.settings['followUpdatesDisabled'] = false;
    appdata.settings['favoriteButtonAction'] = 'openPanelWithDefault';
    appdata.settings['newChapterBadgeMode'] = 'followOnly';
    appdata.settings['comicChapterOrder'] = <String, dynamic>{};
    appdata.settings['comicChapterReadingOrder'] = <String, dynamic>{};
    appdata.settings['detectedChapterReadingOrder'] = <String, dynamic>{};
    appdata.settings['autoCloseFavoritePanel'] = false;

    LocalFavoritesManager().close();
    HistoryManager().close();
    LocalManager().close();
    ReadLaterManager().close();
    await tester.runAsync(() async {
      await LocalFavoritesManager().init();
      await HistoryManager().init();
      await LocalManager().init();
      await ReadLaterManager().init();
    });

    final img = File('${root.path}/cover.png')
      ..writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLttAAAAABJRU5ErkJggg==',
        ),
      );
    source = _TestComicSource('fav-enhance-${seq++}')
      ..cover = 'file://${img.path}';
    ComicSourceManager().add(source);
  }

  Future<void> teardownEnv(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 100));
    ComicSourceManager().remove(source.key);
    LocalFavoritesManager().close();
    HistoryManager().close();
    LocalManager().close();
    ReadLaterManager().close();
    appdata.restoreMemorySnapshot(snapshot);
    await tester.runAsync(() => root.delete(recursive: true));
  }

  testWidgets('ensureDefaultFolders creates short folders and preserves user config', (
    tester,
  ) async {
    await setupEnv(tester);
    try {
      final manager = LocalFavoritesManager();
      manager.ensureDefaultFolders(save: false);

      expect(appdata.settings['defaultFavoriteFolder'], '默认收藏');
      expect(appdata.settings['quickFavorite'], '默认收藏');
      expect(appdata.settings['followUpdatesFolder'], '追更');
      expect(manager.folderNames, containsAll(['默认收藏', '追更']));

      // Renaming keeps settings synchronized.
      await tester.runAsync(() async {
        manager.rename('默认收藏', '我的收藏');
        await appdata.saveData(false);
        manager.rename('追更', '我的追更');
        await appdata.saveData(false);
      });
      expect(appdata.settings['defaultFavoriteFolder'], '我的收藏');
      expect(appdata.settings['quickFavorite'], '我的收藏');
      expect(appdata.settings['followUpdatesFolder'], '我的追更');

      // Existing user config is not overwritten on subsequent init.
      manager.ensureDefaultFolders(save: false);
      expect(appdata.settings['defaultFavoriteFolder'], '我的收藏');
      expect(appdata.settings['followUpdatesFolder'], '我的追更');

      // Explicitly disabling follow updates is respected across restarts.
      await tester.runAsync(() async {
        FollowUpdatesService.disable();
        await appdata.saveData(false);
      });
      expect(appdata.settings['followUpdatesFolder'], isNull);
      expect(appdata.settings[FavoriteSettings.followDisabledKey], isTrue);
      manager.ensureDefaultFolders(save: false);
      expect(appdata.settings['followUpdatesFolder'], isNull);
    } finally {
      await teardownEnv(tester);
    }
  });

  testWidgets('resolveLatestChapter handles ascending, descending, and added diffs', (
    tester,
  ) async {
    await setupEnv(tester);
    try {
      final asc = ComicDetails.fromJson({
        'title': 'Asc',
        'cover': '',
        'tags': <String, dynamic>{},
        'sourceKey': source.key,
        'comicId': 'asc',
        'chapters': {'1': '第1话', '2': '第2话', '195': '第195话'},
      });
      expect(resolveLatestChapter(asc).title, '第195话');
      expect(resolveLatestChapter(asc).id, '195');

      final desc = ComicDetails.fromJson({
        'title': 'Desc',
        'cover': '',
        'tags': <String, dynamic>{},
        'sourceKey': source.key,
        'comicId': 'desc',
        'chapters': {'195': '第195话', '2': '第2话', '1': '第1话'},
      });
      expect(resolveLatestChapter(desc).title, '第195话');
      expect(resolveLatestChapter(desc).id, '195');

      final diff = resolveLatestChapter(
        asc,
        previousChapterIds: {'1', '2'},
      );
      expect(diff.title, '第195话');
      expect(diff.addedIds, ['195']);
    } finally {
      await teardownEnv(tester);
    }
  });

  testWidgets(
    'follow update appends chapter name to description and persists unread until read',
    (tester) async {
      await setupEnv(tester);
      try {
        final manager = LocalFavoritesManager();
        manager.ensureDefaultFolders(save: false);
        final followFolder = appdata.settings['followUpdatesFolder'] as String;
        final type = ComicType.fromKey(source.key);

        manager.addComicWithMetadata(
          followFolder,
          FavoriteItem(
            id: '100',
            name: 'Copy Comic',
            coverPath: source.cover,
            author: 'Author',
            type: type,
            tags: const [],
          ),
          metadata: const FavoriteUpdateMetadata(
            updateTime: '2026-12-20',
            chapterIds: ['c1', 'c2'],
            latestChapterName: '第2话',
          ),
        );

        source.updateTime = '2026-12-26';
        source.chapters = {'c1': '第1话', 'c2': '第2话', 'c195': '第195话'};

        final infoBefore = manager.getFollowUpdateInfo('100', type)!;
        final res = (await tester.runAsync(
          () => updateComic(infoBefore, followFolder),
        ))!;
        expect(res.updated, isTrue);

        final updated = manager.getFollowUpdateInfo('100', type)!;
        expect(updated.hasNewUpdate, isTrue);
        expect(updated.latestChapterName, '第195话');
        expect(updated.newChapterIds, {'c195'});
        expect(updated.description, '2026-12-26 | 拷贝漫画 | 第195话');

        // Recheck must preserve unread flag and newChapterIds.
        final recheck = (await tester.runAsync(
          () => updateComic(updated, followFolder),
        ))!;
        expect(recheck.updated, isFalse);
        final afterRecheck = manager.getFollowUpdateInfo('100', type)!;
        expect(afterRecheck.hasNewUpdate, isTrue);
        expect(afterRecheck.newChapterIds, {'c195'});

        // Reading clears unread flag and newChapterIds.
        manager.onRead('100', type);
        final afterRead = manager.getFollowUpdateInfo('100', type)!;
        expect(afterRead.hasNewUpdate, isFalse);
        expect(afterRead.newChapterIds, isEmpty);

        // Non-first-group unread update name survives a quiet recheck.
        source.chapters = {
          '默认': {'g1': '第1话', 'g2': '第2话'},
          '单行本': {'v1': '第1卷'},
        };
        manager.addComicWithMetadata(
          followFolder,
          FavoriteItem(
            id: '101',
            name: 'Grouped Comic',
            coverPath: source.cover,
            author: 'Author',
            type: type,
            tags: const [],
          ),
          metadata: const FavoriteUpdateMetadata(
            updateTime: '2026-12-20',
            chapterIds: ['g1', 'g2', 'v1'],
            latestChapterName: '第2话',
          ),
        );
        source.chapters = {
          '默认': {'g1': '第1话', 'g2': '第2话'},
          '单行本': {'v1': '第1卷', 'v2': '第2卷'},
        };
        final groupedBefore = manager.getFollowUpdateInfo('101', type)!;
        expect(
          (await tester.runAsync(() => updateComic(groupedBefore, followFolder)))!
              .updated,
          isTrue,
        );
        final groupedUpdated = manager.getFollowUpdateInfo('101', type)!;
        expect(groupedUpdated.latestChapterName, '第2卷');
        expect(groupedUpdated.description, '2026-12-26 | 拷贝漫画 | 第2卷');

        // Quiet recheck must not overwrite unread '第2卷' with first-group '第2话'.
        expect(
          (await tester.runAsync(
                () => updateComic(groupedUpdated, followFolder),
              ))!
              .updated,
          isFalse,
        );
        final groupedAfterRecheck = manager.getFollowUpdateInfo('101', type)!;
        expect(groupedAfterRecheck.latestChapterName, '第2卷');
        expect(groupedAfterRecheck.hasNewUpdate, isTrue);
      } finally {
        await teardownEnv(tester);
      }
    },
  );

  Future<void> pumpComicPage(WidgetTester tester, String comicId) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.rootNavigatorKey,
        builder: (context, child) => WindowFrame(child!),
        home: ComicPage(
          key: UniqueKey(),
          id: comicId,
          sourceKey: source.key,
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'comic page favorite tap opens panel with default pre-selected and disables long press',
    (tester) async {
      await setupEnv(tester);
      try {
        final manager = LocalFavoritesManager();
        manager.ensureDefaultFolders(save: false);
        final type = ComicType.fromKey(source.key);

        await pumpComicPage(tester, '200');

        final favBtn = find.text('Favorite'.tl);
        expect(favBtn, findsOneWidget);

        // Favorite action button must not register a long-press handler.
        final favInkWell = tester.widget<InkWell>(
          find.ancestor(of: favBtn, matching: find.byType(InkWell)).first,
        );
        expect(favInkWell.onLongPress, isNull);

        // Tap opens sidebar and pre-selects default folder.
        await tester.tap(favBtn);
        await tester.pumpAndSettle();
        expect(manager.comicExists('默认收藏', '200', type), isTrue);
        expect(find.byType(CheckboxListTile), findsNWidgets(2));

        // User can also select the follow folder in the panel.
        await tester.tap(find.widgetWithText(CheckboxListTile, '追更'));
        await tester.pumpAndSettle();
        expect(manager.comicExists('追更', '200', type), isTrue);
      } finally {
        await teardownEnv(tester);
      }
    },
  );

  testWidgets(
    'comic page direct favorite mode toggles default folder without opening panel',
    (tester) async {
      await setupEnv(tester);
      try {
        final manager = LocalFavoritesManager();
        manager.ensureDefaultFolders(save: false);
        appdata.settings['favoriteButtonAction'] = 'direct';
        final type = ComicType.fromKey(source.key);

        await pumpComicPage(tester, '201');
        final favBtn = find.text('Favorite'.tl);

        await tester.tap(favBtn);
        await tester.pumpAndSettle();
        expect(manager.comicExists('默认收藏', '201', type), isTrue);
        expect(find.byType(CheckboxListTile), findsNothing);

        // Second tap toggles off from default folder.
        await tester.tap(favBtn);
        await tester.pumpAndSettle();
        expect(manager.comicExists('默认收藏', '201', type), isFalse);

        // Even in direct mode, the More menu provides access to all folders.
        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pumpAndSettle();
        await tester.tap(find.text('选择收藏夹'));
        await tester.pumpAndSettle();
        expect(find.byType(CheckboxListTile), findsNWidgets(2));
      } finally {
        await teardownEnv(tester);
      }
    },
  );

  testWidgets(
    'comic page shows Following in status and red NEW! badge on latest chapter',
    (tester) async {
      await setupEnv(tester);
      try {
        final manager = LocalFavoritesManager();
        manager.ensureDefaultFolders(save: false);
        final followFolder = appdata.settings['followUpdatesFolder'] as String;
        final type = ComicType.fromKey(source.key);

        source.chapters = {'c1': '第1话', 'c2': '第2话', 'c3': '第3话'};

        // Not following yet: no Following tag and no NEW! badge in followOnly mode.
        await pumpComicPage(tester, '300');
        expect(find.text('追更中'), findsNothing);
        expect(find.byKey(const Key('chapter-new-badge')), findsNothing);

        // Switching to all mode displays NEW! on latest unread chapter.
        appdata.settings['newChapterBadgeMode'] = 'all';
        await pumpComicPage(tester, '300');
        expect(find.byKey(const Key('chapter-new-badge')), findsOneWidget);

        // Back to followOnly mode + add to follow folder with unread new chapter.
        appdata.settings['newChapterBadgeMode'] = 'followOnly';
        manager.addComicWithMetadata(
          followFolder,
          FavoriteItem(
            id: '300',
            name: 'Test Comic',
            coverPath: source.cover,
            author: '',
            type: type,
            tags: const [],
          ),
          metadata: const FavoriteUpdateMetadata(
            updateTime: '2026-12-20',
            chapterIds: ['c1', 'c2'],
            latestChapterName: '第2话',
          ),
        );
        manager.updateUpdateTime(
          followFolder,
          '300',
          type,
          '2026-12-26',
          chapterIds: ['c1', 'c2', 'c3'],
          latestChapterName: '第3话',
          newChapterIds: ['c3'],
        );

        await pumpComicPage(tester, '300');
        expect(find.text('连载中'), findsOneWidget);
        expect(find.text('追更中'), findsOneWidget);
        expect(find.byKey(const Key('chapter-new-badge')), findsOneWidget);

        // Opening comic page alone does NOT clear hasNewUpdate.
        expect(manager.getFollowUpdateInfo('300', type)!.hasNewUpdate, isTrue);

        // Once read, NEW! disappears while Following status stays.
        manager.onRead('300', type);
        await pumpComicPage(tester, '300');
        expect(find.text('追更中'), findsOneWidget);
        expect(find.byKey(const Key('chapter-new-badge')), findsNothing);

        // Source without a status tag still renders Status + Following when following.
        source.tags = {};
        await pumpComicPage(tester, '300');
        expect(find.text('状态'), findsOneWidget);
        expect(find.text('追更中'), findsOneWidget);

        // Grouped chapters only mark the comic's single latest chapter in all mode.
        source.chapters = {
          '默认': {'g1': '第1话', 'g2': '第2话'},
          '单行本': {'v1': '第1卷'},
        };
        appdata.settings['newChapterBadgeMode'] = 'all';
        await pumpComicPage(tester, '301');
        expect(find.byKey(const Key('chapter-new-badge')), findsOneWidget);
        await tester.tap(find.text('单行本'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('chapter-new-badge')), findsNothing);

        // openPanel mode does NOT pre-select default folder.
        appdata.settings['favoriteButtonAction'] = 'openPanel';
        await pumpComicPage(tester, '302');
        await tester.tap(find.text('Favorite'.tl));
        await tester.pumpAndSettle();
        expect(manager.comicExists('默认收藏', '302', type), isFalse);
      } finally {
        await teardownEnv(tester);
      }
    },
  );

  test(
    'deleting follow folder disables auto-recreation and syncData migrates quickFavorite',
    () async {
      await ensureTestTranslations();
      final root = await Directory.systemTemp.createTemp('fav-follow-del-');
      App.dataPath = root.path;
      App.cachePath = root.path;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => root.path,
          );
      final prevDefault = appdata.settings[FavoriteSettings.defaultFolderKey];
      final prevLegacy =
          appdata.settings[FavoriteSettings.legacyQuickFavoriteKey];
      final prevFollow = appdata.settings[FavoriteSettings.followFolderKey];
      final prevDisabled = appdata.settings[FavoriteSettings.followDisabledKey];
      await LocalFavoritesManager().init();
      addTearDown(() async {
        await appdata.saveData(false);
        LocalFavoritesManager().close();
        appdata.settings[FavoriteSettings.defaultFolderKey] = prevDefault;
        appdata.settings[FavoriteSettings.legacyQuickFavoriteKey] = prevLegacy;
        appdata.settings[FavoriteSettings.followFolderKey] = prevFollow;
        appdata.settings[FavoriteSettings.followDisabledKey] = prevDisabled;
        if (root.existsSync()) await root.delete(recursive: true);
      });

      final manager = LocalFavoritesManager();
      FavoriteSettings.setFollowFolder(null);
      FavoriteSettings.setFollowDisabled(false);
      manager.ensureDefaultFolders(save: false);
      final followFolder = FavoriteSettings.followFolder!;
      expect(manager.existsFolder(followFolder), isTrue);

      manager.deleteFolder(followFolder);
      expect(FavoriteSettings.followFolder, isNull);
      expect(FavoriteSettings.followDisabled, isTrue);

      // Restarting should not recreate the deleted follow folder.
      manager.ensureDefaultFolders(save: false);
      expect(FavoriteSettings.followFolder, isNull);
      expect(manager.existsFolder(followFolder), isFalse);

      // WebDAV syncData migrates legacy quickFavorite into defaultFavoriteFolder.
      appdata.settings[FavoriteSettings.defaultFolderKey] = null;
      appdata.settings[FavoriteSettings.legacyQuickFavoriteKey] = null;
      appdata.syncData(
        {
          'settings': {
            FavoriteSettings.legacyQuickFavoriteKey: 'Legacy Fav',
          },
        },
        persist: false,
      );
      expect(FavoriteSettings.defaultFolder, 'Legacy Fav');
      expect(
        appdata.settings[FavoriteSettings.defaultFolderKey],
        'Legacy Fav',
      );
    },
  );

  testWidgets(
    'LocalFavoritesSettings places delete invalid local favorites at the bottom',
    (tester) async {
      await ensureTestTranslations();
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('local-fav-settings-'),
      ))!;
      App.dataPath = root.path;
      App.cachePath = root.path;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => root.path,
      );
      await tester.runAsync(() => LocalFavoritesManager().init());
      addTearDown(() async {
        LocalFavoritesManager().close();
        await tester.runAsync(() async {
          if (root.existsSync()) await root.delete(recursive: true);
        });
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: LocalFavoritesSettings()),
        ),
      );
      await tester.pumpAndSettle();

      final scrollable = find.byType(Scrollable).first;
      final clickFavFinder = find.text('Click favorite'.tl);
      final deleteInvalidFinder = find.text(
        'Delete all unavailable local favorite items'.tl,
      );

      await tester.scrollUntilVisible(
        deleteInvalidFinder,
        200,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();

      expect(clickFavFinder, findsOneWidget);
      expect(deleteInvalidFinder, findsOneWidget);
      expect(
        tester.getTopLeft(deleteInvalidFinder).dy,
        greaterThan(tester.getTopLeft(clickFavFinder).dy),
        reason: 'Delete invalid local favorites must appear at the very bottom',
      );
    },
  );
}
