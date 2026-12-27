import 'package:flutter/foundation.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/init.dart';
import 'package:venera/utils/io.dart';

const _localCoverExtensions = {
  'jpg',
  'jpeg',
  'png',
  'webp',
  'gif',
  'jpe',
  'avif',
};

final _invalidationEpochs = <String, int>{};

String localComicCoverCacheKey(LocalComic comic) =>
    'local_cover:${comic.comicType.value}:${comic.id}:${comic.baseDir}/${comic.cover}';

bool _isSafPath(String path) => path.startsWith('android://');

int _currentEpoch(String key) => _invalidationEpochs[key] ?? 0;

Future<Uint8List?> _tryReadBytes(File file) async {
  try {
    final data = await file.readAsBytes();
    return data.isEmpty ? null : data;
  } on FileSystemException {
    return null;
  }
}

Future<({File? image, Directory? firstDir})> _scanDirForImage(
  Directory dir,
) async {
  Directory? firstDir;
  await for (final entity in dir.list()) {
    if (entity is File &&
        _localCoverExtensions.contains(entity.extension.toLowerCase())) {
      return (image: entity, firstDir: firstDir);
    }
    if (entity is Directory) {
      firstDir ??= entity;
    }
  }
  return (image: null, firstDir: firstDir);
}

Future<File?> _findFallbackCoverFile(String baseDir) async {
  final dir = await openDirectoryAsync(baseDir);
  if (!await dir.exists()) {
    return null;
  }
  final rootScan = await _scanDirForImage(dir);
  if (rootScan.image != null) {
    return rootScan.image;
  }
  final firstDir = rootScan.firstDir;
  if (firstDir == null) {
    return null;
  }
  return (await _scanDirForImage(firstDir)).image;
}

/// Reads a [LocalComic] cover without synchronous SAF directory resolution on
/// the UI thread or redundant `exists()` scans.
///
/// SAF (`android://`) covers are cached inside [CacheManager] under
/// `local_cover:...` so subsequent cold starts read directly from internal
/// storage, matching the fast path used for cached network covers.
Future<Uint8List?> readLocalComicCover(
  LocalComic comic, {
  bool allowDirectoryFallback = false,
  void Function()? checkStop,
  @visibleForTesting CacheManager? cacheManager,
  @visibleForTesting Future<void> Function()? ensureSafReady,
  @visibleForTesting Future<File?> Function(String path)? openFile,
}) async {
  final coverPath = FilePath.join(comic.baseDir, comic.cover);
  final useSaf = _isSafPath(comic.baseDir) || _isSafPath(coverPath);
  final cache = useSaf ? (cacheManager ?? CacheManager()) : null;
  final cacheKey = useSaf ? localComicCoverCacheKey(comic) : null;
  final epoch = cacheKey == null ? 0 : _currentEpoch(cacheKey);

  if (cache != null && cacheKey != null) {
    final cached = await cache.readCache(cacheKey);
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }
  }

  checkStop?.call();
  if (useSaf) {
    await (ensureSafReady ?? ensureSafInitialized)();
    checkStop?.call();
  }

  final file = await (openFile ?? openFileAsyncOrNull)(coverPath);
  checkStop?.call();
  var data = file == null ? null : await _tryReadBytes(file);

  if (data == null && allowDirectoryFallback) {
    final fallbackFile = await _findFallbackCoverFile(comic.baseDir);
    if (fallbackFile != null) {
      checkStop?.call();
      data = await _tryReadBytes(fallbackFile);
    }
  }

  if (data != null && cache != null && cacheKey != null) {
    checkStop?.call();
    if (_currentEpoch(cacheKey) == epoch) {
      await cache.writeCache(cacheKey, data);
    }
  }
  return data;
}

Future<void> invalidateLocalComicCover(
  LocalComic comic, {
  @visibleForTesting CacheManager? cacheManager,
}) {
  final key = localComicCoverCacheKey(comic);
  _invalidationEpochs[key] = _currentEpoch(key) + 1;
  final cache = cacheManager ?? CacheManager.instance;
  if (cache == null) {
    return Future<void>.value();
  }
  return cache.delete(key);
}
