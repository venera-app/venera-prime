import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/network/download.dart';
import 'package:venera/utils/import_comic.dart';
import 'package:venera/utils/io.dart';

class _FakeDownloadTask extends DownloadTask {
  _FakeDownloadTask(this._comic) {
    path = _comic.baseDir;
  }

  final LocalComic _comic;

  @override
  ComicType get comicType => _comic.comicType;

  @override
  String? get cover => _comic.cover;

  @override
  String get id => _comic.id;

  @override
  bool get isError => false;

  @override
  bool get isPaused => false;

  @override
  String get message => '';

  @override
  double get progress => 1;

  @override
  String get sourceKey => _comic.sourceKey;

  @override
  int get speed => 0;

  @override
  String get title => _comic.title;

  @override
  void cancel() {}

  @override
  void pause() {}

  @override
  void resume() {}

  @override
  Map<String, dynamic> toJson() => const {};

  @override
  LocalComic toLocalComic() => _comic;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Directory localDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('local_chapter_names_');
    localDir = Directory('${tempDir.path}/local')..createSync(recursive: true);
    App.dataPath = '${tempDir.path}/data';
    App.cachePath = '${tempDir.path}/cache';
    Directory(App.dataPath).createSync(recursive: true);
    Directory(App.cachePath).createSync(recursive: true);
    File('${App.dataPath}/local_path').writeAsStringSync(localDir.path);
    final manager = LocalManager();
    manager.close();
    await manager.init();
  });

  tearDown(() async {
    LocalManager().close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('completeTask writes and merges venera_chapters.json in source order',
      () async {
    const type = ComicType(777);
    final comicDir = Directory('${localDir.path}/Dark Gathering')..createSync();
    for (final dir in ['z-id-1', 'a-id_2', 'm-id-3']) {
      final ch = Directory('${comicDir.path}/$dir')..createSync();
      File('${ch.path}/001.jpg').writeAsBytesSync([1, 2, 3]);
    }
    const chapters = ComicChapters({
      'z-id-1': '第1话',
      'a-id/2': '第2话',
      'm-id-3': '番外篇',
      'undownloaded-4': '第4话',
    });

    final manager = LocalManager();
    final firstTask = _FakeDownloadTask(
      LocalComic(
        id: 'dark-gathering',
        title: 'Dark Gathering',
        subtitle: '',
        tags: const [],
        directory: 'Dark Gathering',
        chapters: chapters,
        cover: 'z-id-1/001.jpg',
        comicType: type,
        downloadedChapters: const ['a-id/2', 'z-id-1'],
        createdAt: DateTime.utc(2026, 12, 28, 12, 0),
      ),
    );
    await manager.completeTask(firstTask);

    final mapFile = File(
      '${comicDir.path}/${LocalManager.chapterMapFileName}',
    );
    expect(mapFile.existsSync(), isTrue);
    final firstJson = jsonDecode(mapFile.readAsStringSync()) as Map;
    final firstChapters = firstJson['chapters'] as Map;
    expect(firstChapters.keys.toList(), ['z-id-1', 'a-id_2']);
    expect(firstChapters, {
      'z-id-1': '第1话',
      'a-id_2': '第2话',
    });

    final secondTask = _FakeDownloadTask(
      LocalComic(
        id: 'dark-gathering',
        title: 'Dark Gathering',
        subtitle: '',
        tags: const [],
        directory: 'Dark Gathering',
        chapters: chapters,
        cover: 'z-id-1/001.jpg',
        comicType: type,
        downloadedChapters: const ['m-id-3'],
        createdAt: DateTime.utc(2026, 12, 28, 12, 5),
      ),
    );
    await manager.completeTask(secondTask);

    final mergedJson = jsonDecode(mapFile.readAsStringSync()) as Map;
    final mergedChapters = mergedJson['chapters'] as Map;
    expect(mergedChapters.keys.toList(), ['z-id-1', 'a-id_2', 'm-id-3']);
    expect(mergedChapters, {
      'z-id-1': '第1话',
      'a-id_2': '第2话',
      'm-id-3': '番外篇',
    });
  });

  test('completeTask skips chapter map when comic has no chapters', () async {
    final comicDir = Directory('${localDir.path}/Single')..createSync();
    File('${comicDir.path}/1.jpg').writeAsBytesSync([1]);
    await LocalManager().completeTask(
      _FakeDownloadTask(
        LocalComic(
          id: 'single-id',
          title: 'Single',
          subtitle: '',
          tags: const [],
          directory: 'Single',
          chapters: null,
          cover: '1.jpg',
          comicType: const ComicType(778),
          downloadedChapters: const [],
          createdAt: DateTime.utc(2026, 12, 28),
        ),
      ),
    );
    expect(
      File('${comicDir.path}/${LocalManager.chapterMapFileName}').existsSync(),
      isFalse,
    );
  });

  test('ImportComic restores chapter titles, order, cover and readable ids',
      () async {
    final comicDir = Directory('${tempDir.path}/Imported UUID')..createSync();
    final id1 = '70607619-4286-11f0-bb62-fa163e02432f';
    final id2 = '1a39d43d-bf4e-11f1-98d5-fa163e02432f';
    final id3 = '2a8c32f1-7222-11f0-a40c-fa163e02432f';
    for (final entry in [(id1, 'p1.jpg'), (id2, 'p2.jpg'), (id3, 'p3.jpg')]) {
      final ch = Directory('${comicDir.path}/${entry.$1}')..createSync();
      File('${ch.path}/${entry.$2}').writeAsBytesSync([1, 2, 3]);
    }
    File('${comicDir.path}/${LocalManager.chapterMapFileName}')
        .writeAsStringSync(
      jsonEncode({
        'chapters': {
          id1: '序章',
          id2: '第1话',
          id3: '第2话',
        },
      }),
    );

    final imported = await const ImportComic().checkSingleComicForTest(comicDir);
    expect(imported, isNotNull);
    expect(imported!.downloadedChapters, [id1, id2, id3]);
    expect(imported.chapters!.ids.toList(), [id1, id2, id3]);
    expect(imported.chapters!.titles.toList(), ['序章', '第1话', '第2话']);
    expect(imported.cover, 'p1.jpg');

    await LocalManager().add(imported, '1');
    final images = await LocalManager().getImages('1', ComicType.local, id2);
    expect(images.single, endsWith('$id2/p2.jpg'));
  });

  test('refresh applies chapter map to new and raw-named local comics',
      () async {
    final newDir = Directory('${localDir.path}/New UUID')..createSync();
    final chA = 'b-uuid';
    final chB = 'a-uuid';
    final chExtra = 'extra-dir';
    for (final id in [chA, chB, chExtra]) {
      final dir = Directory('${newDir.path}/$id')..createSync();
      File('${dir.path}/001.jpg').writeAsBytesSync([1]);
    }
    File('${newDir.path}/${LocalManager.chapterMapFileName}').writeAsStringSync(
      jsonEncode({
        'chapters': {
          chA: '第一话',
          chB: '第二话',
        },
      }),
    );

    final existingDir = Directory('${localDir.path}/Existing Local')
      ..createSync();
    for (final id in ['u1', 'u2']) {
      final dir = Directory('${existingDir.path}/$id')..createSync();
      File('${dir.path}/001.jpg').writeAsBytesSync([1]);
    }
    File('${existingDir.path}/${LocalManager.chapterMapFileName}')
        .writeAsStringSync(
      jsonEncode({
        'chapters': {
          'u1': '第1话',
          'u2': '第2话（映射）',
        },
      }),
    );

    final manager = LocalManager();
    await manager.add(
      LocalComic(
        id: '10',
        title: 'Existing Local',
        subtitle: '',
        tags: const [],
        directory: 'Existing Local',
        chapters: const ComicChapters({
          'u1': 'u1',
          'u2': '自定义标题',
        }),
        cover: 'u1/001.jpg',
        comicType: ComicType.local,
        downloadedChapters: const ['u1', 'u2'],
        createdAt: DateTime.utc(2026, 12, 27),
      ),
    );

    await manager.refresh();

    final discovered = manager.findByName('New UUID');
    expect(discovered, isNotNull);
    expect(discovered!.chapters!.ids.toList(), [chA, chB, chExtra]);
    expect(discovered.chapters!.titles.toList(), ['第一话', '第二话', 'extra-dir']);
    expect(discovered.cover, '$chA/001.jpg');

    final updated = manager.find('10', ComicType.local);
    expect(updated, isNotNull);
    expect(updated!.chapters!.allChapters, {
      'u1': '第1话',
      'u2': '自定义标题',
    });
  });

  test('readChapterNames handles missing and malformed files safely', () async {
    final missingDir = Directory('${tempDir.path}/missing')..createSync();
    expect(await LocalManager.readChapterNames(missingDir), isEmpty);

    final badJsonDir = Directory('${tempDir.path}/bad-json')..createSync();
    File('${badJsonDir.path}/${LocalManager.chapterMapFileName}')
        .writeAsStringSync('{not valid json');
    expect(await LocalManager.readChapterNames(badJsonDir), isEmpty);

    final badShapeDir = Directory('${tempDir.path}/bad-shape')..createSync();
    File('${badShapeDir.path}/${LocalManager.chapterMapFileName}')
        .writeAsStringSync(
      jsonEncode({
        'chapters': {
          'ok': ' 第1话 ',
          'empty': '   ',
          'num': 123,
        },
      }),
    );
    expect(await LocalManager.readChapterNames(badShapeDir), {'ok': '第1话'});

    final oversizedDir = Directory('${tempDir.path}/oversized')..createSync();
    File('${oversizedDir.path}/${LocalManager.chapterMapFileName}')
        .writeAsStringSync(
      jsonEncode({
        'chapters': {'a': 'x' * (2 * 1024 * 1024)},
      }),
    );
    expect(await LocalManager.readChapterNames(oversizedDir), isEmpty);
  });

  test('buildChapterNameMap keeps first title on sanitized dir collision', () {
    final comic = LocalComic(
      id: 'collision-id',
      title: 'Collision',
      subtitle: '',
      tags: const [],
      directory: 'Collision',
      chapters: const ComicChapters({
        'a/1': 'First',
        'a:1': 'Second',
      }),
      cover: 'a_1/001.jpg',
      comicType: const ComicType(779),
      downloadedChapters: const ['a/1', 'a:1'],
      createdAt: DateTime.utc(2026, 12, 28),
    );
    expect(LocalManager.buildChapterNameMap(comic), {'a_1': 'First'});
  });

  test('concurrent completeTask and deleteComicChapters keep chapter map synced',
      () async {
    const type = ComicType(780);
    final comicDir = Directory('${localDir.path}/Concurrent')..createSync();
    for (final dir in ['ch1', 'ch2']) {
      final ch = Directory('${comicDir.path}/$dir')..createSync();
      File('${ch.path}/001.jpg').writeAsBytesSync([1]);
    }
    const chapters = ComicChapters({
      'ch1': '第1话',
      'ch2': '第2话',
    });
    LocalComic makeComic(List<String> downloaded) => LocalComic(
          id: 'concurrent-id',
          title: 'Concurrent',
          subtitle: '',
          tags: const [],
          directory: 'Concurrent',
          chapters: chapters,
          cover: 'ch1/001.jpg',
          comicType: type,
          downloadedChapters: downloaded,
          createdAt: DateTime.utc(2026, 12, 28),
        );

    final manager = LocalManager();
    await Future.wait([
      manager.completeTask(_FakeDownloadTask(makeComic(['ch1']))),
      manager.completeTask(_FakeDownloadTask(makeComic(['ch2']))),
    ]);
    final mapFile = File(
      '${comicDir.path}/${LocalManager.chapterMapFileName}',
    );
    var parsed = jsonDecode(mapFile.readAsStringSync()) as Map;
    expect(parsed['chapters'], {'ch1': '第1话', 'ch2': '第2话'});

    final stored = manager.find('concurrent-id', type)!;
    manager.deleteComicChapters(stored, ['ch1']);
    for (var attempt = 0; attempt < 50; attempt++) {
      parsed = jsonDecode(mapFile.readAsStringSync()) as Map;
      if ((parsed['chapters'] as Map).length == 1) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(parsed['chapters'], {'ch2': '第2话'});

    final remaining = manager.find('concurrent-id', type)!;
    manager.deleteComicChapters(remaining, ['ch2']);
    for (var attempt = 0; attempt < 50; attempt++) {
      if (!mapFile.existsSync()) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(mapFile.existsSync(), isFalse);
  });

  test('sortChapterNamesBy preserves interleaved unnumbered titles in source order',
      () {
    final chapterNames = {
      'uuid-1': '第1话',
      'uuid-special': '动画化纪念',
      'uuid-2': '第2话',
    };
    final dirs = ['uuid-2', 'extra-dir', 'uuid-1', 'uuid-special'];
    LocalManager.sortChapterNamesBy(dirs, (name) => name, chapterNames);
    expect(dirs, ['uuid-1', 'uuid-special', 'uuid-2', 'extra-dir']);
  });

  test('refresh reorders existing local chapters when chapter map is present',
      () async {
    final dir = Directory('${localDir.path}/Reorder Local')..createSync();
    for (final id in ['z', 'a']) {
      final ch = Directory('${dir.path}/$id')..createSync();
      File('${ch.path}/001.jpg').writeAsBytesSync([1]);
    }
    File('${dir.path}/${LocalManager.chapterMapFileName}').writeAsStringSync(
      jsonEncode({
        'chapters': {
          'z': '第1话',
          'a': '第2话',
        },
      }),
    );

    final manager = LocalManager();
    await manager.add(
      LocalComic(
        id: '11',
        title: 'Reorder Local',
        subtitle: '',
        tags: const [],
        directory: 'Reorder Local',
        chapters: const ComicChapters({
          'a': 'a',
          'z': 'z',
        }),
        cover: 'z/001.jpg',
        comicType: ComicType.local,
        downloadedChapters: const ['a', 'z'],
        createdAt: DateTime.utc(2026, 12, 27),
      ),
    );
    await manager.refresh();
    final updated = manager.find('11', ComicType.local)!;
    expect(updated.chapters!.ids.toList(), ['z', 'a']);
    expect(updated.chapters!.titles.toList(), ['第1话', '第2话']);
    expect(updated.downloadedChapters, ['z', 'a']);
  });
}
