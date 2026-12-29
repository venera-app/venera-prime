import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/read_later.dart';
import 'package:venera/pages/local_comics_page.dart';
import 'package:venera/pages/reader/reader.dart';
import 'package:venera/utils/io.dart';
import 'reader_page_margin_test.dart' as fixture;

void main() {
  testWidgets(
    'local library shows size, manages categories and opens a downloaded chapter directly',
    (tester) async {
      await fixture.openReader(tester, 'galleryLeftToRight');
      await tester.pumpWidget(const SizedBox());
      await fixture.settle(tester);
      final local = LocalManager();
      final comic = local.getComics(LocalSortType.name).single;
      await tester.runAsync(() async {
        for (final id in ['first', 'second']) {
          Directory('${comic.baseDir}/$id').createSync();
          File('${comic.baseDir}/1.png').copySync('${comic.baseDir}/$id/1.png');
        }
        await local.add(
          LocalComic(
            id: comic.id,
            title: comic.title,
            subtitle: '',
            tags: [],
            directory: comic.directory,
            chapters: ComicChapters({
              'first': 'First chapter',
              'second': 'Second chapter',
            }),
            cover: comic.cover,
            comicType: ComicType.local,
            downloadedChapters: ['first', 'second'],
            createdAt: comic.createdAt,
          ),
        );
      });
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          builder: (context, child) => WindowFrame(child!),
          home: const LocalComicsPage(),
        ),
      );
      await fixture.settle(tester);
      expect(find.textContaining('Local · '), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byType(MenuButton).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('New folder'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Offline');
      await tester.tap(find.text('Save'));
      await fixture.settle(tester);
      expect(local.library.folders.single.name, 'Offline');
      await tester.longPress(find.text('Margin test'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(MenuButton).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Move to folder'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(SimpleDialog),
          matching: find.text('Offline'),
        ),
      );
      await fixture.settle(tester);
      expect(
        local.library.placements[(comic.id, 0)]?.folder,
        local.library.folders.single.id,
      );
      // Exit selection, filter the category, then open its downloaded chapter.
      await tester.tap(find.byIcon(Icons.close).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Offline'));
      await fixture.settle(tester);
      await tester.tap(find.text('Margin test'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Second chapter'));
      await fixture.settle(tester);
      expect(tester.widget<Reader>(find.byType(Reader)).initialChapter, 2);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await fixture.settle(tester);
    },
  );

  testWidgets(
    'cached comic size survives notifyListeners until downloaded chapters change',
    (tester) async {
      await fixture.openReader(tester, 'galleryLeftToRight');
      await tester.pumpWidget(const SizedBox());
      await fixture.settle(tester);
      LocalComicsPage.clearSizeCache();
      addTearDown(LocalComicsPage.clearSizeCache);
      final local = LocalManager();
      final baseComic = local.getComics(LocalSortType.name).single;
      LocalComic makeComic(List<String> downloaded) => LocalComic(
        id: baseComic.id,
        title: baseComic.title,
        subtitle: '',
        tags: [],
        directory: baseComic.directory,
        chapters: ComicChapters({
          'first': 'First chapter',
          'second': 'Second chapter',
        }),
        cover: baseComic.cover,
        comicType: ComicType.local,
        downloadedChapters: downloaded,
        createdAt: baseComic.createdAt,
      );
      late int initialBytes;
      await tester.runAsync(() async {
        Directory('${baseComic.baseDir}/first').createSync();
        File(
          '${baseComic.baseDir}/1.png',
        ).copySync('${baseComic.baseDir}/first/1.png');
        await local.add(makeComic(['first']));
        initialBytes = await readDirectorySize(baseComic.baseDir);
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          builder: (context, child) => WindowFrame(child!),
          home: const LocalComicsPage(),
        ),
      );
      Future<void> pumpUntilText(String text) async {
        final finder = find.textContaining(text);
        for (var i = 0; i < 40 && finder.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
      }

      final initialLabel = bytesToReadableString(initialBytes);
      await pumpUntilText('Local · $initialLabel');
      expect(find.textContaining('Local · $initialLabel'), findsOneWidget);

      // Write extra bytes without changing downloadedChapters and notify listeners.
      late int updatedBytes;
      await tester.runAsync(() async {
        final extraFile = File('${baseComic.baseDir}/extra.bin');
        extraFile.writeAsBytesSync(List<int>.filled(4096, 7));
        updatedBytes = initialBytes + 4096;
        local.notifyListeners();
      });
      await fixture.settle(tester);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      expect(find.textContaining('Local · $initialLabel'), findsOneWidget);

      // Changing downloadedChapters invalidates the size cache key and recomputes.
      await tester.runAsync(() async {
        await local.add(makeComic(['first', 'second']));
      });
      final updatedLabel = bytesToReadableString(updatedBytes);
      await pumpUntilText('Local · $updatedLabel');
      expect(find.textContaining('Local · $updatedLabel'), findsOneWidget);

      // Reopening LocalComicsPage after clearing memory cache restores from implicitData.
      await tester.runAsync(() async {
        File('${baseComic.baseDir}/after_cache.bin')
            .writeAsBytesSync(List<int>.filled(8192, 9));
      });
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      LocalComicsPage.clearSizeMemoryCacheForTest();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          builder: (context, child) => WindowFrame(child!),
          home: const LocalComicsPage(),
        ),
      );
      await pumpUntilText('Local · $updatedLabel');
      expect(find.textContaining('Local · $updatedLabel'), findsOneWidget);

      // Failed size calculation retries on the next update() once directory returns.
      final backupDir = '${baseComic.baseDir}_bak';
      await tester.runAsync(() async {
        Directory(baseComic.baseDir).renameSync(backupDir);
        local.remove(baseComic.id, baseComic.comicType);
        await local.add(makeComic(['first', 'second']));
      });
      await pumpUntilText('Unavailable');
      expect(find.textContaining('Unavailable'), findsOneWidget);
      await tester.runAsync(() async {
        Directory(backupDir).renameSync(baseComic.baseDir);
        local.notifyListeners();
      });
      final finalLabel = bytesToReadableString(updatedBytes + 8192);
      await pumpUntilText('Local · $finalLabel');
      expect(find.textContaining('Local · $finalLabel'), findsOneWidget);

      expect(appdata.implicitData['local_comic_sizes'], isA<Map>());
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await fixture.settle(tester);
    },
  );

  test('getSafDirectorySize invokes flutter_saf/metadata directorySize', () async {
    const channel = MethodChannel('flutter_saf/metadata');
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.arguments == 'android://missing') return null;
      return 123456;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    expect(await getSafDirectorySize('android://comic/a'), 123456);
    expect(await getSafDirectorySize('android://missing'), isNull);
    expect(calls.map((c) => c.method).toList(), [
      'directorySize',
      'directorySize',
    ]);
    expect(calls.map((c) => c.arguments).toList(), [
      'android://comic/a',
      'android://missing',
    ]);
  });

  testWidgets(
    'top menu and multi-select menu rebuild venera_chapters.json with mode dialog',
    (tester) async {
      await fixture.openReader(tester, 'galleryLeftToRight');
      await tester.pumpWidget(const SizedBox());
      await fixture.settle(tester);
      await tester.runAsync(() async {
        await ReadLaterManager().init();
      });
      addTearDown(() => ReadLaterManager().close());
      final local = LocalManager();
      final comic = local.getComics(LocalSortType.name).single;
      final mapFile = File('${comic.baseDir}/${LocalManager.chapterMapFileName}');
      await tester.runAsync(() async {
        for (final id in ['first', 'second']) {
          Directory('${comic.baseDir}/$id').createSync();
          File('${comic.baseDir}/1.png').copySync('${comic.baseDir}/$id/1.png');
        }
        await local.add(
          LocalComic(
            id: comic.id,
            title: comic.title,
            subtitle: '',
            tags: [],
            directory: comic.directory,
            chapters: const ComicChapters({
              'second': 'Chapter Two',
              'first': 'Chapter One',
            }),
            cover: comic.cover,
            comicType: ComicType.local,
            downloadedChapters: const ['first', 'second'],
            createdAt: comic.createdAt,
          ),
        );
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          builder: (context, child) => OverlayWidget(WindowFrame(child!)),
          home: const LocalComicsPage(),
        ),
      );
      await fixture.settle(tester);

      Future<void> waitForAsyncFile(bool Function() predicate) async {
        for (var i = 0; i < 40; i++) {
          if (predicate()) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      // Top ... menu -> Fill missing only creates venera_chapters.json.
      await tester.tap(find.byType(MenuButton).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-rebuild-chapter-index')));
      await tester.pumpAndSettle();
      expect(find.text('Fill missing only'), findsOneWidget);
      expect(find.text('Overwrite all'), findsOneWidget);
      await tester.tap(find.text('Confirm'));
      await tester.pump();
      await waitForAsyncFile(() => mapFile.existsSync());
      await fixture.settle(tester);
      expect(mapFile.existsSync(), isTrue);
      var parsed = jsonDecode(mapFile.readAsStringSync()) as Map;
      expect((parsed['chapters'] as Map).keys.toList(), ['second', 'first']);

      // Overwrite existing file via multi-select menu.
      await tester.runAsync(() async {
        mapFile.writeAsStringSync(jsonEncode({'chapters': {'old': 'Old'}}));
      });
      await tester.longPress(find.text('Margin test'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(MenuButton).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rebuild chapter index'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Overwrite all'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pump();
      await waitForAsyncFile(() {
        if (!mapFile.existsSync()) return false;
        final data = jsonDecode(mapFile.readAsStringSync()) as Map;
        final chapters = data['chapters'] as Map?;
        return chapters != null && chapters.containsKey('second');
      });
      await fixture.settle(tester);
      parsed = jsonDecode(mapFile.readAsStringSync()) as Map;
      expect(parsed['chapters'], {
        'second': 'Chapter Two',
        'first': 'Chapter One',
      });

      // Single-comic card menu also rebuilds venera_chapters.json.
      await tester.runAsync(() async {
        if (mapFile.existsSync()) mapFile.deleteSync();
      });
      await tester.tap(find.byIcon(Icons.close).first);
      await tester.pumpAndSettle();
      await tester.tap(
        find.text('Margin test'),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rebuild chapter index'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirm'));
      await tester.pump();
      await waitForAsyncFile(() => mapFile.existsSync());
      await fixture.settle(tester);
      expect(mapFile.existsSync(), isTrue);
      parsed = jsonDecode(mapFile.readAsStringSync()) as Map;
      expect(parsed['chapters'], {
        'second': 'Chapter Two',
        'first': 'Chapter One',
      });

      // Empty library shows a clear message instead of opening the dialog.
      await tester.runAsync(() async {
        local.remove(comic.id, comic.comicType);
      });
      await fixture.settle(tester);
      await tester.tap(find.byType(MenuButton).first);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('local-rebuild-chapter-index')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('No comics to rebuild'), findsOneWidget);
      expect(find.text('Fill missing only'), findsNothing);
      await tester.pump(const Duration(seconds: 2));

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await fixture.settle(tester);
    },
  );
}
