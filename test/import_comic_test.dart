import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/background_tasks.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/utils/import_comic.dart';

import 'support/test_translations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(ensureTestTranslations);

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('import_comic_test_');
    App.dataPath = '${tempDir.path}/data';
    App.cachePath = '${tempDir.path}/cache';
    Directory(App.dataPath).createSync(recursive: true);
    Directory(App.cachePath).createSync(recursive: true);
    final manager = LocalManager();
    manager.close();
    await manager.init();
  });

  tearDown(() async {
    LocalManager().close();
    BackgroundTasks.instance.clearFinished();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('checkSingleComic captures chapters and cover without rescan', () async {
    final comicDir = Directory('${tempDir.path}/My Comic')
      ..createSync(recursive: true);
    final ch1 = Directory('${comicDir.path}/Chapter 1')..createSync();
    final ch2 = Directory('${comicDir.path}/Chapter 2')..createSync();
    File('${ch1.path}/001.JPG').writeAsBytesSync([1, 2, 3]);
    File('${ch2.path}/002.png').writeAsBytesSync([4, 5, 6]);

    final comic = await const ImportComic().checkSingleComicForTest(comicDir);
    expect(comic, isNotNull);
    expect(comic!.title, 'My Comic');
    expect(comic.downloadedChapters, ['Chapter 1', 'Chapter 2']);
    expect(comic.cover, '001.JPG');
  });

  test('checkSingleComic rejects nested chapter directory', () async {
    final comicDir = Directory('${tempDir.path}/Nested Comic')
      ..createSync(recursive: true);
    final ch1 = Directory('${comicDir.path}/ch1')..createSync();
    Directory('${ch1.path}/nested').createSync();
    File('${ch1.path}/001.jpg').writeAsBytesSync([1]);

    final comic = await const ImportComic().checkSingleComicForTest(comicDir);
    expect(comic, isNull);
  });

  test('checkSingleComic rejects extensionless image-named file', () async {
    final comicDir = Directory('${tempDir.path}/NoExt Comic')
      ..createSync(recursive: true);
    File('${comicDir.path}/jpg').writeAsBytesSync([1, 2, 3]);

    final comic = await const ImportComic().checkSingleComicForTest(comicDir);
    expect(comic, isNull);
  });

  test('checkSingleComic returns null immediately when cancelled', () async {
    final comicDir = Directory('${tempDir.path}/Cancelled Comic')
      ..createSync(recursive: true);
    File('${comicDir.path}/cover.jpg').writeAsBytesSync([1, 2]);

    final comic = await const ImportComic().checkSingleComicForTest(
      comicDir,
      isCancelled: () => true,
    );
    expect(comic, isNull);
  });

  testWidgets(
    'registerComics creates cancellable background task and respects cancel',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          home: const Scaffold(body: SizedBox()),
        ),
      );
      await tester.pump();

      final comicDir = Directory('${tempDir.path}/Reg Comic')
        ..createSync(recursive: true);
      final comic = LocalComic(
        id: '0',
        title: 'Reg Comic',
        subtitle: '',
        tags: const [],
        directory: comicDir.path,
        chapters: null,
        cover: 'cover.jpg',
        comicType: ComicType.local,
        downloadedChapters: const [],
        createdAt: DateTime.fromMillisecondsSinceEpoch(0),
      );

      final result = await const ImportComic().registerComics(
        {
          null: [comic],
        },
        false,
        isCancelled: () => true,
      );
      await tester.pumpAndSettle();

      expect(result, isFalse);
      expect(LocalManager().findByName('Reg Comic'), isNull);
      final latestTask = BackgroundTasks.instance.tasks.first;
      expect(latestTask.cancellable, isTrue);
    },
  );
}
