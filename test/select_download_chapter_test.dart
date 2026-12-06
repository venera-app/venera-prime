import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/pages/comic_details_page/comic_page.dart';
import 'package:venera/utils/translations.dart';

void main() {
  setUpAll(AppTranslation.init);

  testWidgets(
    'long-press selects unselected, deselects selected, and drags to multi-select',
    (tester) async {
      List<int>? submitted;
      final eps = List<String>.generate(6, (i) => 'Chapter $i');

      await tester.pumpWidget(
        MaterialApp(
          home: SelectDownloadChapter(
            eps,
            (selected) => submitted = selected,
            const [2],
          ),
        ),
      );

      // Long-press unselected Chapter 0 and drag down to Chapter 3 -> selects 0, 1, 3 (skips downloaded 2).
      final start = tester.getCenter(find.text('Chapter 0'));
      final end = tester.getCenter(find.text('Chapter 3'));
      final gesture = await tester.startGesture(start);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await gesture.moveTo(end);
      await tester.pump();
      await gesture.up();
      await tester.pump();

      expect(find.text('Download (3)'), findsOneWidget);

      // Long-press selected Chapter 0 without dragging -> deselects 0.
      await tester.longPress(find.text('Chapter 0'));
      await tester.pump();
      expect(find.text('Download (2)'), findsOneWidget);

      // Long-press selected Chapter 1 and drag to Chapter 3 -> deselects 1 and 3.
      final deselectStart = tester.getCenter(find.text('Chapter 1'));
      final deselectGesture = await tester.startGesture(deselectStart);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await deselectGesture.moveTo(end);
      await tester.pump();
      await deselectGesture.up();
      await tester.pump();

      expect(find.text('Download'), findsOneWidget);

      // Long-press unselected Chapter 4 without dragging -> selects 4.
      await tester.longPress(find.text('Chapter 4'));
      await tester.pump();
      expect(find.text('Download (1)'), findsOneWidget);

      await tester.tap(find.text('Download Selected'));
      await tester.pumpAndSettle();
      expect(submitted, [4]);
    },
  );

  testWidgets('auto-scrolls when dragging near bottom edge', (tester) async {
    List<int>? submitted;
    final eps = List<String>.generate(30, (i) => 'Chapter $i');

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 360,
          child: SelectDownloadChapter(
            eps,
            (selected) => submitted = selected,
            const [],
          ),
        ),
      ),
    );

    final listBox = tester.renderObject<RenderBox>(find.byType(ListView));
    final listBottom =
        listBox.localToGlobal(Offset(0, listBox.size.height)).dy;

    final start = tester.getCenter(find.text('Chapter 0'));
    final gesture = await tester.startGesture(start);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));

    // Drag into the bottom edge auto-scroll zone.
    await gesture.moveTo(Offset(start.dx, listBottom - 12));
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    await gesture.up();
    await tester.pump();

    await tester.tap(find.text('Download Selected'));
    await tester.pumpAndSettle();

    expect(submitted, isNotNull);
    expect(submitted!.length, greaterThan(10));
    expect(submitted!.first, 0);
  });
}
