import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/pages/local_comics_page.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/translations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final pngBytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLttAAAAABJRU5ErkJggg==',
  );

  test('LocalSortType.fromString defaults to timeDesc', () {
    expect(LocalSortType.fromString('unknown'), LocalSortType.timeDesc);
    expect(LocalSortType.fromString('time_desc'), LocalSortType.timeDesc);
    expect(LocalSortType.fromString('time_asc'), LocalSortType.timeAsc);
    expect(LocalSortType.fromString('name'), LocalSortType.name);
  });

  test(
    'getComics/getRecent/search order by last read, then createdAt, then local id',
    () async {
      final temp = await Directory.systemTemp.createTemp('local-sort-unit-');
      final storage = Directory('${temp.path}/storage')..createSync();
      App.dataPath = temp.path;
      App.cachePath = '${temp.path}/cache';
      Directory(App.cachePath).createSync();
      File('${temp.path}/local_path').writeAsStringSync(storage.path);

      final local = LocalManager();
      final history = HistoryManager();
      local.close();
      history.close();
      try {
        await local.init();
        await history.init();

        LocalComic makeComic(String id, String title, DateTime createdAt) =>
            LocalComic(
              id: id,
              title: title,
              subtitle: '',
              tags: const [],
              directory: 'dir_$id',
              chapters: null,
              cover: 'cover.png',
              comicType: ComicType.local,
              downloadedChapters: const [],
              createdAt: createdAt,
            );

        final oldRead = makeComic('1', 'Old Read', DateTime(2026, 1, 1, 10, 0));
        final dlEarlier = makeComic(
          '2',
          'Download Earlier',
          DateTime(2026, 1, 2, 10, 0),
        );
        final dlLater = makeComic(
          '3',
          'Download Later',
          DateTime(2026, 1, 3, 10, 0),
        );
        final sameBatchA = makeComic(
          '4',
          'Import A',
          DateTime(2026, 1, 5, 10, 0),
        );
        final sameBatchB = makeComic(
          '5',
          'Import B',
          DateTime(2026, 1, 5, 10, 0),
        );

        for (final comic in [
          oldRead,
          dlEarlier,
          dlLater,
          sameBatchA,
          sameBatchB,
        ]) {
          await local.add(comic);
        }

        // Read the oldest comic on Jan 4 (between dlLater and sameBatch).
        history.addHistory(
          History.fromModel(
            model: oldRead,
            ep: 1,
            page: 2,
            time: DateTime(2026, 1, 4, 12, 30),
          ),
        );

        expect(
          local.getComics(LocalSortType.timeDesc).map((c) => c.id).toList(),
          ['5', '4', '1', '3', '2'],
        );
        expect(
          local.getRecent().map((c) => c.id).toList(),
          ['5', '4', '1', '3', '2'],
        );
        expect(
          local.getComics(LocalSortType.timeAsc).map((c) => c.id).toList(),
          ['2', '3', '1', '4', '5'],
        );
        expect(
          local.search('Download', sortType: LocalSortType.timeDesc).map((c) => c.id).toList(),
          ['3', '2'],
        );

        // Reading comic 2 right now moves it straight to the top.
        history.addHistory(
          History.fromModel(
            model: dlEarlier,
            ep: 1,
            page: 1,
            time: DateTime(2026, 1, 6, 8, 15),
          ),
        );
        expect(local.getRecent().first.id, '2');
        expect(local.getComics(LocalSortType.timeDesc).first.id, '2');

        // Ties across timestamps and non-local IDs break by title ascending.
        final tieTime = DateTime(2026, 1, 7, 9, 0);
        await local.add(
          LocalComic(
            id: 'z',
            title: 'Zeta',
            subtitle: '',
            tags: const [],
            directory: 'dir_z',
            chapters: null,
            cover: 'cover.png',
            comicType: ComicType(999),
            downloadedChapters: const [],
            createdAt: tieTime,
          ),
        );
        await local.add(
          LocalComic(
            id: 'a',
            title: 'Alpha',
            subtitle: '',
            tags: const [],
            directory: 'dir_a',
            chapters: null,
            cover: 'cover.png',
            comicType: ComicType(999),
            downloadedChapters: const [],
            createdAt: tieTime,
          ),
        );
        final times = history.getAllTimes();
        expect(times[(oldRead.id, oldRead.comicType.value)], isNotNull);
        expect(
          local
              .getComics(LocalSortType.timeDesc, historyTimes: times)
              .take(2)
              .map((c) => c.title)
              .toList(),
          ['Alpha', 'Zeta'],
        );
      } finally {
        local.close();
        history.close();
        await temp.delete(recursive: true);
      }
    },
  );

  testWidgets(
    'LocalComicsPage defaults to timeDesc, lists Date Desc/Date/Name, and displays dates',
    (tester) async {
      final temp = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('local-sort-ui-'),
      ))!;
      final storage = Directory('${temp.path}/storage');
      await tester.runAsync(() async {
        storage.createSync(recursive: true);
        Directory('${temp.path}/cache').createSync(recursive: true);
        for (final dir in ['d1', 'd2']) {
          Directory('${storage.path}/$dir').createSync();
          File('${storage.path}/$dir/cover.png').writeAsBytesSync(pngBytes);
        }
        App.dataPath = temp.path;
        App.cachePath = '${temp.path}/cache';
        await File('${temp.path}/local_path').writeAsString(storage.path);
      });
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => temp.path,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'),
        (call) async => call.method == 'isMaximized' ? false : null,
      );

      final local = LocalManager();
      final history = HistoryManager();
      final favorites = LocalFavoritesManager();
      final prevSort = appdata.implicitData['local_sort'];
      final prevCustom = appdata.implicitData['local_custom_order'];
      final prevMode = appdata.settings['comicDisplayMode'];
      appdata.implicitData.remove('local_sort');
      appdata.implicitData['local_custom_order'] = false;
      appdata.settings['comicDisplayMode'] = 'brief';
      await AppTranslation.init();

      final unreadTime = DateTime(2026, 2, 10, 9, 5);
      final readCreatedTime = DateTime(2026, 1, 1, 8, 0);
      final readHistoryTime = DateTime(2026, 3, 15, 14, 25);

      await tester.runAsync(() async {
        local.close();
        history.close();
        favorites.close();
        await local.init();
        await history.init();
        await favorites.init();

        final readComic = LocalComic(
          id: '1',
          title: 'Read Older Download',
          subtitle: '',
          descriptionText: 'Archive note',
          tags: const [],
          directory: 'd1',
          chapters: null,
          cover: 'cover.png',
          comicType: ComicType.local,
          downloadedChapters: const [],
          createdAt: readCreatedTime,
        );
        final unreadComic = LocalComic(
          id: '2',
          title: 'Unread Newer Download',
          subtitle: '',
          tags: const [],
          directory: 'd2',
          chapters: null,
          cover: 'cover.png',
          comicType: ComicType.local,
          downloadedChapters: const [],
          createdAt: unreadTime,
        );
        await local.add(readComic);
        await local.add(unreadComic);
        history.addHistory(
          History.fromModel(
            model: readComic,
            ep: 1,
            page: 3,
            time: readHistoryTime,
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
        if (prevSort == null) {
          appdata.implicitData.remove('local_sort');
        } else {
          appdata.implicitData['local_sort'] = prevSort;
        }
        appdata.implicitData['local_custom_order'] = prevCustom;
        appdata.settings['comicDisplayMode'] = prevMode;
        local.close();
        history.close();
        favorites.close();
        await tester.runAsync(() => temp.delete(recursive: true));
      });

      await tester.pumpWidget(
        const MaterialApp(home: LocalComicsPage()),
      );
      await tester.pumpAndSettle();

      // Read comic (Mar 15) appears before unread comic (Feb 10).
      final readY = tester.getTopLeft(find.text('Read Older Download')).dy;
      final unreadY = tester.getTopLeft(find.text('Unread Newer Download')).dy;
      final readX = tester.getTopLeft(find.text('Read Older Download')).dx;
      final unreadX = tester.getTopLeft(find.text('Unread Newer Download')).dx;
      expect(readY < unreadY || (readY == unreadY && readX < unreadX), isTrue);

      // Concrete formatted dates are visible without mutating LocalComic.description.
      // When descriptionText is non-empty, date appears on the first line above it.
      expect(find.text(History.formatTime(readHistoryTime)), findsOneWidget);
      expect(find.text('Archive note'), findsOneWidget);
      expect(find.text(History.formatTime(unreadTime)), findsOneWidget);
      expect(local.find('1', ComicType.local)!.description, 'Archive note');
      expect(local.find('2', ComicType.local)!.description, isEmpty);

      // Sort dialog order is Date Desc -> Date -> Name.
      await tester.tap(find.byIcon(Icons.sort));
      await tester.pumpAndSettle();
      final dateDescY = tester.getTopLeft(find.text('Date Desc')).dy;
      final dateY = tester.getTopLeft(find.text('Date')).dy;
      final nameY = tester.getTopLeft(find.text('Name')).dy;
      expect(dateDescY, lessThan(dateY));
      expect(dateY, lessThan(nameY));
    },
  );
}
