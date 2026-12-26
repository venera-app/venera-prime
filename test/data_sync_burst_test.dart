import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/background_tasks.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/image_provider/history_image_provider.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/utils/data_sync.dart';

import 'support/source_fixture.dart';

class _SpyDataSync extends Fake implements DataSync {
  int dataChangedCount = 0;
  int batchCount = 0;
  int uploadCalls = 0;
  bool insideBatch = false;

  @override
  void onDataChanged() {
    dataChangedCount++;
  }

  @override
  Future<Res<bool>> uploadData({
    bool force = false,
    bool allowOverwriteNewer = false,
  }) async {
    uploadCalls++;
    return const Res(true);
  }

  @override
  Future<T> batchAutomaticUploads<T>(Future<T> Function() action) async {
    batchCount++;
    insideBatch = true;
    try {
      return await action();
    } finally {
      insideBatch = false;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'ComicSourceManager only triggers DataSync on persisted source mutations',
    () {
      final previousSync = DataSync.instance;
      final spy = _SpyDataSync();
      DataSync.instance = spy;
      final manager = ComicSourceManager();
      final source = sourceFixture();
      addTearDown(() {
        manager.remove(source.key);
        manager.clearUpdateCandidates();
        DataSync.instance = previousSync;
      });

      manager.notifyStateChange();
      manager.setAvailableUpdates({});
      manager.setAvailableUpdates({source.key: '2.0.0'});
      manager.updateAvailableUpdates({source.key: '2.1.0'});
      manager.setUpdateState(source.key, ComicSourceUpdateState.downloading);
      manager.tryStartUpdate(source.key);
      manager.cancelUpdate(source.key);
      manager.finishUpdate(source.key);
      manager.clearUpdateState(source.key);
      manager.removeAvailableUpdate(source.key);
      manager.clearUpdateCandidates();
      expect(
        spy.dataChangedCount,
        0,
        reason:
            'UI/ephemeral source notifications must not trigger WebDAV upload',
      );

      manager.add(source);
      expect(spy.dataChangedCount, 1);

      manager.replace(source);
      expect(spy.dataChangedCount, 2);

      manager.remove(source.key);
      expect(spy.dataChangedCount, 3);
    },
  );

  testWidgets(
    'DataSync automatic upload cooldown coalesces bursts and lets force bypass',
    (tester) async {
      final previousSync = DataSync.instance;
      final previousCooldown = DataSync.automaticUploadCooldown;
      final previousWebdav = appdata.settings['webdav'];
      final previousAutoSync = appdata.implicitData['webdavAutoSync'];
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('sync-cooldown-'),
      ))!;
      App.dataPath = root.path;
      App.cachePath = root.path;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'),
        (call) async => call.method == 'isMaximized' ? false : null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => root.path,
      );
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          builder: (context, child) => WindowFrame(child!),
          home: const SizedBox(),
        ),
      );

      final startedUploads = Set<BackgroundTask>.identity();
      void trackUploads() {
        final latest = BackgroundTasks.instance.latest('webdav-upload');
        if (latest != null) {
          startedUploads.add(latest);
        }
      }

      BackgroundTasks.instance.addListener(trackUploads);

      addTearDown(() async {
        BackgroundTasks.instance.removeListener(trackUploads);
        DataSync.automaticUploadCooldown = previousCooldown;
        DataSync.instance = previousSync;
        appdata.settings['webdav'] = previousWebdav;
        appdata.implicitData['webdavAutoSync'] = previousAutoSync;
        await tester.runAsync(() async {
          if (root.existsSync()) await root.delete(recursive: true);
        });
      });

      DataSync.instance = null;
      DataSync.automaticUploadCooldown = const Duration(milliseconds: 300);
      appdata.settings['webdav'] = ['http://127.0.0.1:1/', 'user', 'pass'];
      appdata.implicitData['webdavAutoSync'] = false;
      final sync = DataSync();
      appdata.implicitData['webdavAutoSync'] = true;

      await tester.runAsync(() async {
        // 1. First automatic upload runs immediately.
        await sync.uploadData();
        expect(startedUploads.length, 1);

        // 2. Rapid burst during cooldown coalesces into a single queued upload.
        final queued = <Future<Res<bool>>>[];
        for (var i = 0; i < 12; i++) {
          queued.add(sync.uploadData());
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(sync.uploadQueued, isTrue);
        expect(startedUploads.length, 1);

        await Future.wait(queued).timeout(const Duration(seconds: 5));
        expect(startedUploads.length, 2);
        expect(sync.uploadQueued, isFalse);

        // 3. Manual upload (force: true) wakes and bypasses cooldown immediately.
        final pendingAuto = sync.uploadData();
        expect(sync.uploadQueued, isTrue);
        expect(startedUploads.length, 2);

        final watch = Stopwatch()..start();
        final forced = sync.uploadData(force: true);
        await Future.wait([pendingAuto, forced]).timeout(
          const Duration(seconds: 5),
        );
        watch.stop();
        expect(startedUploads.length, 3);
        expect(
          watch.elapsedMilliseconds,
          lessThan(250),
          reason: 'Manual upload must not wait for automatic upload cooldown',
        );
      });
      await tester.pump(const Duration(seconds: 2));
    },
  );

  test(
    'HistoryImageProvider batches cover refresh and avoids duplicate loadComicInfo',
    () async {
      final previousSync = DataSync.instance;
      final spy = _SpyDataSync();
      DataSync.instance = spy;
      final manager = ComicSourceManager();
      var loadCalls = 0;
      var sawBatchInsideLoad = false;
      final png1x1 = <int>[
        0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d,
        0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4, 0x89, 0x00, 0x00, 0x00,
        0x0a, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9c, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0d, 0x0a, 0x2d, 0xb4, 0x00, 0x00, 0x00, 0x00, 0x49,
        0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
      ];
      const coverUrl = 'https://example.invalid/new-cover.png';
      final source = sourceFixture(
        details: (id) async {
          loadCalls++;
          sawBatchInsideLoad = spy.insideBatch;
          return Res(
            ComicDetails.fromJson({
              'title': 'Updated Title',
              'cover': coverUrl,
              'tags': <String, List<String>>{},
              'comicId': id,
              'sourceKey': 'availability-fixture',
              'chapters': const {'ep1': 'Ch 1'},
            }),
          );
        },
      );
      final root = await Directory.systemTemp.createTemp('history-img-');
      App.dataPath = root.path;
      App.cachePath = root.path;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => root.path,
          );
      await HistoryManager().init();
      await LocalFavoritesManager().init();
      manager.add(source);
      HistoryImageProvider.clearRefreshCacheForTesting();
      await CacheManager().writeCache(
        '$coverUrl@${source.key}@comic-dup-1',
        png1x1,
      );
      addTearDown(() async {
        HistoryImageProvider.clearRefreshCacheForTesting();
        manager.remove(source.key);
        HistoryManager().close();
        LocalFavoritesManager().close();
        DataSync.instance = previousSync;
        if (root.existsSync()) await root.delete(recursive: true);
      });

      final history = History.fromMap({
        'id': 'comic-dup-1',
        'title': 'Old Title',
        'subtitle': '',
        'cover': 'https://example.invalid/old-missing.png',
        'type': ComicType.fromKey(source.key).value,
        'time': DateTime.now().millisecondsSinceEpoch,
        'ep': 1,
        'page': 1,
      });
      HistoryManager().addHistory(history);

      final provider = HistoryImageProvider(history);
      final chunks = StreamController<ImageChunkEvent>.broadcast();
      addTearDown(chunks.close);

      final bytes1 = await provider.load(chunks, () {});
      expect(bytes1, png1x1);
      expect(loadCalls, 1);
      expect(sawBatchInsideLoad, isTrue);
      expect(spy.batchCount, 1);
      expect(history.cover, coverUrl);

      // A second provider instance with the newly saved cover URL succeeds
      // and must NOT trigger a duplicate background _scheduleSourceRefresh().
      final provider2 = HistoryImageProvider(history);
      final bytes2 = await provider2.load(chunks, () {});
      expect(bytes2, png1x1);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(loadCalls, 1);
    },
  );

  test(
    'LocalFavoritesManager.removeInvalid batches automatic uploads',
    () async {
      final previousSync = DataSync.instance;
      final spy = _SpyDataSync();
      DataSync.instance = spy;
      final root = await Directory.systemTemp.createTemp('remove-invalid-');
      App.dataPath = root.path;
      App.cachePath = root.path;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => root.path,
          );
      await LocalFavoritesManager().init();
      addTearDown(() async {
        LocalFavoritesManager().close();
        DataSync.instance = previousSync;
        if (root.existsSync()) await root.delete(recursive: true);
      });

      final manager = LocalFavoritesManager();
      manager.createFolder('InvalidBatch');
      final missingType = ComicType.fromKey('nonexistent_source_key');
      for (var i = 0; i < 3; i++) {
        manager.addComic(
          'InvalidBatch',
          FavoriteItem(
            id: 'missing-$i',
            name: 'Missing $i',
            coverPath: '',
            author: '',
            type: missingType,
            tags: const [],
          ),
        );
      }

      final removed = await manager.removeInvalid();
      expect(removed, 3);
      expect(spy.batchCount, 1);
    },
  );
}
