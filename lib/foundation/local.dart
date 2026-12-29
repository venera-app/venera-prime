import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/widgets.dart' show ChangeNotifier;
import 'package:flutter_saf/flutter_saf.dart';
import 'package:path/path.dart' as path_utils;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:xml/xml.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/background_tasks.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/download_scheduler.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/image_provider/local_cover_cache.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/init.dart';
import 'package:venera/network/download.dart';
import 'package:venera/pages/reader/reader.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/translations.dart';
import 'package:venera/utils/natural_sort.dart';
import 'package:venera/utils/chapter_title_sort.dart';
import 'package:venera/utils/atomic_file.dart';

import 'local_library.dart';
import 'app.dart';
import 'history.dart';

class LocalComic with HistoryMixin implements Comic {
  @override
  final String id;

  @override
  final String title;

  @override
  final String subtitle;

  /// Optional description imported from local archive metadata.
  final String descriptionText;

  @override
  final List<String> tags;

  /// The name of the directory where the comic is stored
  final String directory;

  /// key: chapter id, value: chapter title
  ///
  /// chapter id is the name of the directory in `LocalManager.path/$directory`
  final ComicChapters? chapters;

  bool get hasChapters => chapters != null;

  /// relative path to the cover image
  @override
  final String cover;

  final ComicType comicType;

  final List<String> downloadedChapters;

  final DateTime createdAt;

  /// Whether deleting this record is allowed to remove its files.
  final bool managedByApp;

  const LocalComic({
    required this.id,
    required this.title,
    required this.subtitle,
    this.descriptionText = '',
    required this.tags,
    required this.directory,
    required this.chapters,
    required this.cover,
    required this.comicType,
    required this.downloadedChapters,
    required this.createdAt,
    this.managedByApp = true,
  });

  LocalComic.fromRow(Row row)
    : id = row['id'] as String,
      title = row['title'] as String,
      subtitle = row['subtitle'] as String,
      descriptionText = row['description'] as String? ?? '',
      tags = List.from(jsonDecode(row['tags'] as String)),
      directory = row['directory'] as String,
      chapters = ComicChapters.fromJsonOrNull(
        jsonDecode(row['chapters'] as String),
      ),
      cover = row['cover'] as String,
      comicType = ComicType(row['comic_type'] as int),
      downloadedChapters = List.from(
        jsonDecode(row['downloadedChapters'] as String),
      ),
      createdAt = DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int),
      managedByApp = (row['managed_by_app'] as int? ?? 1) != 0;

  File get coverFile => File(FilePath.join(baseDir, cover));

  String get baseDir => (directory.contains('/') || directory.contains('\\'))
      ? directory
      : FilePath.join(LocalManager().path, directory);

  bool get isMissing => !Directory(baseDir).existsSync();

  @override
  String get description => descriptionText;

  @override
  String get sourceKey =>
      comicType == ComicType.local ? "local" : comicType.sourceKey;

  @override
  Map<String, dynamic> toJson() {
    return {
      "title": title,
      "cover": cover,
      "id": id,
      "subTitle": subtitle,
      "tags": tags,
      "description": description,
      "sourceKey": sourceKey,
      "chapters": chapters?.toJson(),
    };
  }

  @override
  int? get maxPage => null;

  void read({String? chapterId}) {
    if (chapterId != null && !downloadedChapters.contains(chapterId)) return;
    var history = HistoryManager().find(id, comicType);
    int? firstDownloadedChapter;
    int? firstDownloadedChapterGroup;
    if (downloadedChapters.isNotEmpty && chapters != null) {
      final chapters = this.chapters!;
      if (chapters.isGrouped) {
        for (int i = 0; i < chapters.groupCount; i++) {
          var group = chapters.getGroupByIndex(i);
          var keys = group.keys.toList();
          for (int j = 0; j < keys.length; j++) {
            var chapterId = keys[j];
            if (downloadedChapters.contains(chapterId)) {
              firstDownloadedChapter = j + 1;
              firstDownloadedChapterGroup = i + 1;
              break;
            }
          }
          if (firstDownloadedChapter != null) break;
        }
      } else {
        var keys = chapters.allChapters.keys;
        for (int i = 0; i < keys.length; i++) {
          if (downloadedChapters.contains(keys.elementAt(i))) {
            firstDownloadedChapter = i + 1;
            break;
          }
        }
      }
    }
    if (history != null && chapters != null) {
      final group = history.group ?? 1;
      final chapterMap = chapters!.isGrouped
          ? (group > 0 && group <= chapters!.groupCount
                ? chapters!.getGroupByIndex(group - 1)
                : <String, String>{})
          : chapters!.allChapters;
      final savedChapter = history.ep > 0
          ? chapterMap.keys.elementAtOrNull(history.ep - 1)
          : null;
      if (!downloadedChapters.contains(savedChapter)) history = null;
    }
    if (chapterId != null && chapters != null) {
      history = null;
      if (chapters!.isGrouped) {
        for (var i = 0; i < chapters!.groupCount; i++) {
          final keys = chapters!.getGroupByIndex(i).keys.toList();
          final index = keys.indexOf(chapterId);
          if (index >= 0) {
            firstDownloadedChapter = index + 1;
            firstDownloadedChapterGroup = i + 1;
            break;
          }
        }
      } else {
        firstDownloadedChapter = chapters!.ids.toList().indexOf(chapterId) + 1;
      }
    }
    App.rootContext.to(
      () => Reader(
        type: comicType,
        cid: id,
        name: title,
        chapters: chapters,
        initialChapter: history?.ep ?? firstDownloadedChapter,
        initialPage: history?.page,
        initialChapterGroup: history?.group ?? firstDownloadedChapterGroup,
        history: history ?? History.fromModel(model: this, ep: 0, page: 0),
        author: subtitle,
        tags: tags,
      ),
    );
  }

  @override
  HistoryType get historyType => comicType;

  @override
  String? get subTitle => subtitle;

  @override
  String? get language => null;

  @override
  String? get favoriteId => null;

  @override
  double? get stars => null;
}

class _LocalMetadata {
  final String? title;
  final String? author;
  final String? description;
  final List<String>? tags;

  const _LocalMetadata({this.title, this.author, this.description, this.tags});
}

class StorageDirectoryInspection {
  const StorageDirectoryInspection({
    required this.selectedPath,
    required this.isSelectedNamedDefault,
    required this.hasUserContents,
    required this.existingLibraryPath,
    required this.suggestedNewPath,
  });

  final String selectedPath;
  final bool isSelectedNamedDefault;
  final bool hasUserContents;
  final String? existingLibraryPath;
  final String suggestedNewPath;

  bool get hasExistingLibrary => existingLibraryPath != null;
}

class StorageMigrationResult {
  const StorageMigrationResult({
    this.error,
    this.cleanupWarning,
    this.finalPath,
    this.switched = false,
  });

  final String? error;
  final String? cleanupWarning;
  final String? finalPath;
  final bool switched;

  bool get isSuccess => error == null;
}

class _DirectoryStats {
  const _DirectoryStats(this.files, this.bytes);

  final int files;
  final int bytes;
}

class LocalManager with ChangeNotifier {
  static const defaultLibraryFolderName = 'VeneraPrime';

  static const _ignoredMarkerFiles = {
    '.nomedia',
    '.ds_store',
    'thumbs.db',
    'desktop.ini',
  };

  static bool _isIgnoredMarkerFile(String name) =>
      _ignoredMarkerFiles.contains(name.toLowerCase());

  static LocalManager? _instance;

  LocalManager._();

  factory LocalManager() {
    return _instance ??= LocalManager._();
  }

  late Database _db;

  bool isInitialized = false;
  Future<void>? _initializing;

  /// path to the directory where all the comics are stored
  late String path;

  bool _changingPath = false;

  Directory get directory => Directory(path);

  void _checkNoMedia() {
    if (App.isAndroid) {
      var file = File(FilePath.join(path, '.nomedia'));
      if (!file.existsSync()) {
        file.createSync();
      }
    }
  }

  bool _isIgnoredMarkerEntity(FileSystemEntity entity) =>
      entity is File && _isIgnoredMarkerFile(entity.name);

  Future<bool> _looksLikeExistingLibrary(Directory dir) async {
    if (!await dir.exists()) return false;
    var hasUserEntry = false;
    await for (final entity in dir.list(followLinks: false)) {
      if (_isIgnoredMarkerEntity(entity)) continue;
      hasUserEntry = true;
      if (entity is File) {
        final lower = entity.name.toLowerCase();
        if (lower == '.venera_download.json' ||
            lower == 'metadata.json' ||
            lower == 'comicinfo.xml') {
          return true;
        }
      } else if (entity is Directory) {
        try {
          await for (final child in entity.list(followLinks: false)) {
            if (child is File) {
              final lower = child.name.toLowerCase();
              if (lower == '.venera_download.json' ||
                  lower == 'metadata.json' ||
                  lower == 'comicinfo.xml' ||
                  lower == chapterMapFileName ||
                  lower.startsWith('cover.')) {
                return true;
              }
            }
          }
        } catch (_) {
          // Ignore unreadable child directories when probing heuristically.
        }
      }
    }
    if (dir.name == defaultLibraryFolderName && hasUserEntry) {
      return true;
    }
    return false;
  }

  Future<bool> _hasUserContents(Directory dir) async {
    if (!await dir.exists()) return false;
    await for (final entity in dir.list(followLinks: false)) {
      if (!_isIgnoredMarkerEntity(entity)) return true;
    }
    return false;
  }

  /// Returns true when the current storage directory contains non-marker files
  /// or folders (i.e. existing downloads or local library data).
  Future<bool> hasExistingDownloads() async {
    return _hasUserContents(directory);
  }

  bool isSameStoragePath(String otherPath) {
    return path_utils.canonicalize(path) == path_utils.canonicalize(otherPath);
  }

  Future<String> _pickUniqueSiblingLibraryPath(
    String parentPath, {
    bool skipBaseName = false,
  }) async {
    if (!skipBaseName) {
      final base = Directory(
        FilePath.join(parentPath, defaultLibraryFolderName),
      );
      if (!await base.exists()) return base.path;
    }
    for (var i = 2; i <= 999; i++) {
      final candidate = Directory(
        FilePath.join(parentPath, '$defaultLibraryFolderName ($i)'),
      );
      if (!await candidate.exists()) return candidate.path;
    }
    return FilePath.join(
      parentPath,
      '$defaultLibraryFolderName (${DateTime.now().millisecondsSinceEpoch})',
    );
  }

