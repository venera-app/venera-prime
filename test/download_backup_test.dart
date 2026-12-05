import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/utils/download_backup.dart';
import 'package:venera/utils/archive_security.dart';
import 'package:zip_flutter/zip_flutter.dart';

void main() {
  test(
    'download backup preserves identity, chapters and pages and rolls back failed import',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'prime-download-backup',
      );
      final manager = LocalManager();
      try {
        App.dataPath = root.path;
        final storage = Directory('${root.path}/local')..createSync();
        File('${root.path}/local_path').writeAsStringSync(storage.path);
        await manager.init();
        final chapter = Directory('${storage.path}/book/one')
          ..createSync(recursive: true);
        File('${chapter.path}/0.png').writeAsBytesSync([1, 2, 3]);
        final comic = LocalComic(
          id: '42',
          title: 'Book',
          subtitle: 'Author',
          tags: ['tag'],
          directory: 'book',
          chapters: const ComicChapters({'one': 'Chapter one'}),
          cover: 'one/0.png',
          comicType: const ComicType(123),
          downloadedChapters: ['one'],
          createdAt: DateTime(2026),
        );
        await manager.add(comic);
        final backup = File('${root.path}/test.venera');
        final zip = ZipFile.open(backup.path);
        try {
          writeDownloadBackup(zip, downloadBackupEntries());
        } finally {
          zip.close();
        }
        final staging = Directory('${root.path}/stage');
        await ArchiveSecurity.checkBackupZip(backup);
        await ArchiveSecurity.extract(backup, staging, manualBackup: true);
        await restoreDownloadBackup(staging, () async {});
        expect(manager.find('42', comic.comicType)!.directory, 'book');
        manager.removeComic(comic);
        await expectLater(
          restoreDownloadBackup(
            staging,
            () async => throw StateError('rollback'),
          ),
          throwsStateError,
        );
        expect(manager.find('42', comic.comicType), isNull);
        expect(storage.listSync().whereType<Directory>().length, 1);
        await restoreDownloadBackup(staging, () async {});
        final restored = manager.find('42', comic.comicType)!;
        expect(restored.downloadedChapters, ['one']);
        expect(restored.coverFile.readAsBytesSync(), [1, 2, 3]);
        expect(await manager.getImages('42', comic.comicType, 1), hasLength(1));
      } finally {
        manager.close();
        await root.delete(recursive: true);
      }
    },
    skip: Platform.environment['PRIME_NATIVE_ZIP_TEST'] != '1',
  );
}
