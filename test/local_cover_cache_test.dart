import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/image_provider/history_image_provider.dart';
import 'package:venera/foundation/image_provider/local_comic_image.dart';
import 'package:venera/foundation/image_provider/local_cover_cache.dart';
import 'package:venera/foundation/local.dart';

class _CountingFile implements File {
  _CountingFile(this.path, this._bytes, {this.error});

  @override
  final String path;
  final Uint8List? _bytes;
  final Object? error;
  int readCalls = 0;
  int existsCalls = 0;

  @override
  Future<Uint8List> readAsBytes() async {
    readCalls++;
    if (error != null) {
      throw error!;
    }
    final data = _bytes;
    if (data == null) {
      throw FileSystemException('Not found', path);
    }
    return data;
  }

  @override
  Future<bool> exists() async {
    existsCalls++;
    return _bytes != null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

LocalComic _safComic({
  String id = '73680',
  ComicType? comicType,
  String directory = 'android://tree:abc/VeneraPrime/comic-a',
  String cover = 'cover.jpg',
}) => LocalComic(
  id: id,
  title: 'Test Comic',
  subtitle: '',
  tags: const [],
  directory: directory,
  chapters: null,
  cover: cover,
  comicType: comicType ?? ComicType.fromKey('jm'),
  downloadedChapters: const [],
  createdAt: DateTime.fromMillisecondsSinceEpoch(0),
);

void main() {
  late Directory tempDir;
  late CacheManager cache;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('local_cover_cache_test_');
    cache = CacheManager.open(
      directory: '${tempDir.path}/cache',
      databasePath: '${tempDir.path}/cache.db',
    );
  });