  /// Inspects a user-selected directory to decide whether to offer adopting
  /// an existing library or creating an isolated `VeneraPrime` directory.
  Future<StorageDirectoryInspection> inspectStorageTarget(
    String selectedPath,
  ) async {
    final selectedDir = Directory(selectedPath);
    if (!await selectedDir.exists()) {
      throw const FileSystemException('Directory does not exist');
    }
    final isDefaultNamed = selectedDir.name == defaultLibraryFolderName;
    final hasContents = await _hasUserContents(selectedDir);
    String? existingLibraryPath;

    if (await _looksLikeExistingLibrary(selectedDir)) {
      existingLibraryPath = selectedPath;
    } else if (!isDefaultNamed) {
      final childDefault = Directory(
        FilePath.join(selectedPath, defaultLibraryFolderName),
      );
      if (await childDefault.exists() &&
          await _hasUserContents(childDefault)) {
        existingLibraryPath = childDefault.path;
      }
    }

    final String suggestedNewPath;
    if (isDefaultNamed && !hasContents) {
      // Selected an empty VeneraPrime folder: use it directly without
      // escaping the folder or creating a numbered sibling.
      suggestedNewPath = selectedPath;
    } else if (isDefaultNamed && selectedPath.startsWith('android://')) {
      // SAF only grants write permission inside the selected tree, so avoid
      // nesting an identical VeneraPrime/VeneraPrime child directory.
      suggestedNewPath = await _pickUniqueSiblingLibraryPath(
        selectedPath,
        skipBaseName: true,
      );
    } else {
      final parentForNew = isDefaultNamed
          ? path_utils.dirname(selectedPath)
          : selectedPath;
      suggestedNewPath = await _pickUniqueSiblingLibraryPath(parentForNew);
    }

    return StorageDirectoryInspection(
      selectedPath: selectedPath,
      isSelectedNamedDefault: isDefaultNamed,
      hasUserContents: hasContents,
      existingLibraryPath: existingLibraryPath,
      suggestedNewPath: suggestedNewPath,
    );
  }

  /// Switches storage path to an existing library directory without copying,
  /// deleting, renaming, or creating numbered sibling directories.
  Future<String?> switchToExistingLibrary(String existingPath) async {
    if (_changingPath) {
      return "Storage path change already in progress";
    }
    final targetDir = Directory(existingPath);
    if (!await targetDir.exists()) {
      return "Directory does not exist";
    }
    final sourcePath = path_utils.canonicalize(path);
    final destinationPath = path_utils.canonicalize(existingPath);
    if (sourcePath == destinationPath) {
      return null;
    }
    if (downloadingTasks.isNotEmpty) {
      return 'Please finish or cancel downloads before changing the storage path'
          .tl;
    }
    _changingPath = true;
    try {
      if (App.isAndroid && !await targetDir.joinFile('.nomedia').exists()) {
        await targetDir.joinFile('.nomedia').create();
      }
      // Scan the target library BEFORE changing path or modifying local.db so
      // any SAF/IO failure leaves the previous path and database rows intact.
      final scanned = await _scanLibraryDirectory(
        rootPath: existingPath,
        ignoreRelativeExisting: true,
      );
      if (scanned.canceled) {
        return "Directory does not exist";
      }
      await atomicWriteString(
        File(FilePath.join(App.dataPath, 'local_path')),
        existingPath,
      );
      path = existingPath;
      _replaceRelativeLibraryRecords(scanned.pendingUpserts);
      notifyListeners();
      return null;
    } catch (e, s) {
      Log.error("IO", e, s);
      return e.toString();
    } finally {
      _changingPath = false;
    }
  }

