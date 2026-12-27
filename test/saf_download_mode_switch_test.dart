import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/init.dart';
import 'package:venera/network/download.dart';
import 'package:venera/pages/settings/settings_page.dart';
import 'package:venera/utils/data_sync.dart';
import 'package:venera/utils/translations.dart';

class _NoopDataSync with ChangeNotifier implements DataSync {
  @override
  void onDataChanged() {}

  @override
  Future<Res<bool>> uploadData({
    bool force = false,
    bool allowOverwriteNewer = false,
  }) async => const Res(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestSource implements ComicSource {
  _TestSource(this.key);

  @override
  final String key;

  @override
  String get name => key;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(AppTranslation.init);

  Future<({Directory temp, LocalManager manager, _TestSource source})>
  setupEnv(WidgetTester tester, {bool isSafPath = false}) async {
    final previousSync = DataSync.instance;
    DataSync.instance = _NoopDataSync();
    final temp = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('saf-mode-switch-'),
    ))!;
    App.dataPath = temp.path;
    App.cachePath = '${temp.path}/cache';
    Directory(App.cachePath).createSync(recursive: true);
    if (isSafPath) {
      File('${temp.path}/local_path').writeAsStringSync('android://saf-root');
    } else {
      final localDir = Directory('${temp.path}/local')..createSync();
      File('${temp.path}/local_path').writeAsStringSync(localDir.path);
    }

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => temp.path,
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      (call) async => call.method == 'isMaximized' ? false : null,
    );

    final source = _TestSource('saf-mode-src-${temp.path.hashCode}');
    ComicSourceManager().add(source);

    final manager = LocalManager();
    await tester.runAsync(() async {
      manager.close();
      await manager.init();
    });
    if (isSafPath) {
      manager.path = 'android://saf-root';
    }