  tearDown(() async {
    await cache.close();
    CacheManager.instance = null;
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('cache key distinguishes comicType, id, directory, and cover', () {
    final a = _safComic(id: '1', cover: 'cover.jpg');
    final b = _safComic(id: '2', cover: 'cover.jpg');
    final c = _safComic(
      id: '1',
      comicType: ComicType.local,
      cover: 'cover.jpg',
    );
    final d = _safComic(id: '1', cover: 'cover.png');

    final keys = {
      localComicCoverCacheKey(a),
      localComicCoverCacheKey(b),
      localComicCoverCacheKey(c),
      localComicCoverCacheKey(d),
    };
    expect(keys.length, 4);
    expect(localComicCoverCacheKey(a), startsWith('local_cover:'));
  });

  test('SAF cover miss awaits SAF init, avoids exists(), and caches bytes', () async {
    final comic = _safComic();
    final bytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
    final fakeFile = _CountingFile('${comic.baseDir}/${comic.cover}', bytes);
    final safReady = Completer<void>();
    var safWaitCount = 0;
    var openCount = 0;

    final future = readLocalComicCover(
      comic,
      cacheManager: cache,
      ensureSafReady: () {
        safWaitCount++;
        return safReady.future;
      },
      openFile: (path) async {
        expect(safReady.isCompleted, isTrue);
        openCount++;
        return fakeFile;
      },
    );

    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(safWaitCount, 1);
    expect(openCount, 0);

    safReady.complete();
    final result = await future;
    expect(result, bytes);
    expect(openCount, 1);
    expect(fakeFile.readCalls, 1);
    expect(fakeFile.existsCalls, 0);

    // Subsequent call must hit CacheManager with zero SAF init or file opens.
    final cached = await readLocalComicCover(
      comic,
      cacheManager: cache,
      ensureSafReady: () async => fail('must not wait for SAF on cache hit'),
      openFile: (path) async => fail('must not open SAF file on cache hit'),
    );
    expect(cached, bytes);
  });

  test('invalidateLocalComicCover removes cached SAF cover', () async {
    final comic = _safComic();
    final key = localComicCoverCacheKey(comic);
    await cache.writeCache(key, Uint8List.fromList([1, 2, 3, 4]));
    expect(await cache.readCache(key), isNotNull);

    await invalidateLocalComicCover(comic, cacheManager: cache);
    expect(await cache.readCache(key), isNull);
  });

  test('invalidate during in-flight SAF read prevents writing stale cover', () async {
    final comic = _safComic(id: 'race-1');
    final bytes = Uint8List.fromList([10, 20, 30, 40]);
    final openGate = Completer<void>();
    final fakeFile = _CountingFile('${comic.baseDir}/${comic.cover}', bytes);

    final future = readLocalComicCover(
      comic,
      cacheManager: cache,
      ensureSafReady: () async {},
      openFile: (path) async {
        await openGate.future;
        return fakeFile;
      },
    );

    await Future<void>.delayed(const Duration(milliseconds: 10));
    await invalidateLocalComicCover(comic, cacheManager: cache);
    openGate.complete();

    final result = await future;
    expect(result, bytes);
    expect(await cache.readCache(localComicCoverCacheKey(comic)), isNull);
  });

  test('non-FileSystemException is rethrown instead of masked', () async {
    final comic = _safComic(id: 'err-1');
    final fakeFile = _CountingFile(
      '${comic.baseDir}/${comic.cover}',
      null,
      error: StateError('SAFTaskWorker is not initialized'),
    );

    expect(
      () => readLocalComicCover(
        comic,
        allowDirectoryFallback: true,
        cacheManager: cache,
        ensureSafReady: () async {},
        openFile: (_) async => fakeFile,
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('checkStop aborts before writing to cache', () async {
    final comic = _safComic(id: 'stop-1');
    final bytes = Uint8List.fromList([5, 6, 7]);
    final fakeFile = _CountingFile('${comic.baseDir}/${comic.cover}', bytes);
    var stopped = false;

    expect(
      () => readLocalComicCover(
        comic,
        cacheManager: cache,
        ensureSafReady: () async {},
        openFile: (_) async {
          stopped = true;
          return fakeFile;
        },
        checkStop: () {
          if (stopped) {
            throw StateError('stopped');
          }
        },
      ),
      throwsA(isA<StateError>()),
    );
    expect(await cache.readCache(localComicCoverCacheKey(comic)), isNull);
  });

  test('non-SAF local cover reads directly without duplicating into cache', () async {
    final comicDir = Directory('${tempDir.path}/plain_comic')
      ..createSync(recursive: true);
    final coverFile = File('${comicDir.path}/cover.jpg')
      ..writeAsBytesSync([9, 8, 7, 6]);
    final comic = _safComic(
      id: 'local-1',
      comicType: ComicType.local,
      directory: comicDir.path,
      cover: 'cover.jpg',
    );

    final result = await readLocalComicCover(
      comic,
      cacheManager: cache,
      ensureSafReady: () async => fail('must not initialize SAF for plain FS'),
      openFile: (path) async {
        expect(path, coverFile.path);
        return coverFile;
      },
    );

    expect(result, Uint8List.fromList([9, 8, 7, 6]));
    expect(await cache.readCache(localComicCoverCacheKey(comic)), isNull);
  });

  test('LocalComicImageProvider falls back to first image in subdirectory when cover missing', () async {
    final comicDir = Directory('${tempDir.path}/fallback_comic')
      ..createSync(recursive: true);
    final chapterDir = Directory('${comicDir.path}/ch1')
      ..createSync(recursive: true);
    final expected = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2]);
    File('${chapterDir.path}/001.png').writeAsBytesSync(expected);
    final comic = _safComic(
      id: 'fallback-1',
      comicType: ComicType.local,
      directory: comicDir.path,
      cover: 'missing_cover.jpg',
    );

    final provider = LocalComicImageProvider(comic);
    expect(provider.diskCacheKey, localComicCoverCacheKey(comic));

    final controller = StreamController<ImageChunkEvent>.broadcast();
    addTearDown(controller.close);
    final data = await provider.load(controller, () {});
    expect(data, expected);
  });

  test('HistoryImageProvider uses local cover cache and diskCacheKey for cover.jpg', () async {
    App.dataPath = '${tempDir.path}/data';
    App.cachePath = '${tempDir.path}/cache_root';
    Directory(App.dataPath).createSync(recursive: true);
    Directory(App.cachePath).createSync(recursive: true);
    CacheManager.instance = cache;

    final comicDir = Directory('${tempDir.path}/local_lib')
      ..createSync(recursive: true);
    final manager = LocalManager();
    manager.close();
    await manager.init();
    addTearDown(manager.close);

    final comic = _safComic(
      id: 'hist-local-1',
      comicType: ComicType.local,
      directory: comicDir.path,
      cover: 'cover.jpg',
    );
    final expected = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
    File('${comicDir.path}/cover.jpg').writeAsBytesSync(expected);
    await manager.add(comic);

    final history = History.fromModel(model: comic, ep: 1, page: 1);
    final provider = HistoryImageProvider(history);
    expect(provider.diskCacheKey, localComicCoverCacheKey(comic));

    final controller = StreamController<ImageChunkEvent>.broadcast();
    addTearDown(controller.close);
    final data = await provider.load(controller, () {});
    expect(data, expected);
  });
}
