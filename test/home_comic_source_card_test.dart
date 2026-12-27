import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/home_layout.dart';
import 'package:venera/pages/home_page.dart';

import 'support/source_fixture.dart';
import 'support/test_translations.dart';

void main() {
  setUp(() async {
    await ensureTestTranslations();
    ComicSourceManager().resetInitializationStateForTesting();
  });

  tearDown(() {
    ComicSourceManager().resetInitializationStateForTesting();
  });

  testWidgets(
    'Home comic source card hides 0 badge while initializing or errored and reserves one chip row',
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
      final s1 = sourceFixture(key: 'alpha-src', name: 'Alpha');
      final s2 = sourceFixture(key: 'beta-src', name: 'Beta');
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
        expect(heightAfter, heightBefore);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 2));
      }
    },
  );
}
