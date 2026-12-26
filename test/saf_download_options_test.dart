import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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
}
