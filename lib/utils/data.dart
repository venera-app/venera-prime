import 'dart:convert';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:venera/network/cookie_jar.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/history.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/foundation/read_later.dart';
import 'package:venera/foundation/reading_statistics.dart';
import 'package:venera/utils/archive_security.dart';
import 'package:venera/utils/restore_files.dart';
import 'package:venera/utils/ext.dart';
import 'package:zip_flutter/zip_flutter.dart';

import 'download_backup.dart';
import 'io.dart';

String _safeImportedTable(String name) {
  if (name.isEmpty ||
      name.length > 128 ||
      name.codeUnits.any((value) => value < 0x20 || value == 0x7f)) {
    throw const FormatException('Invalid imported table name');
  }
  return '"${name.replaceAll('"', '""')}"';
}

Future<File> exportAppData([
  bool sync = true,
  bool includeDownloads = false,
]) async {
  // Manual backups include migration settings; sync keeps device-local fields.
  await appdata.saveData(false);
  var time = DateTime.now().microsecondsSinceEpoch;
  var cacheFilePath = FilePath.join(App.cachePath, '$time.venera');
  var cacheFile = File(cacheFilePath);
  var dataPath = App.dataPath;
  if (await cacheFile.exists()) {
    await cacheFile.delete();
  }
  final downloads = !sync && includeDownloads ? downloadBackupEntries() : null;
  try {
    await Isolate.run(() {
      var zipFile = ZipFile.open(cacheFilePath);
      try {
        final manifestFiles = <String>[];
        Uint8List readStableFile(String path) {
          Object? lastError;
          for (var attempt = 0; attempt < 5; attempt++) {
            try {
              return File(path).readAsBytesSync();
            } catch (error) {
              lastError = error;
              sleep(const Duration(milliseconds: 20));
            }
          }
          throw lastError ?? StateError('Unable to read $path');
        }

        void addStableFile(String name, String path, {bool optional = false}) {
          if (!File(path).existsSync()) {
            if (optional) return;
            throw StateError('Backup file does not exist: $path');
          }
          zipFile.addFileFromBytes(name, readStableFile(path));
          manifestFiles.add(name);
        }

        void addDatabaseSnapshot(
          String name,
          String path, {
          bool optional = false,
        }) {
          if (!File(path).existsSync()) {
            if (optional) return;
            throw StateError('Backup database does not exist: $name');
          }
          final snapshotPath = '$cacheFilePath.$name';
          final db = sqlite3.open(path, mode: OpenMode.readOnly);
          try {
            db.execute('PRAGMA busy_timeout = 5000;');
            // Copying the main file alone omits committed rows still in WAL.
            db.execute('VACUUM main INTO ?;', [snapshotPath]);
            addStableFile(name, snapshotPath);
          } finally {
            db.dispose();
            final snapshot = File(snapshotPath);
            if (snapshot.existsSync()) snapshot.deleteSync();
          }
        }

        void addSourceFile(String name, String path) {
          final bytes = readStableFile(path);
          try {
            final decoded = jsonDecode(utf8.decode(bytes));
            if (decoded is! Map) {
              throw const FormatException('Expected an object');
            }
            zipFile.addFileFromBytes(name, bytes);
          } catch (error) {
            throw const FormatException('Source data is not valid JSON');
          }
          manifestFiles.add(name);
        }

        var historyFile = FilePath.join(dataPath, "history.db");
        var localFavoriteFile = FilePath.join(dataPath, "local_favorite.db");
        var readLaterFile = FilePath.join(dataPath, "read_later.db");
        var statisticsFile = FilePath.join(dataPath, "reading_statistics.db");
        var appdataFile = FilePath.join(
          dataPath,
          sync ? "syncdata.json" : "appdata.json",
        );
        final cookiePath = FilePath.join(dataPath, 'cookie.db');
        addDatabaseSnapshot('cookie.db', cookiePath, optional: true);
        addDatabaseSnapshot("history.db", historyFile);
        addDatabaseSnapshot("local_favorite.db", localFavoriteFile);
        addDatabaseSnapshot("read_later.db", readLaterFile, optional: true);
        addDatabaseSnapshot(
          "reading_statistics.db",
          statisticsFile,
          optional: true,
        );
        addStableFile("appdata.json", appdataFile);
        final sourceDirectory = Directory(
          FilePath.join(dataPath, "comic_source"),
        );
        if (sourceDirectory.existsSync()) {
          for (var file in sourceDirectory.listSync()) {
            if (file is File) {
              final name = file.name;
              if (name.endsWith('.tmp') || name.endsWith('.bak')) {
                continue;
              }
              if (name.endsWith('.data')) {
                addSourceFile("comic_source/$name", file.path);
              } else {
                addStableFile("comic_source/$name", file.path);
              }
            }
          }
        }
        if (downloads != null) {
          overrideIO(() => writeDownloadBackup(zipFile, downloads));
        }
        zipFile.addFileFromBytes(
          'manifest.json',
          utf8.encode(jsonEncode({'format': 1, 'files': manifestFiles})),
        );
      } finally {
        zipFile.close();
      }
    });
    if (downloads != null) await ArchiveSecurity.checkBackupZip(cacheFile);
  } catch (_) {
    await cacheFile.deleteIgnoreError();
    rethrow;
  }
  return cacheFile;
}

