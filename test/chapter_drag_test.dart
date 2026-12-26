import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/pages/comic_details_page/comic_page.dart';
import 'package:venera/utils/translations.dart';

void main() {
  setUpAll(() {
    AppTranslation.translations = {};
  });
  testWidgets(
    'drag skips downloaded, retracts and deselects, stops on release',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: SelectDownloadChapter(
            List.generate(40, (i) => 'Chapter $i'),
            (_) {},
            [1],
          ),
        ),
      );
      final tiles = find.byType(CheckboxListTile);
      bool checked(int i) =>
          tester.widget<CheckboxListTile>(tiles.at(i)).value!;
      final start = tester.getCenter(tiles.first);
      final gesture = await tester.startGesture(start);
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.moveTo(tester.getCenter(tiles.at(4)));
      await tester.pump();
      expect(checked(4), isTrue);
      await gesture.moveTo(tester.getCenter(tiles.at(2)));
      await tester.pump();
      expect(checked(3), isFalse);
      expect(find.text('Download (2)'), findsOneWidget);
      await gesture.up();
      final undo = await tester.startGesture(start);
      await tester.pump(const Duration(milliseconds: 600));
      await undo.moveTo(tester.getCenter(tiles.at(2)));
      await undo.up();
      await tester.pump();
      expect(checked(0), isFalse);
      expect(checked(1), isTrue);
      expect(checked(2), isFalse);
      final drag = await tester.startGesture(start);
      await tester.pump(const Duration(milliseconds: 600));
      await drag.moveTo(
        tester.getBottomLeft(find.byType(ListView)) + const Offset(50, -5),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await drag.up();
      await tester.pumpAndSettle();
      final pos = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      expect(pos.pixels, greaterThan(0));
      final offset = pos.pixels;
      await tester.pump(const Duration(milliseconds: 200));
      expect(pos.pixels, offset);
      await tester.tap(find.byIcon(Icons.deselect));
      await tester.pump();
      expect(find.text('Download (0)'), findsOneWidget);
    },
  );

  testWidgets('auto-scrolls while pointer keeps jittering near edges', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SelectDownloadChapter(
          List.generate(40, (i) => 'Chapter $i'),
          (_) {},
          const [],
        ),
      ),
    );
    final tiles = find.byType(CheckboxListTile);
    final list = find.byType(ListView);
    final start = tester.getCenter(tiles.first);
    final bottomEdge = tester.getBottomLeft(list) + const Offset(50, -5);
    final topEdge = tester.getTopLeft(list) + const Offset(50, 5);
    final pos = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;

    final drag = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 600));
    for (var i = 0; i < 20; i++) {
      await drag.moveTo(bottomEdge + Offset(0, i.isEven ? -1 : 1));
      await tester.pump(const Duration(milliseconds: 8));
    }
    final scrolledDown = pos.pixels;
    expect(scrolledDown, greaterThan(0));

    for (var i = 0; i < 20; i++) {
      await drag.moveTo(topEdge + Offset(0, i.isEven ? -1 : 1));
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(pos.pixels, lessThan(scrolledDown));
    await drag.up();
    await tester.pumpAndSettle();
  });
}
