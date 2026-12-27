import 'dart:async' show Future, unawaited;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/network/images.dart';
import 'package:venera/utils/data_sync.dart';
import '../history.dart';
import 'base_image_provider.dart';
import 'history_image_provider.dart' as image_provider;
import 'local_cover_cache.dart';

class HistoryImageProvider
    extends BaseImageProvider<image_provider.HistoryImageProvider> {
  /// Image provider for normal image.
  ///
  /// [url] is the url of the image. Local file path is also supported.
  HistoryImageProvider(this.history)
    : _key = "history${history.id}${history.type.value}${history.cover}";

  final History history;

  final String _key;

  // Refreshing every visible history item on every rebuild would create a
  // burst of source requests. Keep a process-local refresh timestamp instead.
  static final _sourceRefreshAt = <String, DateTime>{};
  static const _sourceRefreshInterval = Duration(hours: 6);

  Future<Uint8List> _loadThumbnail(String url, chunkEvents, checkStop) async {
    await for (var progress in ImageDownloader.loadThumbnail(
      url,
      history.type.sourceKey,
      history.id,
    )) {
      checkStop();
      chunkEvents.add(
        ImageChunkEvent(
          cumulativeBytesLoaded: progress.currentBytes,
          expectedTotalBytes: progress.totalBytes,
        ),
      );
      if (progress.imageBytes != null) {
        return progress.imageBytes!;
      }
    }
    throw "Error: Empty response body.";
  }

  String? _findFavoriteCover() {
    try {
      var folders = LocalFavoritesManager().find(history.id, history.type);
      if (folders.isEmpty) {
        return null;
      }
      return LocalFavoritesManager()
          .getComic(folders.first, history.id, history.type)
          .coverPath;
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static void clearRefreshCacheForTesting() => _sourceRefreshAt.clear();

  String get _refreshKey => '${history.type.value}:${history.id}';

  Future<String> _refreshCoverFromSource() => DataSync.runBatched(() async {
    var comicSource =
        history.type.comicSource ?? (throw "Comic source not found.");
    _sourceRefreshAt[_refreshKey] = DateTime.now();
    final comic = await comicSource.loadComicInfo!(history.id);
    if (comic.error) {
      throw comic.errorMessage ?? "Failed to load comic info";
    }
    final title = comic.data.title;
    final subtitle = comic.data.subTitle ?? '';
    final cover = comic.data.cover;
    if (history.title != title ||
        history.subtitle != subtitle ||
        history.cover != cover) {
      history.title = title;
      history.subtitle = subtitle;
      history.cover = cover;
      HistoryManager().addHistory(history);
    }
    return cover;
  });

  void _scheduleSourceRefresh() {
    if (history.sourceKey == 'local' || history.type.comicSource == null) {
      return;
    }
    final now = DateTime.now();
    final lastRefresh = _sourceRefreshAt[_refreshKey];
    if (lastRefresh != null &&
        now.difference(lastRefresh) < _sourceRefreshInterval) {
      return;
    }
    _sourceRefreshAt[_refreshKey] = now;
    unawaited(
      _refreshCoverFromSource().then<void>((_) {}, onError: (_, __) {}),
    );
  }

  void _saveCover(String cover) {
    if (cover.isEmpty || cover == history.cover) {
      return;
    }
    history.cover = cover;
    HistoryManager().addHistory(history);
  }

  @override
  Future<Uint8List> load(chunkEvents, checkStop) async {
    var url = history.cover;
    if (!url.contains('/')) {
      var localComic = LocalManager().find(history.id, history.type);
      if (localComic != null) {
        final data = await readLocalComicCover(
          localComic,
          checkStop: checkStop,
        );
        if (data != null) {
          return data;
        }
        throw "Error: Cover not found.";
      }
    }

    Object? lastError;
    var tried = <String>{};

    Future<Uint8List?> tryLoad(String? cover, {bool saveCover = false}) async {
      cover = cover?.trim();
      if (cover == null || cover.isEmpty || tried.contains(cover)) {
        return null;
      }
      tried.add(cover);
      try {
        var data = await _loadThumbnail(cover, chunkEvents, checkStop);
        if (saveCover) {
          _saveCover(cover);
        }
        return data;
      } catch (e) {
        lastError = e;
        return null;
      }
    }

    if (url.contains('/')) {
      var data = await tryLoad(url);
      if (data != null) {
        // The stored URL is still usable, but it may be an old cover. Return
        // it immediately and refresh metadata in the background so a changed
        // source cover is persisted and the history page rebuilds.
        _scheduleSourceRefresh();
        return data;
      }
    }

    var data = await tryLoad(_findFavoriteCover(), saveCover: true);
    if (data != null) {
      return data;
    }

    try {
      data = await tryLoad(await _refreshCoverFromSource());
      if (data != null) {
        return data;
      }
    } catch (e) {
      lastError = e;
    }

    data = await tryLoad(url);
    if (data != null) {
      return data;
    }

    throw lastError ?? "Error: Empty response body.";
  }

  @override
  Future<HistoryImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture(this);
  }

  @override
  String get key => _key;

  @override
  String get diskCacheKey {
    if (!history.cover.contains('/') && LocalManager().isInitialized) {
      final localComic = LocalManager().find(history.id, history.type);
      if (localComic != null) {
        return localComicCoverCacheKey(localComic);
      }
    }
    return super.diskCacheKey;
  }
}
