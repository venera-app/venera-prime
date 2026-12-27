import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/cache_manager.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/pages/settings/settings_page.dart';

import 'support/test_translations.dart';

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
  });

  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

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
        expect(await CacheManager().findCache('test-key'), isNotNull);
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
      await tester.tap(
        find.descendant(of: clearRow, matching: find.text('Clear')),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(PaintingBinding.instance.imageCache.currentSize, 0);
      final remaining = await tester.runAsync(
        () => CacheManager().findCache('test-key'),
      );
      expect(remaining, isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 3));
    },
  );
}
