import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/app_page_route.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/local.dart';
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

    Future<void> pumpSettingsWithLocalTemp(
      WidgetTester tester,
      Size size,
    ) async {
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('settings-search-'),
      ))!;
      App.dataPath = root.path;
      App.cachePath = root.path;
      LocalManager().path = root.path;
      addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
      tester.view.physicalSize = size;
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
    }

    for (final width in [360.0, 1000.0]) {
      testWidgets(
        'jumps directly to off-screen setting below pinned appbar at width $width',
        (tester) async {
          await pumpSettingsWithLocalTemp(tester, Size(width, 600));

          final searchField = find.byKey(const Key('settings-search-field'));
          await tester.enterText(searchField, 'Language');
          await tester.pumpAndSettle();

          await tester.tap(
            find.descendant(
              of: find.byKey(const Key('settings-search-results')),
              matching: find.byType(ListTile).first,
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byType(AppSettings), findsOneWidget);
          if (width <= 720) {
            final editable = tester.widget<EditableText>(
              find.byType(EditableText, skipOffstage: false),
            );
            expect(editable.focusNode.hasFocus, isFalse);
          }
          final scrollable = find.descendant(
            of: find.byType(AppSettings),
            matching: find.byType(Scrollable),
          );
          final scrollPosition = tester
              .state<ScrollableState>(scrollable)
              .position;
          expect(scrollPosition.pixels, greaterThan(0));

          final appbarRect = tester.getRect(
            find.descendant(
              of: find.byType(AppSettings),
              matching: find.byType(BlurEffect),
            ),
          );
          final targetText = find.descendant(
            of: find.byType(AppSettings),
            matching: find.text('Language'),
          );
          expect(targetText, findsOneWidget);
          final targetRect = tester.getRect(targetText);
          expect(targetRect.top, greaterThanOrEqualTo(appbarRect.bottom));
          expect(targetRect.bottom, lessThanOrEqualTo(600));

          await tester.pumpWidget(const SizedBox());
        },
      );
    }

    testWidgets(
      're-jumps within same category in two-pane mode and ignores typing without tap',
      (tester) async {
        await pumpSettingsWithLocalTemp(tester, const Size(1000, 600));

        final searchField = find.byKey(const Key('settings-search-field'));

        // 1) Open AppSettings near the bottom ("Language").
        await tester.enterText(searchField, 'Language');
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('settings-search-results')),
            matching: find.byType(ListTile).first,
          ),
        );
        await tester.pumpAndSettle();

        final scrollable = find.descendant(
          of: find.byType(AppSettings),
          matching: find.byType(Scrollable),
        );
        final position = tester.state<ScrollableState>(scrollable).position;
        final languageOffset = position.pixels;
        expect(languageOffset, greaterThan(0));

        // 2) Typing another query without tapping must NOT move the scroll position.
        await tester.enterText(searchField, 'Cache Limit');
        await tester.pumpAndSettle();
        expect(position.pixels, closeTo(languageOffset, 0.5));

        // 3) Tapping a different result in the same AppSettings jumps directly to it.
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('settings-search-results')),
            matching: find.byType(ListTile).first,
          ),
        );
        await tester.pumpAndSettle();
        final cacheLimitOffset = position.pixels;
        expect(cacheLimitOffset, lessThan(languageOffset));

        // 4) Tapping the top item ("Floating task button") jumps back to top (0.0).
        await tester.enterText(searchField, 'Floating task button');
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('settings-search-results')),
            matching: find.byType(ListTile).first,
          ),
        );
        await tester.pumpAndSettle();
        expect(position.pixels, closeTo(0.0, 0.5));

        // 5) Manual scroll + typing does not snap back.
        position.jumpTo(200);
        await tester.pump();
        await tester.enterText(searchField, 'Floating task button');
        await tester.pumpAndSettle();
        expect(position.pixels, closeTo(200.0, 0.5));

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'expires unconsumed target for hidden setting and jumps on alias match in NetworkSettings',
      (tester) async {
        final prevMargin = appdata.settings['readerPageMarginEnabled'];
        final prevLang = appdata.settings['language'];
        appdata.settings['readerPageMarginEnabled'] = false;
        appdata.settings['language'] = 'en-US';
        addTearDown(() {
          appdata.settings['readerPageMarginEnabled'] = prevMargin;
          appdata.settings['language'] = prevLang;
        });

        await pumpSettingsWithLocalTemp(tester, const Size(1000, 500));
        final searchField = find.byKey(const Key('settings-search-field'));

        // 1) Hidden conditional setting ("Page margin size") expires after initial frames.
        await tester.enterText(searchField, 'Page margin size');
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('settings-search-results')),
            matching: find.byType(ListTile).first,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ReaderSettings), findsOneWidget);
        final readerScrollable = find.descendant(
          of: find.byType(ReaderSettings),
          matching: find.byType(Scrollable),
        );
        final readerPos = tester
            .state<ScrollableState>(readerScrollable)
            .position;
        expect(readerPos.pixels, closeTo(0.0, 0.5));

        // Enabling "Page margin" afterward must NOT trigger a delayed jump.
        final marginSwitch = find.descendant(
          of: find.ancestor(
            of: find.text('Page margin'),
            matching: find.byType(ListTile),
          ),
          matching: find.byType(Switch),
        );
        await tester.tap(marginSwitch);
        await tester.pumpAndSettle();
        expect(readerPos.pixels, closeTo(0.0, 0.5));

        // 2) Alias match in NetworkSettings ("并发数" -> "Max Concurrent Comics") still jumps.
        await tester.enterText(searchField, '并发数');
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('settings-search-results')),
            matching: find.byType(ListTile).first,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(NetworkSettings), findsOneWidget);
        final netScrollable = find.descendant(
          of: find.byType(NetworkSettings),
          matching: find.byType(Scrollable),
        );
        expect(
          tester.state<ScrollableState>(netScrollable).position.pixels,
          greaterThan(0),
        );

        // Unmount before draining delayed DataSync/saveData timers so WindowFrame lookup skips cleanly.
        await tester.pumpWidget(const SizedBox());
        for (var i = 0; i < 12; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 25));
        }
        await tester.pump(const Duration(seconds: 2));
      },
    );

    testWidgets(
      'highlights localized setting titles in orange when matched via English query in both list and detail page',
      (tester) async {
        final prevLang = appdata.settings['language'];
        appdata.settings['language'] = 'zh-CN';
        addTearDown(() => appdata.settings['language'] = prevLang);

        await pumpSettingsWithLocalTemp(tester, const Size(1000, 600));
        final searchField = find.byKey(const Key('settings-search-field'));
        await tester.enterText(searchField, 'language');
        await tester.pumpAndSettle();

        bool isOrangeHighlight(Text widget) {
          final color = widget.style?.color;
          return color == Colors.orange.shade800 ||
              color == Colors.orange.shade400;
        }

        final listOrangeTitles = tester
            .widgetList<Text>(
              find.descendant(
                of: find.byKey(const Key('settings-search-results')),
                matching: find.byType(Text),
              ),
            )
            .where(isOrangeHighlight)
            .map((t) => t.data)
            .toList();
        expect(listOrangeTitles, contains('语言'));
        expect(listOrangeTitles, contains('自动语言筛选'));

        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('settings-search-results')),
            matching: find.text('语言'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(AppSettings), findsOneWidget);
        final detailOrangeTitles = tester
            .widgetList<Text>(
              find.descendant(
                of: find.byType(AppSettings),
                matching: find.byType(Text),
              ),
            )
            .where(isOrangeHighlight)
            .map((t) => t.data)
            .toList();
        expect(detailOrangeTitles, contains('语言'));

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'highlights single-pane pushed detail page for English query and matches cross-field English subtitle',
      (tester) async {
        final prevLang = appdata.settings['language'];
        appdata.settings['language'] = 'zh-CN';
        addTearDown(() => appdata.settings['language'] = prevLang);

        final crossResults = searchSettingsEntries('webdav migrate');
        expect(
          crossResults.any(
            (r) =>
                r.entry.titleKey == 'WebDAV config QR code' &&
                r.matchedAlias != null,
          ),
          isTrue,
        );

        await pumpSettingsWithLocalTemp(tester, const Size(360, 600));
        final searchField = find.byKey(const Key('settings-search-field'));
        await tester.enterText(searchField, 'language');
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('settings-search-results')),
            matching: find.text('语言'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(AppSettings), findsOneWidget);
        final orangeInDetail = tester
            .widgetList<Text>(
              find.descendant(
                of: find.byType(AppSettings),
                matching: find.byType(Text),
              ),
            )
            .where((t) {
              final c = t.style?.color;
              return c == Colors.orange.shade800 || c == Colors.orange.shade400;
            })
            .map((t) => t.data)
            .toList();
        expect(orangeInDetail, contains('语言'));

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'viewInsets updates do not trigger SettingsPage or SliverAppbar rebuilds',
      (tester) async {
        final insets = ValueNotifier<EdgeInsets>(EdgeInsets.zero);
        addTearDown(insets.dispose);

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: App.rootNavigatorKey,
            home: ValueListenableBuilder<EdgeInsets>(
              valueListenable: insets,
              builder: (context, viewInsets, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(viewInsets: viewInsets),
                child: child!,
              ),
              child: const SettingsPage(initialPage: 2),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final rebuiltTypes = <Type>[];
        final prevCallback = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          rebuiltTypes.add(element.widget.runtimeType);
          prevCallback?.call(element, builtOnce);
        };
        addTearDown(() => debugOnRebuildDirtyWidget = prevCallback);

        insets.value = const EdgeInsets.only(bottom: 300);
        await tester.pump();

        expect(rebuiltTypes, isNot(contains(SettingsPage)));
        expect(rebuiltTypes, isNot(contains(SliverAppbar)));

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'tapping Auto Sync Data opens WebDAV popup and highlights it in orange under zh-CN',
      (tester) async {
        final prevLang = appdata.settings['language'];
        final prevWebdav = appdata.settings['webdav'];
        appdata.settings['language'] = 'zh-CN';
        appdata.settings['webdav'] = <String>[];
        addTearDown(() {
          appdata.settings['language'] = prevLang;
          appdata.settings['webdav'] = prevWebdav;
        });

        await pumpSettingsWithLocalTemp(tester, const Size(1000, 600));
        final searchField = find.byKey(const Key('settings-search-field'));
        await tester.enterText(searchField, 'Auto Sync Data');
        await tester.pumpAndSettle();

        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('settings-search-results')),
            matching: find.byType(ListTile).first,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Webdav'), findsOneWidget);
        final popupOrange = tester
            .widgetList<Text>(
              find.descendant(
                of: find.byType(PopUpWidgetScaffold),
                matching: find.byType(Text),
              ),
            )
            .where((t) {
              final c = t.style?.color;
              return c == Colors.orange.shade800 || c == Colors.orange.shade400;
            })
            .map((t) => t.data)
            .toList();
        expect(popupOrange, contains('自动同步数据'));

        // Closing the popup must NOT reopen it on AppSettings.
        App.rootPop();
        await tester.pumpAndSettle();
        expect(find.text('Webdav'), findsNothing);

        await tester.pumpWidget(const SizedBox());
      },
    );
  });

  group('BlurEffect, SliverAppbar, and AppPageRoute optimizations', () {
    testWidgets(
      'BlurEffect skips BackdropFilter at blur 0 and preserves child State across toggle',
      (tester) async {
        final blur = ValueNotifier<double>(0);
        addTearDown(blur.dispose);
        final childKey = GlobalKey();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<double>(
                valueListenable: blur,
                builder: (context, value, _) => BlurEffect(
                  blur: value,
                  child: SizedBox(key: childKey, width: 100, height: 48),
                ),
              ),
            ),
          ),
        );

        expect(find.byType(BackdropFilter), findsNothing);
        final initialElement = childKey.currentContext;
        expect(initialElement, isNotNull);

        blur.value = 15;
        await tester.pump();
        expect(find.byType(BackdropFilter), findsOneWidget);
        expect(childKey.currentContext, same(initialElement));

        blur.value = 0;
        await tester.pump();
        expect(find.byType(BackdropFilter), findsNothing);
        expect(childKey.currentContext, same(initialElement));
      },
    );

    testWidgets(
      'SliverAppbar enables BackdropFilter only when content overlaps',
      (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CustomScrollView(
                controller: controller,
                slivers: [
                  const SliverAppbar(title: Text('Header')),
                  SliverList.builder(
                    itemCount: 30,
                    itemBuilder: (_, i) => ListTile(title: Text('Item $i')),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(BackdropFilter), findsNothing);

        controller.jumpTo(120);
        await tester.pump();
        expect(find.byType(BackdropFilter), findsOneWidget);

        controller.jumpTo(0);
        await tester.pump();
        expect(find.byType(BackdropFilter), findsNothing);
      },
    );

    testWidgets(
      'AppPageRoute clips child bounds, shows gradient shadow only mid-transition, and disposes cleanly',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    AppPageRoute(
                      builder: (_) => Scaffold(
                        appBar: AppBar(title: const Text('Next')),
                        body: const Text('Next body'),
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          find.byWidgetPredicate(
            (w) =>
                w is DecoratedBox &&
                w.decoration is BoxDecoration &&
                (w.decoration as BoxDecoration).gradient is LinearGradient,
          ),
          findsOneWidget,
        );
        expect(
          find.byWidgetPredicate(
            (w) => w is Material && w.clipBehavior == Clip.hardEdge,
          ),
          findsWidgets,
        );

        await tester.pumpAndSettle();
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is DecoratedBox &&
                w.decoration is BoxDecoration &&
                (w.decoration as BoxDecoration).gradient is LinearGradient,
          ),
          findsNothing,
        );

        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('Open'), findsOneWidget);
        expect(tester.takeException(), isNull);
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
