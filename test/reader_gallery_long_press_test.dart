import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/pages/reader/reader.dart';
import 'package:venera/utils/translations.dart';

void main() {
  testWidgets(
    'gallery keeps long-press zoom working across round-trip, interrupted fling, drag, and boundary swipes',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await AppTranslation.init();
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('gallery-lp-'),
      ))!;
      App.dataPath = root.path;
      App.cachePath = root.path;
      final local = LocalManager();
      addTearDown(() async {
        local.close();
        LocalFavoritesManager().close();
        HistoryManager().close();
        await tester.runAsync(() => root.delete(recursive: true));
      });
      for (final channel in [
        'flutter_memory_info',
        'window_manager',
        'venera/method_channel',
      ]) {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          MethodChannel(channel),
          (call) async => call.method == 'isMaximized' ? false : null,
        );
      }
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => root.path,
      );
      appdata.settings['enablePageAnimation'] = false;
      appdata.settings['readerTwoPageSpread'] = false;
      appdata.settings['limitImageWidth'] = false;
      appdata.settings['enableTapToTurnPages'] = false;
      appdata.settings['enableDoubleTapToZoom'] = false;
      appdata.settings['enableLongPressToZoom'] = true;
      appdata.settings['longPressZoomPosition'] = 'tap';
      appdata.settings['enableClockAndBatteryInfoInReader'] = false;
      appdata.settings['enableTurnPageByVolumeKey'] = false;
      appdata.settings['recordReadingStatistics'] = false;
      appdata.settings['removeReadLaterOnComplete'] = false;
      appdata.settings['webdav'] = [];
      appdata.settings['readerMode'] = 'galleryLeftToRight';
      appdata.settings['readerWaterfall'] = false;

      late LocalComic comic;
      const chapters = ComicChapters({'ep1': 'First'});
      await tester.runAsync(() async {
        File('${root.path}/local_path').writeAsStringSync('${root.path}/local');
        final bytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==',
        );
        final dir = Directory('${root.path}/local/comic/ep1')
          ..createSync(recursive: true);
        for (var i = 1; i <= 5; i++) {
          File('${dir.path}/$i.png').writeAsBytesSync(bytes);
        }
        await local.init();
        await LocalFavoritesManager().init();
        await HistoryManager().init();
        comic = LocalComic(
          id: 'gallery-lp',
          title: 'GalleryLP',
          subtitle: '',
          tags: [],
          directory: 'comic',
          chapters: chapters,
          cover: 'ep1/1.png',
          comicType: ComicType.local,
          downloadedChapters: chapters.ids.toList(),
          createdAt: DateTime.now(),
        );
        await local.add(comic);
      });

      Future<void> pumpFrames(int totalMs) async {
        for (var elapsed = 0; elapsed < totalMs; elapsed += 16) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      Future<void> settle() async {
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 200));
        }
      }

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          builder: (context, child) => Material(child: WindowFrame(child!)),
          home: Reader(
            type: ComicType.local,
            cid: comic.id,
            name: comic.title,
            chapters: chapters,
            initialChapter: 1,
            history: History.fromModel(model: comic, ep: 1, page: 1),
            author: '',
            tags: [],
          ),
        ),
      );
      await settle();

      dynamic readerState() => tester.state(find.byType(Reader));
      dynamic galleryState() =>
          (find
                      .byWidgetPredicate(
                        (w) => w.runtimeType.toString() == '_GalleryMode',
                      )
                      .evaluate()
                      .first
                  as StatefulElement)
              .state;

      Future<double> waitForInitialScale(int page) async {
        for (
          var i = 0;
          i < 10 && galleryState().initialScaleForPage(page) == null;
          i++
        ) {
          await settle();
        }
        return galleryState().initialScaleForPage(page) as double;
      }

      final center = tester.getRect(find.byType(Reader)).center;

      Future<double?> longPressAndMeasure() async {
        final g = await tester.startGesture(center);
        await pumpFrames(650);
        final page = readerState().page as int;
        final scale =
            galleryState().pageStates[page]?.controller.scale as double?;
        await g.up();
        await pumpFrames(600);
        return scale;
      }

      final initial1 = await waitForInitialScale(1);
      expect(await longPressAndMeasure(), greaterThan(initial1 * 1.5));

      // Round-trip page 1 -> page 2 -> page 1 with allowImplicitScrolling: true.
      await tester.flingFrom(center, const Offset(-600, 0), 1500);
      await pumpFrames(600);
      expect(readerState().page, 2);
      final initial2 = galleryState().initialScaleForPage(2) as double;
      expect(await longPressAndMeasure(), greaterThan(initial2 * 1.5));

      await tester.flingFrom(center, const Offset(600, 0), 1500);
      await pumpFrames(600);
      expect(readerState().page, 1);
      expect(galleryState().pageStates[1], isNotNull);
      expect(await longPressAndMeasure(), greaterThan(initial1 * 1.5));

      // Stop a fling mid-motion, release, and immediately long-press.
      await tester.flingFrom(center, const Offset(-600, 0), 1500);
      await pumpFrames(32);
      final stopGesture = await tester.startGesture(center);
      await pumpFrames(16);
      await stopGesture.up();
      await pumpFrames(600);
      final settledPage = readerState().page as int;
      final settledInitial =
          galleryState().initialScaleForPage(settledPage) as double;
      expect(await longPressAndMeasure(), greaterThan(settledInitial * 1.5));

      // Return to page 1, leave it zoomed in, switch away and back, and verify
      // reset completes smoothly while keeping long-press zoom working.
      readerState().toPage(1, animate: false);
      await pumpFrames(200);
      final p1Controller = galleryState().pageStates[1]?.controller;
      expect(p1Controller, isNotNull);
      p1Controller.updateMultiple(
        scale: initial1 * 2.0,
        position: const Offset(40, 20),
      );
      await pumpFrames(32);
      readerState().toPage(2, animate: false);
      await pumpFrames(600);
      expect(readerState().page, 2);
      readerState().toPage(1, animate: false);
      await pumpFrames(200);
      final returnedController = galleryState().pageStates[1]?.controller;
      expect(returnedController, isNotNull);
      expect(returnedController.scale, closeTo(initial1, 1.0));
      expect(returnedController.position.distance, lessThan(1.0));
      expect(await longPressAndMeasure(), greaterThan(initial1 * 1.5));

      // Hold long-press while moving across a page change (no null-check crash).
      final dragLP = await tester.startGesture(center);
      await pumpFrames(350);
      expect(galleryState().isLongPressing, isTrue);
      readerState().toPage(2, animate: false);
      await dragLP.moveBy(const Offset(-80, 0));
      await pumpFrames(64);
      await dragLP.up();
      await pumpFrames(300);
      expect(tester.takeException(), isNull);
      expect(await longPressAndMeasure(), greaterThan(initial2 * 1.5));

      // Boundary swipe past page 1 (index 0) jumps back without evicting page 1.
      readerState().toPage(1, animate: false);
      await pumpFrames(200);
      await tester.flingFrom(center, const Offset(600, 0), 1500);
      await pumpFrames(600);
      expect(readerState().page, 1);
      expect(galleryState().pageStates[1], isNotNull);
      expect(await longPressAndMeasure(), greaterThan(initial1 * 1.5));

      // Distant page eviction (>2 pages away) cleans up old controllers.
      readerState().toPage(5, animate: false);
      await pumpFrames(200);
      expect(galleryState().pageStates.containsKey(1), isFalse);

      // Boundary swipe past last page (totalPages + 1) keeps page 5 controller.
      final initial5 = await waitForInitialScale(5);
      await tester.flingFrom(center, const Offset(-600, 0), 1500);
      await pumpFrames(600);
      expect(readerState().page, 5);
      expect(galleryState().pageStates[5], isNotNull);
      expect(await longPressAndMeasure(), greaterThan(initial5 * 1.5));

      // Returning to page 1 after eviction rebuilds and restores zoom.
      readerState().toPage(1, animate: false);
      await pumpFrames(200);
      final rebuiltInitial = await waitForInitialScale(1);
      expect(await longPressAndMeasure(), greaterThan(rebuiltInitial * 1.5));

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 2));
      await settle();
    },
  );
}
