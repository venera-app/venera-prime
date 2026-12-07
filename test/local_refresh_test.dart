import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/utils/io.dart';

void main() {
  test('SAF managed paths reject traversal, siblings and the root itself', () {
    final manager = LocalManager();
    manager.path = 'android://tree:authority-root';
    expect(manager.isManagedPath('${manager.path}/comic/chapter'), isTrue);
    for (final path in [
      manager.path,
      '${manager.path}-other/comic',
      '${manager.path}/comic/../outside',
      '${manager.path}/./comic',
      '${manager.path}//comic',
    ]) {
      expect(manager.isManagedPath(path), isFalse, reason: path);
    }
  });
  test(
    'provider unknown timestamps use now; known timestamps are retained',
    () {
      expect(
        validLocalModifiedTime(
          DateTime.fromMillisecondsSinceEpoch(0),
        ).difference(DateTime.now()).abs(),
        lessThan(const Duration(seconds: 1)),
      );
      final date = DateTime.utc(2024, 3, 1);
      expect(validLocalModifiedTime(date), date);
    },
  );

  test(
    'new local chapters use one sequence for mixed chapter name formats',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'chapter-number-order-',
      );
      final localDirectory = Directory('${directory.path}/local')..createSync();
      App.dataPath = directory.path;
      File(
        '${directory.path}/local_path',
      ).writeAsStringSync(localDirectory.path);
      final comicDirectory = Directory('${localDirectory.path}/Mixed chapters')
        ..createSync();
      for (final title in ['第10话', '2', '第 １ 話', 'Chapter 3']) {
        final chapter = Directory('${comicDirectory.path}/$title')
          ..createSync();
        File('${chapter.path}/1.jpg').writeAsBytesSync([1]);
      }
      final manager = LocalManager();
      manager.close();
      try {
        await manager.init();
        await manager.refresh();
        final comic = manager.getComics(LocalSortType.timeDesc).single;
        expect(comic.chapters!.titles.toList(), [
          '第 １ 話',
          '2',
          'Chapter 3',
          '第10话',
        ]);
        expect(comic.chapters!.ids.toList(), [
          '第 １ 話',
          '2',
          'Chapter 3',
          '第10话',
        ]);
      } finally {
        manager.close();
        await directory.delete(recursive: true);
      }
    },
  );

  test(
    'refresh keeps source chapters while detecting downloaded directories',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'venera-local-refresh-',
      );
      final localDirectory = Directory('${directory.path}/local')
        ..createSync(recursive: true);
      App.dataPath = directory.path;
      File(
        '${directory.path}/local_path',
      ).writeAsStringSync(localDirectory.path);

      final comicDirectory = Directory('${localDirectory.path}/cached-comic')
        ..createSync();
      final chapterDirectory = Directory('${comicDirectory.path}/1')
        ..createSync();
      File('${chapterDirectory.path}/1.jpg').writeAsBytesSync([1]);

      final manager = LocalManager();
      manager.close();
      await manager.init();
      await manager.add(
        LocalComic(
          id: 'network-id',
          title: 'Cached comic',
          subtitle: 'Author',
          tags: [],
          directory: 'cached-comic',
          chapters: ComicChapters({'1': 'Chapter 1', '2': 'Chapter 2'}),
          cover: '1/1.jpg',
          comicType: ComicType(123),
          downloadedChapters: ['1'],
          createdAt: DateTime.utc(2026, 1, 1),
        ),
      );

      await manager.refresh();
      final refreshed = manager.find('network-id', const ComicType(123));
      expect(refreshed, isNotNull);
      expect(refreshed!.chapters!.allChapters, {
        '1': 'Chapter 1',
        '2': 'Chapter 2',
      });
      expect(refreshed.downloadedChapters, ['1']);

      manager.close();
      await directory.delete(recursive: true);
    },
  );

  test('deleting a downloaded comic removes its directory', () async {
    final directory = await Directory.systemTemp.createTemp(
      'venera-local-delete-',
    );
    final localDirectory = Directory('${directory.path}/local')
      ..createSync(recursive: true);
    App.dataPath = directory.path;
    File('${directory.path}/local_path').writeAsStringSync(localDirectory.path);

    final comicDirectory = Directory('${localDirectory.path}/cached-comic')
      ..createSync();
    File('${comicDirectory.path}/1.jpg').writeAsBytesSync([1]);

    final manager = LocalManager();
    manager.close();
    await manager.init();
    final comic = LocalComic(
      id: 'network-id',
      title: 'Cached comic',
      subtitle: 'Author',
      tags: const [],
      directory: 'cached-comic',
      chapters: null,
      cover: '1.jpg',
      comicType: const ComicType(123),
      downloadedChapters: const [],
      createdAt: DateTime.utc(2026, 1, 1),
    );
    await manager.add(comic);

    manager.batchDeleteComics([comic], true, false);

    for (
      var attempt = 0;
      attempt < 50 && comicDirectory.existsSync();
      attempt++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(comicDirectory.existsSync(), isFalse);
    expect(manager.find('network-id', const ComicType(123)), isNull);

    manager.close();
    await directory.delete(recursive: true);
  });

  test(
    'refresh scans each comic and chapter directory once and reports progress',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'venera-refresh-single-pass-',
      );
      final localDirectory = Directory('${directory.path}/local')
        ..createSync(recursive: true);
      App.dataPath = directory.path;
      File(
        '${directory.path}/local_path',
      ).writeAsStringSync(localDirectory.path);

      final comicA = Directory('${localDirectory.path}/comic-a')..createSync();
      File('${comicA.path}/cover.png').writeAsBytesSync([1]);
      File('${comicA.path}/metadata.json').writeAsStringSync(
        '{"title":"Comic A","author":"Author A","tags":["t1"]}',
      );
      final ch1 = Directory('${comicA.path}/ch1')..createSync();
      File('${ch1.path}/10.jpg').writeAsBytesSync([1]);
      File('${ch1.path}/2.jpg').writeAsBytesSync([1]);

      final comicB = Directory('${localDirectory.path}/comic-b')..createSync();
      final chB = Directory('${comicB.path}/ep1')..createSync();
      File('${chB.path}/10.webp').writeAsBytesSync([1]);
      File('${chB.path}/2.webp').writeAsBytesSync([1]);

      final downloading = Directory('${localDirectory.path}/downloading')
        ..createSync();
      File('${downloading.path}/.venera_download.json').writeAsStringSync('{}');
      File('${downloading.path}/1.jpg').writeAsBytesSync([1]);

      final manager = LocalManager();
      manager.close();
      try {
        await manager.init();
        await manager.add(
          LocalComic(
            id: '99',
            title: 'Missing Comic',
            subtitle: '',
            tags: const [],
            directory: 'missing-dir',
            chapters: null,
            cover: '1.jpg',
            comicType: ComicType.local,
            downloadedChapters: const [],
            createdAt: DateTime.utc(2026, 1, 1),
          ),
        );

        final listCounts = <String, int>{};
        final progressUpdates = <(int, int)>[];
        final result = await IOOverrides.runWithIOOverrides(
          () => manager.refresh(
            onProgress: (done, total) => progressUpdates.add((done, total)),
          ),
          _CountingIOOverrides(listCounts),
        );

        expect(result.canceled, isFalse);
        expect(result.discovered, 2);
        expect(result.missing, 1);
        expect(progressUpdates.first, (0, 3));
        expect(progressUpdates.last, (3, 3));
        expect(listCounts[comicA.path], 1);
        expect(listCounts[ch1.path], 1);
        expect(listCounts[comicB.path], 1);
        expect(listCounts[chB.path], 1);

        final foundA = manager.findByName('Comic A');
        final foundB = manager.findByName('comic-b');
        expect(foundA?.cover, 'cover.png');
        expect(foundA?.subtitle, 'Author A');
        expect(foundB?.cover, FilePath.join('ep1', '2.webp'));
      } finally {
        manager.close();
        await directory.delete(recursive: true);
      }
    },
  );
}

class _CountingDirectory implements Directory {
  _CountingDirectory(this.actual, this.counts);
  final Directory actual;
  final Map<String, int> counts;

  @override
  String get path => actual.path;

  @override
  Future<bool> exists() => actual.exists();

  @override
  bool existsSync() => actual.existsSync();

  @override
  Future<FileStat> stat() => actual.stat();

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) {
    counts[path] = (counts[path] ?? 0) + 1;
    return actual
        .list(recursive: recursive, followLinks: followLinks)
        .map((e) => e is Directory ? _CountingDirectory(e, counts) : e);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _CountingIOOverrides extends IOOverrides {
  _CountingIOOverrides(this.counts);
  final Map<String, int> counts;

  @override
  Directory createDirectory(String path) =>
      _CountingDirectory(super.createDirectory(path), counts);
}
