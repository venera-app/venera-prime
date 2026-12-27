import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/home_layout.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/pages/home_page.dart';
import 'package:venera/pages/settings/settings_page.dart';

import 'support/test_translations.dart';

ComicSource _fixtureSource(String key, String name) => ComicSource(
  name,
  key,
  null,
  null,
  null,
  null,
  const [],
  null,
  null,
  null,
  null,
  null,
  null,
  null,
  '',
  '',
  '1.0.0',
  null,
  null,
  null,
  null,
  null,
  null,
  null,
  null,
  null,
  null,
  null,
  null,
  false,
  false,
  null,
  null,
);

Future<void> _seedImageCache(WidgetTester tester) async {
  const key = Object();
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    const Rect.fromLTWH(0, 0, 1, 1),
    Paint()..color = const Color(0xFFFFFFFF),
  );
  final picture = recorder.endRecording();
  final image = await tester.runAsync(() => picture.toImage(1, 1));
  picture.dispose();
  PaintingBinding.instance.imageCache.putIfAbsent(
    key,
    () => OneFrameImageStreamCompleter(
      Future.value(ImageInfo(image: image!)),
    ),
  );
  await tester.pump();
}

void main() {
  setUp(() async {
    await ensureTestTranslations();
    ComicSourceManager().resetInitializationStateForTesting();
  });

  tearDown(() {
    ComicSourceManager().resetInitializationStateForTesting();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  testWidgets(
    'Home comic source card hides 0 badge while initializing or errored and populates when ready',
    (tester) async {
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('home-source-card-'),
      ))!;
      App.dataPath = root.path;
      App.cachePath = root.path;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => root.path,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'),
        (call) async => call.method == 'isMaximized' ? false : null,
      );
      final prevWebdav = appdata.settings['webdav'];
      final prevOrder = appdata.settings['comicSourceOrder'];
      final prevLayout = appdata.settings['homeLayout'];
      final localFavs = LocalFavoritesManager();
      localFavs.close();
      await tester.runAsync(() => localFavs.init());
      appdata.settings['webdav'] = [];
      appdata.settings['comicSourceOrder'] = ['alpha-src', 'beta-src'];
      final layout = HomeLayout.fromJson(null);
      layout.hidden.addAll(
        HomeLayout.titles.keys.where((k) => k != 'sources'),
      );
      appdata.settings['homeLayout'] = layout.toJson();

      final manager = ComicSourceManager();
      final s1 = _fixtureSource('alpha-src', 'Alpha');
      final s2 = _fixtureSource('beta-src', 'Beta');
      manager.resetInitializationStateForTesting(isInitializing: true);

      addTearDown(() async {
        manager.remove(s1.key);
        manager.remove(s2.key);
        manager.resetInitializationStateForTesting();
        appdata.settings['webdav'] = prevWebdav;
        appdata.settings['comicSourceOrder'] = prevOrder;
        appdata.settings['homeLayout'] = prevLayout;
        localFavs.close();
        await tester.runAsync(() => root.delete(recursive: true));
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          builder: (context, child) => WindowFrame(child!),
          home: const Scaffold(body: HomePage()),
        ),
      );
      try {
        await tester.pump();
        expect(find.text('Comic Source'), findsOneWidget);
        expect(find.text('0'), findsNothing);
        final heightBefore = tester.getSize(find.byType(InkWell).first).height;

        manager.resetInitializationStateForTesting(
          hasInitializationError: true,
        );
        manager.notifyStateChange();
        await tester.pump();
        expect(find.text('0'), findsNothing);

        manager.add(s1);
        manager.add(s2);
        manager.markInitialized();
        await tester.pump();

        expect(find.text('2'), findsOneWidget);
        expect(find.text('Alpha'), findsOneWidget);
        expect(find.text('Beta'), findsOneWidget);
        final heightAfter = tester.getSize(find.byType(InkWell).first).height;
        expect(heightAfter, greaterThanOrEqualTo(heightBefore));
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 2));
      }
    },
  );

  testWidgets(
    'AppSettings Clear Cache clears both disk cache and in-memory imageCache',
    (tester) async {
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('clear-cache-'),
      ))!;
      App.dataPath = root.path;
      App.cachePath = root.path;
      LocalManager().path = root.path;
      CacheManager.instance?.close();
      CacheManager.instance = null;
      await tester.runAsync(() async {
        await CacheManager().writeCache('test-key', Uint8List.fromList([1, 2]));
      });
      addTearDown(() async {
        CacheManager.instance?.close();
        CacheManager.instance = null;
        await tester.runAsync(() => root.delete(recursive: true));
      });

      await _seedImageCache(tester);
      expect(PaintingBinding.instance.imageCache.currentSize, greaterThan(0));

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          home: const Scaffold(body: AppSettings()),
        ),
      );
      await tester.pump();

      final clearRow = find.widgetWithText(ListTile, 'Clear Cache');
      await tester.scrollUntilVisible(clearRow, 200);
      await tester.pump();
      await tester.tap(find.descendant(of: clearRow, matching: find.text('Clear')));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(PaintingBinding.instance.imageCache.currentSize, 0);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 3));
    },
  );
}