  static Future<_DirectoryStats> _walkDirectoryStats(String rootPath) async {
    var files = 0;
    var bytes = 0;
    Future<void> walk(Directory dir) async {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) {
          if (_isIgnoredMarkerFile(entity.name)) continue;
          files++;
          bytes += await File(entity.path).length();
        } else if (entity is Directory) {
          await walk(entity);
        } else {
          throw FileSystemException(
            'Unsupported filesystem entry during verification',
            entity.path,
          );
        }
      }
    }

    await walk(Directory(rootPath));
    return _DirectoryStats(files, bytes);
  }

  Future<_DirectoryStats> _measureDirectory(Directory root) async {
    final rootPath = root.path;
    final isSaf = rootPath.startsWith('android://');
    // Keep custom unit-test IOOverrides working on the current isolate while
    // still running production local paths off the UI isolate.
    if (!isSaf && hasCustomIOOverrides) {
      return _walkDirectoryStats(rootPath);
    }
    return Isolate.run(() async {
      if (isSaf) {
        await SAFTaskWorker().init();
        try {
          return await overrideIO(() => _walkDirectoryStats(rootPath));
        } finally {
          SAFTaskWorker().dispose();
        }
      }
      return _walkDirectoryStats(rootPath);
    });
  }

  Future<void> _deleteDirectoryContentsOffMain(
    Directory dir, {
    required bool removeEmptyDefaultShell,
  }) async {
    final dirPath = dir.path;
    final isSaf = dirPath.startsWith('android://');
    if (!isSaf && hasCustomIOOverrides) {
      await dir.deleteContents(recursive: true);
      if (removeEmptyDefaultShell &&
          await dir.exists() &&
          await dir.list(followLinks: false).isEmpty) {
        await dir.delete();
      }
      return;
    }
    await Isolate.run(() async {
      Future<void> clean() async {
        final target = Directory(dirPath);
        if (!await target.exists()) return;
        await for (final entity in target.list(followLinks: false)) {
          await entity.delete(recursive: true);
        }
        if (removeEmptyDefaultShell &&
            await target.exists() &&
            await target.list(followLinks: false).isEmpty) {
          await target.delete();
        }
      }

      if (isSaf) {
        await SAFTaskWorker().init();
        try {
          await overrideIO(clean);
        } finally {
          SAFTaskWorker().dispose();
        }
      } else {
        await clean();
      }
    });
  }

  Future<void> _rollbackTargetDirectory(
    Directory newDir, {
    required bool createdTargetDirectory,
  }) async {
    try {
      if (createdTargetDirectory) {
        if (await newDir.exists()) {
          await newDir.delete(recursive: true);
        }
      } else {
        await newDir.deleteContents(recursive: true);
      }
    } catch (error, stack) {
      Log.warning('IO', 'Failed to clean incomplete migration target: $error');
      Log.error('IO', error, stack);
    }
  }

  /// Migrates storage contents to [newPath], verifies file counts and byte
  /// totals before committing the path switch, and reports old-directory
  /// cleanup failures instead of ignoring them silently.
  Future<StorageMigrationResult> migrateStoragePath(
    String newPath, {
    String? confirmedUnavailablePath,
    bool createdTargetDirectory = false,
    bool createTargetIfMissing = false,
    CopyProgressCallback? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (_changingPath) {
      return const StorageMigrationResult(
        error: "Storage path change already in progress",
      );
    }
    var newDir = Directory(newPath);
    final sourcePath = path_utils.canonicalize(path);
    final destinationPath = path_utils.canonicalize(newPath);
    if (sourcePath == destinationPath) {
      return StorageMigrationResult(finalPath: newPath, switched: true);
    }
    if (downloadingTasks.isNotEmpty) {
      if (createdTargetDirectory &&
          !path_utils.isWithin(sourcePath, destinationPath)) {
        await _rollbackTargetDirectory(newDir, createdTargetDirectory: true);
      }
      return StorageMigrationResult(
        error:
            'Please finish or cancel downloads before changing the storage path'
                .tl,
      );
    }
    if (path_utils.isWithin(sourcePath, destinationPath)) {
      return const StorageMigrationResult(
        error: "New storage path cannot be inside the current storage path",
      );
    }
    var ownsTargetDir = createdTargetDirectory;
    if (!await newDir.exists()) {
      if (!createTargetIfMissing) {
        return const StorageMigrationResult(error: "Directory does not exist");
      }
      await newDir.create(recursive: true);
      ownsTargetDir = true;
    }
    if (await _hasUserContents(newDir)) {
      return const StorageMigrationResult(error: "Directory is not empty");
    }
    _changingPath = true;
    try {
      final oldDirectory = directory;
      final migrate = await oldDirectory.exists();
      if (!migrate && confirmedUnavailablePath != oldDirectory.path) {
        if (ownsTargetDir) {
          await _rollbackTargetDirectory(newDir, createdTargetDirectory: true);
        }
        return const StorageMigrationResult(error: 'Directory does not exist');
      }
      if (isCancelled?.call() == true) {
        await _rollbackTargetDirectory(
          newDir,
          createdTargetDirectory: ownsTargetDir,
        );
        return StorageMigrationResult(error: 'Migration cancelled'.tl);
      }
      _DirectoryStats? expectedStats;
      try {
        if (migrate) {
          expectedStats = await _measureDirectory(oldDirectory);
          await copyDirectoryIsolate(
            oldDirectory,
            newDir,
            onProgress: onProgress,
            isCancelled: isCancelled,
          );
          final actualStats = await _measureDirectory(newDir);
          if (actualStats.files != expectedStats.files ||
              actualStats.bytes != expectedStats.bytes) {
            await _rollbackTargetDirectory(
              newDir,
              createdTargetDirectory: ownsTargetDir,
            );
            return StorageMigrationResult(
              error:
                  'Migration verification failed (source: ${expectedStats.files} files / ${expectedStats.bytes} bytes, target: ${actualStats.files} files / ${actualStats.bytes} bytes). Original folder has been kept.',
            );
          }
        }
      } on CopyCancelledException {
        await _rollbackTargetDirectory(
          newDir,
          createdTargetDirectory: ownsTargetDir,
        );
        return StorageMigrationResult(error: 'Migration cancelled'.tl);
      } catch (e, s) {
        Log.error("IO", e, s);
        await _rollbackTargetDirectory(
          newDir,
          createdTargetDirectory: ownsTargetDir,
        );
        return StorageMigrationResult(
          error:
              'Migration failed or could not be verified: $e. Original folder has been kept.',
        );
      }
      if (App.isAndroid && !await newDir.joinFile('.nomedia').exists()) {
        await newDir.joinFile('.nomedia').create();
      }
      await atomicWriteString(
        File(FilePath.join(App.dataPath, 'local_path')),
        newPath,
      );
      path = newPath;
      notifyListeners();

      // Only clean the old directory after copy + verification + commit succeed.
      String? cleanupWarning;
      if (migrate) {
        try {
          await _deleteDirectoryContentsOffMain(
            oldDirectory,
            removeEmptyDefaultShell:
                oldDirectory.name == defaultLibraryFolderName,
          );
        } catch (error, stack) {
          cleanupWarning =
              'Storage path switched to the new folder, but cleaning the old folder failed: $error. Please review the old folder manually.';
          Log.warning('IO', cleanupWarning);
          Log.error('IO', error, stack);
        }
      }
      return StorageMigrationResult(
        finalPath: newPath,
        switched: true,
        cleanupWarning: cleanupWarning,
      );
    } catch (e, s) {
      Log.error("IO", e, s);
      return StorageMigrationResult(error: e.toString());
    } finally {
      _changingPath = false;
    }
  }

  // return error message if failed
  Future<String?> setNewPath(
    String newPath, {
    String? confirmedUnavailablePath,
    bool createdTargetDirectory = false,
    CopyProgressCallback? onProgress,
    bool Function()? isCancelled,
    void Function(String warning)? onWarning,
  }) async {
    final result = await migrateStoragePath(
      newPath,
      confirmedUnavailablePath: confirmedUnavailablePath,
      createdTargetDirectory: createdTargetDirectory,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
    if (result.cleanupWarning != null) {
      onWarning?.call(result.cleanupWarning!);
    }
    return result.error;
  }

  Future<String> findDefaultPath() async {
    if (App.isAndroid) {
      var external = await getExternalStorageDirectories();
      if (external != null && external.isNotEmpty) {
        return FilePath.join(external.first.path, 'local');
      } else {
        return FilePath.join(App.dataPath, 'local');
      }
    } else if (App.isIOS) {
      var oldPath = FilePath.join(App.dataPath, 'local');
      if (Directory(oldPath).existsSync() &&
          Directory(oldPath).listSync().isNotEmpty) {
        return oldPath;
      } else {
        var directory = await getApplicationDocumentsDirectory();
        return FilePath.join(directory.path, 'local');
      }
    } else {
      return FilePath.join(App.dataPath, 'local');
    }
  }

  Future<void> _checkPathValidation() async {
    var testFile = File(FilePath.join(path, 'venera_test'));
    try {
      testFile.createSync();
      testFile.deleteSync();
    } catch (e) {
      if (path.startsWith('android://')) {
        Log.error("IO", "SAF storage unavailable; keeping configured path: $e");
        return;
      }
      Log.error(
        "IO",
        "Failed to create test file in local path: $e\nUsing default path instead.",
      );
      path = await findDefaultPath();
      await _persistPath();
    }
  }

  Future<void> _persistPath() async {
    await atomicWriteString(
      File(FilePath.join(App.dataPath, 'local_path')),
      path,
    );
  }

  Future<void> init() => _initializing ??= _initWithReset();

  Future<void> _initWithReset() async {
    try {
      await _initInternal();
    } catch (_) {
      _initializing = null;
      isInitialized = false;
      try {
        _db.dispose();
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> _initInternal() async {
    if (isInitialized) return;
    final dbPath = '${App.dataPath}/local.db';
    try {
      _db = sqlite3.open(dbPath);
      final integrity = _db.select('PRAGMA integrity_check;');
      if (integrity.isEmpty || integrity.first[0] != 'ok') {
        throw StateError('local database integrity check failed');
      }
      _db.execute('''
      CREATE TABLE IF NOT EXISTS comics (
        id TEXT NOT NULL,
        title TEXT NOT NULL,
        subtitle TEXT NOT NULL,
        description TEXT NOT NULL DEFAULT '',
        tags TEXT NOT NULL,
        directory TEXT NOT NULL,
        chapters TEXT NOT NULL,
        cover TEXT NOT NULL,
        comic_type INTEGER NOT NULL,
          downloadedChapters TEXT NOT NULL,
          created_at INTEGER,
          managed_by_app INTEGER NOT NULL DEFAULT 1,
          PRIMARY KEY (id, comic_type)
      );
    ''');
    } catch (e, s) {
      Log.error(
        'Local',
        'Database is corrupt; preserving it and creating a new one: $e',
        s,
      );
      try {
        _db.dispose();
      } catch (_) {}
      final backup = File(
        '$dbPath.corrupt.${DateTime.now().millisecondsSinceEpoch}',
      );
      File(dbPath).renameSync(backup.path);
      _db = sqlite3.open(dbPath);
      _db.execute('''
        CREATE TABLE comics (
          id TEXT NOT NULL, title TEXT NOT NULL, subtitle TEXT NOT NULL,
          description TEXT NOT NULL DEFAULT '',
          tags TEXT NOT NULL, directory TEXT NOT NULL, chapters TEXT NOT NULL,
          cover TEXT NOT NULL, comic_type INTEGER NOT NULL,
          downloadedChapters TEXT NOT NULL, created_at INTEGER,
          managed_by_app INTEGER NOT NULL DEFAULT 1,
          PRIMARY KEY (id, comic_type)
        );
      ''');
    }
    library = LocalLibrary(_db);
    final columns = _db.select('PRAGMA table_info(comics);');
    if (!columns.any((row) => row['name'] == 'description')) {
      _db.execute(
        "ALTER TABLE comics ADD COLUMN description TEXT NOT NULL DEFAULT '';",
      );
    }
    if (!columns.any((row) => row['name'] == 'managed_by_app')) {
      _db.execute(
        'ALTER TABLE comics ADD COLUMN managed_by_app INTEGER NOT NULL DEFAULT 1;',
      );
    }
    if (File(FilePath.join(App.dataPath, 'local_path')).existsSync()) {
      final pathFile = File(FilePath.join(App.dataPath, 'local_path'));
      path = pathFile.readAsStringSync().trim();
      if (path.isEmpty ||
          (!path.startsWith('android://') && !directory.existsSync())) {
        path = await findDefaultPath();
        await _persistPath();
      }
    } else {
      path = await findDefaultPath();
      await _persistPath();
    }
    try {
      if (!directory.existsSync()) {
        await directory.create();
      }
    } catch (e, s) {
      Log.error("IO", "Failed to create local folder: $e", s);
    }
    await _checkPathValidation();
    try {
      _checkNoMedia();
    } catch (e, s) {
      Log.error("IO", "Failed to create .nomedia: $e", s);
    }
    isInitialized = true;
  }

  String findValidId(ComicType type) {
    final res = _db.select(
      '''
      SELECT id FROM comics WHERE comic_type = ?
      ORDER BY CAST(id AS INTEGER) DESC
      LIMIT 1;
      ''',
      [type.value],
    );
    var maxId = res.isEmpty
        ? 0
        : (int.tryParse(res.first[0].toString()) ?? 0);
    if (type == ComicType.local) {
      // Never reuse a local comic ID that still has a reading history entry
      // (for example after deleting only local files while keeping history).
      for (final key in HistoryManager().getAllTimes().keys) {
        if (key.$2 == type.value) {
          final historyId = int.tryParse(key.$1) ?? 0;
          if (historyId > maxId) maxId = historyId;
        }
      }
    }
    return (maxId + 1).toString();
  }

  void _upsertComicRow(LocalComic comic, [String? id]) {
    var old = find(id ?? comic.id, comic.comicType);
    // A resumed task may report chapters already present in the database.
    // Merge idempotently so retries never duplicate chapter identifiers.
    var downloaded = <String>{...comic.downloadedChapters};
    if (old != null) {
      downloaded.addAll(old.downloadedChapters);
    }
    _db.execute(
      '''INSERT INTO comics
         (id, title, subtitle, description, tags, directory, chapters, cover,
          comic_type, downloadedChapters, created_at, managed_by_app)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(id, comic_type) DO UPDATE SET
           title = excluded.title, subtitle = excluded.subtitle,
           description = excluded.description, tags = excluded.tags,
           directory = excluded.directory, chapters = excluded.chapters,
           cover = excluded.cover, downloadedChapters = excluded.downloadedChapters,
           created_at = excluded.created_at, managed_by_app = excluded.managed_by_app;''',
      [
        id ?? comic.id,
        comic.title,
        comic.subtitle,
        comic.description,
        jsonEncode(comic.tags),
        comic.directory,
        jsonEncode(comic.chapters),
        comic.cover,
        comic.comicType.value,
        jsonEncode(downloaded.toList()),
        comic.createdAt.millisecondsSinceEpoch,
        comic.managedByApp ? 1 : 0,
      ],
    );
  }

  Future<void> add(LocalComic comic, [String? id]) async {
    _upsertComicRow(comic, id);
    notifyListeners();
  }

  void _upsertComicsBatch(List<LocalComic> comics) {
    if (comics.isEmpty) return;
    _db.execute('BEGIN;');
    try {
      for (final comic in comics) {
        _upsertComicRow(comic);
      }
      _db.execute('COMMIT;');
    } catch (_) {
      _db.execute('ROLLBACK;');
      rethrow;
    }
  }

  void _replaceRelativeLibraryRecords(List<LocalComic> comics) {
    _db.execute('BEGIN;');
    try {
      _db.execute(
        r"DELETE FROM comics WHERE instr(directory, '/') = 0 AND instr(directory, '\') = 0;",
      );
      for (final comic in comics) {
        _upsertComicRow(comic);
      }
      _db.execute('COMMIT;');
    } catch (_) {
      _db.execute('ROLLBACK;');
      rethrow;
    }
  }

  void remove(String id, ComicType comicType) async {
    final existing = find(id, comicType);
    _db.execute('DELETE FROM comics WHERE id = ? AND comic_type = ?;', [
      id,
      comicType.value,
    ]);
    if (existing != null) {
      unawaited(invalidateLocalComicCover(existing));
    }
    notifyListeners();
  }

  void removeComic(LocalComic comic) {
    remove(comic.id, comic.comicType);
    notifyListeners();
  }

  late LocalLibrary library;

  static void _sortByDisplayTime(
    List<LocalComic> comics, {
    required bool descending,
    Map<(String, int), DateTime>? historyTimes,
  }) {
    if (comics.length <= 1) return;
    final resolvedTimes = historyTimes ?? HistoryManager().getAllTimes();
    DateTime effectiveTime(LocalComic comic) =>
        resolvedTimes[(comic.id, comic.comicType.value)] ?? comic.createdAt;
    comics.sort((a, b) {
      final timeCmp = effectiveTime(a).compareTo(effectiveTime(b));
      if (timeCmp != 0) return descending ? -timeCmp : timeCmp;
      final createdCmp = a.createdAt.compareTo(b.createdAt);
      if (createdCmp != 0) return descending ? -createdCmp : createdCmp;
      if (a.comicType == ComicType.local && b.comicType == ComicType.local) {
        final aId = int.tryParse(a.id);
        final bId = int.tryParse(b.id);
        if (aId != null && bId != null && aId != bId) {
          return descending ? bId.compareTo(aId) : aId.compareTo(bId);
        }
      }
      return a.title.compareTo(b.title);
    });
  }

  List<LocalComic> _queryComics({
    required LocalSortType sortType,
    String? whereClause,
    List<Object?> params = const [],
    Map<(String, int), DateTime>? historyTimes,
  }) {
    final where = whereClause == null ? '' : 'WHERE $whereClause';
    final column = sortType == LocalSortType.name ? 'title' : 'created_at';
    final direction = sortType == LocalSortType.timeAsc ? 'ASC' : 'DESC';
    final res = _db.select('''
      SELECT * FROM comics
      $where
      ORDER BY $column $direction;
    ''', params);
    final comics = res.map((row) => LocalComic.fromRow(row)).toList();
    if (sortType != LocalSortType.name) {
      _sortByDisplayTime(
        comics,
        descending: sortType == LocalSortType.timeDesc,
        historyTimes: historyTimes,
      );
    }
    return comics;
  }

  List<LocalComic> getComics(
    LocalSortType sortType, {
    Map<(String, int), DateTime>? historyTimes,
  }) => _queryComics(sortType: sortType, historyTimes: historyTimes);

  LocalComic? find(String id, ComicType comicType) {
    final res = _db.select(
      'SELECT * FROM comics WHERE id = ? AND comic_type = ?;',
      [id, comicType.value],
    );
    if (res.isEmpty) {
      return null;
    }
    return LocalComic.fromRow(res.first);
  }

  @override
  void dispose() {
    super.dispose();
    close();
  }

  void close() {
    if (!isInitialized) return;
    _db.dispose();
    isInitialized = false;
    _initializing = null;
  }

  List<LocalComic> getRecent() {
    final comics = getComics(LocalSortType.timeDesc);
    return comics.length > 20 ? comics.sublist(0, 20) : comics;
  }

  int get count {
    final res = _db.select('''
      SELECT COUNT(*) FROM comics;
    ''');
    return res.first[0] as int;
  }

  LocalComic? findByName(String name) {
    final res = _db.select(
      '''
      SELECT * FROM comics
      WHERE title = ? OR directory = ?;
    ''',
      [name, name],
    );
    if (res.isEmpty) {
      return null;
    }
    return LocalComic.fromRow(res.first);
  }

  List<LocalComic> search(
    String keyword, {
    LocalSortType sortType = LocalSortType.timeDesc,
    Map<(String, int), DateTime>? historyTimes,
  }) => _queryComics(
    sortType: sortType,
    whereClause: 'title LIKE ? OR tags LIKE ? OR subtitle LIKE ?',
    params: ['%$keyword%', '%$keyword%', '%$keyword%'],
    historyTimes: historyTimes,
  );

  bool _inLibrary(String dir) => getComics(
    LocalSortType.timeDesc,
  ).any((comic) => path_utils.equals(comic.baseDir, dir));

  Future<bool> _isAbandoned(Directory dir) async {
    if (!isManagedPath(dir.path) || !path_utils.equals(dir.parent.path, path)) {
      return false;
    }
    final marker = dir.joinFile('.venera_download.json');
    if (!await marker.exists()) return false;
    return !_inLibrary(dir.path) &&
        !downloadingTasks.any(
          (task) =>
              task.path != null && path_utils.equals(task.path!, dir.path),
        );
  }

  Future<List<Directory>> abandonedDownloads() async {
    final result = <Directory>[];
    final root = directory;
    if (!await root.exists()) return result;
    await for (final entity in root.list(followLinks: false)) {
      if (entity is Directory && await _isAbandoned(entity)) result.add(entity);
    }
    return result;
  }

  Future<void> deleteAbandonedDownload(Directory dir) async {
    if (!await _isAbandoned(dir)) {
      throw StateError('Download directory is in use');
    }
    await dir.delete(recursive: true);
  }

  static const _imageExtensions = {
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'jpe',
    'avif',
    'bmp',
  };

  Future<bool> _isSymlink(FileSystemEntity entity) async {
    if (entity.path.startsWith('android://')) return false;
    return await FileSystemEntity.type(entity.path, followLinks: false) ==
        FileSystemEntityType.link;
  }

  Future<LocalRefreshResult> refresh({
    bool Function()? isCanceled,
    void Function(int processed, int total)? onProgress,
  }) async {
    final result = await _scanLibraryDirectory(
      rootPath: path,
      ignoreRelativeExisting: false,
      isCanceled: isCanceled,
      onProgress: onProgress,
    );
    if (result.canceled) {
      if (result.pendingUpserts.isNotEmpty) {
        _upsertComicsBatch(result.pendingUpserts);
        notifyListeners();
      }
      return LocalRefreshResult(
        result.discovered,
        result.updated,
        result.missing,
        true,
      );
    }
    _upsertComicsBatch(result.pendingUpserts);
    notifyListeners();
    return LocalRefreshResult(
      result.discovered,
      result.updated,
      result.missing,
      false,
    );
  }

  Future<
    ({
      List<LocalComic> pendingUpserts,
      int discovered,
      int updated,
      int missing,
      bool canceled,
    })
  >
  _scanLibraryDirectory({
    required String rootPath,
    required bool ignoreRelativeExisting,
    bool Function()? isCanceled,
    void Function(int processed, int total)? onProgress,
  }) async {
    final root = Directory(rootPath);
    if (!await root.exists()) {
      return (
        pendingUpserts: const <LocalComic>[],
        discovered: 0,
        updated: 0,
        missing: 0,
        canceled: true,
      );
    }
    final comicDirs = <Directory>[];
    final seenCanonicalDirs = <String>{};
    final frameWatch = Stopwatch()..start();

    Future<void> yieldFrameIfNeeded() async {
      if (frameWatch.elapsedMilliseconds >= 8) {
        await Future<void>.delayed(Duration.zero);
        frameWatch.reset();
      }
    }

    await for (final entity in root.list()) {
      if (isCanceled?.call() == true) {
        return (
          pendingUpserts: const <LocalComic>[],
          discovered: 0,
          updated: 0,
          missing: 0,
          canceled: true,
        );
      }
      if (entity is! Directory || await _isSymlink(entity)) {
        continue;
      }
      comicDirs.add(entity);
      seenCanonicalDirs.add(path_utils.canonicalize(entity.path));
      await yieldFrameIfNeeded();
    }

    final total = comicDirs.length;
    onProgress?.call(0, total);

    var discovered = 0;
    var updated = 0;
    var missing = 0;
    final allExisting = getComics(LocalSortType.timeDesc).where((comic) {
      if (!ignoreRelativeExisting) return true;
      return comic.directory.contains('/') || comic.directory.contains('\\');
    }).toList();
    final known = <String, LocalComic>{
      for (final comic in allExisting)
        path_utils.canonicalize(comic.baseDir): comic,
    };
    final knownByTitleOrDir = <String, String>{};
    for (final comic in allExisting) {
      knownByTitleOrDir.putIfAbsent(comic.title, () => comic.id);
      knownByTitleOrDir.putIfAbsent(comic.directory, () => comic.id);
    }
    var nextLocalId = int.parse(findValidId(ComicType.local));
    final pendingUpserts = <LocalComic>[];
    final progressWatch = Stopwatch()..start();

    for (var i = 0; i < total; i++) {
      if (isCanceled?.call() == true) {
        return (
          pendingUpserts: pendingUpserts,
          discovered: discovered,
          updated: updated,
          missing: missing,
          canceled: true,
        );
      }

      final entity = comicDirs[i];
      final canonical = path_utils.canonicalize(entity.path);
      final scanned = await _scanComicDirectory(entity);
      if (scanned == null) {
        await yieldFrameIfNeeded();
        if (progressWatch.elapsedMilliseconds >= 50 || i + 1 == total) {
          onProgress?.call(i + 1, total);
          progressWatch.reset();
        }
        continue;
      }

      final chapterDirs = <Directory>[];
      final chapterFirstImages = <String, String>{};
      for (final child in scanned.candidateChapters) {
        if (isCanceled?.call() == true) {
          return (
            pendingUpserts: pendingUpserts,
            discovered: discovered,
            updated: updated,
            missing: missing,
            canceled: true,
          );
        }
        final firstImage = await _firstChapterImage(child);
        if (firstImage != null) {
          chapterDirs.add(child);
          chapterFirstImages[child.name] = firstImage;
        }
        await yieldFrameIfNeeded();
      }
      final chapterNames = await readChapterNames(entity);
      sortChapterNamesBy(chapterDirs, (dir) => dir.name, chapterNames);

      final metadata = await _readLocalMetadataFiles(
        scanned.metadataJsonFile,
        scanned.comicInfoXmlFile,
      );
      final cover =
          scanned.preferredCoverName ??
          scanned.firstRootImage ??
          (chapterDirs.isNotEmpty
              ? FilePath.join(
                  chapterDirs.first.name,
                  chapterFirstImages[chapterDirs.first.name]!,
                )
              : null);
      final existing = known[canonical];
      if (existing != null) {
        updated++;
        final refreshedChapters = _chaptersFromDisk(
          existing,
          chapterDirs,
          chapterNames,
        );
        var title = metadata?.title ?? existing.title;
        if (title != existing.title) {
          final duplicateId = knownByTitleOrDir[title];
          if (duplicateId != null && duplicateId != existing.id) {
            title = existing.title;
          } else {
            knownByTitleOrDir.remove(existing.title);
            knownByTitleOrDir[title] = existing.id;
          }
        }
        final refreshed = LocalComic(
          id: existing.id,
          title: title,
          subtitle: metadata?.author ?? existing.subtitle,
          descriptionText: metadata?.description ?? existing.descriptionText,
          tags: metadata?.tags ?? existing.tags,
          directory: existing.directory,
          chapters: refreshedChapters ?? existing.chapters,
          cover: cover ?? existing.cover,
          comicType: existing.comicType,
          downloadedChapters: _downloadedChapterIds(
            refreshedChapters ?? existing.chapters,
            chapterDirs,
          ),
          createdAt: existing.createdAt,
          managedByApp: existing.managedByApp,
        );
        if (!_sameLocalMetadata(existing, refreshed)) {
          pendingUpserts.add(refreshed);
        }
      } else if ((scanned.firstRootImage != null || chapterDirs.isNotEmpty) &&
          cover != null) {
        final chapters = chapterDirs.isEmpty
            ? null
            : ComicChapters({
                for (final chapter in chapterDirs)
                  chapter.name: chapterNames[chapter.name] ?? chapter.name,
              });
        final id = (nextLocalId++).toString();
        final title = metadata?.title ?? entity.name;
        final comic = LocalComic(
          id: id,
          title: title,
          subtitle: metadata?.author ?? '',
          descriptionText: metadata?.description ?? '',
          tags: metadata?.tags ?? const [],
          directory: entity.name,
          chapters: chapters,
          cover: cover,
          comicType: ComicType.local,
          downloadedChapters: chapters?.ids.toList() ?? const [],
          createdAt: validLocalModifiedTime((await entity.stat()).modified),
        );
        knownByTitleOrDir.putIfAbsent(title, () => id);
        knownByTitleOrDir.putIfAbsent(comic.directory, () => id);
        pendingUpserts.add(comic);
        discovered++;
      }

      await yieldFrameIfNeeded();
      if (progressWatch.elapsedMilliseconds >= 50 || i + 1 == total) {
        onProgress?.call(i + 1, total);
        progressWatch.reset();
      }
    }

    for (final entry in known.entries) {
      if (seenCanonicalDirs.contains(entry.key)) continue;
      if (!await Directory(entry.value.baseDir).exists()) {
        missing++;
      }
      await yieldFrameIfNeeded();
    }
    return (
      pendingUpserts: pendingUpserts,
      discovered: discovered,
      updated: updated,
      missing: missing,
      canceled: false,
    );
  }

  Future<_ScannedComicDir?> _scanComicDirectory(Directory directory) async {
    File? metadataJsonFile;
    File? comicInfoXmlFile;
    String? preferredCoverName;
    String? firstRootImage;
    final candidateChapters = <Directory>[];

    await for (final entry in directory.list()) {
      if (entry is File) {
        final name = entry.name;
        final lowerName = name.toLowerCase();
        if (lowerName == '.venera_download.json') {
          return null;
        }
        if (lowerName == 'metadata.json') {
          metadataJsonFile = entry;
        } else if (lowerName == 'comicinfo.xml') {
          comicInfoXmlFile = entry;
        } else if (_imageExtensions.contains(entry.extension.toLowerCase())) {
          if (entry.basenameWithoutExt.toLowerCase() == 'cover') {
            if (preferredCoverName == null ||
                naturalCompare(name, preferredCoverName) < 0) {
              preferredCoverName = name;
            }
          } else if (!lowerName.startsWith('cover.')) {
            if (firstRootImage == null ||
                naturalCompare(name, firstRootImage) < 0) {
              firstRootImage = name;
            }
          }
        }
      } else if (entry is Directory && !await _isSymlink(entry)) {
        candidateChapters.add(entry);
      }
    }

    return _ScannedComicDir(
      metadataJsonFile: metadataJsonFile,
      comicInfoXmlFile: comicInfoXmlFile,
      preferredCoverName: preferredCoverName,
      firstRootImage: firstRootImage,
      candidateChapters: candidateChapters,
    );
  }

  Future<String?> _firstChapterImage(Directory chapterDir) async {
    String? first;
    await for (final entry in chapterDir.list()) {
      if (entry is! File) continue;
      if (!_imageExtensions.contains(entry.extension.toLowerCase())) continue;
      final name = entry.name;
      if (name.toLowerCase().startsWith('cover.')) continue;
      if (first == null || naturalCompare(name, first) < 0) {
        first = name;
      }
    }
    return first;
  }

  Future<_LocalMetadata?> _readLocalMetadataFiles(
    File? jsonFile,
    File? xmlFile,
  ) async {
    if (jsonFile != null) {
      try {
        final decoded = jsonDecode(await jsonFile.readAsString());
        if (decoded is Map) {
          String? text(String key) {
            final value = decoded[key];
            if (value is! String || value.length > 1024 * 1024) return null;
            final trimmed = value.trim();
            return trimmed.isEmpty ? null : trimmed;
          }

          final rawTags = decoded['tags'];
          List<String>? tags;
          if (rawTags is List && rawTags.length <= 256) {
            final values = rawTags.whereType<String>().toList();
            if (values.length == rawTags.length &&
                values.every((value) => value.length <= 1024)) {
              tags = values;
            }
          } else if (rawTags is String && rawTags.length <= 64 * 1024) {
            tags = rawTags
                .split(RegExp(r'[,;|]'))
                .map((value) => value.trim())
                .where((value) => value.isNotEmpty)
                .take(256)
                .toList();
          }
          return _LocalMetadata(
            title: text('title') ?? text('Title'),
            author: text('author') ?? text('Author'),
            description: text('description') ?? text('summary'),
            tags: tags,
          );
        }
      } catch (_) {}
    }

    if (xmlFile != null) {
      try {
        final document = XmlDocument.parse(await xmlFile.readAsString());
        String read(String name) {
          return document.descendants
              .whereType<XmlElement>()
              .where((element) => element.localName == name)
              .map((element) => element.innerText.trim())
              .where((value) => value.isNotEmpty)
              .join(', ');
        }

        String? nullableText(String value) => value.isEmpty ? null : value;
        final genres = read('Genre')
            .split(RegExp(r'[,;]'))
            .map((value) => value.trim())
            .where((value) => value.isNotEmpty)
            .take(256)
            .toList();
        return _LocalMetadata(
          title: nullableText(read('Title')),
          author:
              (nullableText(read('Writer')) ?? nullableText(read('Penciller'))),
          description: nullableText(read('Summary')),
          tags: genres,
        );
      } catch (_) {}
    }
    return null;
  }

  ComicChapters? _chaptersFromDisk(
    LocalComic existing,
    List<Directory> chapterDirs, [
    Map<String, String> chapterNames = const {},
  ]) {
    if (chapterDirs.isEmpty) return existing.chapters;
    final diskNames = chapterDirs.map((directory) => directory.name).toSet();
    final chapters = <String, String>{};
    final existingChapters = existing.chapters?.allChapters ?? const {};
    if (existing.comicType != ComicType.local) {
      // Network downloads may only contain a subset of the source chapters.
      // Keep the source metadata and add any chapter directories introduced
      // by an older export or a manual filesystem change.
      chapters.addAll(existingChapters);
      for (final directory in chapterDirs) {
        if (!chapters.keys.any(
          (id) => getChapterDirectoryName(id) == directory.name,
        )) {
          chapters[directory.name] =
              chapterNames[directory.name] ?? directory.name;
        }
      }
    } else if (chapterNames.isNotEmpty) {
      // Rebuild in the sorted chapterDirs order so chapter labels and
      // downloadedChapters stay aligned after applying a chapter name map.
      // Match exact keys first so a sanitized id (e.g. a/1) cannot shadow a_1.
      final existingByDir = <String, MapEntry<String, String>>{};
      for (final entry in existingChapters.entries) {
        existingByDir.putIfAbsent(entry.key, () => entry);
      }
      for (final entry in existingChapters.entries) {
        existingByDir.putIfAbsent(
          getChapterDirectoryName(entry.key),
          () => entry,
        );
      }
      for (final directory in chapterDirs) {
        final existingEntry = existingByDir[directory.name];
        if (existingEntry != null) {
          final mapped =
              chapterNames[existingEntry.key] ?? chapterNames[directory.name];
          final isRawTitle =
              existingEntry.value == existingEntry.key ||
              existingEntry.value == directory.name;
          chapters[existingEntry.key] = (isRawTitle && mapped != null)
              ? mapped
              : existingEntry.value;
        } else {
          chapters[directory.name] =
              chapterNames[directory.name] ?? directory.name;
        }
      }
    } else {
      for (final entry in existingChapters.entries) {
        final directoryName = getChapterDirectoryName(entry.key);
        if (diskNames.contains(entry.key) ||
            diskNames.contains(directoryName)) {
          chapters[entry.key] = entry.value;
        }
      }
      for (final directory in chapterDirs) {
        if (!chapters.keys.any(
          (id) => getChapterDirectoryName(id) == directory.name,
        )) {
          chapters[directory.name] = directory.name;
        }
      }
    }
    return chapters.isEmpty ? null : ComicChapters(chapters);
  }

  List<String> _downloadedChapterIds(
    ComicChapters? chapters,
    List<Directory> chapterDirs,
  ) {
    if (chapters == null || chapterDirs.isEmpty) return const [];
    final existingIds = chapters.allChapters.keys.toList();
    return chapterDirs
        .map((directory) {
          return existingIds.firstWhere(
            (id) =>
                id == directory.name ||
                getChapterDirectoryName(id) == directory.name,
            orElse: () => directory.name,
          );
        })
        .toSet()
        .toList();
  }

  bool _sameLocalMetadata(LocalComic a, LocalComic b) {
    return a.title == b.title &&
        a.subtitle == b.subtitle &&
        a.descriptionText == b.descriptionText &&
        a.cover == b.cover &&
        _sameList(a.tags, b.tags) &&
        _sameList(a.downloadedChapters, b.downloadedChapters) &&
        jsonEncode(a.chapters?.toJson()) == jsonEncode(b.chapters?.toJson());
  }

  bool _sameList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<List<String>> getImages(String id, ComicType type, Object ep) async {
    if (ep is! String && ep is! int) {
      throw "Invalid ep";
    }
    var comic = find(id, type) ?? (throw "Comic Not Found");
    var directory = await openDirectoryAsync(comic.baseDir);
    if (comic.hasChapters) {
      var cid = ep is int
          ? comic.chapters!.ids.elementAt(ep - 1)
          : (ep as String);
      cid = getChapterDirectoryName(cid);
      directory = await openDirectoryAsync(FilePath.join(directory.path, cid));
    }
    var files = <File>[];
    await for (var entity in directory.list()) {
      if (entity is File) {
        // Do not exclude comic.cover, since it may be the first page of the chapter.
        // A file with name starting with 'cover.' is not a comic page.
        if (entity.name.toLowerCase().startsWith('cover.')) {
          continue;
        }
        //Hidden file in some file system
        if (entity.name.startsWith('.')) {
          continue;
        }
        // Ignore metadata and unrelated files; passing them to the image
        // decoder can crash when a local comic folder contains extra files.
        const imageExtensions = {
          'jpg',
          'jpeg',
          'png',
          'webp',
          'gif',
          'jpe',
          'avif',
          'bmp',
        };
        if (!imageExtensions.contains(entity.extension.toLowerCase())) {
          continue;
        }
        files.add(entity);
      }
    }
    files.sort((a, b) => naturalCompare(a.name, b.name));
    return files.map((e) => "file://${e.path}").toList();
  }

  bool isDownloaded(
    String id,
    ComicType type, [
    int? ep,
    ComicChapters? chapters,
  ]) {
    var comic = find(id, type);
    if (comic == null) return false;
    if (comic.chapters == null || ep == null) return true;
    if (chapters != null) {
      if (comic.chapters?.length != chapters.length) {
        // update
        add(
          LocalComic(
            id: comic.id,
            title: comic.title,
            subtitle: comic.subtitle,
            descriptionText: comic.descriptionText,
            tags: comic.tags,
            directory: comic.directory,
            chapters: chapters,
            cover: comic.cover,
            comicType: comic.comicType,
            downloadedChapters: comic.downloadedChapters,
            createdAt: comic.createdAt,
            managedByApp: comic.managedByApp,
          ),
        );
      }
    }
    return comic.downloadedChapters.contains(
      (chapters ?? comic.chapters)!.ids.elementAtOrNull(ep - 1),
    );
  }

  List<DownloadTask> downloadingTasks = [];

  bool isDownloadQueuePaused = false;

  int get maxConcurrentDownloads {
    final value = appdata.settings['maxConcurrentDownloads'];
    if (value is! num || !value.isFinite) return 5;
    return value.toInt().clamp(1, 6);
  }

  bool isDownloading(String id, ComicType type) {
    return findDownloadingTask(id, type) != null;
  }

  DownloadTask? findDownloadingTask(String id, ComicType type) {
    for (final task in downloadingTasks) {
      if (task.id == id && task.comicType == type) return task;
    }
    return null;
  }

  void scheduleDownloads() {
    if (downloadingTasks.isEmpty) {
      notifyListeners();
      return;
    }
    if (_changingPath) {
      notifyListeners();
      return;
    }
    final entries = [
      for (final task in downloadingTasks)
        DownloadQueueEntry(
          sourceKey: task.sourceKey,
          isRunning: task.isRunning,
          isBlocked: task.isBlocked,
        ),
    ];
    final toStart = selectDownloadsToStart(
      entries,
      maxConcurrent: maxConcurrentDownloads,
      globalPaused: isDownloadQueuePaused,
    );
    for (final index in toStart) {
      downloadingTasks[index].resume();
    }
    notifyListeners();
  }

  void _persistDownloadQueuePaused() {
    appdata.implicitData['downloadQueuePaused'] = isDownloadQueuePaused;
    appdata.writeImplicitData();
  }

  void pauseAllDownloads() {
    isDownloadQueuePaused = true;
    _persistDownloadQueuePaused();
    for (final task in downloadingTasks) {
      if (task.isRunning) {
        task.pause();
      }
    }
    saveCurrentDownloadingTasks();
    notifyListeners();
  }

  /// Ensures comic sources (and persisted download tasks restored after them)
  /// have finished initializing before inspecting [downloadingTasks].
  Future<bool> ensureDownloadQueueReady() async {
    final sources = ComicSourceManager();
    if (!sources.isReady) {
      try {
        await ensureComicSourcesInitialized();
      } catch (e, s) {
        Log.error('Download', 'Failed to initialize comic sources: $e', s);
        return false;
      }
    }
    return sources.isReady;
  }

  Future<void> retryAllErroredDownloads() async {
    if (_changingPath) return;
    isDownloadQueuePaused = false;
    _persistDownloadQueuePaused();
    final cleanups = <Future<void>>[];
    for (final task in downloadingTasks.toList()) {
      if (task.isError) {
        cleanups.add(task.retryAllFailures(startImmediately: false));
      }
    }
    if (cleanups.isNotEmpty) {
      await Future.wait(cleanups);
    }
    if (_changingPath) return;
    await saveCurrentDownloadingTasks();
    scheduleDownloads();
  }

  void resumeAllDownloads() {
    if (_changingPath) return;
    isDownloadQueuePaused = false;
    _persistDownloadQueuePaused();
    var hasRunnableNonError = false;
    for (final task in downloadingTasks) {
      task.clearManualPause();
      if (!task.isError) {
        hasRunnableNonError = true;
      }
    }
    if (!hasRunnableNonError && downloadingTasks.any((t) => t.isError)) {
      unawaited(retryAllErroredDownloads());
      return;
    }
    saveCurrentDownloadingTasks();
    scheduleDownloads();
  }

  void pauseTaskManually(DownloadTask task) {
    if (!downloadingTasks.contains(task)) return;
    task.pauseManually();
    saveCurrentDownloadingTasks();
    scheduleDownloads();
  }

  /// Starts a single task regardless of [maxConcurrentDownloads] and global
  /// pause. Any other running task from the same source yields (paused, not
  /// removed from the queue).
  void startTaskManually(DownloadTask task) {
    if (_changingPath || !downloadingTasks.contains(task)) return;
    task.clearManualPause();
    for (final other in downloadingTasks) {
      if (!identical(other, task) &&
          other.sourceKey == task.sourceKey &&
          other.isRunning) {
        other.pause();
      }
    }
    task.resume();
    saveCurrentDownloadingTasks();
    notifyListeners();
  }

  Future<Directory> findValidDirectory(
    String id,
    ComicType type,
    String name,
  ) async {
    var comic = find(id, type);
    if (comic != null) {
      return Directory(FilePath.join(path, comic.directory));
    }
    const comicDirectoryMaxLength = 80;
    if (name.length > comicDirectoryMaxLength) {
      name = name.substring(0, comicDirectoryMaxLength);
    }
    var dir = findValidDirectoryName(path, name);
    return Directory(FilePath.join(path, dir));
  }

  Future<void> completeTask(DownloadTask task) async {
    // Keep failed finalization in the queue so Continue can retry it safely.
    final localComic = task.toLocalComic();
    await add(localComic);
    final stored = find(localComic.id, localComic.comicType) ?? localComic;
    if (stored.chapters != null && stored.downloadedChapters.isNotEmpty) {
      await _writeChapterNamesSerialized(
        stored.id,
        stored.comicType,
        stored.baseDir,
      );
    }
    final position = downloadingTasks.indexOf(task);
    downloadingTasks.remove(task);
    try {
      await saveCurrentDownloadingTasks();
    } catch (_) {
      if (position >= 0 && !downloadingTasks.contains(task)) {
        downloadingTasks.insert(
          position.clamp(0, downloadingTasks.length),
          task,
        );
      }
      notifyListeners();
      rethrow;
    }
    task.completeBackgroundTask();
    notifyListeners();
    scheduleDownloads();
  }

  void removeTask(DownloadTask task) {
    downloadingTasks.remove(task);
    notifyListeners();
    saveCurrentDownloadingTasks();
    scheduleDownloads();
  }

  void moveToFirst(DownloadTask task) {
    if (downloadingTasks.isEmpty || downloadingTasks.first == task) return;
    final index = downloadingTasks.indexOf(task);
    if (index < 0) return;
    if (!isDownloadQueuePaused && !task.isBlocked && !_changingPath) {
      final otherSameSourceRunning = downloadingTasks
          .where(
            (other) =>
                !identical(other, task) &&
                other.sourceKey == task.sourceKey &&
                other.isRunning,
          )
          .toList();
      for (final other in otherSameSourceRunning) {
        other.pause();
      }
    }
    downloadingTasks.removeAt(index);
    downloadingTasks.insert(0, task);
    notifyListeners();
    saveCurrentDownloadingTasks();
    scheduleDownloads();
  }

  void retryTask(DownloadTask task) {
    if (!downloadingTasks.contains(task)) return;
    if (!task.isError && task.failures.isEmpty) return;
    task.retryAllFailures();
  }

  Future<void> _taskSaveTail = Future<void>.value();
  Timer? _scheduledTaskSave;

  void scheduleCurrentDownloadingTasksSave() {
    _scheduledTaskSave ??= Timer(const Duration(seconds: 1), () {
      _scheduledTaskSave = null;
      unawaited(saveCurrentDownloadingTasks());
    });
  }

  Future<void> saveCurrentDownloadingTasks() {
    _scheduledTaskSave?.cancel();
    _scheduledTaskSave = null;
    // Progress and queue changes can save concurrently. Atomic replacement
    // still needs a single writer for the same target file.
    final write = _taskSaveTail.then((_) async {
      final tasks = downloadingTasks.map((e) => e.toJson()).toList();
      await atomicWriteString(
        File(FilePath.join(App.dataPath, 'downloading_tasks.json')),
        jsonEncode(tasks),
      );
    });
    _taskSaveTail = write.catchError((Object error, StackTrace stack) {
      Log.error('Download', 'Failed to save download queue: $error', stack);
    });
    return write;
  }

  void restoreDownloadingTasks() {
    isDownloadQueuePaused = appdata.implicitData['downloadQueuePaused'] == true;
    var file = File(FilePath.join(App.dataPath, 'downloading_tasks.json'));
    if (file.existsSync()) {
      try {
        var tasks = jsonDecode(file.readAsStringSync());
        if (tasks is! Iterable) {
          throw const FormatException('Invalid task list');
        }
        for (var e in tasks) {
          if (e is! Map<String, dynamic>) continue;
          try {
            var task = DownloadTask.fromJson(e);
            if (task != null) {
              downloadingTasks.add(task);
              task.trackBackgroundTask(queued: true);
            }
          } catch (taskError, taskStack) {
            Log.error(
              "LocalManager",
              "Failed to restore one download task: $taskError",
              taskStack,
            );
          }
        }
      } catch (e) {
        Log.error("LocalManager", "Failed to restore downloading tasks: $e");
      }
    }
    if (appdata.settings['autoResumeDownloadsOnStartup'] == true &&
        downloadingTasks.isNotEmpty) {
      // Respect explicit global Pause All (isDownloadQueuePaused) and per-task
      // manualPaused/isError states inside scheduleDownloads().
      scheduleDownloads();
    }
  }

  void addTask(DownloadTask task) => addTasks([task]);

  int queueComics(Iterable<Comic> comics) {
    return addTasks(
      comics.expand((comic) {
        final source = ComicSource.find(comic.sourceKey);
        if (source?.loadComicPages == null ||
            isDownloaded(comic.id, ComicType.fromKey(comic.sourceKey))) {
          return const <DownloadTask>[];
        }
        return [
          ImagesDownloadTask(
            source: source!,
            comicId: comic.id,
            comicTitle: comic.title,
          ),
        ];
      }),
    );
  }

  int addTasks(Iterable<DownloadTask> tasks) {
    if (_changingPath) {
      Log.warning(
        "LocalManager",
        "Ignored adding download tasks while storage path change is in progress.",
      );
      return 0;
    }
    final additions = tasks.toSet()..removeAll(downloadingTasks);
    if (additions.isEmpty) return 0;
    downloadingTasks.addAll(additions);
    for (final task in additions) {
      task.trackBackgroundTask(queued: true);
    }
    isDownloadQueuePaused = false;
    _persistDownloadQueuePaused();
    notifyListeners();
    saveCurrentDownloadingTasks();
    scheduleDownloads();
    return additions.length;
  }

  void deleteComic(LocalComic c, [bool removeFileOnDisk = true]) {
    if (removeFileOnDisk && c.managedByApp && _isManagedPath(c.baseDir)) {
      _deleteDirectories([Directory(c.baseDir)]);
    }
    // Deleting a local comic means that it's no longer available, thus both favorite and history should be deleted.
    if (c.comicType == ComicType.local) {
      if (HistoryManager().find(c.id, c.comicType) != null) {
        HistoryManager().remove(c.id, c.comicType);
      }
      var folders = LocalFavoritesManager().find(c.id, c.comicType);
      for (var f in folders) {
        LocalFavoritesManager().deleteComicWithId(f, c.id, c.comicType);
      }
    }
    remove(c.id, c.comicType);
    notifyListeners();
  }

  void deleteComicChapters(LocalComic c, List<String> chapters) {
    if (chapters.isEmpty) {
      return;
    }
    var newDownloadedChapters = c.downloadedChapters
        .where((e) => !chapters.contains(e))
        .toList();
    if (newDownloadedChapters.isNotEmpty) {
      _db.execute(
        'UPDATE comics SET downloadedChapters = ? WHERE id = ? AND comic_type = ?;',
        [jsonEncode(newDownloadedChapters), c.id, c.comicType.value],
      );
    } else {
      _db.execute('DELETE FROM comics WHERE id = ? AND comic_type = ?;', [
        c.id,
        c.comicType.value,
      ]);
    }
    var shouldRemovedDirs = <Directory>[];
    for (var chapter in chapters) {
      var dir = Directory(
        FilePath.join(c.baseDir, getChapterDirectoryName(chapter)),
      );
      if (dir.existsSync()) {
        shouldRemovedDirs.add(dir);
      }
    }
    if (c.managedByApp &&
        shouldRemovedDirs.isNotEmpty &&
        shouldRemovedDirs.every((dir) => _isManagedPath(dir.path))) {
      _deleteDirectories(shouldRemovedDirs);
    }
    if (c.managedByApp && c.chapters != null) {
      unawaited(_writeChapterNamesSerialized(c.id, c.comicType, c.baseDir));
    }
    notifyListeners();
  }

  void batchDeleteComics(
    List<LocalComic> comics, [
    bool removeFileOnDisk = true,
    bool removeFavoriteAndHistory = true,
  ]) {
    if (comics.isEmpty) {
      return;
    }

    var shouldRemovedDirs = <Directory>[];
    _db.execute('BEGIN TRANSACTION;');
    try {
      for (var c in comics) {
        if (removeFileOnDisk) {
          var dir = Directory(c.baseDir);
          if (dir.existsSync() && c.managedByApp && _isManagedPath(dir.path)) {
            shouldRemovedDirs.add(dir);
          }
        }
        _db.execute('DELETE FROM comics WHERE id = ? AND comic_type = ?;', [
          c.id,
          c.comicType.value,
        ]);
      }
    } catch (e, s) {
      Log.error("LocalManager", "Failed to batch delete comics: $e", s);
      _db.execute('ROLLBACK;');
      return;
    }
    _db.execute('COMMIT;');

    var comicIDs = comics.map((e) => ComicID(e.comicType, e.id)).toList();

    if (removeFavoriteAndHistory) {
      LocalFavoritesManager().batchDeleteComicsInAllFolders(comicIDs);
      HistoryManager().batchDeleteHistories(comicIDs);
    }

    notifyListeners();

    if (removeFileOnDisk) {
      _deleteDirectories(shouldRemovedDirs);
    }
  }

  static int _deleteBatchId = 0;

  /// Keep each deletion batch independent: another batch must never replace or
  /// deduplicate work that has already removed its corresponding DB records.
  static void _deleteDirectories(List<Directory> directories) {
    if (directories.isEmpty) return;
    final paths = directories.map((dir) => dir.path).toList();
    final storagePath = LocalManager().path;
    final root = storagePath.startsWith('android://')
        ? storagePath
        : path_utils.canonicalize(storagePath);
    unawaited(
      BackgroundTasks.instance
          .run<void>('local-delete:${++_deleteBatchId}', 'Delete local files', (
            task,
          ) async {
            task.update(completed: 0, total: paths.length);
            final progress = ReceivePort();
            final subscription = progress.listen((completed) {
              task.update(completed: completed as int);
            });
            late List<String> errors;
            try {
              errors = await _deleteDirectoriesInIsolate(
                paths,
                root,
                progress.sendPort,
              );
            } finally {
              await subscription.cancel();
              progress.close();
            }
            for (final error in errors) {
              task.addError(error);
              Log.error('LocalManager', error);
            }
            task.update(completed: paths.length);
          })
          .catchError((Object error, StackTrace stack) {
            // BackgroundTasks.run has already retained the failure for inspection.
            Log.error(
              'LocalManager',
              'Failed to run local directory cleanup: $error',
              stack,
            );
          }),
    );
  }

  // Only send paths, the captured storage root, and a SendPort to the worker.
  // In particular, do not capture the UI task/notifier in an isolate closure.
  static Future<List<String>> _deleteDirectoriesInIsolate(
    List<String> paths,
    String root,
    SendPort progress,
  ) => Isolate.run(() async {
    var errors = <String>[];
    final saf = root.startsWith('android://');
    final needsSaf =
        saf || paths.any((path) => path.startsWith('android://'));
    if (needsSaf) {
      await SAFTaskWorker().init();
    }
    try {
      await overrideIO(() async {
        var completed = 0;
        for (var path in paths) {
          var dir = Directory(path);
          try {
            final target = path_utils.canonicalize(path);
            var current = target;
            var safe = saf
                ? _isSafChild(root, path)
                : target != root && path_utils.isWithin(root, target);
            while (safe && !saf) {
              if (FileSystemEntity.typeSync(current, followLinks: false) ==
                  FileSystemEntityType.link) {
                safe = false;
                break;
              }
              if (current == root) break;
              final parent = path_utils.dirname(current);
              if (parent == current ||
                  (parent != root && !path_utils.isWithin(root, parent))) {
                safe = false;
                break;
              }
              current = parent;
            }
            if (!safe) {
              throw const FileSystemException(
                'Refusing to delete a path outside local storage',
              );
            }
            for (var attempt = 0; attempt < 3; attempt++) {
              if (!await dir.exists()) {
                break;
              }
              if (FileSystemEntity.typeSync(dir.path, followLinks: false) ==
                  FileSystemEntityType.link) {
                throw const FileSystemException(
                  'Refusing to delete a symbolic link',
                );
              }
              try {
                await dir.delete(recursive: true);
              } catch (e) {
                if (attempt == 2) rethrow;
              }
              if (!await dir.exists()) {
                break;
              }
              await Future.delayed(
                Duration(milliseconds: 100 * (attempt + 1)),
              );
            }
            if (await dir.exists()) {
              throw FileSystemException(
                'Directory still exists after delete retries',
                dir.path,
              );
            }
          } catch (e, s) {
            errors.add(
              "Failed to delete local directory ${dir.path}: "
              "$e\n${s.toString()}",
            );
          } finally {
            progress.send(++completed);
          }
        }
      });
    } finally {
      if (needsSaf) {
        SAFTaskWorker().dispose();
      }
    }
    return errors;
  });

  static bool _isSafChild(String root, String target) {
    if (!target.startsWith('$root/')) return false;
    return target
        .substring(root.length + 1)
        .split('/')
        .every((part) => part.isNotEmpty && part != '.' && part != '..');
  }

  bool _isManagedPath(String candidate) {
    if (path.startsWith('android://')) return _isSafChild(path, candidate);
    final root = path_utils.canonicalize(path);
    final target = path_utils.canonicalize(candidate);
    if (target == root || !path_utils.isWithin(root, target)) return false;

    // A canonical string alone does not protect against an existing symlink
    // in a path component. Reject links before any caller writes or deletes.
    var current = target;
    while (true) {
      if (FileSystemEntity.typeSync(current, followLinks: false) ==
          FileSystemEntityType.link) {
        return false;
      }
      if (current == root) break;
      final parent = path_utils.dirname(current);
      if (parent == current ||
          (parent != root && !path_utils.isWithin(root, parent))) {
        return false;
      }
      current = parent;
    }
    return true;
  }

  bool isManagedPath(String candidate) => _isManagedPath(candidate);

  static const chapterMapFileName = 'venera_chapters.json';

  static const _maxChapterMapBytes = 2 * 1024 * 1024;

  final Map<String, Future<void>> _chapterMapWriteTails = {};

  static String _chapterMapKey(String baseDir) => baseDir.startsWith('android://')
      ? baseDir
      : path_utils.canonicalize(baseDir);

  Future<T> _runChapterMapTask<T>(
    String baseDir,
    Future<T> Function() action,
  ) {
    final key = _chapterMapKey(baseDir);
    final previous = _chapterMapWriteTails[key] ?? Future<void>.value();
    final next = previous
        .catchError((Object _) {})
        .then((_) => action());
    _chapterMapWriteTails[key] = next;
    return next.whenComplete(() {
      if (identical(_chapterMapWriteTails[key], next)) {
        _chapterMapWriteTails.remove(key);
      }
    });
  }

  Future<void> _writeChapterNamesSerialized(
    String id,
    ComicType comicType,
    String baseDir,
  ) {
    return _runChapterMapTask(baseDir, () async {
      final current = find(id, comicType);
      if (current == null ||
          current.chapters == null ||
          current.downloadedChapters.isEmpty) {
        await deleteChapterNames(baseDir);
        return;
      }
      await writeChapterNames(current);
    });
  }

  static Future<void> deleteChapterNames(String baseDir) async {
    try {
      final dir = await openDirectoryAsync(baseDir);
      if (!await dir.exists()) return;
      final file = await openFileAsyncOrNull(
        FilePath.join(baseDir, chapterMapFileName),
      );
      await file?.deleteIgnoreError();
    } on FileSystemException {
      // Directory may have been removed concurrently.
    } catch (e, s) {
      Log.warning('LocalManager', 'Failed to delete $chapterMapFileName: $e\n$s');
    }
  }

  static Map<String, String> buildChapterNameMap(LocalComic comic) {
    final chapters = comic.chapters;
    if (chapters == null || comic.downloadedChapters.isEmpty) {
      return const {};
    }
    final downloadedSet = comic.downloadedChapters.toSet();
    final map = <String, String>{};
    for (final entry in chapters.allChapters.entries) {
      if (!downloadedSet.contains(entry.key)) continue;
      final title = entry.value.trim();
      if (title.isEmpty) continue;
      final dirName = getChapterDirectoryName(entry.key);
      if (dirName.isEmpty || dirName == '.' || dirName == '..') continue;
      if (map.containsKey(dirName)) {
        if (map[dirName] != title) {
          Log.warning(
            'LocalManager',
            'Chapter directory collision for "$dirName": keeping "${map[dirName]}", skipping "$title" (${entry.key}).',
          );
        }
        continue;
      }
      map[dirName] = title;
    }
    return map;
  }

  static Future<ChapterIndexWriteStatus> _writeChapterNamesChecked(
    LocalComic comic, {
    required bool overwrite,
    Future<Directory> Function(String path)? openDirectory,
    Future<File?> Function(String path)? openFile,
  }) async {
    final chapterNames = buildChapterNameMap(comic);
    if (chapterNames.isEmpty) {
      return ChapterIndexWriteStatus.skippedNoChapters;
    }
    Directory? dir;
    try {
      dir = await (openDirectory ?? openDirectoryAsync)(comic.baseDir);
      if (!await dir.exists()) {
        return ChapterIndexWriteStatus.skippedMissingDir;
      }
      final targetPath = FilePath.join(comic.baseDir, chapterMapFileName);
      final isSaf = comic.baseDir.startsWith('android://');
      File? safFile;
      if (isSaf) {
        safFile = await (openFile ?? openFileAsyncOrNull)(targetPath);
        if (safFile == null) {
          return ChapterIndexWriteStatus.failed;
        }
        if (!overwrite && await safFile.exists()) {
          return ChapterIndexWriteStatus.skippedExisting;
        }
      } else if (!overwrite && await File(targetPath).exists()) {
        return ChapterIndexWriteStatus.skippedExisting;
      }
      final content = jsonEncode({'chapters': chapterNames});
      if (safFile != null) {
        await safFile.writeAsBytes(utf8.encode(content));
      } else {
        await atomicWriteString(File(targetPath), content);
      }
      return ChapterIndexWriteStatus.written;
    } catch (e, s) {
      if (e is FileSystemException && dir != null) {
        try {
          if (!await dir.exists()) {
            return ChapterIndexWriteStatus.skippedMissingDir;
          }
        } catch (existsError) {
          Log.warning(
            'LocalManager',
            'Failed to recheck directory existence for ${comic.baseDir}: $existsError',
          );
        }
      }
      Log.error('LocalManager', 'Failed to write $chapterMapFileName: $e', s);
      return ChapterIndexWriteStatus.failed;
    }
  }

  static Future<void> writeChapterNames(LocalComic comic) async {
    final chapterNames = buildChapterNameMap(comic);
    if (chapterNames.isEmpty) {
      await deleteChapterNames(comic.baseDir);
      return;
    }
    await _writeChapterNamesChecked(comic, overwrite: true);
  }

  static List<LocalComic> deduplicateComics(Iterable<LocalComic> source) {
    final seen = <(String, int)>{};
    final result = <LocalComic>[];
    for (final comic in source) {
      if (seen.add((comic.id, comic.comicType.value))) {
        result.add(comic);
      }
    }
    return result;
  }

  Future<ChapterIndexRebuildResult> rebuildChapterIndexes({
    List<LocalComic>? comics,
    bool overwrite = false,
    bool Function()? isCanceled,
    void Function(int processed, int total)? onProgress,
    @visibleForTesting Future<Directory> Function(String path)? openDirectory,
    @visibleForTesting Future<File?> Function(String path)? openFile,
  }) async {
    if (isCanceled?.call() == true) {
      return const ChapterIndexRebuildResult(canceled: true);
    }
    final targets = deduplicateComics(
      comics ?? getComics(LocalSortType.timeDesc),
    );
    final total = targets.length;
    onProgress?.call(0, total);

    var written = 0;
    var skippedExisting = 0;
    var skippedNoChapters = 0;
    var skippedMissingDir = 0;
    var skippedRemoved = 0;
    var failed = 0;
    final frameWatch = Stopwatch()..start();
    final progressWatch = Stopwatch()..start();

    Future<void> yieldFrameIfNeeded() async {
      if (frameWatch.elapsedMilliseconds >= 8) {
        await Future<void>.delayed(Duration.zero);
        frameWatch.reset();
      }
    }

    for (var i = 0; i < total; i++) {
      if (isCanceled?.call() == true) {
        return ChapterIndexRebuildResult(
          written: written,
          skippedExisting: skippedExisting,
          skippedNoChapters: skippedNoChapters,
          skippedMissingDir: skippedMissingDir,
          skippedRemoved: skippedRemoved,
          failed: failed,
          canceled: true,
        );
      }

      final snapshot = targets[i];
      final status = await _runChapterMapTask(snapshot.baseDir, () async {
        final current = find(snapshot.id, snapshot.comicType);
        if (current == null) {
          return ChapterIndexWriteStatus.skippedRemoved;
        }
        if (_chapterMapKey(current.baseDir) !=
            _chapterMapKey(snapshot.baseDir)) {
          return _runChapterMapTask(current.baseDir, () async {
            final latest = find(snapshot.id, snapshot.comicType);
            if (latest == null) {
              return ChapterIndexWriteStatus.skippedRemoved;
            }
            return _writeChapterNamesChecked(
              latest,
              overwrite: overwrite,
              openDirectory: openDirectory,
              openFile: openFile,
            );
          });
        }
        return _writeChapterNamesChecked(
          current,
          overwrite: overwrite,
          openDirectory: openDirectory,
          openFile: openFile,
        );
      });

      switch (status) {
        case ChapterIndexWriteStatus.written:
          written++;
        case ChapterIndexWriteStatus.skippedExisting:
          skippedExisting++;
        case ChapterIndexWriteStatus.skippedNoChapters:
          skippedNoChapters++;
        case ChapterIndexWriteStatus.skippedMissingDir:
          skippedMissingDir++;
        case ChapterIndexWriteStatus.skippedRemoved:
          skippedRemoved++;
        case ChapterIndexWriteStatus.failed:
          failed++;
      }

      await yieldFrameIfNeeded();
      if (progressWatch.elapsedMilliseconds >= 50 || i + 1 == total) {
        onProgress?.call(i + 1, total);
        progressWatch.reset();
      }
    }

    return ChapterIndexRebuildResult(
      written: written,
      skippedExisting: skippedExisting,
      skippedNoChapters: skippedNoChapters,
      skippedMissingDir: skippedMissingDir,
      skippedRemoved: skippedRemoved,
      failed: failed,
    );
  }

  static Future<Map<String, String>> readChapterNames(
    Directory comicDir,
  ) async {
    try {
      final file = await openFileAsyncOrNull(
        FilePath.join(comicDir.path, chapterMapFileName),
      );
      if (file == null || !await file.exists()) {
        return const {};
      }
      if (await file.length() > _maxChapterMapBytes) {
        Log.warning(
          'LocalManager',
          'Skipping oversized $chapterMapFileName in ${comicDir.path}',
        );
        return const {};
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return const {};
      final raw = decoded['chapters'];
      if (raw is! Map) return const {};
      final result = <String, String>{};
      for (final entry in raw.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is! String || value is! String) continue;
        final trimmedKey = key.trim();
        final trimmedValue = value.trim();
        if (trimmedKey.isEmpty || trimmedValue.isEmpty) continue;
        result[trimmedKey] = trimmedValue;
      }
      return result;
    } catch (e) {
      Log.warning('LocalManager', 'Failed to read $chapterMapFileName: $e');
      return const {};
    }
  }

  static void sortChapterNamesBy<T>(
    List<T> items,
    String Function(T item) nameOf,
    Map<String, String> chapterNames,
  ) {
    final chapterOrder = <String, int>{};
    var i = 0;
    for (final key in chapterNames.keys) {
      chapterOrder[key] = i++;
    }
    items.sort((aItem, bItem) {
      final left = nameOf(aItem);
      final right = nameOf(bItem);
      if (chapterNames.isNotEmpty) {
        final leftIndex = chapterOrder[left];
        final rightIndex = chapterOrder[right];
        if (leftIndex != null && rightIndex != null) {
          return leftIndex.compareTo(rightIndex);
        }
        if (leftIndex != null) return -1;
        if (rightIndex != null) return 1;
      }
      final result = compareChapterTitles(left, right);
      return result == 0 ? naturalCompare(left, right) : result;
    });
  }

  static String getChapterDirectoryName(String name) {
    var builder = StringBuffer();
    for (var i = 0; i < name.length; i++) {
      var char = name[i];
      if (char == '/' ||
          char == '\\' ||
          char == ':' ||
          char == '*' ||
          char == '?' ||
          char == '"' ||
          char == '<' ||
          char == '>' ||
          char == '|') {
        builder.write('_');
      } else {
        builder.write(char);
      }
    }
    return builder.toString();
  }
}

class _ScannedComicDir {
  final File? metadataJsonFile;
  final File? comicInfoXmlFile;
  final String? preferredCoverName;
  final String? firstRootImage;
  final List<Directory> candidateChapters;

  const _ScannedComicDir({
    required this.metadataJsonFile,
    required this.comicInfoXmlFile,
    required this.preferredCoverName,
    required this.firstRootImage,
    required this.candidateChapters,
  });
}

class LocalRefreshResult {
  final int discovered;
  final int updated;
  final int missing;
  final bool canceled;

  const LocalRefreshResult(
    this.discovered,
    this.updated,
    this.missing,
    this.canceled,
  );
}

enum ChapterIndexWriteStatus {
  written,
  skippedExisting,
  skippedNoChapters,
  skippedMissingDir,
  skippedRemoved,
  failed,
}

class ChapterIndexRebuildResult {
  final int written;
  final int skippedExisting;
  final int skippedNoChapters;
  final int skippedMissingDir;
  final int skippedRemoved;
  final int failed;
  final bool canceled;

  const ChapterIndexRebuildResult({
    this.written = 0,
    this.skippedExisting = 0,
    this.skippedNoChapters = 0,
    this.skippedMissingDir = 0,
    this.skippedRemoved = 0,
    this.failed = 0,
    this.canceled = false,
  });

  int get totalProcessed =>
      written +
      skippedExisting +
      skippedNoChapters +
      skippedMissingDir +
      skippedRemoved +
      failed;
}

enum LocalSortType {
  name("name"),
  timeAsc("time_asc"),
  timeDesc("time_desc");

  final String value;

  const LocalSortType(this.value);

  static LocalSortType fromString(String value) {
    for (var type in values) {
      if (type.value == value) {
        return type;
      }
    }
    return timeDesc;
  }
}

DateTime validLocalModifiedTime(DateTime modified) =>
    modified.millisecondsSinceEpoch > 0 ? modified : DateTime.now();
