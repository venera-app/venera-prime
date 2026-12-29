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

  test('rebuildChapterIndexes fills missing without deleting or overwriting',
      () async {
    final manager = LocalManager();
    const type = ComicType(781);

    final missingMapDir = Directory('${localDir.path}/NeedIndex')..createSync();
    Directory('${missingMapDir.path}/ch-b').createSync();
    Directory('${missingMapDir.path}/ch-a').createSync();
    final needIndex = LocalComic(
      id: 'need-index',
      title: 'Need Index',
      subtitle: '',
      tags: const [],
      directory: 'NeedIndex',
      chapters: const ComicChapters({
        'ch-b': '第1话',
        'ch-a': '特别篇',
        'ch-c': '未下载',
      }),
      cover: 'ch-b/001.jpg',
      comicType: type,
      downloadedChapters: const ['ch-a', 'ch-b'],
      createdAt: DateTime.utc(2026, 12, 29),
    );

    final existingDir = Directory('${localDir.path}/HasIndex')..createSync();
    final existingMapFile = File(
      '${existingDir.path}/${LocalManager.chapterMapFileName}',
    )..writeAsStringSync(jsonEncode({'chapters': {'old': '旧标题'}}));
    final hasIndex = LocalComic(
      id: 'has-index',
      title: 'Has Index',
      subtitle: '',
      tags: const [],
      directory: 'HasIndex',
      chapters: const ComicChapters({'new': '新标题'}),
      cover: 'new/001.jpg',
      comicType: type,
      downloadedChapters: const ['new'],
      createdAt: DateTime.utc(2026, 12, 29),
    );

    // Pre-existing venera_chapters.json must NOT be deleted when DB has no chapters.
    final noChaptersDir = Directory('${localDir.path}/Single')..createSync();
    final noChaptersMap = File(
      '${noChaptersDir.path}/${LocalManager.chapterMapFileName}',
    )..writeAsStringSync(jsonEncode({'chapters': {'keep': '保留'}}));
    final noChapters = LocalComic(
      id: 'no-chapters',
      title: 'Single',
      subtitle: '',
      tags: const [],
      directory: 'Single',
      chapters: null,
      cover: '001.jpg',
      comicType: ComicType.local,
      downloadedChapters: const [],
      createdAt: DateTime.utc(2026, 12, 29),
    );

    final missingDirComic = LocalComic(
      id: 'missing-dir',
      title: 'Missing Dir',
      subtitle: '',
      tags: const [],
      directory: 'DoesNotExist',
      chapters: const ComicChapters({'ch1': '第1话'}),
      cover: 'ch1/001.jpg',
      comicType: type,
      downloadedChapters: const ['ch1'],
      createdAt: DateTime.utc(2026, 12, 29),
    );

    final localWithChaptersDir = Directory('${localDir.path}/LocalWithCh')
      ..createSync();
    final localWithChapters = LocalComic(
      id: 'local-with-ch',
      title: 'Local With Ch',
      subtitle: '',
      tags: const [],
      directory: 'LocalWithCh',
      chapters: const ComicChapters({'z': '卷一', 'a': '卷二'}),
      cover: 'z/001.jpg',
      comicType: ComicType.local,
      downloadedChapters: const ['z', 'a'],
      createdAt: DateTime.utc(2026, 12, 29),
    );

    for (final comic in [
      needIndex,
      hasIndex,
      noChapters,
      missingDirComic,
      localWithChapters,
    ]) {
      await manager.add(comic);
    }

    final result = await manager.rebuildChapterIndexes(overwrite: false);
    expect(result.canceled, isFalse);
    expect(result.written, 2);
    expect(result.skippedExisting, 1);
    expect(result.skippedNoChapters, 1);
    expect(result.skippedMissingDir, 1);
    expect(result.failed, 0);

    final needMap =
        jsonDecode(
              File('${missingMapDir.path}/${LocalManager.chapterMapFileName}')
                  .readAsStringSync(),
            )
            as Map;
    expect(needMap['chapters'], {'ch-b': '第1话', 'ch-a': '特别篇'});
    expect((needMap['chapters'] as Map).keys.toList(), ['ch-b', 'ch-a']);

    final localMap =
        jsonDecode(
              File(
                '${localWithChaptersDir.path}/${LocalManager.chapterMapFileName}',
              ).readAsStringSync(),
            )
            as Map;
    expect((localMap['chapters'] as Map).keys.toList(), ['z', 'a']);
    expect(localMap['chapters'], {'z': '卷一', 'a': '卷二'});

    // Existing file preserved in fill-missing mode.
    expect(
      (jsonDecode(existingMapFile.readAsStringSync()) as Map)['chapters'],
      {'old': '旧标题'},
    );
    // Single-chapter comic's pre-existing file was NOT deleted.
    expect(noChaptersMap.existsSync(), isTrue);

    // Overwrite mode rewrites existing file from DB while still preserving
    // pre-existing file for comics without DB chapters.
    final overwriteResult = await manager.rebuildChapterIndexes(
      overwrite: true,
    );
    expect(overwriteResult.written, 3);
    expect(overwriteResult.skippedExisting, 0);
    expect(overwriteResult.skippedNoChapters, 1);
    expect(overwriteResult.skippedMissingDir, 1);
    expect(
      (jsonDecode(existingMapFile.readAsStringSync()) as Map)['chapters'],
      {'new': '新标题'},
    );
    expect(noChaptersMap.existsSync(), isTrue);
  });

  test('rebuildChapterIndexes supports subset, deduplication and cancellation',
      () async {
    final manager = LocalManager();
    final d1 = Directory('${localDir.path}/Sub1')..createSync();
    final d2 = Directory('${localDir.path}/Sub2')..createSync();
    final c1 = LocalComic(
      id: 'sub-1',
      title: 'Sub 1',
      subtitle: '',
      tags: const [],
      directory: 'Sub1',
      chapters: const ComicChapters({'1': '第1话'}),
      cover: '1/001.jpg',
      comicType: ComicType.local,
      downloadedChapters: const ['1'],
      createdAt: DateTime.utc(2026, 12, 29),
    );
    final c2 = LocalComic(
      id: 'sub-2',
      title: 'Sub 2',
      subtitle: '',
      tags: const [],
      directory: 'Sub2',
      chapters: const ComicChapters({'1': '第1话'}),
      cover: '1/001.jpg',
      comicType: ComicType.local,
      downloadedChapters: const ['1'],
      createdAt: DateTime.utc(2026, 12, 29),
    );
    await manager.add(c1);
    await manager.add(c2);

    final progressCalls = <(int, int)>[];
    final subsetResult = await manager.rebuildChapterIndexes(
      comics: [c1, c1],
      overwrite: true,
      onProgress: (processed, total) => progressCalls.add((processed, total)),
    );
    expect(subsetResult.written, 1);
    expect(subsetResult.totalProcessed, 1);
    expect(progressCalls.first, (0, 1));
    expect(progressCalls.last, (1, 1));
    expect(File('${d1.path}/${LocalManager.chapterMapFileName}').existsSync(),
        isTrue);
    expect(File('${d2.path}/${LocalManager.chapterMapFileName}').existsSync(),
        isFalse);

    var checks = 0;
    final canceledResult = await manager.rebuildChapterIndexes(
      comics: [c1, c2],
      overwrite: true,
      // check 1: before loop, check 2: before c1, check 3: before c2
      isCanceled: () => ++checks >= 3,
    );
    expect(canceledResult.canceled, isTrue);
    expect(canceledResult.written, 1);
    expect(File('${d2.path}/${LocalManager.chapterMapFileName}').existsSync(),
        isFalse);

    // Pre-cancelled before loop does not emit onProgress(0, total).
    final canceledProgress = <(int, int)>[];
    final immediateCancel = await manager.rebuildChapterIndexes(
      comics: [c1, c2],
      overwrite: true,
      isCanceled: () => true,
      onProgress: (processed, total) => canceledProgress.add((processed, total)),
    );
    expect(immediateCancel.canceled, isTrue);
    expect(canceledProgress, isEmpty);
  });

  test(
      'rebuildChapterIndexes reports skippedRemoved and SAF null open failure',
      () async {
    final manager = LocalManager();
    final removedComic = LocalComic(
      id: 'removed-id',
      title: 'Removed',
      subtitle: '',
      tags: const [],
      directory: 'Removed',
      chapters: const ComicChapters({'1': '第1话'}),
      cover: '1/001.jpg',
      comicType: ComicType.local,
      downloadedChapters: const ['1'],
      createdAt: DateTime.utc(2026, 12, 29),
    );
    final removedResult = await manager.rebuildChapterIndexes(
      comics: [removedComic],
      overwrite: true,
    );
    expect(removedResult.skippedRemoved, 1);
    expect(removedResult.skippedMissingDir, 0);

    final safComic = LocalComic(
      id: 'saf-id',
      title: 'SAF Comic',
      subtitle: '',
      tags: const [],
      directory: 'android://tree/comic-1',
      chapters: const ComicChapters({'1': '第1话'}),
      cover: '1/001.jpg',
      comicType: const ComicType(782),
      downloadedChapters: const ['1'],
      createdAt: DateTime.utc(2026, 12, 29),
    );
    await manager.add(safComic);
    final existingDir = Directory('${localDir.path}/saf-mock-dir')..createSync();
    var fileOpenCalls = 0;
    final safFailResult = await manager.rebuildChapterIndexes(
      comics: [safComic],
      overwrite: false,
      openDirectory: (_) async => existingDir,
      openFile: (_) async {
        fileOpenCalls++;
        return null;
      },
    );
    expect(safFailResult.failed, 1);
    expect(safFailResult.written, 0);
    expect(fileOpenCalls, 1);

    final safTarget = File(
      '${existingDir.path}/${LocalManager.chapterMapFileName}',
    );
    fileOpenCalls = 0;
    final safWriteResult = await manager.rebuildChapterIndexes(
      comics: [safComic],
      overwrite: false,
      openDirectory: (_) async => existingDir,
      openFile: (_) async {
        fileOpenCalls++;
        return safTarget;
      },
    );
    expect(safWriteResult.written, 1);
    expect(fileOpenCalls, 1);
    expect(
      (jsonDecode(safTarget.readAsStringSync()) as Map)['chapters'],
      {'1': '第1话'},
    );
  });
}
