import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/log.dart';

void main() {
  group('Log rotation', () {
    test('rotates logs.txt at 1MB, isolates errors.txt, and clears all files', () async {
      final dir = await Directory.systemTemp.createTemp('log-rotate-');
      Log.setLogDirectoryForTesting(dir.path);
      try {
        Log.clear();
        await Log.flush();
        Log.error('Boom', 'critical-error-marker');
        final chunk = 'x' * 2500;
        for (var i = 0; i < 450; i++) {
          Log.info('Rotate', '$i-$chunk');
        }
        await Log.flush();
        expect(Log.maxLogFileBytes, 1024 * 1024);
        expect(Log.maxErrorLogFileBytes, 4 * 1024 * 1024);
        expect(File('${dir.path}/logs.old.txt').existsSync(), isTrue);
        expect(File('${dir.path}/logs.old.txt').lengthSync(), greaterThan(0));
        expect(File('${dir.path}/logs.txt').existsSync(), isTrue);
        expect(File('${dir.path}/errors.txt').existsSync(), isTrue);
        expect(
          File('${dir.path}/errors.txt').readAsStringSync(),
          contains('critical-error-marker'),
        );
        expect(Log.errorLogSizeBytes(), greaterThan(0));
        expect(Log.totalLogSizeBytes(), greaterThan(Log.errorLogSizeBytes()));
        Log.clear();
        await Log.flush();
        expect(Log.totalLogSizeBytes(), 0);
        expect(File('${dir.path}/logs.old.txt').existsSync(), isFalse);
        expect(File('${dir.path}/errors.txt').existsSync(), isFalse);
      } finally {
        Log.setLogDirectoryForTesting(null);
        await dir.delete(recursive: true);
      }
    });
  });

  group('Storage directory inspection & migration', () {
    test('handles non-empty parent, existing library, and non-nesting', () async {
      final root = await Directory.systemTemp.createTemp('storage-inspect-');
      final oldDir = await Directory('${root.path}/old').create();
      final parent = await Directory('${root.path}/parent').create();
      File('${parent.path}/user_file.txt').writeAsStringSync('keep');
      App.dataPath = root.path;
      File('${root.path}/local_path').writeAsStringSync(oldDir.path);
      final manager = LocalManager()..close();
      try {
        await manager.init();
        final first = await manager.inspectStorageTarget(parent.path);
        expect(first.hasExistingLibrary, isFalse);
        expect(first.hasUserContents, isTrue);
        expect(
          first.suggestedNewPath,
          '${parent.path}/${LocalManager.defaultLibraryFolderName}',
        );

        final existing =
            await Directory('${parent.path}/${LocalManager.defaultLibraryFolderName}')
                .create();
        File('${existing.path}/sample.jpg').writeAsBytesSync([1, 2, 3]);
        final second = await manager.inspectStorageTarget(parent.path);
        expect(second.hasExistingLibrary, isTrue);
        expect(second.existingLibraryPath, existing.path);
        expect(
          second.suggestedNewPath,
          '${parent.path}/${LocalManager.defaultLibraryFolderName} (2)',
        );

        final nested = await manager.inspectStorageTarget(existing.path);
        expect(nested.isSelectedNamedDefault, isTrue);
        expect(
          nested.suggestedNewPath,
          '${parent.path}/${LocalManager.defaultLibraryFolderName} (2)',
        );

        final emptyDefault = await Directory(
          '${root.path}/${LocalManager.defaultLibraryFolderName}',
        ).create();
        final emptyDefaultInspect = await manager.inspectStorageTarget(
          emptyDefault.path,
        );
        expect(emptyDefaultInspect.isSelectedNamedDefault, isTrue);
        expect(emptyDefaultInspect.hasUserContents, isFalse);
        expect(emptyDefaultInspect.suggestedNewPath, emptyDefault.path);
      } finally {
        manager.close();
        await root.delete(recursive: true);
      }
    });

    test(
      'hasExistingDownloads ignores marker files and switching keeps old files',
      () async {
        final root = await Directory.systemTemp.createTemp('storage-keep-old-');
        final oldDir = await Directory('${root.path}/old').create();
        final newDir = await Directory('${root.path}/new').create();
        App.dataPath = root.path;
        File('${root.path}/local_path').writeAsStringSync(oldDir.path);
        final manager = LocalManager()..close();
        try {
          await manager.init();
          expect(await manager.hasExistingDownloads(), isFalse);
          File('${oldDir.path}/.nomedia').writeAsStringSync('');
          expect(await manager.hasExistingDownloads(), isFalse);

          final downloaded = File('${oldDir.path}/comic_a/1.jpg');
          await downloaded.create(recursive: true);
          await downloaded.writeAsBytes([1, 2, 3, 4]);
          expect(await manager.hasExistingDownloads(), isTrue);
          expect(manager.isSameStoragePath(oldDir.path), isTrue);
          expect(manager.isSameStoragePath(newDir.path), isFalse);

          final err = await manager.switchToExistingLibrary(newDir.path);
          expect(err, isNull);
          expect(manager.path, newDir.path);
          expect(await downloaded.exists(), isTrue);
          expect(await downloaded.length(), 4);
        } finally {
          manager.close();
          await root.delete(recursive: true);
        }
      },
    );
  });
}