    addTearDown(() async {
      DataSync.instance = previousSync;
      resetComicSourcesInitializationForTesting();
      manager.downloadingTasks.clear();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'),
        null,
      );
      manager.close();
      await tester.runAsync(() => temp.delete(recursive: true));
    });

    return (temp: temp, manager: manager, source: source);
  }

  Future<void> pumpModeSelector(
    WidgetTester tester, {
    required VoidCallback onSwitched,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: App.rootNavigatorKey,
        builder: (context, child) => OverlayWidget(child!),
        home: Scaffold(
          body: Builder(
            builder: (context) => SelectSetting(
              title: 'External Storage (SAF) Download Mode'.tl,
              settingKey: 'safDownloadMode',
              optionTranslation: {
                'direct': 'Direct Write (Default)'.tl,
                'staging': 'Cache First, Batch Copy (Faster)'.tl,
              },
              beforeChange: (value) =>
                  confirmSafDownloadModeChange(context, value),
              onChanged: () {
                onSwitched();
                context.showMessage(message: 'Download mode switched'.tl);
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> flushAppdataSave(WidgetTester tester) async {
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }

  Future<void> waitForDialog(WidgetTester tester) async {
    for (var i = 0; i < 10 && find.byType(AlertDialog).evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  Future<void> selectOption(WidgetTester tester, String optionLabel) async {
    await tester.tap(find.byType(Select));
    await tester.pumpAndSettle();
    await tester.tap(find.text(optionLabel).last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> expectBlockedSwitch(
    WidgetTester tester, {
    required String optionLabel,
    required String expectedMode,
    required String expectedMessage,
    required int Function() switchedCount,
  }) async {
    await selectOption(tester, optionLabel);
    expect(appdata.settings['safDownloadMode'], expectedMode);
    expect(switchedCount(), 0);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text(expectedMessage), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
  }

  group('SAF download mode switch translations', () {
    test('defines zh_CN and zh_TW entries for SAF switch and settings search', () {
      final decoded =
          jsonDecode(File('assets/translation.json').readAsStringSync())
              as Map<String, dynamic>;
      const keys = [
        'Finish or cancel unfinished downloads before switching download mode.',
        'Switch SAF Download Mode',
        'Current library uses local internal storage (@path). SAF download mode only takes effect after switching to an external SAF folder. Switch to "@mode" anyway?',
        'Switch external storage download mode to "@mode"?\n\nDetected @files leftover staging files in cache. You can clear them in Debug settings -> Clean staging cache.',
        'Switch external storage download mode to "@mode"? This will apply to subsequent downloads.',
        'Download mode switched',
        'Search settings',
        'No matching settings',
      ];
      for (final locale in ['zh_CN', 'zh_TW']) {
        final map = decoded[locale] as Map<String, dynamic>;
        for (final key in keys) {
          expect(
            map[key],
            isA<String>().having((s) => s.trim(), 'non-empty', isNotEmpty),
            reason: 'Missing "$key" in $locale',
          );
        }
      }
    });
  });

  group('SAF download mode switch detection & confirmation', () {
    testWidgets(
      'blocks switch when comic sources initialization fails on cold start',
      (tester) async {
        final prevMode = appdata.settings['safDownloadMode'];
        appdata.settings['safDownloadMode'] = 'direct';
        addTearDown(() => appdata.settings['safDownloadMode'] = prevMode);

        await setupEnv(tester);
        resetComicSourcesInitializationForTesting(
          startPending: true,
          initializer: () async {
            ComicSourceManager().markInitializationFailed();
            throw StateError('cold init failed');
          },
        );

        var switched = 0;
        await pumpModeSelector(tester, onSwitched: () => switched++);

        await expectBlockedSwitch(
          tester,
          optionLabel: 'Cache First, Batch Copy (Faster)'.tl,
          expectedMode: 'direct',
          expectedMessage:
              "${'Initialize comic sources'.tl}: ${'Failed'.tl}",
          switchedCount: () => switched,
        );

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      'blocks switch when paused, errored, or queued unfinished downloads exist',
      (tester) async {
        final prevMode = appdata.settings['safDownloadMode'];
        appdata.settings['safDownloadMode'] = 'direct';
        addTearDown(() => appdata.settings['safDownloadMode'] = prevMode);

        final env = await setupEnv(tester, isSafPath: true);
        var switched = 0;
        await pumpModeSelector(tester, onSwitched: () => switched++);

        final blockedMsg =
            'Finish or cancel unfinished downloads before switching download mode.'
                .tl;
        final cases = <Map<String, dynamic>>[
          {
            'type': 'ImagesDownloadTask',
            'source': env.source.key,
            'comicId': 'p1',
            'comicTitle': 'Paused',
            'manualPaused': true,
          },
          {
            'type': 'ImagesDownloadTask',
            'source': env.source.key,
            'comicId': 'e1',
            'comicTitle': 'Errored',
            'isError': true,
          },
          {
            'type': 'ImagesDownloadTask',
            'source': env.source.key,
            'comicId': 'q1',
            'comicTitle': 'Queued',
          },
        ];
        for (final taskJson in cases) {
          env.manager.downloadingTasks
            ..clear()
            ..add(ImagesDownloadTask.fromJson(taskJson)!);
          await expectBlockedSwitch(
            tester,
            optionLabel: 'Cache First, Batch Copy (Faster)'.tl,
            expectedMode: 'direct',
            expectedMessage: blockedMsg,
            switchedCount: () => switched,
          );
        }

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      'prompts local-storage notice on non-SAF library; Cancel keeps old value and Confirm switches',
      (tester) async {
        final prevMode = appdata.settings['safDownloadMode'];
        appdata.settings['safDownloadMode'] = 'direct';
        addTearDown(() => appdata.settings['safDownloadMode'] = prevMode);

        final env = await setupEnv(tester, isSafPath: false);
        var switched = 0;
        await pumpModeSelector(tester, onSwitched: () => switched++);

        // Selecting the same mode is a no-op without dialog.
        await selectOption(tester, 'Direct Write (Default)'.tl);
        expect(find.byType(AlertDialog), findsNothing);
        expect(appdata.settings['safDownloadMode'], 'direct');

        // Selecting staging shows local-storage warning dialog -> Cancel keeps 'direct'.
        await selectOption(tester, 'Cache First, Batch Copy (Faster)'.tl);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text('Switch SAF Download Mode'.tl), findsOneWidget);
        expect(
          find.text(
            'Current library uses local internal storage (@path). SAF download mode only takes effect after switching to an external SAF folder. Switch to "@mode" anyway?'
                .tlParams({
                  'path': env.manager.path,
                  'mode': 'Cache First, Batch Copy (Faster)'.tl,
                }),
          ),
          findsOneWidget,
        );

        await tester.tap(find.text('Cancel'.tl));
        await tester.pumpAndSettle();
        expect(appdata.settings['safDownloadMode'], 'direct');
        expect(switched, 0);

        // Confirm switches to 'staging' and shows confirmation toast.
        await selectOption(tester, 'Cache First, Batch Copy (Faster)'.tl);
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.tap(find.text('Confirm'.tl));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(appdata.settings['safDownloadMode'], 'staging');
        expect(switched, 1);
        expect(find.text('Download mode switched'.tl), findsOneWidget);

        await tester.pump(const Duration(seconds: 4));
        await flushAppdataSave(tester);

        // Switching staging -> direct on local storage still surfaces leftover
        // staging files if present.
        final stagingDir = Directory(
          '${App.cachePath}/saf_download_staging/local_leftover/active',
        )..createSync(recursive: true);
        File('${stagingDir.path}/0.jpg').writeAsBytesSync([1, 2, 3]);

        await selectOption(tester, 'Direct Write (Default)'.tl);
        await waitForDialog(tester);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(
          find.textContaining('Detected 1 leftover staging files in cache.'),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'.tl));
        await tester.pumpAndSettle();
        expect(appdata.settings['safDownloadMode'], 'staging');

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      'prompts SAF confirmation with leftover staging file count when leaving staging mode',
      (tester) async {
        final prevMode = appdata.settings['safDownloadMode'];
        appdata.settings['safDownloadMode'] = 'staging';
        addTearDown(() => appdata.settings['safDownloadMode'] = prevMode);

        await setupEnv(tester, isSafPath: true);
        final stagingDir = Directory(
          '${App.cachePath}/saf_download_staging/old_task/active',
        )..createSync(recursive: true);
        File('${stagingDir.path}/0.jpg').writeAsBytesSync([1, 2, 3]);
        File('${stagingDir.path}/1.jpg').writeAsBytesSync([4, 5, 6]);

        var switched = 0;
        await pumpModeSelector(tester, onSwitched: () => switched++);

        // Switching staging -> direct detects 2 leftover staging files.
        await selectOption(tester, 'Direct Write (Default)'.tl);
        await waitForDialog(tester);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(
          find.text(
            'Switch external storage download mode to "@mode"?\n\nDetected @files leftover staging files in cache. You can clear them in Debug settings -> Clean staging cache.'
                .tlParams({
                  'mode': 'Direct Write (Default)'.tl,
                  'files': 2,
                }),
          ),
          findsOneWidget,
        );

        // Cancel preserves 'staging'.
        await tester.tap(find.text('Cancel'.tl));
        await tester.pumpAndSettle();
        expect(appdata.settings['safDownloadMode'], 'staging');
        expect(switched, 0);

        // Confirm switches to 'direct'.
        await selectOption(tester, 'Direct Write (Default)'.tl);
        await waitForDialog(tester);
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.tap(find.text('Confirm'.tl));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(appdata.settings['safDownloadMode'], 'direct');
        expect(switched, 1);
        expect(find.text('Download mode switched'.tl), findsOneWidget);
        await tester.pump(const Duration(seconds: 4));
        await flushAppdataSave(tester);

        // Switching direct -> staging shows standard SAF prompt (no leftover notice).
        await selectOption(tester, 'Cache First, Batch Copy (Faster)'.tl);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(
          find.text(
            'Switch external storage download mode to "@mode"? This will apply to subsequent downloads.'
                .tlParams({'mode': 'Cache First, Batch Copy (Faster)'.tl}),
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Confirm'.tl));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(appdata.settings['safDownloadMode'], 'staging');
        expect(switched, 2);

        await tester.pump(const Duration(seconds: 4));
        await flushAppdataSave(tester);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  });
}
