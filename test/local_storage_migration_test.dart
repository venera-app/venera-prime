import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/utils/io.dart'
    show CopyCancelledException, copyDirectoryToSafNative;

class _LockedFile implements File {
  _LockedFile(this.actual);
  final File actual;
  @override
  String get path => actual.path;
  @override
  Future<bool> exists() => actual.exists();
  @override
  bool existsSync() => actual.existsSync();
  @override
  Future<File> delete({bool recursive = false}) async =>
      throw FileSystemException(
        'File locked by another process',
        path,
        const OSError('sharing violation', 32),
      );
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _LockedDirectory implements Directory {
  _LockedDirectory(this.actual);
  final Directory actual;
  @override
  String get path => actual.path;
  @override
  Future<bool> exists() => actual.exists();
  @override
  bool existsSync() => actual.existsSync();
  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) => actual
      .listSync(recursive: recursive, followLinks: followLinks)
      .map((e) => e is File ? _LockedFile(e) : e)
      .toList();
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

final class _LockedOverrides extends IOOverrides {
  _LockedOverrides(this.locked);
  final String locked;
  @override
  Directory createDirectory(String path) {
    final directory = super.createDirectory(path);
    return path == locked ? _LockedDirectory(directory) : directory;
  }
}

class _MissingDirectory implements Directory {
  _MissingDirectory(this.path);
  @override
  final String path;
  @override
  Future<bool> exists() async => false;
  @override
  bool existsSync() => false;
  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => Stream.error(
    FileSystemException('Cannot list missing SAF directory', path),
  );
  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) => throw FileSystemException('Cannot list missing SAF directory', path);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

final class _MissingOverrides extends IOOverrides {
  _MissingOverrides(this.missingPath);
  final String missingPath;
  @override
  Directory createDirectory(String path) {
    return path == missingPath
        ? _MissingDirectory(path)
        : super.createDirectory(path);
  }
}

void main() {
  test(
    'committed storage migration survives Windows-style source cleanup failure',
    () async {
      final root = await Directory.systemTemp.createTemp('storage-move-');
      final old = Directory('${root.path}/old')..createSync();
      final target = Directory('${root.path}/new')..createSync();
      final bytes = List<int>.generate(200000, (i) => i % 251);
      File('${old.path}/page.jpg').writeAsBytesSync(bytes);
      App.dataPath = root.path;
      File('${root.path}/local_path').writeAsStringSync(old.path);
      final manager = LocalManager();
      manager.close();
      try {
        await manager.init();
        await IOOverrides.runWithIOOverrides(() async {
          expect(await manager.setNewPath(target.path), isNull);
        }, _LockedOverrides(old.path));
        expect(manager.path, target.path);
        expect(File('${root.path}/local_path').readAsStringSync(), target.path);
        expect(File('${target.path}/page.jpg').readAsBytesSync(), bytes);
        expect(File('${old.path}/page.jpg').existsSync(), isTrue);
        manager.close();
        await manager.init();
        expect(manager.path, target.path);
      } finally {
        manager.close();
        await root.delete(recursive: true);
      }
    },
  );

  test('native SAF copy reports progress and supports cancellation', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('flutter_saf/metadata');
    var polls = 0;
    var cancelCalled = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'startCopyToSaf':
              return 'op-1';
            case 'copyStatus':
              polls++;
              if (polls == 1) {
                return {
                  'scanning': false,
                  'totalFiles': 10,
                  'totalBytes': 1000,
                  'completedFiles': 4,
                  'completedBytes': 400,
                  'done': false,
                  'cancelled': false,
                  'error': null,
                };
              }
              return {
                'scanning': false,
                'totalFiles': 10,
                'totalBytes': 1000,
                'completedFiles': 10,
                'completedBytes': 1000,
                'done': true,
                'cancelled': false,
                'error': null,
              };
            case 'cancelCopy':
              cancelCalled = true;
              return null;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final progress = <(int, int)>[];
    await copyDirectoryToSafNative(
      '/tmp/src',
      'android://tree:abc',
      onProgress: (done, total, _, __) => progress.add((done, total)),
    );
    expect(progress, [(4, 10), (10, 10)]);
    expect(cancelCalled, isFalse);

    var shouldCancel = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'startCopyToSaf':
              return 'op-2';
            case 'copyStatus':
              if (!cancelCalled) {
                shouldCancel = true;
                return {
                  'scanning': false,
                  'totalFiles': 10,
                  'totalBytes': 1000,
                  'completedFiles': 2,
                  'completedBytes': 200,
                  'done': false,
                  'cancelled': false,
                  'error': null,
                };
              }
              return {
                'scanning': false,
                'totalFiles': 10,
                'totalBytes': 1000,
                'completedFiles': 2,
                'completedBytes': 200,
                'done': true,
                'cancelled': true,
                'error': null,
              };
            case 'cancelCopy':
              cancelCalled = true;
              return null;
          }
          return null;
        });

    await expectLater(
      () => copyDirectoryToSafNative(
        '/tmp/src',
        'android://tree:abc',
        isCancelled: () => shouldCancel,
      ),
      throwsA(isA<CopyCancelledException>()),
    );
    expect(cancelCalled, isTrue);
  });

  test(
    'setNewPath and abandonedDownloads handle missing storage directory',
    () async {
      final root = await Directory.systemTemp.createTemp('storage-missing-');
      final old = Directory('${root.path}/old')..createSync();
      final target = Directory('${root.path}/new')..createSync();
      App.dataPath = root.path;
      File('${root.path}/local_path').writeAsStringSync(old.path);
      final manager = LocalManager();
      manager.close();
      try {
        await manager.init();
        await IOOverrides.runWithIOOverrides(() async {
          expect(await manager.abandonedDownloads(), isEmpty);
          expect(await manager.setNewPath(target.path), isNull);
        }, _MissingOverrides(old.path));
        expect(manager.path, target.path);
        expect(File('${root.path}/local_path').readAsStringSync(), target.path);
      } finally {
        manager.close();
        await root.delete(recursive: true);
      }
    },
  );
}
