import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/image_provider/reader_image.dart';
import 'package:venera/utils/io.dart' show readLocalFileBytes;

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('read_local_file_bytes_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('readLocalFileBytes reads plain path and file:// URI', () async {
    final file = File('${tempDir.path}/001.jpg');
    final expected = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
    await file.writeAsBytes(expected);

    expect(await readLocalFileBytes(file.path), expected);
    expect(await readLocalFileBytes('file://${file.path}'), expected);
  });

  test('readLocalFileBytes throws FileSystemException for missing file', () async {
    final missingPath = '${tempDir.path}/missing.jpg';
    await expectLater(
      readLocalFileBytes('file://$missingPath'),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('ReaderImageProvider loads local file and maps missing file error', () async {
    final previousCustomProcessing =
        appdata.settings['enableCustomImageProcessing'];
    appdata.settings['enableCustomImageProcessing'] = false;
    addTearDown(() {
      appdata.settings['enableCustomImageProcessing'] =
          previousCustomProcessing;
    });

    final file = File('${tempDir.path}/page.jpg');
    final expected = Uint8List.fromList([1, 2, 3, 4]);
    await file.writeAsBytes(expected);

    final chunks = StreamController<ImageChunkEvent>.broadcast();
    addTearDown(chunks.close);

    final okProvider = ReaderImageProvider(
      'file://${file.path}',
      null,
      'cid',
      'eid',
      1,
    );
    expect(await okProvider.load(chunks, () {}), expected);

    final missingProvider = ReaderImageProvider(
      'file://${tempDir.path}/absent.jpg',
      null,
      'cid',
      'eid',
      2,
    );
    await expectLater(
      missingProvider.load(chunks, () {}),
      throwsA('Error: File not found.'),
    );
  });

  test('HistoryManager enables WAL and busy_timeout for concurrent snapshot', () async {
    App.dataPath = tempDir.path;
    final historyDbFile = File('${tempDir.path}/history.db');
    if (historyDbFile.existsSync()) historyDbFile.deleteSync();
    await HistoryManager().init();
    addTearDown(() {
      HistoryManager().close();
    });

    final readerDb = sqlite3.open(historyDbFile.path, mode: OpenMode.readOnly);
    final snapshotPath = '${tempDir.path}/history_snapshot.db';
    try {
      readerDb.execute('PRAGMA busy_timeout = 5000;');
      final journalMode = readerDb.select('PRAGMA journal_mode;').first[0];
      expect(journalMode.toString().toLowerCase(), 'wal');

      // Snapshot via VACUUM INTO must coexist cleanly with HistoryManager writes.
      readerDb.execute('VACUUM main INTO ?;', [snapshotPath]);
      final entry = History.fromMap({
        'type': 0,
        'time': DateTime.now().millisecondsSinceEpoch,
        'title': 'Test',
        'subtitle': '',
        'cover': 'cover.jpg',
        'ep': 1,
        'page': 12,
        'id': 'local-test',
        'readEpisode': ['1'],
        'max_page': 272,
      });
      await HistoryManager().addHistoryAsync(entry);
    } finally {
      readerDb.dispose();
      final snap = File(snapshotPath);
      if (snap.existsSync()) snap.deleteSync();
    }
  });
}
