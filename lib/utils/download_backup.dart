import 'dart:convert';
import 'package:path/path.dart' as p;
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/local.dart';
import 'package:zip_flutter/zip_flutter.dart';
import 'archive_security.dart';
import 'io.dart';

/// Capture database identities before entering the ZIP worker isolate.
List<Map<String, dynamic>> downloadBackupEntries() {
  final manager = LocalManager();
  if (manager.downloadingTasks.isNotEmpty) {
    throw StateError('Finish or cancel downloads before backing up comics');
  }
  return [
    for (final comic in manager.getComics(LocalSortType.timeDesc))
      if (comic.managedByApp)
        {
          ...comic.toJson(),
          'root': comic.baseDir,
          'type': comic.comicType.value,
          'downloaded': comic.downloadedChapters,
          'created': comic.createdAt.millisecondsSinceEpoch,
        },
  ];
}

void writeDownloadBackup(ZipFile zip, List<Map<String, dynamic>> entries) {
  for (var i = 0; i < entries.length; i++) {
    final root = entries[i]['root'] as String;
    var count = 0;
    void walk(Directory dir, String prefix) {
      for (final entity in dir.listSync(followLinks: false)) {
        final name = p.basename(entity.path);
        if (name.contains('\\') ||
            name == '.' ||
            name == '..' ||
            name.contains(':')) {
          throw const FormatException('Unsupported download filename');
        }
        final key = '$prefix/$name';
        if (entity is Directory) {
          walk(entity, key);
        } else if (entity is File) {
          final file = File(entity.path);
          if (file.lengthSync() > ArchiveSecurity.maxSingleFileBytes) {
            throw const FormatException('Download file exceeds backup limit');
          }
          if (root.startsWith('android://')) {
            zip.addFileFromBytes(key, file.readAsBytesSync());
          } else {
            zip.addFile(key, file.path);
          }
          count++;
        } else {
          throw const FormatException('Unsupported download file');
        }
      }
    }

    walk(Directory(root), 'downloads/$i');
    if (count == 0) throw StateError('Download folder is empty: $root');
  }
  zip.addFileFromBytes(
    'downloads.json',
    utf8.encode(
      jsonEncode([for (final entry in entries) Map.of(entry)..remove('root')]),
    ),
  );
}

Future<void> restoreDownloadBackup(
  Directory staging,
  Future<void> Function() commitSettings,
) async {
  final index = staging.joinFile('downloads.json');
  if (!await index.exists()) return commitSettings();
  final entries = jsonDecode(await index.readAsString()) as List;
  final manager = LocalManager();
  if (manager.downloadingTasks.isNotEmpty) {
    throw StateError('Finish or cancel downloads before importing comics');
  }
  final dirs = <Directory>[];
  final inserted = <LocalComic>[];
  try {
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i] as Map;
      final type = ComicType(entry['type'] as int);
      final id = entry['id'] as String;
      if (manager.find(id, type) != null) continue;
      final source = Directory(p.join(staging.path, 'downloads', '$i'));
      if (!await source.exists()) {
        throw const FormatException('Missing downloaded comic');
      }
      final cover = entry['cover'] as String;
      ArchiveSecurity.safeTarget(source.path, cover);
      final chapters =
          ComicChapters.fromJsonOrNull(entry['chapters']) as ComicChapters?;
      final downloaded = List<String>.from(entry['downloaded'] as List);
      for (final chapter in {...?chapters?.ids, ...downloaded}) {
        if ([
          '.',
          '..',
          '',
        ].contains(LocalManager.getChapterDirectoryName(chapter))) {
          throw const FormatException('Invalid chapter directory');
        }
      }
      final folder = 'restored_${DateTime.now().microsecondsSinceEpoch}_$i';
      final dest = Directory(p.join(manager.path, folder));
      if (await dest.exists()) {
        throw StateError('Restore folder already exists');
      }
      await dest.create();
      dirs.add(dest);
      await copyDirectoryIsolate(source, dest);
      final comic = LocalComic(
        id: id,
        title: entry['title'] as String,
        subtitle: entry['subTitle'] as String,
        descriptionText: entry['description'] as String,
        tags: List<String>.from(entry['tags']),
        directory: folder,
        chapters: chapters,
        cover: cover,
        comicType: type,
        downloadedChapters: downloaded,
        createdAt: DateTime.fromMillisecondsSinceEpoch(entry['created'] as int),
      );
      await manager.add(comic);
      if (comic.chapters != null && comic.downloadedChapters.isNotEmpty) {
        await LocalManager.writeChapterNames(comic);
      }
      inserted.add(comic);
    }
    await commitSettings();
  } catch (_) {
    for (final comic in inserted) {
      manager.removeComic(comic);
    }
    for (final dir in dirs) {
      await dir.deleteIgnoreError(recursive: true);
    }
    rethrow;
  }
}
