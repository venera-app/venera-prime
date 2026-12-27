import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/pages/settings/settings_page.dart';

import 'support/test_translations.dart';

List<TextSpan> _collectHighlightedSpans(WidgetTester tester) {
  final highlighted = <TextSpan>[];
  void visit(InlineSpan span) {
    if (span is TextSpan) {
      final color = span.style?.color;
      if (color == Colors.orange.shade800 || color == Colors.orange.shade400) {
        highlighted.add(span);
      }
      if (span.children != null) {
        for (final child in span.children!) {
          visit(child);
        }
      }
    }
  }

  for (final richText in tester.widgetList<RichText>(find.byType(RichText))) {
    visit(richText.text);
  }
  return highlighted;
}

void main() {
  setUp(() async {
    await ensureTestTranslations();
  });

  group('Fuzzy search engine', () {
    test('direct substring match ranks above multi-token and subsequence', () {
      final direct = fuzzyMatchText('Proxy Settings', 'proxy');
      final multi = fuzzyMatchText('Proxy Network Settings', 'settings proxy');
      final subseq = fuzzyMatchText('Performance Proxy', 'ppx');

      expect(direct, isNotNull);
      expect(direct!.matchedIndices, {0, 1, 2, 3, 4});
      expect(multi, isNotNull);
      expect(subseq, isNotNull);
      expect(direct.score, greaterThan(multi!.score));
      expect(multi.score, greaterThan(subseq!.score));
    });

    test('multi-token search matches tokens in any order', () {
      final match = fuzzyMatchText('外置目录（SAF）下载模式', '模式 saf');
      expect(match, isNotNull);
      expect(match!.matchedIndices.length, 5);
      final highlightedChars = [
        for (final i in match.matchedIndices.toList()..sort())
          '外置目录（SAF）下载模式'[i],
      ].join();
      expect(highlightedChars.toLowerCase(), 'saf模式');
    });

    test('ordered subsequence fuzzy match handles CJK abbreviations', () {
      final safMode = fuzzyMatchText('外置目录（SAF）下载模式', '外置模式');
      expect(safMode, isNotNull);
      expect(safMode!.matchedIndices, {0, 1, 11, 12});

      final concurrency = fuzzyMatchText('最大同时下载漫画数', '并发数');
      expect(concurrency, isNull); // '并' is not in '最大同时下载漫画数'

      final maxDownload = fuzzyMatchText('最大同时下载漫画数', '下载数');
      expect(maxDownload, isNotNull);
      expect(maxDownload!.matchedIndices, {4, 5, 8});
    });

    test('searchSettingsEntries matches localized text, English keys, and aliases', () {
      final safResults = searchSettingsEntries('saf 模式', includeHidden: true);
      expect(
        safResults.any(
          (r) => r.entry.titleKey == 'External Storage (SAF) Download Mode',
        ),
        isTrue,
      );

      final webdavResults = searchSettingsEntries('webdav');
      expect(
        webdavResults.any((r) => r.entry.titleKey == 'Data Sync'),
        isTrue,
      );

      final concurrencyResults = searchSettingsEntries('并发数');
      expect(
        concurrencyResults.any(
          (r) => r.entry.titleKey == 'Max Concurrent Comics',
        ),
        isTrue,
      );

      final deviceSpecific = searchSettingsEntries(
        'Enable device specific settings',
      );
      expect(
        deviceSpecific.any(
          (r) => r.entry.titleKey == 'Enable device specific settings',
        ),
        isTrue,
      );

      final autoSync = searchSettingsEntries('Auto Sync Data');
      expect(
        autoSync.any((r) => r.entry.titleKey == 'Auto Sync Data'),
        isTrue,
      );

      expect(searchSettingsEntries('zzzzz_not_a_real_setting'), isEmpty);
    });
  });

  group('HighlightedText orange styling', () {
    testWidgets('highlights matched spans in orange for light and dark themes', (
      tester,
    ) async {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: const Scaffold(
              body: SettingsSearchScope(
                query: '外置模式',
                child: HighlightedText(text: '外置目录（SAF）下载模式'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final spans = _collectHighlightedSpans(tester);
        expect(spans.map((s) => s.text).join(), '外置模式');
        final expectedColor = brightness == Brightness.dark
            ? Colors.orange.shade400
            : Colors.orange.shade800;
        for (final span in spans) {
          expect(span.style?.color, expectedColor);
          expect(span.style?.fontWeight, FontWeight.w700);
          expect(span.style?.backgroundColor, isNotNull);
        }
      }
    });
  });

  group('SettingsPage search box & orange highlight navigation', () {
    for (final width in [360.0, 1000.0]) {
      testWidgets(
        'renders search box right of Settings without overflow and opens highlighted page at width $width',
        (tester) async {
          tester.view.physicalSize = Size(width, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            MaterialApp(
              navigatorKey: App.rootNavigatorKey,
              home: const SettingsPage(),
            ),
          );
          await tester.pumpAndSettle();

          final settingsRect = tester.getRect(find.text('Settings'));
          final searchField = find.byKey(const Key('settings-search-field'));
          expect(searchField, findsOneWidget);
          final searchRect = tester.getRect(searchField);

          // Search box must sit directly to the right of "Settings" on the same header row.
          expect(searchRect.left, greaterThanOrEqualTo(settingsRect.right));
          expect(
            (searchRect.center.dy - settingsRect.center.dy).abs(),
            lessThan(16),
          );
          expect(tester.takeException(), isNull);

          // Type a query and verify orange-highlighted search results appear.
          await tester.enterText(searchField, 'Proxy');
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('settings-search-results')), findsOneWidget);
          expect(find.byKey(const Key('settings-search-clear')), findsOneWidget);
          final resultSpans = _collectHighlightedSpans(tester);
          expect(
            resultSpans.any((s) => s.text?.toLowerCase() == 'proxy'),
            isTrue,
          );

          // Tap the matching Proxy result and verify NetworkSettings opens with orange highlight.
          await tester.tap(
            find.descendant(
              of: find.byKey(const Key('settings-search-results')),
              matching: find.byType(ListTile).first,
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byType(NetworkSettings), findsOneWidget);
          final detailSpans = _collectHighlightedSpans(
            tester,
          ).where((s) => s.text?.toLowerCase() == 'proxy').toList();
          expect(detailSpans, isNotEmpty);

          if (width <= 720) {
            await tester.pageBack();
            await tester.pumpAndSettle();
          }

          // Nonsense query shows localized empty message.
          await tester.enterText(searchField, 'nonexistent_xyz_setting');
          await tester.pumpAndSettle();
          expect(find.text('No matching settings'), findsOneWidget);

          // Clear button restores category list.
          await tester.tap(find.byKey(const Key('settings-search-clear')));
          await tester.pumpAndSettle();
          expect(find.text('Explore'), findsOneWidget);
          expect(find.byKey(const Key('settings-search-clear')), findsNothing);
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox());
        },
      );
    }

    testWidgets(
      'highlights English alias badge under zh-CN UI, highlights categoryLabel, and highlights custom tiles in detail pages',
      (tester) async {
        final prevLanguage = appdata.settings['language'];
        tester.view.physicalSize = const Size(1000, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          appdata.settings['language'] = prevLanguage;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        // 1) Under zh-CN locale, searching English keyword "proxy" matches
        // localized "代理" via alias and renders an orange-highlighted alias badge.
        appdata.settings['language'] = 'zh-CN';
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: const SettingsPage(),
          ),
        );
        await tester.pumpAndSettle();

        final searchField = find.byKey(const Key('settings-search-field'));
        await tester.enterText(searchField, 'proxy');
        await tester.pumpAndSettle();

        final aliasSpans = _collectHighlightedSpans(
          tester,
        ).where((s) => s.text?.toLowerCase() == 'proxy').toList();
        expect(aliasSpans, isNotEmpty);

        // 2) Searching category label "外观" highlights categoryLabel in orange.
        await tester.enterText(searchField, '外观');
        await tester.pumpAndSettle();
        final categorySpans = _collectHighlightedSpans(
          tester,
        ).where((s) => s.text == '外观').toList();
        expect(categorySpans, isNotEmpty);

        // 3) Searching custom hand-written ListTile title "Customize home" under English
        // opens AppearanceSettings and highlights the custom ListTile title in orange.
        appdata.settings['language'] = 'en-US';
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: const SettingsPage(),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(searchField, 'Customize home');
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('settings-search-results')),
            matching: find.byType(ListTile).first,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(AppearanceSettings), findsOneWidget);
        final customTileSpans = _collectHighlightedSpans(
          tester,
        ).where((s) => s.text == 'Customize home').toList();
        // Appears in both search results and opened AppearanceSettings custom ListTile.
        expect(customTileSpans.length, greaterThanOrEqualTo(2));

        await tester.pumpWidget(const SizedBox());
      },
    );
  });

  group('SelectSetting.beforeChange', () {
    for (final width in [380.0, 600.0]) {
      testWidgets(
        'guards option changes (blocks on false, commits on true, skips same value) at width $width',
        (tester) async {
          final root = (await tester.runAsync(
            () => Directory.systemTemp.createTemp('select-before-change-'),
          ))!;
          App.dataPath = root.path;
          App.cachePath = root.path;
          final prevValue = appdata.settings['safDownloadMode'];
          appdata.settings['safDownloadMode'] = 'direct';
          addTearDown(() async {
            appdata.settings['safDownloadMode'] = prevValue;
            await tester.runAsync(() => root.delete(recursive: true));
          });

          var allowChange = false;
          final beforeCalls = <String>[];
          var onChangedCount = 0;

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: width,
                    child: SelectSetting(
                      title: 'Test Mode',
                      settingKey: 'safDownloadMode',
                      optionTranslation: const {
                        'direct': 'Direct Option',
                        'staging': 'Staging Option',
                      },
                      beforeChange: (newValue) async {
                        beforeCalls.add(newValue);
                        return allowChange;
                      },
                      onChanged: () => onChangedCount++,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          Future<void> pickOption(String label) async {
            if (width < 450) {
              await tester.tap(find.byType(ListTile));
            } else {
              await tester.tap(find.text(appdata.settings['safDownloadMode'] == 'direct' ? 'Direct Option' : 'Staging Option'));
            }
            await tester.pumpAndSettle();
            await tester.tap(find.text(label).last);
            await tester.pumpAndSettle();
          }

          // Selecting the already-current option must not trigger beforeChange.
          await pickOption('Direct Option');
          expect(beforeCalls, isEmpty);
          expect(onChangedCount, 0);

          // Returning false blocks mutation and onChanged.
          allowChange = false;
          await pickOption('Staging Option');
          expect(beforeCalls, ['staging']);
          expect(appdata.settings['safDownloadMode'], 'direct');
          expect(onChangedCount, 0);

          // Returning true commits mutation and fires onChanged.
          allowChange = true;
          await pickOption('Staging Option');
          expect(beforeCalls, ['staging', 'staging']);
          expect(appdata.settings['safDownloadMode'], 'staging');
          expect(onChangedCount, 1);

          // Drain background saveData disk write.
          for (var i = 0; i < 12; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump(const Duration(milliseconds: 25));
          }
          await tester.pump(const Duration(seconds: 2));
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  });
}
