import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/init.dart';
import 'package:venera/network/images.dart';

class _TestThumbnailSource extends Fake implements ComicSource {
  _TestThumbnailSource(this.key);

  @override
  final String key;

  int configCalls = 0;

  @override
  Map<String, dynamic> Function(String url)? get getThumbnailLoadingConfig =>
      (url) {
        configCalls++;
        return <String, dynamic>{};
      };
}

final _testPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgYAAAAAMAASsJTYQAAAAASUVORK5CYII=',
);

Future<void> _withTempImageServer(
  Future<void> Function(
    Directory root,
    HttpServer server,
    int Function() requestCount,
  )
  body,
) async {
  final root = await Directory.systemTemp.createTemp('prime-img-test-');
  App.dataPath = root.path;
  App.cachePath = '${root.path}/cache';
  CacheManager.instance = null;
  appdata.settings['proxy'] = 'direct';
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  var requests = 0;
  final subscription = server.listen((request) async {
    requests++;
    request.response.add(_testPng);
    await request.response.close();
  });
  try {
    await body(root, server, () => requests);
  } finally {
    resetComicSourcesInitializationForTesting();
    ImageDownloader.cancelAllLoadingImages();
    await subscription.cancel();
    await server.close(force: true);
    CacheManager.instance = null;
    await root.delete(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('cache hit returns without attempting another network request', () async {
    final root = await Directory.systemTemp.createTemp('prime-image-download-');
    try {
      App.dataPath = root.path;
      App.cachePath = Directory('${root.path}/cache').path;
      CacheManager.instance = null;
      const url = 'http://127.0.0.1:1/must-not-be-requested.png';
      const cacheKey = '$url@null@comic@chapter';
      final imageBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgYAAAAAMAASsJTYQAAAAASUVORK5CYII=',
      );
      await CacheManager().writeCache(cacheKey, imageBytes);

      final events = await ImageDownloader.loadComicImageUnwrapped(
        url,
        null,
        'comic',
        'chapter',
      ).toList();

      expect(events, hasLength(1));
      expect(events.single.imageBytes, imageBytes);
    } finally {
      CacheManager.instance = null;
      await root.delete(recursive: true);
    }
  });
  test('refresh ignores a late response from the invalidated request', () async {
    final root = await Directory.systemTemp.createTemp('prime-image-refresh-');
    App.dataPath = root.path;
    App.cachePath = root.path;
    CacheManager.instance = null;
    appdata.settings['proxy'] = 'direct';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final firstRequest = Completer<HttpRequest>();
    final image = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgYAAAAAMAASsJTYQAAAAASUVORK5CYII=',
    );
    final fresh = [...image, 42];
    var requests = 0;
    final subscription = server.listen((request) async {
      if (++requests == 1) {
        firstRequest.complete(request);
      } else {
        request.response.add(fresh);
        await request.response.close();
      }
    });
    final url = 'http://127.0.0.1:${server.port}/page.png';
    try {
      final old = ImageDownloader.loadComicImage(url, null, 'c', 'e').toList();
      final pending = await firstRequest.future.timeout(
        const Duration(seconds: 10),
      );
      await ImageDownloader.invalidateComicImage(url, null, 'c', 'e');
      final events = await ImageDownloader.loadComicImage(
        url,
        null,
        'c',
        'e',
      ).toList();
      expect(events.last.imageBytes, fresh);
      pending.response.add(image);
      await pending.response.close();
      await old;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(await CacheManager().readCache('$url@null@c@e'), fresh);
      expect(requests, 2);
    } finally {
      ImageDownloader.cancelAllLoadingImages();
      await subscription.cancel();
      await server.close(force: true);
      CacheManager.instance = null;
      await root.delete(recursive: true);
    }
  });

  test(
    'loadThumbnail waits for comic source init before caching Unknown:<hash>',
    () => _withTempImageServer((root, server, requestCount) async {
      final source = _TestThumbnailSource('thumb-init-test-src');
      final unknownKey = ComicType.fromKey(source.key).sourceKey;
      expect(unknownKey, 'Unknown:${source.key.hashCode}');
      final initStarted = Completer<void>();
      final initGate = Completer<void>();
      resetComicSourcesInitializationForTesting(
        startPending: true,
        initializer: () async {
          initStarted.complete();
          await initGate.future;
          ComicSourceManager().add(source);
        },
      );
      final url = 'http://127.0.0.1:${server.port}/cover.png';
      try {
        final loadFuture = ImageDownloader.loadThumbnail(
          url,
          unknownKey,
          'c1',
        ).toList();
        await initStarted.future;
        await Future<void>.delayed(Duration.zero);
        expect(requestCount(), 0);
        initGate.complete();

        final events = await loadFuture;
        expect(events.last.imageBytes, _testPng);
        expect(requestCount(), 1);
        expect(source.configCalls, 1);
        expect(
          await CacheManager().readCache('$url@${source.key}@c1'),
          _testPng,
        );
        expect(await CacheManager().readCache('$url@$unknownKey@c1'), isNull);
      } finally {
        ComicSourceManager().remove(source.key);
      }
    }),
  );

  test(
    'loadThumbnail skips disk cache when Unknown:<hash> stays unresolved after init failure',
    () => _withTempImageServer((root, server, requestCount) async {
      const unknownKey = 'Unknown:123456789';
      resetComicSourcesInitializationForTesting(
        startPending: true,
        initializer: () async {
          throw StateError('init failed');
        },
      );
      final url = 'http://127.0.0.1:${server.port}/fallback.png';
      final events = await ImageDownloader.loadThumbnail(
        url,
        unknownKey,
        'c2',
      ).toList();
      expect(events.last.imageBytes, _testPng);
      expect(requestCount(), 1);
      expect(await CacheManager().readCache('$url@$unknownKey@c2'), isNull);
    }),
  );

  test(
    'loadComicImageUnwrapped skips cache and null-guards unresolved Unknown:<hash>',
    () => _withTempImageServer((root, server, requestCount) async {
      const unknownKey = 'Unknown:987654321';
      final url = 'http://127.0.0.1:${server.port}/page-unresolved.png';
      final events = await ImageDownloader.loadComicImageUnwrapped(
        url,
        unknownKey,
        'c3',
        'e1',
      ).toList();
      expect(events.last.imageBytes, _testPng);
      expect(requestCount(), 1);
      expect(await CacheManager().readCache('$url@$unknownKey@c3@e1'), isNull);
    }),
  );

  test(
    'invalidateComicImage resolves Unknown:<hash> before deleting canonical cache',
    () => _withTempImageServer((root, server, requestCount) async {
      final source = _TestThumbnailSource('invalidate-test-src');
      final unknownKey = 'Unknown:${source.key.hashCode}';
      ComicSourceManager().add(source);
      final url = 'http://127.0.0.1:${server.port}/page-cached.png';
      try {
        await CacheManager().writeCache('$url@${source.key}@c4@e2', _testPng);
        await ImageDownloader.invalidateComicImage(url, unknownKey, 'c4', 'e2');
        expect(
          await CacheManager().readCache('$url@${source.key}@c4@e2'),
          isNull,
        );
      } finally {
        ComicSourceManager().remove(source.key);
      }
    }),
  );
}
