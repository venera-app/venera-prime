import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/local.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('local_find_valid_id_');
    App.dataPath = '${tempDir.path}/data';
    App.cachePath = '${tempDir.path}/cache';
    Directory(App.dataPath).createSync(recursive: true);
    Directory(App.cachePath).createSync(recursive: true);
    final manager = LocalManager();
    manager.close();
    await manager.init();
  });

  tearDown(() async {
    HistoryManager().remove('5', ComicType.local);
    LocalManager().close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('findValidId skips local comic IDs still present in history', () async {
    final history = HistoryManager();
    await history.init();
    history.addHistory(
      History.fromMap({
        'type': ComicType.local.value,
        'id': '5',
        'time': DateTime.now().millisecondsSinceEpoch,
        'title': 'Deleted Comic',
        'subtitle': '',
        'cover': '',
        'ep': 0,
        'page': 13,
        'readEpisode': const <String>[],
        'max_page': 272,
      }),
    );
    expect(LocalManager().findValidId(ComicType.local), '6');
  });
}