class ImportAppDataResult {
  const ImportAppDataResult({
    this.skippedSources = const [],
    this.settingsReport,
  });

  final List<String> skippedSources;
  final SettingsRestoreReport? settingsReport;
}

/// Returns empty source scripts omitted from this restore.
Future<List<String>> importAppData(File file, {bool sync = false}) async {
  final result = await importAppDataWithReport(file, sync: sync);
  return result.skippedSources;
}

/// Imports a backup and returns skipped source scripts plus restore details.
Future<ImportAppDataResult> importAppDataWithReport(
  File file, {
  bool sync = false,
}) async {
  var cacheDirPath = FilePath.join(
    App.cachePath,
    'temp_data_${DateTime.now().microsecondsSinceEpoch}',
  );
  var cacheDir = Directory(cacheDirPath);
  await cacheDir.create(recursive: true);
  try {
    await ArchiveSecurity.extract(file, cacheDir, manualBackup: !sync);
    _validateBackupManifest(cacheDir);
    final skippedSources = await _validateBackupSources(cacheDir);
    var historyFile = cacheDir.joinFile("history.db");
    var localFavoriteFile = cacheDir.joinFile("local_favorite.db");
    var readLaterFile = cacheDir.joinFile("read_later.db");
    var statisticsFile = cacheDir.joinFile("reading_statistics.db");
    var appdataFile = cacheDir.joinFile("appdata.json");
    _validateBackupJson(appdataFile);
    _validateBackupDatabase(historyFile, 'history');
    _validateBackupDatabase(localFavoriteFile, 'local_favorite');
    final cookieFile = cacheDir.joinFile('cookie.db');
    if (cookieFile.existsSync()) {
      _validateBackupDatabase(cookieFile, 'cookie');
      final db = sqlite3.open(cookieFile.path, mode: OpenMode.readOnly);
      try {
        db.select(
          'SELECT name, value, domain, path, expires, secure, httpOnly FROM cookies LIMIT 0;',
        );
      } finally {
        db.dispose();
      }
    }
    if (await readLaterFile.exists()) {
      _validateBackupDatabase(readLaterFile, 'read_later');
    }
    if (await statisticsFile.exists()) {
      _validateBackupDatabase(statisticsFile, 'reading_statistics');
    }
    // DataSync checks remote snapshot identity. Independent devices can have
    // equal counters with different contents, so the counter is not a gate.
    SettingsRestoreReport? settingsReport;
    Future<void> commitSettings() async {
      settingsReport = await _commitBackup(
        cacheDir,
        historyFile,
        localFavoriteFile,
        readLaterFile,
        statisticsFile,
        appdataFile,
        restoreWebdav: !sync,
        manualRestore: !sync,
        skippedSources: skippedSources,
      );
    }
    if (sync) {
      await commitSettings();
    } else {
      await restoreDownloadBackup(cacheDir, commitSettings);
    }
    for (final name in skippedSources) {
      Log.warning('Import Data', 'Skipped empty source script: $name');
    }
    return ImportAppDataResult(
      skippedSources: skippedSources,
      settingsReport: settingsReport,
    );
  } finally {
    await cacheDir.deleteIgnoreError(recursive: true);
  }
}

