import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/download_debug_stats.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/pages/settings/settings_page.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/translations.dart';

import 'support/test_translations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SAF download defaults and native concurrency forwarding', () {
    test('defaults to direct mode and half CPU thread count clamped to 1..8', () {
      final expectedThreads = (Platform.numberOfProcessors ~/ 2).clamp(1, 8);
      final defaults = Settings.defaultData();
      expect(Settings.defaultHalfCpuThreads, expectedThreads);
      expect(defaults['safDownloadMode'], 'direct');
      expect(defaults['safDirectWriteThreads'], expectedThreads);
      expect(defaults['safCopyThreads'], expectedThreads);
      appdata.settings['maxConcurrentDownloads'] = 0;
      expect(LocalManager().maxConcurrentDownloads, 1);
      appdata.settings['maxConcurrentDownloads'] = 12;
      expect(LocalManager().maxConcurrentDownloads, 6);
      appdata.settings['maxConcurrentDownloads'] = 5;
      expect(LocalManager().maxConcurrentDownloads, 5);
    });

    test('copyDirectoryToSafNative forwards clamped concurrency 1..8', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('flutter_saf/metadata'),
            (call) async {
              calls.add(call);
              if (call.method == 'startCopyToSaf') return 'op-1';
              if (call.method == 'copyStatus') {
                return <String, dynamic>{
                  'scanning': false,
                  'totalFiles': 1,
                  'totalBytes': 10,
                  'completedFiles': 1,
                  'completedBytes': 10,
                  'done': true,
                  'cancelled': false,
                  'error': null,
                };
              }
              return null;
            },
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('flutter_saf/metadata'),
              null,
            );
      });

      await copyDirectoryToSafNative('/tmp/src', 'android://dst', concurrency: 3);
      await copyDirectoryToSafNative('/tmp/src', 'android://dst', concurrency: 99);
      await copyDirectoryToSafNative('/tmp/src', 'android://dst', concurrency: 0);

      final startCalls = calls
          .where((c) => c.method == 'startCopyToSaf')
          .map((c) => (c.arguments as Map)['concurrency'])
          .toList();
      expect(startCalls, [3, 8, 1]);
    });
  });

  group('DownloadDebugStats', () {
    setUp(DownloadDebugStats.clear);

    test('caps entries at 20 and computes rates and percentiles', () {
      for (var i = 0; i < 25; i++) {
        DownloadDebugStats.record(
          ChapterDownloadMetric(
            timestamp: DateTime(2026, 12, 26, 12, 0, i),
            comicTitle: 'Comic $i',
            chapterId: 'ch$i',
            mode: 'SAF-Direct',
            pageCount: 10,
            totalBytes: 1000,
            downloadDurationMs: 500,
            avgPageWriteMs: 5.0,
            p90PageWriteMs: 10.0,
            safFlushDurationMs: 250,
            safFlushBytes: 1000,
            safConcurrency: 4,
            endToEndDurationMs: 1000,
            peakBytesPerSec: 4000,
            retryCount: 0,
            skippedCount: 0,
          ),
        );
      }
      expect(DownloadDebugStats.entries.length, DownloadDebugStats.maxEntries);
      final latest = DownloadDebugStats.entries.first;
      expect(latest.chapterId, 'ch24');
      expect(latest.downloadBytesPerSec, 2000);
      expect(latest.safFlushBytesPerSec, 4000);
      expect(latest.endToEndBytesPerSec, 1000);
      expect(DownloadDebugStats.percentile([10, 20, 30, 40, 50], 0.9), 46.0);
    });
  });

  testWidgets('DebugPage places stats cards below Result and localizes labels', (
    tester,
  ) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('debug-page-test-'),
    ))!;
    addTearDown(() async {
      LocalManager().close();
      await tester.runAsync(() => dir.delete(recursive: true));
    });
    App.dataPath = dir.path;
    App.cachePath = dir.path;
    await ensureTestTranslations();
    LocalManager().close();
    await tester.runAsync(() => LocalManager().init());

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.rootNavigatorKey,
        locale: const Locale('zh', 'CN'),
        home: const Scaffold(body: DebugPage()),
      ),
    );
    await tester.pump();

    final resultFinder = find.text('Result'.tl);
    final runtimeCardFinder = find.text('Runtime & Storage Status'.tl);
    expect(resultFinder, findsOneWidget);
    expect(runtimeCardFinder, findsOneWidget);

    final resultY = tester.getTopLeft(resultFinder).dy;
    final runtimeY = tester.getTopLeft(runtimeCardFinder).dy;
    expect(runtimeY, greaterThan(resultY));

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets(
    'DebugPage separates browsing cache, staging cache, and system files',
    (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('debug-cache-breakdown-'),
      ))!;
      addTearDown(() async {
        LocalManager().close();
        await tester.runAsync(() => dir.delete(recursive: true));
      });
      App.dataPath = '${dir.path}/data';
      App.cachePath = '${dir.path}/cache';
      Directory(App.dataPath).createSync(recursive: true);
      Directory('${App.cachePath}/cache/0').createSync(recursive: true);
      File('${App.cachePath}/cache/0/img1').writeAsBytesSync(List.filled(100, 1));
      File('${App.cachePath}/cache/0/img2').writeAsBytesSync(List.filled(200, 2));
      Directory('${App.cachePath}/saf_download_staging/task/active')
          .createSync(recursive: true);
      File('${App.cachePath}/saf_download_staging/task/active/p0.jpg')
          .writeAsBytesSync(List.filled(300, 3));
      Directory('${App.cachePath}/oat_primary/arm64')
          .createSync(recursive: true);
      File('${App.cachePath}/oat_primary/arm64/base.art')
          .writeAsBytesSync(List.filled(400, 4));
      await ensureTestTranslations();
      LocalManager().close();
      await tester.runAsync(() => LocalManager().init());

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: App.rootNavigatorKey,
          locale: const Locale('zh', 'CN'),
          builder: (context, child) => OverlayWidget(child!),
          home: const Scaffold(body: DebugPage()),
        ),
      );
      await tester.pump();

      final measureBtn = find.text('Measure disk'.tl);
      await tester.scrollUntilVisible(
        measureBtn,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(measureBtn);
      await tester.pump();
      await tester.tap(measureBtn);
      await tester.pump();
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        if (find.text('Tap Measure disk below'.tl).evaluate().isEmpty) {
          break;
        }
      }

      expect(find.text('Browsing disk cache'.tl), findsOneWidget);
      expect(find.text('Download staging'.tl), findsOneWidget);
      expect(find.text('Other / system files'.tl), findsOneWidget);
      expect(find.text('Cache folder total'.tl), findsOneWidget);
      final selectableValues = tester
          .widgetList<SelectableText>(find.byType(SelectableText))
          .map((w) => w.data ?? '')
          .toList();
      expect(
        selectableValues,
        contains(contains('oat_primary')),
        reason: 'Actual SelectableText values: $selectableValues',
      );
      expect(
        selectableValues,
        contains(contains('Android runtime cache (safe to ignore)'.tl)),
      );
      expect(
        selectableValues,
        contains(
          contains(
            '@files files / @size'.tlParams({'files': 4, 'size': '1000 B'}),
          ),
        ),
      );

      // Cleaning staging should immediately update Download staging & total.
      final cleanBtn = find.text('Clean staging cache'.tl);
      await tester.ensureVisible(cleanBtn);
      await tester.pump();
      await tester.tap(cleanBtn);
      await tester.pump();
      final expectedUpdatedTotal = '@files files / @size'.tlParams({
        'files': 3,
        'size': '700 B',
      });
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        final current = tester
            .widgetList<SelectableText>(find.byType(SelectableText))
            .map((w) => w.data ?? '');
        if (current.any((s) => s.contains(expectedUpdatedTotal))) {
          break;
        }
      }
      final updatedValues = tester
          .widgetList<SelectableText>(find.byType(SelectableText))
          .map((w) => w.data ?? '')
          .toList();
      expect(
        updatedValues,
        contains(
          contains(
            '@files files / @size'.tlParams({'files': 3, 'size': '700 B'}),
          ),
        ),
        reason: 'Updated SelectableText values: $updatedValues',
      );
      expect(
        updatedValues,
        contains(
          '@files files / @size'.tlParams({'files': 0, 'size': '0 B'}),
        ),
      );
      await tester.pump(const Duration(seconds: 4));

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
}