void _validateBackupManifest(Directory staging) {
  final manifest = staging.joinFile('manifest.json');
  if (!manifest.existsSync()) {
    // Backups created before the manifest was introduced remain importable.
    return;
  }
  final decoded = jsonDecode(manifest.readAsStringSync());
  if (decoded is! Map || decoded['format'] != 1 || decoded['files'] is! List) {
    throw const FormatException('Backup manifest has an invalid structure');
  }
  final listed = <String>{};
  for (final value in decoded['files'] as List) {
    if (value is! String || value.isEmpty || value.length > 512) {
      throw const FormatException('Backup manifest contains an invalid path');
    }
    if (!listed.add(value)) {
      throw const FormatException('Backup manifest contains duplicate paths');
    }
    final path = ArchiveSecurity.safeTarget(staging.path, value);
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FormatException('Backup manifest references a missing file');
    }
  }
  const required = ['history.db', 'local_favorite.db', 'appdata.json'];
  if (required.any((name) => !listed.contains(name))) {
    throw const FormatException('Backup manifest is missing required files');
  }
}

Future<List<String>> _validateBackupSources(Directory staging) async {
  final skipped = <String>[];
  final sourceDir = Directory(FilePath.join(staging.path, 'comic_source'));
  if (!await sourceDir.exists()) return skipped;
  await for (final entity in sourceDir.list(
    recursive: true,
    followLinks: false,
  )) {
    if (FileSystemEntity.typeSync(entity.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const FormatException('Backup contains a symbolic link');
    }
    if (entity is! File) continue;
    final name = entity.name.toLowerCase();
    try {
      await entity.readAsBytes();
    } catch (_) {
      throw const FormatException('Backup source file is unreadable');
    }
    if (name.endsWith('.data')) {
      Object? decoded;
      try {
        decoded = jsonDecode(await entity.readAsString());
      } on FormatException {
        // Parser exceptions may include snippets containing credentials.
        throw const FormatException('Source data is not valid JSON');
      }
      if (decoded is! Map) {
        throw const FormatException('Source data must be a JSON object');
      }
    } else if (name.endsWith('.js') &&
        (await entity.readAsString()).trim().isEmpty) {
      skipped.add(
        p.relative(entity.path, from: staging.path).replaceAll('\\', '/'),
      );
      await entity.delete();
    }
  }
  return skipped;
}

void _validateBackupJson(File file) {
  if (!file.existsSync()) {
    throw const FormatException('Backup is missing appdata.json');
  }
  final decoded = jsonDecode(file.readAsStringSync());
  if (decoded is! Map || decoded['settings'] is! Map) {
    throw const FormatException('Backup appdata.json has an invalid structure');
  }
}

void _validateBackupDatabase(File file, String name) {
  if (!file.existsSync()) {
    throw FormatException('Backup is missing $name database');
  }
  final db = sqlite3.open(file.path, mode: OpenMode.readOnly);
  try {
    final result = db.select('PRAGMA integrity_check;');
    if (result.isEmpty || result.first[0] != 'ok') {
      throw FormatException('Backup $name database failed integrity_check');
    }
  } finally {
    db.dispose();
  }
}

Future<SettingsRestoreReport?> _commitBackup(
  Directory staging,
  File historyFile,
  File favoriteFile,
  File readLaterFile,
  File statisticsFile,
  File appdataFile, {
  required bool restoreWebdav,
  required bool manualRestore,
  required List<String> skippedSources,
}) async {
  // An invalid backup script must not discard a working local copy.
  for (final name in skippedSources) {
    final current = File(ArchiveSecurity.safeTarget(App.dataPath, name));
    if (FileSystemEntity.typeSync(current.path, followLinks: false) ==
            FileSystemEntityType.file &&
        (await current.readAsString()).trim().isNotEmpty) {
      await current.copy(ArchiveSecurity.safeTarget(staging.path, name));
    }
  }
  final stamp = DateTime.now().millisecondsSinceEpoch.toString();
  final rollback = Directory(FilePath.join(App.cachePath, 'restore_$stamp'));
  await rollback.create(recursive: true);
  final names = <String>['history.db', 'local_favorite.db', 'appdata.json'];
  // saveData also rewrites syncdata; include it in the same rollback scope.
  await File(FilePath.join(staging.path, 'syncdata.json')).writeAsString('{}');
  names.add('syncdata.json');
  if (readLaterFile.existsSync()) names.add('read_later.db');
  if (statisticsFile.existsSync()) names.add('reading_statistics.db');
  final replaceCookies = staging.joinFile('cookie.db').existsSync();
  if (replaceCookies) names.add('cookie.db');
  final sourceDir = Directory(FilePath.join(staging.path, 'comic_source'));
  final replaceSources = sourceDir.existsSync();
  if (replaceSources) names.add('comic_source');
  final snapshot = Map<String, dynamic>.from(
    jsonDecode(jsonEncode(appdata.toJson())),
  );
  final transaction = RestoreFiles(
    staging: staging,
    live: Directory(App.dataPath),
    backup: rollback,
    names: names,
  );
  void closeDatabases() {
    if (replaceCookies) SingleInstanceCookieJar.instance?.dispose();
    HistoryManager().close();
    LocalFavoritesManager().close();
    ReadLaterManager().close();
    ReadingStatisticsManager().close();
  }

  Future<void> openDatabases() async {
    if (replaceCookies) {
      final cookies = SingleInstanceCookieJar.instance;
      if (cookies == null) {
        SingleInstanceCookieJar(FilePath.join(App.dataPath, 'cookie.db'));
      } else {
        cookies.init();
      }
    }
    await HistoryManager().init();
    await LocalFavoritesManager().init();
    await ReadLaterManager().init();
    await ReadingStatisticsManager().init();
  }

  var cleanupRollback = false;
  SettingsRestoreReport? report;
  try {
    closeDatabases();
    await transaction.apply();
    final decoded = jsonDecode(
      await File(FilePath.join(App.dataPath, 'appdata.json')).readAsString(),
    );
    if (manualRestore) {
      report = appdata.restoreBackupData(
        decoded,
        persist: false,
        restoreWebdav: restoreWebdav,
      );
    } else {
      appdata.syncData(
        decoded,
        persist: false,
        restoreWebdav: restoreWebdav,
      );
    }
    await openDatabases();
    if (replaceSources) await ComicSourceManager().reload();
    await appdata.saveData(false);
    cleanupRollback = true;
    return report;
  } catch (error, stack) {
    try {
      closeDatabases();
      await transaction.rollback();
      appdata.restoreMemorySnapshot(snapshot);
      await openDatabases();
      if (replaceSources) await ComicSourceManager().reload();
      cleanupRollback = true;
    } catch (e, s) {
      Log.error(
        'Import Data',
        'Restore failed; preserving rollback directory at ${rollback.path}: $e',
        s,
      );
    }
    Error.throwWithStackTrace(error, stack);
  } finally {
    if (cleanupRollback && rollback.existsSync()) {
      await rollback.deleteIgnoreError(recursive: true);
    }
  }
}

Future<void> importPicaData(File file) async {
  var cacheDirPath = FilePath.join(
    App.cachePath,
    'temp_data_${DateTime.now().microsecondsSinceEpoch}',
  );
  var cacheDir = Directory(cacheDirPath);
  if (cacheDir.existsSync()) {
    cacheDir.deleteSync(recursive: true);
  }
  cacheDir.createSync();
  try {
    await ArchiveSecurity.extract(file, cacheDir);
    var localFavoriteFile = cacheDir.joinFile("local_favorite.db");
    if (localFavoriteFile.existsSync()) {
      var db = sqlite3.open(localFavoriteFile.path);
      try {
        var folderNames = db
            .select("SELECT name FROM sqlite_master WHERE type='table';")
            .map((e) => e["name"] as String)
            .toList();
        folderNames.removeWhere(
          (e) =>
              e == "folder_order" ||
              e == "folder_sync" ||
              (() {
                try {
                  _safeImportedTable(e);
                  return false;
                } catch (_) {
                  return true;
                }
              })(),
        );
        for (var folderSyncValue in db.select("SELECT * FROM folder_sync;")) {
          var folderName = folderSyncValue["folder_name"];
          String sourceKey = folderSyncValue["key"];
          sourceKey = sourceKey.toLowerCase() == "htmanga"
              ? "wnacg"
              : sourceKey;
          // 有值就跳过
          if (LocalFavoritesManager().findLinked(folderName).$1 != null) {
            continue;
          }
          try {
            LocalFavoritesManager().linkFolderToNetwork(
              folderName,
              sourceKey,
              jsonDecode(folderSyncValue["sync_data"])["folderId"],
            );
          } catch (e, stack) {
            Log.error(e.toString(), stack);
          }
        }
        for (var folderName in folderNames) {
          if (!LocalFavoritesManager().existsFolder(folderName)) {
            LocalFavoritesManager().createFolder(folderName);
          }
          for (var comic in db.select(
            'SELECT * FROM ${_safeImportedTable(folderName)};',
          )) {
            LocalFavoritesManager().addComic(
              folderName,
              FavoriteItem(
                id: comic['target'],
                name: comic['name'],
                coverPath: comic['cover_path'],
                author: comic['author'],
                type: ComicType(switch (comic['type']) {
                  0 => 'picacg'.hashCode,
                  1 => 'ehentai'.hashCode,
                  2 => 'jm'.hashCode,
                  3 => 'hitomi'.hashCode,
                  4 => 'wnacg'.hashCode,
                  6 => 'nhentai'.hashCode,
                  _ => comic['type'],
                }),
                tags: comic['tags'].split(','),
              ),
            );
          }
        }
      } catch (e) {
        Log.error("Import Data", "Failed to import local favorite: $e");
      } finally {
        db.dispose();
      }
    }
    var historyFile = cacheDir.joinFile("history.db");
    if (historyFile.existsSync()) {
      var db = sqlite3.open(historyFile.path);
      try {
        for (var comic in db.select("SELECT * FROM history;")) {
          HistoryManager().addHistory(
            History.fromMap({
              "type": switch (comic['type']) {
                0 => 'picacg'.hashCode,
                1 => 'ehentai'.hashCode,
                2 => 'jm'.hashCode,
                3 => 'hitomi'.hashCode,
                4 => 'wnacg'.hashCode,
                5 => 'nhentai'.hashCode,
                _ => comic['type'],
              },
              "id": comic['target'],
              "max_page": comic["max_page"],
              "ep": comic["ep"],
              "page": comic["page"],
              "time": comic["time"],
              "title": comic["title"],
              "subtitle": comic["subtitle"],
              "cover": comic["cover"],
              "readEpisode": [comic["ep"]],
            }),
          );
        }
        List<ImageFavoritesComic> imageFavoritesComicList =
            ImageFavoriteManager().comics;
        for (var comic in db.select("SELECT * FROM image_favorites;")) {
          String sourceKey = comic["id"].split("-")[0];
          // 换名字了, 绅士漫画
          if (sourceKey.toLowerCase() == "htmanga") {
            sourceKey = "wnacg";
          }
          if (ComicSource.find(sourceKey) == null) {
            continue;
          }
          String id = comic["id"].split("-")[1];
          int page = comic["page"];
          // 章节和page是从1开始的, pica 可能有从 0 开始的, 得转一下
          int ep = comic["ep"] == 0 ? 1 : comic["ep"];
          String title = comic["title"];
          String epName = "";
          ImageFavoritesComic? tempComic = imageFavoritesComicList
              .firstWhereOrNull((e) => e.id == id && e.sourceKey == sourceKey);
          ImageFavorite curImageFavorite = ImageFavorite(
            page,
            "",
            null,
            "",
            id,
            ep,
            sourceKey,
            epName,
          );
          if (tempComic == null) {
            tempComic = ImageFavoritesComic(
              id,
              [],
              title,
              sourceKey,
              [],
              [],
              DateTime.now(),
              "",
              {},
              "",
              1,
            );
            tempComic.imageFavoritesEp = [
              ImageFavoritesEp("", ep, [curImageFavorite], epName, 1),
            ];
            imageFavoritesComicList.add(tempComic);
          } else {
            ImageFavoritesEp? tempEp = tempComic.imageFavoritesEp
                .firstWhereOrNull((e) => e.ep == ep);
            if (tempEp == null) {
              tempComic.imageFavoritesEp.add(
                ImageFavoritesEp("", ep, [curImageFavorite], epName, 1),
              );
            } else {
              // 如果已经有这个page了, 就不添加了
              if (tempEp.imageFavorites.firstWhereOrNull(
                    (e) => e.page == page,
                  ) ==
                  null) {
                tempEp.imageFavorites.add(curImageFavorite);
              }
            }
          }
        }
        for (var temp in imageFavoritesComicList) {
          ImageFavoriteManager().addOrUpdateOrDelete(
            temp,
            temp == imageFavoritesComicList.last,
          );
        }
      } catch (e, stack) {
        Log.error("Import Data", "Failed to import history: $e", stack);
      } finally {
        db.dispose();
      }
    }
  } finally {
    cacheDir.deleteIgnoreError(recursive: true);
  }
}
