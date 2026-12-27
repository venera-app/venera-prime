import 'dart:async';
import 'dart:convert';
import 'package:path/path.dart' as paths;

import 'package:flutter_saf/flutter_saf.dart' show AndroidDirectory;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart' show ChangeNotifier;
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/background_tasks.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/download_debug_stats.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/network/app_dio.dart';
import 'package:venera/network/images.dart';
import 'package:venera/utils/error_message.dart';
import 'package:venera/utils/ext.dart';
import 'package:venera/utils/file_type.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/archive_security.dart';

import 'file_downloader.dart';
import 'download_page.dart';

enum DownloadFailureKind { comicInfo, cover, imageList, page, finalize }

/// Persisted download failure item without image URLs.
class DownloadFailure {
  const DownloadFailure({
    required this.kind,
    this.chapterId,
    this.chapterTitle,
    this.pageIndex,
    required this.message,
  });

  final DownloadFailureKind kind;
  final String? chapterId;
  final String? chapterTitle;
  final int? pageIndex;
  final String message;

  static String sanitizeMessage(Object error) {
    final cleaned = error.toString().replaceAll(
      RegExp(r'https?://\S+', caseSensitive: false),
      '<url>',
    );
    return cleaned.length > 500 ? '${cleaned.substring(0, 500)}...' : cleaned;
  }

  String get displayTarget {
    final chapter = (chapterTitle != null && chapterTitle!.isNotEmpty)
        ? chapterTitle!
        : (chapterId != null && chapterId!.isNotEmpty ? chapterId! : '');
    if (pageIndex != null) {
      return chapter.isEmpty
          ? 'P${pageIndex! + 1}'
          : '$chapter · P${pageIndex! + 1}';
    }
    return chapter.isEmpty ? kind.name : chapter;
  }

  bool matches(DownloadFailure other) =>
      kind == other.kind &&
      chapterId == other.chapterId &&
      pageIndex == other.pageIndex;

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    if (chapterId != null) 'chapterId': chapterId,
    if (chapterTitle != null) 'chapterTitle': chapterTitle,
    if (pageIndex != null) 'pageIndex': pageIndex,
    'message': sanitizeMessage(message),
  };

  static DownloadFailure? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final kindName = raw['kind'] as String?;
    final kind = DownloadFailureKind.values
        .where((value) => value.name == kindName)
        .firstOrNull;
    if (kind == null) return null;
    final page = raw['pageIndex'];
    return DownloadFailure(
      kind: kind,
      chapterId: raw['chapterId'] as String?,
      chapterTitle: raw['chapterTitle'] as String?,
      pageIndex: page is num ? page.toInt() : null,
      message: sanitizeMessage(raw['message'] ?? ''),
    );
  }
}

abstract class DownloadTask with ChangeNotifier {
  Future<void>? _activeRun;
  bool _resumeRequested = false;
  bool _manualPaused = false;

  /// Includes final library/queue persistence, even after the row disappears.
  Future<void> get settled => _activeRun ?? Future<void>.value();

  void _runSerialized(
    Future<void> Function() action,
    void Function(String) onError,
  ) {
    if (_activeRun != null) {
      if (isPaused) _resumeRequested = true;
      return;
    }
    _resumeRequested = false;
    _activeRun = Future<void>.sync(action)
        .catchError((Object error, StackTrace stack) {
          onError('Error: $error');
          Log.error('Download', error, stack);
        })
        .whenComplete(() {
          _activeRun = null;
          if (_resumeRequested) resume();
        });
  }

  BackgroundTask? _backgroundTask;

  String get backgroundTaskKey => 'download:${comicType.value}:$id';

  int get completedUnits => 0;
  int? get totalUnits => null;

  /// Queue restoration and direct resume calls share the same task record.
  void trackBackgroundTask({bool queued = false}) {
    if (_backgroundTask?.isRunning != true) {
      _backgroundTask = BackgroundTasks.instance.start(
        backgroundTaskKey,
        'Download: $title',
        cancellable: true,
      )..onCancel = cancel;
    }
    _updateBackgroundTask(queued: queued);
  }

  void _updateBackgroundTask({bool queued = false}) {
    final task = _backgroundTask;
    if (task == null || !task.isRunning) return;
    task.update(
      completed: completedUnits,
      total: totalUnits,
      message: task.cancelRequested
          ? 'Cancelling...'
          : queued
          ? 'Queued'
          : message,
    );
    if (isError && !task.cancelRequested) {
      task.onCancel = null;
      task.fail(message);
    }
  }

  void completeBackgroundTask() {
    _updateBackgroundTask();
    _backgroundTask?.onCancel = null;
    _backgroundTask?.finish(message: 'Download completed');
  }

  void failBackgroundTask(Object error) {
    _backgroundTask?.onCancel = null;
    _backgroundTask?.fail(error);
  }

  void _requestBackgroundCancellation() {
    _resumeRequested = false;
    final task = _backgroundTask;
    if (task == null || !task.isRunning) return;
    task.cancelRequested = true;
    task.update(message: 'Cancelling...');
  }

  void _finishBackgroundCancellation() {
    _backgroundTask?.onCancel = null;
    _backgroundTask?.finish(message: 'Cancelled');
  }

  @override
  void notifyListeners() {
    _updateBackgroundTask();
    super.notifyListeners();
  }

  /// 0-1
  double get progress;

  bool get isError;

  bool get isPaused;

  bool get isCancelling => false;

  bool get isRunning => !isPaused;

  bool get isManuallyPaused => _manualPaused;

  bool get isBlocked => isError || _manualPaused;

  void setManualPause(bool value) {
    if (_manualPaused == value) return;
    _manualPaused = value;
    notifyListeners();
  }

  void clearManualPause() => setManualPause(false);

  void pauseManually() {
    setManualPause(true);
    pause();
  }

  /// Optional chapter-level progress text for the download queue page.
  String? get currentChapterLabel => null;

  /// Persisted failure details for item-level retry.
  List<DownloadFailure> get failures => const [];

  void retryFailure(DownloadFailure failure) =>
      LocalManager().startTaskManually(this);

  void retryChapter(String chapterId) => LocalManager().startTaskManually(this);

  Future<void> retryAllFailures({bool startImmediately = true}) async {
    if (startImmediately) {
      LocalManager().startTaskManually(this);
    }
  }

  /// Source identifier used for per-source serialization in the queue.
  String get sourceKey;

  /// bytes per second
  int get speed;

  void cancel();

  void pause();

  void resume();

  String get title;

  String? get cover;

  String get message;

  /// root path for the comic. If null, the task is not scheduled.
  String? path;

  /// convert current state to json, which can be used to restore the task
  Map<String, dynamic> toJson();

  LocalComic toLocalComic();

  String get id;

  ComicType get comicType;

  static DownloadTask? fromJson(Map<String, dynamic> json) {
    switch (json["type"]) {
      case "ImagesDownloadTask":
        return ImagesDownloadTask.fromJson(json);
      case "ArchiveDownloadTask":
        return ArchiveDownloadTask.fromJson(json);
      default:
        return null;
    }
  }

  static String? restoreManagedPath(Object? value) {
    if (value == null) return null;
    if (value is! String ||
        value.isEmpty ||
        value.length > 4096 ||
        !LocalManager().isManagedPath(value)) {
      throw const FormatException(
        'Download task path is outside local storage',
      );
    }
    return value;
  }

  @override
  bool operator ==(Object other) {
    return other is DownloadTask &&
        other.id == id &&
        other.comicType == comicType;
  }

  @override
  int get hashCode => Object.hash(id, comicType);
}

class ImagesDownloadTask extends DownloadTask with _TransferSpeedMixin {
  // 1x1 transparent PNG used to keep page order when an image is skipped.
  static const _skippedImagePlaceholderBase64 =
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgYAAAAAMAASsJTYQAAAAASUVORK5CYII=';

  final ComicSource source;

  final String comicId;

  /// comic details. If null, the comic details will be fetched from the source.
  ComicDetails? comic;

  /// chapters to download. If null, all chapters will be downloaded.
  List<String>? _chapters;

  List<String>? get chapters =>
      _chapters == null ? null : List.unmodifiable(_chapters!);

  @override
  String get sourceKey => source.key;

  @override
  String get id => comicId;

  @override
  ComicType get comicType => ComicType(source.key.hashCode);

  String? comicTitle;

  bool _createdDownloadDirectory = false;
  String? _ownerToken;
  bool _committing = false;
  bool get isCommitting => _committing;

  Future<void>? _pendingSafFlush;
  Object? _safFlushError;
  bool _safCopyCancelled = false;

  Stopwatch? _chapterWatch;
  DateTime? _chapterStartTime;
  int _chapterDownloadedPages = 0;
  int _chapterDownloadedBytes = 0;
  int _chapterRetryCount = 0;
  int _chapterSkippedCount = 0;
  double _chapterPeakBytesPerSec = 0;
  final List<double> _chapterPageWriteMs = [];
  final Map<
    String,
    ({
      DateTime startTime,
      int downloadMs,
      int pages,
      int bytes,
      double avgWriteMs,
      double p90WriteMs,
      double peakBps,
      int retries,
      int skipped,
    })
  >
  _pendingChapterMetrics = {};

  void _resetChapterMetrics() {
    _chapterStartTime = DateTime.now();
    _chapterWatch = Stopwatch()..start();
    _chapterDownloadedPages = 0;
    _chapterDownloadedBytes = 0;
    _chapterRetryCount = 0;
    _chapterSkippedCount = 0;
    _chapterPeakBytesPerSec = 0;
    _chapterPageWriteMs.clear();
  }

  void _recordPageMetric(int bytes, double writeMs) {
    _chapterDownloadedPages++;
    _chapterDownloadedBytes += bytes;
    _chapterPageWriteMs.add(writeMs);
    final spd = currentSpeed.toDouble();
    if (spd > _chapterPeakBytesPerSec) {
      _chapterPeakBytesPerSec = spd;
    }
  }

  void _finalizeChapterDownloadMetric(String chapterId, {required bool staged}) {
    _chapterWatch?.stop();
    if (_chapterDownloadedPages <= 0) return;
    final downloadMs = _chapterWatch?.elapsedMilliseconds ?? 0;
    final avgWriteMs = _chapterPageWriteMs.isEmpty
        ? 0.0
        : _chapterPageWriteMs.reduce((a, b) => a + b) /
              _chapterPageWriteMs.length;
    final p90WriteMs = DownloadDebugStats.percentile(_chapterPageWriteMs, 0.9);
    final startTime = _chapterStartTime ?? DateTime.now();
    if (staged) {
      _pendingChapterMetrics[chapterId] = (
        startTime: startTime,
        downloadMs: downloadMs,
        pages: _chapterDownloadedPages,
        bytes: _chapterDownloadedBytes,
        avgWriteMs: avgWriteMs,
        p90WriteMs: p90WriteMs,
        peakBps: _chapterPeakBytesPerSec,
        retries: _chapterRetryCount,
        skipped: _chapterSkippedCount,
      );
      return;
    }
    final mode = _isSafPath
        ? (_useSafStaging ? 'SAF-Staging' : 'SAF-Direct')
        : 'NATIVE';
    DownloadDebugStats.record(
      ChapterDownloadMetric(
        timestamp: DateTime.now(),
        comicTitle: title,
        chapterId: chapterId,
        mode: mode,
        pageCount: _chapterDownloadedPages,
        totalBytes: _chapterDownloadedBytes,
        downloadDurationMs: downloadMs,
        avgPageWriteMs: avgWriteMs,
        p90PageWriteMs: p90WriteMs,
        endToEndDurationMs: downloadMs,
        peakBytesPerSec: _chapterPeakBytesPerSec,
        retryCount: _chapterRetryCount,
        skippedCount: _chapterSkippedCount,
      ),
    );
  }

  static const int _safBatchPageThreshold = 150;
  static const int _safBatchByteThreshold = 60 * 1024 * 1024;

  int _pendingBatchPages = 0;
  int _pendingBatchBytes = 0;
  int _pendingBatchDownloadMs = 0;
  int _pendingBatchRetries = 0;
  int _pendingBatchSkipped = 0;
  double _pendingBatchPeakBps = 0;
  final List<double> _pendingBatchWriteMs = [];
  final List<String> _pendingBatchChapterIds = [];
  DateTime? _pendingBatchStartTime;

  void _resetBatchCounters() {
    _pendingBatchPages = 0;
    _pendingBatchBytes = 0;
    _pendingBatchDownloadMs = 0;
    _pendingBatchRetries = 0;
    _pendingBatchSkipped = 0;
    _pendingBatchPeakBps = 0;
    _pendingBatchWriteMs.clear();
    _pendingBatchChapterIds.clear();
    _pendingBatchStartTime = null;
  }

  bool get _isSafPath =>
      (App.isAndroid || forceSafPathForTest) &&
      path != null &&
      path!.startsWith('android://');

  bool get _useSafStaging =>
      _isSafPath && appdata.settings['safDownloadMode'] == 'staging';

  int get _safCopyThreads {
    final value = appdata.settings['safCopyThreads'];
    if (value is! num || !value.isFinite) {
      return Settings.defaultHalfCpuThreads;
    }
    return value.toInt().clamp(1, 8);
  }

  int get _safDirectWriteThreads {
    final value = appdata.settings['safDirectWriteThreads'];
    if (value is! num || !value.isFinite) {
      return Settings.defaultHalfCpuThreads;
    }
    return value.toInt().clamp(1, 8);
  }

  String get _stagingRootPath => FilePath.join(
    App.cachePath,
    'saf_download_staging',
    '${source.key.hashCode}_${sanitizeFileName(comicId)}',
  );

  String get _stagingActivePath => FilePath.join(_stagingRootPath, 'active');

  String get _stagingFlushingPath =>
      FilePath.join(_stagingRootPath, 'flushing');

  String _stagingChapterDirPath(String chapterId, {String? basePath}) {
    final base = basePath ?? _stagingActivePath;
    if (comic?.chapters == null || chapterId.isEmpty) {
      return base;
    }
    return FilePath.join(
      base,
      LocalManager.getChapterDirectoryName(chapterId),
    );
  }


  Future<bool> _matchesDirectoryOwner(Directory dir) async {
    final file = dir.joinFile(_downloadInfoFileName);
    if (_ownerToken == null || !await file.exists()) return false;
    final info = jsonDecode(utf8.decode(await file.readAsBytes()));
    return info is Map &&
        info['owner'] == _ownerToken &&
        info['id'] == id &&
        info['type'] == comicType.value;
  }

  ImagesDownloadTask({
    required this.source,
    required this.comicId,
    this.comic,
    List<String>? chapters,
    this.comicTitle,
  }) : _chapters = chapters == null ? null : List<String>.from(chapters);

  final _createdFiles = <String>{};
  final _createdDirectories = <String>{};
  bool _cancelled = false;

  Future<void> _recordNewFile(File file) async {
    if (_createdDownloadDirectory) return;
    if (_createdDirectories.contains(paths.dirname(file.path))) return;
    if (!await file.exists()) {
      if (_createdFiles.add(file.path)) {
        await LocalManager().saveCurrentDownloadingTasks();
      }
    }
  }

  Future<void> _recordNewDirectoryPaths(Iterable<String> dirPaths) async {
    if (_createdDownloadDirectory) return;
    var changed = false;
    for (final dirPath in dirPaths) {
      if (_createdDirectories.add(dirPath)) {
        changed = true;
      }
    }
    if (changed) {
      await LocalManager().saveCurrentDownloadingTasks();
    }
  }

  Future<void> _recordNewFilePaths(Iterable<String> filePaths) async {
    if (_createdDownloadDirectory) return;
    var changed = false;
    for (final filePath in filePaths) {
      if (_createdDirectories.contains(paths.dirname(filePath))) continue;
      if (_createdFiles.add(filePath)) {
        changed = true;
      }
    }
    if (changed) {
      await LocalManager().saveCurrentDownloadingTasks();
    }
  }

  @override
  void cancel() {
    if (_cancelled || _committing) return;
    _cancelled = true;
    _safCopyCancelled = true;
    _manualPaused = false;
    _isError = false;
    _retryCleanupPending = false;
    _retryToken++;
    _prefetchGeneration++;
    _activeImageListRequest = null;
    _activeImageListChapterId = null;
    _requestBackgroundCancellation();
    _isRunning = false;
    _message = "Cancelling...";
    stopRecorder();
    notifyListeners();
    unawaited(_cancelAndClean());
  }

  Future<void> _cancelAndClean() async {
    try {
      await _cancelPendingDownloads();
      final pendingFlush = _pendingSafFlush;
      if (pendingFlush != null) {
        await pendingFlush;
        _pendingSafFlush = null;
      }
      await settled;
      if (_isSafPath) {
        await Directory(_stagingRootPath).deleteIgnoreError(recursive: true);
      }
      final root = path;
      final manager = LocalManager();
      if (root == null || !manager.isManagedPath(root)) return;
      final dir = await openDirectoryAsync(root);
      if (_createdDownloadDirectory && manager.find(id, comicType) == null) {
        if (await _matchesDirectoryOwner(dir)) {
          await dir.delete(recursive: true);
        }
      } else {
        // 1. Delete newly created chapter directories in a single recursive
        // SAF/FS call each, instead of deleting thousands of pages one by one.
        final createdDirNames = <String>{};
        for (final dirPath in _createdDirectories) {
          if (manager.isManagedPath(dirPath) &&
              paths.equals(paths.dirname(dirPath), root)) {
            createdDirNames.add(paths.basename(dirPath));
          }
        }
        if (createdDirNames.isNotEmpty && await dir.exists()) {
          final totalDirs = createdDirNames.length;
          var deletedDirs = 0;
          await for (final entity in dir.list(followLinks: false)) {
            if (entity is Directory && createdDirNames.contains(entity.name)) {
              await entity.delete(recursive: true);
              deletedDirs++;
              _message = "Cancelling... ($deletedDirs/$totalDirs)";
              notifyListeners();
            }
          }
        }

        // 2. Group remaining individual files by parent directory and list each
        // parent once to reuse resolved SAF handles without repeated tree walks.
        final filesByParent = <String, Set<String>>{};
        for (final name in _createdFiles) {
          final parentPath = paths.dirname(name);
          final grandParentPath = paths.dirname(parentPath);
          final inRoot = paths.equals(parentPath, root);
          final inChapterDir = paths.equals(grandParentPath, root);
          if (!manager.isManagedPath(name) || (!inRoot && !inChapterDir)) {
            continue;
          }
          if (inChapterDir &&
              createdDirNames.contains(paths.basename(parentPath))) {
            continue;
          }
          (filesByParent[parentPath] ??= <String>{}).add(paths.basename(name));
        }

        for (final entry in filesByParent.entries) {
          final parentPath = entry.key;
          final targetNames = entry.value;
          final inRoot = paths.equals(parentPath, root);
          final parentDir = inRoot ? dir : await openDirectoryAsync(parentPath);
          if (!await parentDir.exists()) continue;
          var remainingEntries = 0;
          await for (final entity in parentDir.list(followLinks: false)) {
            if (entity is File && targetNames.contains(entity.name)) {
              await entity.delete();
            } else {
              remainingEntries++;
            }
          }
          if (!inRoot && remainingEntries == 0) {
            await parentDir.delete();
          }
        }
        // Leave an old, unowned partial download marked so refresh skips it.
        if (manager.find(id, comicType) != null) await _deleteDownloadInfo();
      }
    } catch (e, s) {
      _backgroundTask?.addError('Download cleanup: $e');
      Log.error('Download', e, s);
    } finally {
      LocalManager().removeTask(this);
      _finishBackgroundCancellation();
    }
  }

  Future<void> _cancelPendingDownloads() async {
    var pendingTasks = tasks.values.toList();
    for (var i = 0; i < pendingTasks.length; i++) {
      if (!pendingTasks[i].isComplete) {
        pendingTasks[i].cancel();
        await pendingTasks[i].wait();
      }
    }
  }

  @override
  String? get cover => _cover ?? comic?.cover;

  @override
  String get message => _message;

  @override
  void pause() {
    _resumeRequested = false;
    _safCopyCancelled = true;
    _retryCleanupPending = false;
    _retryToken++;
    _prefetchGeneration++;
    _activeImageListRequest = null;
    _activeImageListChapterId = null;
    if (isPaused) {
      return;
    }
    _isRunning = false;
    _message = "Paused";
    _currentSpeed = 0;
    for (var entry in tasks.entries) {
      if (!entry.value.isComplete) {
        entry.value.cancel();
      }
    }
    stopRecorder();
    notifyListeners();
  }

  @override
  double get progress => _totalCount == 0 ? 0 : _downloadedCount / _totalCount;

  @override
  int get completedUnits => _downloadedCount;
  @override
  int? get totalUnits => _totalCount > 0 ? _totalCount : null;

  bool _isRunning = false;

  bool _isError = false;

  String _message = "Fetching comic info...";

  String? _cover;

  /// All loaded chapter image lists, key is chapter id ('' for single-chapter comics).
  Map<String, List<String>>? _images;

  /// Ordered list of chapter IDs planned for this download task.
  List<String> _plannedChapterIds = [];

  /// Known page counts per chapter ID (persisted across restarts).
  Map<String, int> _chapterPageCounts = {};

  /// Persisted failure items without image URLs.
  final List<DownloadFailure> _failures = [];

  int _prefetchGeneration = 0;

  int _retryToken = 0;

  bool _retryCleanupPending = false;

  @override
  bool get isBlocked => super.isBlocked || _retryCleanupPending;
  Future<Res<List<String>>>? _activeImageListRequest;
  String? _activeImageListChapterId;

  String? _currentChapterId;
  int _currentChapterOrder = 0;
  int _currentChapterDownloaded = 0;
  int _currentChapterTotal = 0;

  List<String> get plannedChapterIds => List.unmodifiable(_plannedChapterIds);

  Map<String, int> get chapterPageCounts =>
      Map.unmodifiable(_chapterPageCounts);

  @override
  List<DownloadFailure> get failures => List.unmodifiable(_failures);

  @override
  String? get currentChapterLabel {
    if (_plannedChapterIds.isEmpty || _currentChapterOrder <= 0) return null;
    final chapterTitle = _currentChapterId == null
        ? null
        : _chapterTitleFor(_currentChapterId!);
    final prefix = 'Ch $_currentChapterOrder/${_plannedChapterIds.length}';
    final label = chapterTitle != null && chapterTitle.isNotEmpty
        ? '$prefix · $chapterTitle'
        : prefix;
    return _currentChapterTotal > 0
        ? '$label ($_currentChapterDownloaded/$_currentChapterTotal)'
        : label;
  }

  String? _chapterTitleFor(String chapterId) {
    final chapters = comic?.chapters;
    if (chapters == null) return null;
    final idx = chapters.ids.toList().indexOf(chapterId);
    if (idx < 0) return null;
    return chapters.titles.elementAtOrNull(idx);
  }

  void _recordFailure(DownloadFailure failure) {
    final index = _failures.indexWhere((item) => item.matches(failure));
    if (index >= 0) {
      _failures[index] = failure;
    } else {
      _failures.add(failure);
    }
    LocalManager().scheduleCurrentDownloadingTasksSave();
    notifyListeners();
  }

  void _removeFailureWhere(bool Function(DownloadFailure) test) {
    final before = _failures.length;
    _failures.removeWhere(test);
    if (_failures.length != before) {
      LocalManager().scheduleCurrentDownloadingTasksSave();
      notifyListeners();
    }
  }

  Future<void> _deleteErrorMarkersForPages(
    String chapterId,
    Iterable<int> pageIndexes,
  ) async {
    final root = path;
    if (root == null || !LocalManager().isManagedPath(root)) return;
    final dirPath = comic?.chapters == null || chapterId.isEmpty
        ? root
        : _chapterDirectoryPath(chapterId);
    for (final pageIndex in pageIndexes) {
      try {
        await (await openFileAsync(
          FilePath.join(dirPath, '.$pageIndex.error.txt'),
        )).deleteIgnoreError();
        await (await openFileAsync(
          FilePath.join(dirPath, '$pageIndex.png'),
        )).deleteIgnoreError();
        if (_isSafPath) {
          final stgDirPath = _stagingChapterDirPath(chapterId);
          await File(
            FilePath.join(stgDirPath, '.$pageIndex.error.txt'),
          ).deleteIgnoreError();
          await File(
            FilePath.join(stgDirPath, '$pageIndex.png'),
          ).deleteIgnoreError();
        }
      } catch (_) {}
      _failedPageIndexes[dirPath]?.remove(pageIndex);
    }
  }

  Future<void> _scheduleRetryCleanup(
    Future<void> Function() cleanup, {
    bool startImmediately = true,
  }) {
    final wasRunning = _isRunning;
    if (wasRunning) {
      pause();
    }
    final token = ++_retryToken;
    _retryCleanupPending = true;
    notifyListeners();
    final future = () async {
      try {
        if (wasRunning) {
          await settled;
        }
        if (_cancelled || token != _retryToken || _manualPaused) return;
        await cleanup();
        if (_cancelled || token != _retryToken || _manualPaused) return;
        _isError = false;
        _manualPaused = false;
        if (startImmediately) {
          await LocalManager().saveCurrentDownloadingTasks();
          if (_cancelled || token != _retryToken || _manualPaused) return;
        }
        if (token == _retryToken) {
          _retryCleanupPending = false;
        }
        if (startImmediately) {
          LocalManager().startTaskManually(this);
        }
      } finally {
        if (token == _retryToken && _retryCleanupPending) {
          _retryCleanupPending = false;
          notifyListeners();
        }
      }
    }();
    unawaited(future);
    return future;
  }

  @override
  void retryFailure(DownloadFailure failure) {
    if (failure.kind == DownloadFailureKind.page &&
        failure.chapterId != null &&
        failure.pageIndex != null) {
      retryPage(failure.chapterId!, failure.pageIndex!);
      return;
    }
    if (failure.kind == DownloadFailureKind.imageList &&
        failure.chapterId != null) {
      retryChapter(failure.chapterId!);
      return;
    }
    _removeFailureWhere((item) => item.matches(failure));
    _isError = false;
    _manualPaused = false;
    _scheduleRetryCleanup(() async {});
  }

  void retryPage(String chapterId, int pageIndex) {
    _removeFailureWhere(
      (item) =>
          item.kind == DownloadFailureKind.page &&
          item.chapterId == chapterId &&
          item.pageIndex == pageIndex,
    );
    _isError = false;
    _manualPaused = false;
    _scheduleRetryCleanup(
      () => _deleteErrorMarkersForPages(chapterId, [pageIndex]),
    );
  }

  @override
  void retryChapter(String chapterId) {
    final failedPages = _failures
        .where(
          (item) =>
              item.kind == DownloadFailureKind.page &&
              item.chapterId == chapterId &&
              item.pageIndex != null,
        )
        .map((item) => item.pageIndex!)
        .toList();
    final needsImageListReload = _failures.any(
      (item) =>
          item.kind == DownloadFailureKind.imageList &&
          item.chapterId == chapterId,
    );
    _removeFailureWhere((item) => item.chapterId == chapterId);
    if (needsImageListReload) {
      _images?.remove(chapterId);
      _chapterPageCounts.remove(chapterId);
      _refreshTotalCount();
    }
    _isError = false;
    _manualPaused = false;
    _scheduleRetryCleanup(
      () => _deleteErrorMarkersForPages(chapterId, failedPages),
    );
  }

  @override
  Future<void> retryAllFailures({bool startImmediately = true}) {
    final byChapter = <String, List<int>>{};
    for (final failure in _failures) {
      if (failure.kind == DownloadFailureKind.page &&
          failure.chapterId != null &&
          failure.pageIndex != null) {
        (byChapter[failure.chapterId!] ??= []).add(failure.pageIndex!);
      }
      if (failure.kind == DownloadFailureKind.imageList &&
          failure.chapterId != null) {
        _images?.remove(failure.chapterId!);
        _chapterPageCounts.remove(failure.chapterId!);
      }
    }
    _failures.clear();
    _refreshTotalCount();
    _isError = false;
    _manualPaused = false;
    if (!startImmediately && !_isRunning && byChapter.isEmpty) {
      _retryToken++;
      _retryCleanupPending = false;
      notifyListeners();
      return Future<void>.value();
    }
    return _scheduleRetryCleanup(
      () async {
        for (final entry in byChapter.entries) {
          await _deleteErrorMarkersForPages(entry.key, entry.value);
        }
      },
      startImmediately: startImmediately,
    );
  }

  /// Appends additional chapter IDs to an existing task without interrupting
  /// the chapter currently being downloaded. Returns the number of newly added
  /// chapters.
  int appendChapters(
    List<String> newChapterIds, {
    ComicDetails? comicDetails,
  }) {
    if (_cancelled || _committing || _chapters == null) return 0;
    if (comic == null && comicDetails != null) {
      comic = comicDetails;
    }
    final existing = <String>{..._chapters!, ..._plannedChapterIds};
    final additions = newChapterIds.where((id) => existing.add(id)).toList();
    if (additions.isEmpty) return 0;

    final orderedSourceIds = comic?.chapters?.ids.toList();
    final merged = <String>[..._chapters!, ...additions];
    if (orderedSourceIds != null && orderedSourceIds.isNotEmpty) {
      final selectedSet = merged.toSet();
      _chapters = [
        for (final id in orderedSourceIds)
          if (selectedSet.remove(id)) id,
        ...selectedSet,
      ];
    } else {
      _chapters = merged;
    }

    if (_isRunning) {
      // Keep the active cursor (_chapter) intact by appending newly added
      // chapters after existing planned chapters instead of reordering before it.
      final orderedAdditions =
          orderedSourceIds != null && orderedSourceIds.isNotEmpty
          ? [
              for (final id in orderedSourceIds)
                if (additions.contains(id)) id,
              for (final id in additions)
                if (!orderedSourceIds.contains(id)) id,
            ]
          : additions;
      final plannedExisting = _plannedChapterIds.toSet();
      _plannedChapterIds = [
        ..._plannedChapterIds,
        for (final id in orderedAdditions)
          if (plannedExisting.add(id)) id,
      ];
    } else {
      final plannedSet = <String>{
        ..._chapters!,
        ..._plannedChapterIds,
        ...additions,
      };
      if (orderedSourceIds != null && orderedSourceIds.isNotEmpty) {
        final remaining = Set<String>.from(plannedSet);
        _plannedChapterIds = [
          for (final id in orderedSourceIds)
            if (remaining.remove(id)) id,
          ...remaining,
        ];
      } else {
        _plannedChapterIds = [..._plannedChapterIds, ...additions];
      }
    }

    _refreshTotalCount();
    LocalManager().saveCurrentDownloadingTasks();
    notifyListeners();
    return additions.length;
  }

  /// Downloaded image count
  int _downloadedCount = 0;

  /// Total image count
  int _totalCount = 0;

  /// Current downloading image index
  int _index = 0;

  /// Current downloading chapter index inside [_images] / [_plannedChapterIds]
  int _chapter = 0;

  int _skippedImageCount = 0;

  var tasks = <int, _ImageDownloadWrapper>{};

  static const _downloadInfoFileName = ".venera_download.json";

  Future<void> _writeDownloadInfo() async {
    if (path == null || comic == null) {
      return;
    }
    try {
      var file = Directory(path!).joinFile(_downloadInfoFileName);
      await file.writeAsBytes(
        utf8.encode(
          jsonEncode({
            "id": comicId,
            if (_ownerToken != null) "owner": _ownerToken,
            "type": comicType.value,
            "source": source.key,
            "title": comic!.title,
          }),
        ),
      );
    } catch (e, s) {
      Log.error("Download", "Failed to write download info: $e", s);
      rethrow;
    }
  }

  Future<void> _deleteDownloadInfo() async {
    if (path == null) {
      return;
    }
    await Directory(path!).joinFile(_downloadInfoFileName).deleteIgnoreError();
  }

  String _chapterDirectoryPath(String chapterId) {
    return FilePath.join(
      path!,
      LocalManager.getChapterDirectoryName(chapterId),
    );
  }

  String _currentSaveDirectoryPath() {
    if (comic!.chapters != null) {
      final id = _currentChapterId ?? _images!.keys.elementAt(_chapter);
      return _chapterDirectoryPath(id);
    }
    return path!;
  }

  Iterable<String> _requestedChapterIds() sync* {
    var comicChapters = comic?.chapters;
    if (comicChapters == null) {
      return;
    }
    var selectedChapters = _chapters?.toSet();
    for (var chapterId in comicChapters.ids) {
      if (selectedChapters == null || selectedChapters.contains(chapterId)) {
        yield chapterId;
      }
    }
  }

  int get _prefetchWindow {
    final value = appdata.settings['chapterPrefetchWindow'];
    if (value is! num || !value.isFinite) return 1;
    return value.toInt().clamp(1, 2);
  }

  void _syncPlannedChapterIds() {
    if (comic?.chapters == null) {
      _plannedChapterIds = const [''];
      return;
    }
    final requested = _requestedChapterIds().toList();
    if (_plannedChapterIds.isEmpty) {
      _plannedChapterIds = requested;
    } else {
      final known = _plannedChapterIds.toSet();
      for (final id in requested) {
        if (known.add(id)) {
          _plannedChapterIds.add(id);
        }
      }
    }
  }

  List<String> _chapterIdsNeedingImageList() {
    if (comic?.chapters == null) {
      return const [];
    }
    var images = _images;
    final list = _plannedChapterIds.isNotEmpty
        ? _plannedChapterIds
        : _requestedChapterIds().toList();
    return list.where((id) => images?[id]?.isNotEmpty != true).toList();
  }

  void _refreshTotalCount() {
    final keys = <String>{...?_images?.keys, ..._chapterPageCounts.keys};
    var total = 0;
    for (final key in keys) {
      total += _images?[key]?.length ?? _chapterPageCounts[key] ?? 0;
    }
    _totalCount = total;
  }

  Future<Res<List<String>>> _loadChapterImages(
    String chapterId,
    int generation,
  ) async {
    final existing = _images?[chapterId];
    if (existing != null && existing.isNotEmpty) {
      _chapterPageCounts[chapterId] = existing.length;
      return Res(existing);
    }
    while (_activeImageListRequest != null) {
      final active = _activeImageListRequest!;
      final sameChapter = _activeImageListChapterId == chapterId;
      final res = await active;
      if (generation != _prefetchGeneration || !_isRunning) {
        return const Res.error('Canceled');
      }
      if (sameChapter) {
        return res;
      }
      final loaded = _images?[chapterId];
      if (loaded != null && loaded.isNotEmpty) {
        return Res(loaded);
      }
    }
    if (generation != _prefetchGeneration || !_isRunning) {
      return const Res.error('Canceled');
    }
    final completer = Completer<Res<List<String>>>();
    _activeImageListRequest = completer.future;
    _activeImageListChapterId = chapterId;
    try {
      final res = await _runWithRetry(() async {
        final r = await source.loadComicPages!(
          comicId,
          chapterId.isEmpty ? null : chapterId,
        );
        if (r.error) {
          throw r.errorMessage!;
        } else {
          return r.data;
        }
      }, shouldContinue: () => _isRunning && generation == _prefetchGeneration);
      if (generation != _prefetchGeneration || !_isRunning) {
        const canceled = Res<List<String>>.error('Canceled');
        completer.complete(canceled);
        return canceled;
      }
      if (!res.error) {
        _images ??= {};
        _images![chapterId] = res.data;
        _chapterPageCounts[chapterId] = res.data.length;
        _refreshTotalCount();
        _removeFailureWhere(
          (item) =>
              item.kind == DownloadFailureKind.imageList &&
              item.chapterId == chapterId,
        );
        await LocalManager().saveCurrentDownloadingTasks();
      } else {
        _recordFailure(
          DownloadFailure(
            kind: DownloadFailureKind.imageList,
            chapterId: chapterId,
            chapterTitle: _chapterTitleFor(chapterId),
            message: res.errorMessage ?? 'Failed to load image list',
          ),
        );
      }
      completer.complete(res);
      return res;
    } catch (e) {
      final failed = Res<List<String>>.error(e.toString());
      if (!completer.isCompleted) {
        completer.complete(failed);
      }
      return failed;
    } finally {
      if (identical(_activeImageListRequest, completer.future)) {
        _activeImageListRequest = null;
        _activeImageListChapterId = null;
      }
    }
  }

  void _maybePrefetchNextChapter(int currentIndex, int generation) {
    if (comic?.chapters == null ||
        !_isRunning ||
        generation != _prefetchGeneration ||
        _activeImageListRequest != null) {
      return;
    }
    final upper = (currentIndex + _prefetchWindow).clamp(
      0,
      _plannedChapterIds.length - 1,
    );
    for (var i = currentIndex + 1; i <= upper; i++) {
      final nextId = _plannedChapterIds[i];
      if (_images?[nextId]?.isNotEmpty == true) continue;
      unawaited(
        _loadChapterImages(nextId, generation).then((res) {
          if (!res.error &&
              _isRunning &&
              generation == _prefetchGeneration &&
              _activeImageListRequest == null) {
            _maybePrefetchNextChapter(currentIndex, generation);
          }
        }),
      );
      return;
    }
  }

  Future<Map<String, Set<int>>> _scanChapters({
    bool includeStaging = true,
  }) async {
    final result = <String, Set<int>>{};
    for (final entry in _images!.entries) {
      if (!_isRunning) break;
      final dirPath = comic!.chapters == null
          ? path!
          : _chapterDirectoryPath(entry.key);
      result[entry.key] = await _downloadedPageIndexes(
        dirPath,
        entry.value.length,
        chapterId: entry.key,
        includeStaging: includeStaging,
      );
    }
    return result;
  }

  String _formatDownloadProgressMessage() {
    var message = "$_downloadedCount/$_totalCount";
    if (_skippedImageCount > 0) {
      message += " ($_skippedImageCount skipped)";
    }
    return message;
  }

  Future<void> _writeSkippedImagePlaceholder(
    Directory saveTo,
    int index,
    Object error,
  ) async {
    if (!await saveTo.exists()) {
      await saveTo.create(recursive: true);
    }
    final isStagedDir = !saveTo.path.startsWith('android://') && _isSafPath;
    var file = await openFileAsync(FilePath.join(saveTo.path, "$index.png"));
    if (!isStagedDir) {
      await _recordNewFile(file);
    }
    await file.writeAsBytes(base64Decode(_skippedImagePlaceholderBase64));
    var errorFile = await openFileAsync(
      FilePath.join(saveTo.path, ".$index.error.txt"),
    );
    if (!isStagedDir) {
      await _recordNewFile(errorFile);
    }
    await errorFile.writeAsBytes(utf8.encode(error.toString()));
    (_failedPageIndexes[saveTo.path] ??= {}).add(index);
    _skippedImageCount++;
  }

  final _existingSafPages = <String, Set<String>>{};
  final _failedPageIndexes = <String, Set<int>>{};

  Future<(Set<int>, Set<int>)> _scanDirectoryPageStats(
    String directoryPath,
    int count,
  ) async {
    final indexes = <int>{};
    final failed = <int>{};
    void inspect(String name, int size) {
      final marker = RegExp(r'^\.(\d+)\.error\.txt$').firstMatch(name);
      if (marker != null) {
        final index = int.tryParse(marker[1]!);
        if (index != null) failed.add(index);
        return;
      }
      final dot = name.lastIndexOf('.');
      final index = int.tryParse(dot < 0 ? name : name.substring(0, dot));
      if (index != null && index >= 0 && index < count && size > 0) {
        indexes.add(index);
      }
    }

    if (directoryPath.startsWith('android://')) {
      final sizes = await const MethodChannel(
        'flutter_saf/metadata',
      ).invokeMapMethod<String, int>('fileSizes', directoryPath);
      if (sizes == null) throw StateError('Missing SAF directory listing');
      sizes.forEach(inspect);
      _existingSafPages[directoryPath] = sizes.keys.toSet();
    } else {
      final directory = Directory(directoryPath);
      if (await directory.exists()) {
        await for (final entity in directory.list(followLinks: false)) {
          if (entity is File) {
            inspect(entity.name, await File(entity.path).length());
          }
        }
      }
    }
    _failedPageIndexes[directoryPath] = failed;
    return (indexes, failed);
  }

  Future<Set<int>> _downloadedPageIndexes(
    String directoryPath,
    int count, {
    String chapterId = '',
    bool includeStaging = true,
  }) async {
    final (safIndexes, safFailed) = await _scanDirectoryPageStats(
      directoryPath,
      count,
    );
    if (!includeStaging ||
        !_isSafPath ||
        !directoryPath.startsWith('android://')) {
      return safIndexes..removeAll(safFailed);
    }
    final mergedIndexes = <int>{...safIndexes};
    final mergedFailed = <int>{...safFailed};
    for (final base in [_stagingFlushingPath, _stagingActivePath]) {
      final stagingDirPath = _stagingChapterDirPath(chapterId, basePath: base);
      if (!await Directory(stagingDirPath).exists()) continue;
      final (stgIndexes, stgFailed) = await _scanDirectoryPageStats(
        stagingDirPath,
        count,
      );
      mergedIndexes.addAll(stgIndexes);
      mergedFailed.removeAll(stgIndexes);
      mergedFailed.addAll(stgFailed);
    }
    return mergedIndexes..removeAll(mergedFailed);
  }

  Future<bool> _hasStagingFiles(String stagingDirPath) async {
    final dir = Directory(stagingDirPath);
    if (!await dir.exists()) return false;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File) return true;
      if (entity is Directory && await _hasStagingFiles(entity.path)) {
        return true;
      }
    }
    return false;
  }

  int? _pageIndexFromName(String name) {
    final marker = RegExp(r'^\.(\d+)\.error\.txt$').firstMatch(name);
    if (marker != null) return int.tryParse(marker[1]!);
    final dot = name.lastIndexOf('.');
    return int.tryParse(dot < 0 ? name : name.substring(0, dot));
  }

  Future<void> _prepareStagingForSafCopy(
    String stagingDirPath,
    String safDirPath,
  ) async {
    final sizes = await const MethodChannel(
      'flutter_saf/metadata',
    ).invokeMapMethod<String, int>('fileSizes', safDirPath);
    if (sizes == null) {
      throw StateError('Missing SAF directory listing');
    }
    final existingNames = sizes.keys.toSet();
    final safFailed = <int>{};
    for (final name in existingNames) {
      final marker = RegExp(r'^\.(\d+)\.error\.txt$').firstMatch(name);
      if (marker != null) {
        final idx = int.tryParse(marker[1]!);
        if (idx != null) safFailed.add(idx);
      }
    }
    final stagingDir = Directory(stagingDirPath);
    if (!await stagingDir.exists()) return;
    await for (final entity in stagingDir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.name;
      final isMarker = RegExp(r'^\.(\d+)\.error\.txt$').hasMatch(name);
      final pageIndex = _pageIndexFromName(name);
      if (!isMarker && pageIndex != null && safFailed.contains(pageIndex)) {
        await (await openFileAsync(
          FilePath.join(safDirPath, '.$pageIndex.error.txt'),
        )).deleteIgnoreError();
        await (await openFileAsync(
          FilePath.join(safDirPath, '$pageIndex.png'),
        )).deleteIgnoreError();
        existingNames.remove('.$pageIndex.error.txt');
        existingNames.remove('$pageIndex.png');
        continue;
      }
      if (existingNames.contains(name)) {
        final existingSize = sizes[name] ?? 0;
        if (existingSize > 0 || isMarker) {
          await entity.deleteIgnoreError();
        } else {
          await (await openFileAsync(
            FilePath.join(safDirPath, name),
          )).deleteIgnoreError();
          existingNames.remove(name);
        }
      }
    }
  }

  Future<void> _awaitPendingSafFlush() async {
    final pending = _pendingSafFlush;
    if (pending != null) {
      await pending;
      _pendingSafFlush = null;
    }
    final error = _safFlushError;
    if (error != null) {
      _safFlushError = null;
      throw error;
    }
  }

  Future<Set<String>> _prepareBatchStagingForSafCopy(
    String batchDirPath,
    String safRootPath,
  ) async {
    if (comic?.chapters == null) {
      await _prepareStagingForSafCopy(batchDirPath, safRootPath);
      return const {};
    }
    final safRoot = await openDirectoryAsync(safRootPath);
    final existingSafDirs = <String>{};
    if (await safRoot.exists()) {
      await for (final entity in safRoot.list(followLinks: false)) {
        if (entity is Directory) {
          existingSafDirs.add(entity.name);
        }
      }
    }
    final newChapterDirs = <String>{};
    final batchDir = Directory(batchDirPath);
    if (!await batchDir.exists()) return newChapterDirs;
    await for (final entity in batchDir.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final chapterDirName = entity.name;
      if (existingSafDirs.contains(chapterDirName)) {
        final safChapterPath = FilePath.join(safRootPath, chapterDirName);
        await _prepareStagingForSafCopy(entity.path, safChapterPath);
        _existingSafPages.remove(safChapterPath);
      } else if (await _hasStagingFiles(entity.path)) {
        newChapterDirs.add(FilePath.join(safRootPath, chapterDirName));
      }
      if (!await _hasStagingFiles(entity.path)) {
        await entity.deleteIgnoreError(recursive: true);
      }
    }
    return newChapterDirs;
  }

  Future<List<String>> _collectStagedSafTargetPaths(
    String batchDirPath,
    String safRootPath, {
    Set<String> skipChapterDirs = const {},
  }) async {
    final batchDir = Directory(batchDirPath);
    if (!await batchDir.exists()) return const [];
    final targets = <String>[];
    await for (final entity in batchDir.list(followLinks: false)) {
      if (entity is File) {
        targets.add(FilePath.join(safRootPath, entity.name));
      } else if (entity is Directory) {
        final safChapterDir = FilePath.join(safRootPath, entity.name);
        if (skipChapterDirs.contains(safChapterDir) ||
            _createdDirectories.contains(safChapterDir)) {
          continue;
        }
        await for (final child in entity.list(followLinks: false)) {
          if (child is File) {
            targets.add(FilePath.join(safChapterDir, child.name));
          }
        }
      }
    }
    return targets;
  }

  @visibleForTesting
  Future<void> flushBatchDirToSafForTest(String batchDirPath) async {
    final wasRunning = _isRunning;
    _isRunning = true;
    _safCopyCancelled = false;
    try {
      await _flushBatchDirToSaf(
        batchDirPath,
        _prefetchGeneration,
        label: 'test-batch',
        startTime: DateTime.now(),
        downloadMs: 0,
        pages: 0,
        bytes: 0,
        avgWriteMs: 0,
        p90WriteMs: 0,
        peakBps: 0,
        retries: 0,
        skipped: 0,
      );
    } finally {
      _isRunning = wasRunning;
    }
  }

  Future<void> _flushBatchDirToSaf(
    String batchDirPath,
    int generation, {
    required String label,
    required DateTime? startTime,
    required int downloadMs,
    required int pages,
    required int bytes,
    required double avgWriteMs,
    required double p90WriteMs,
    required double peakBps,
    required int retries,
    required int skipped,
  }) async {
    if (!_isSafPath) return;
    if (!await _hasStagingFiles(batchDirPath)) {
      await Directory(batchDirPath).deleteIgnoreError(recursive: true);
      return;
    }
    if (_safCopyCancelled || !_isRunning || generation != _prefetchGeneration) {
      return;
    }
    final safRootPath = path!;
    final copyThreads = _safCopyThreads;
    try {
      final safRoot = await openDirectoryAsync(safRootPath);
      if (!await safRoot.exists()) {
        await safRoot.create(recursive: true);
      }
      final newChapterDirs = await _prepareBatchStagingForSafCopy(
        batchDirPath,
        safRootPath,
      );
      if (!await _hasStagingFiles(batchDirPath)) {
        await Directory(batchDirPath).deleteIgnoreError(recursive: true);
        return;
      }
      if (_safCopyCancelled || !_isRunning || generation != _prefetchGeneration) {
        return;
      }
      if (!_createdDownloadDirectory) {
        // Record brand-new chapter dirs for O(1) recursive delete on cancel,
        // and only record individual files for pre-existing directories.
        await _recordNewDirectoryPaths(newChapterDirs);
        final stagedTargets = await _collectStagedSafTargetPaths(
          batchDirPath,
          safRootPath,
          skipChapterDirs: newChapterDirs,
        );
        await _recordNewFilePaths(stagedTargets);
      }
      var flushedBytes = 0;
      final flushWatch = Stopwatch()..start();
      await copyDirectoryToSafNative(
        batchDirPath,
        safRootPath,
        concurrency: copyThreads,
        onProgress: (completedFiles, totalFiles, completedBytes, totalBytes) {
          if (totalBytes > flushedBytes) {
            flushedBytes = totalBytes;
          }
        },
        isCancelled: () =>
            _safCopyCancelled || !_isRunning || generation != _prefetchGeneration,
      );
      flushWatch.stop();
      if (pages > 0 || flushedBytes > 0) {
        final effectiveBytes = flushedBytes > 0 ? flushedBytes : bytes;
        final e2eMs = startTime != null
            ? DateTime.now().difference(startTime).inMilliseconds
            : (downloadMs + flushWatch.elapsedMilliseconds);
        DownloadDebugStats.record(
          ChapterDownloadMetric(
            timestamp: DateTime.now(),
            comicTitle: title,
            chapterId: label,
            mode: 'SAF-Batch',
            pageCount: pages,
            totalBytes: effectiveBytes,
            downloadDurationMs: downloadMs,
            avgPageWriteMs: avgWriteMs,
            p90PageWriteMs: p90WriteMs,
            safFlushDurationMs: flushWatch.elapsedMilliseconds,
            safFlushBytes: effectiveBytes,
            safConcurrency: copyThreads,
            endToEndDurationMs: e2eMs,
            peakBytesPerSec: peakBps,
            retryCount: retries,
            skippedCount: skipped,
          ),
        );
      }
      await Directory(batchDirPath).deleteIgnoreError(recursive: true);
    } on CopyCancelledException {
      // Keep staging batch directory so the next resume finishes copying it.
    } catch (e, s) {
      if (_safCopyCancelled || generation != _prefetchGeneration) return;
      Log.error('Download', 'SAF batch flush failed for $label: $e', s);
      _safFlushError = e;
    }
  }

  Future<void> _rotateAndStartSafBatchFlush(int generation) async {
    await _awaitPendingSafFlush();
    if (!_isRunning || generation != _prefetchGeneration) return;
    final activeDir = Directory(_stagingActivePath);
    if (!await _hasStagingFiles(activeDir.path)) {
      _resetBatchCounters();
      return;
    }
    final flushingDir = Directory(_stagingFlushingPath);
    if (await flushingDir.exists()) {
      await _flushBatchDirToSaf(
        flushingDir.path,
        generation,
        label: 'resume-flushing',
        startTime: DateTime.now(),
        downloadMs: 0,
        pages: 0,
        bytes: 0,
        avgWriteMs: 0,
        p90WriteMs: 0,
        peakBps: 0,
        retries: 0,
        skipped: 0,
      );
      final error = _safFlushError;
      if (error != null) {
        _safFlushError = null;
        throw error;
      }
      if (!_isRunning || generation != _prefetchGeneration) return;
    }
    await activeDir.rename(_stagingFlushingPath);
    final label = _pendingBatchChapterIds.length > 1
        ? 'batch ${_pendingBatchChapterIds.length}ch (${_pendingBatchChapterIds.first}..${_pendingBatchChapterIds.last})'
        : (_pendingBatchChapterIds.firstOrNull ?? 'batch');
    final avgWriteMs = _pendingBatchWriteMs.isEmpty
        ? 0.0
        : _pendingBatchWriteMs.reduce((a, b) => a + b) /
              _pendingBatchWriteMs.length;
    final p90WriteMs = DownloadDebugStats.percentile(_pendingBatchWriteMs, 0.9);
    final startTime = _pendingBatchStartTime;
    final downloadMs = _pendingBatchDownloadMs;
    final pages = _pendingBatchPages;
    final bytes = _pendingBatchBytes;
    final peakBps = _pendingBatchPeakBps;
    final retries = _pendingBatchRetries;
    final skipped = _pendingBatchSkipped;
    _resetBatchCounters();
    _pendingSafFlush = _flushBatchDirToSaf(
      _stagingFlushingPath,
      generation,
      label: label,
      startTime: startTime,
      downloadMs: downloadMs,
      pages: pages,
      bytes: bytes,
      avgWriteMs: avgWriteMs,
      p90WriteMs: p90WriteMs,
      peakBps: peakBps,
      retries: retries,
      skipped: skipped,
    );
  }

  List<String> _verifiedChapters = [];

  String? _downloadCompletionError(Map<String, Set<int>> pagesOnDisk) {
    var images = _images;
    if (images == null || images.isEmpty) {
      return "Error: No image list found";
    }
    if (_totalCount == 0) {
      return "Error: Image list is empty";
    }
    if (comic?.chapters == null) {
      var pages = images[''];
      if (pages == null || pages.isEmpty) {
        return "Error: Image list is empty";
      }
      if (pagesOnDisk['']?.length != pages.length) {
        return "Error: Downloaded images are incomplete";
      }
      return null;
    }
    var requestedChapters = _plannedChapterIds.isNotEmpty
        ? _plannedChapterIds
        : _requestedChapterIds().toList();
    if (requestedChapters.isEmpty) {
      return "Error: No chapters to download";
    }
    if (_chapterIdsNeedingImageList().isNotEmpty) {
      return "Error: Image list is incomplete";
    }
    _verifiedChapters = requestedChapters
        .where((id) => pagesOnDisk[id]?.length == images[id]!.length)
        .toList();
    if (_verifiedChapters.length != requestedChapters.length) {
      return "Error: Downloaded chapters are incomplete";
    }
    return null;
  }

  int get _maxConcurrentTasks {
    final value = appdata.settings["downloadThreads"];
    if (value is! num || !value.isFinite) {
      return 1;
    }
    return value.toInt().clamp(1, 32);
  }

  void _scheduleTasks(
    String chapterId,
    Set<int> downloadedPages,
    Directory saveTo,
  ) {
    if (!_isRunning) {
      return;
    }
    var images = _images?[chapterId];
    if (images == null) {
      return;
    }
    var downloading = 0;
    for (var i = _index; i < images.length; i++) {
      if (downloadedPages.contains(i)) {
        continue;
      }
      if (downloading >= _maxConcurrentTasks) {
        return;
      }
      if (tasks[i] != null) {
        if (!tasks[i]!.isComplete) {
          downloading++;
        }
        if (tasks[i]!.error == null) {
          continue;
        }
      }
      var task = _ImageDownloadWrapper(
        this,
        chapterId,
        images[i],
        saveTo,
        i,
      );
      tasks[i] = task;
      final scheduledChapter = _chapter;
      task
          .wait()
          .then((task) {
            if (_isRunning &&
                task.isComplete &&
                scheduledChapter == _chapter &&
                identical(tasks[i], task)) {
              _scheduleTasks(chapterId, downloadedPages, saveTo);
            }
          })
          .catchError((Object error, StackTrace stack) {
            _setError('Error: $error');
            Log.error('Download', error, stack);
          });
      downloading++;
    }
  }

  void _failWithKind(
    DownloadFailureKind kind,
    String failureMessage, {
    String? statusMessage,
  }) {
    _recordFailure(DownloadFailure(kind: kind, message: failureMessage));
    _setError(statusMessage ?? 'Error: $failureMessage');
  }

  @override
  void resume() {
    if (!_cancelled) {
      _runSerialized(
        _resume,
        (message) => _failWithKind(
          DownloadFailureKind.finalize,
          message,
          statusMessage: message,
        ),
      );
    }
  }

  Future<void> _resume() async {
    if (_isRunning) return;
    _isError = false;
    _manualPaused = false;
    _safCopyCancelled = false;
    _safFlushError = null;
    _resetBatchCounters();
    _pendingChapterMetrics.clear();
    _message = "Resuming...";
    _isRunning = true;
    final generation = ++_prefetchGeneration;
    _activeImageListRequest = null;
    _activeImageListChapterId = null;
    trackBackgroundTask();
    await _cancelPendingDownloads();
    final previousFlush = _pendingSafFlush;
    if (previousFlush != null) {
      await previousFlush;
      _pendingSafFlush = null;
    }
    _safFlushError = null;
    if (!_isRunning || generation != _prefetchGeneration) return;
    tasks.clear();
    // Serialized cursors may already be past failed pages (or the last
    // chapter). Re-scan disk and reuse successful pages on every resume.
    _chapter = 0;
    _index = 0;
    _skippedImageCount = 0;
    notifyListeners();
    runRecorder();

    if (comic == null) {
      _message = "Fetching comic info...";
      notifyListeners();
      var res = await _runWithRetry(() async {
        var r = await source.loadComicInfo!(comicId);
        if (r.error) {
          throw r.errorMessage!;
        } else {
          return r.data;
        }
      }, shouldContinue: () => _isRunning);
      if (!_isRunning) {
        return;
      }
      if (res.error) {
        _failWithKind(
          DownloadFailureKind.comicInfo,
          res.errorMessage ?? 'Failed to fetch comic info',
          statusMessage: "Error: ${res.errorMessage}",
        );
        return;
      } else {
        comic = res.data;
        _removeFailureWhere(
          (item) => item.kind == DownloadFailureKind.comicInfo,
        );
      }
    } else {
      _removeFailureWhere(
        (item) => item.kind == DownloadFailureKind.comicInfo,
      );
    }

    final restoringOwnedDirectory = path != null && _createdDownloadDirectory;
    if (path == null) {
      try {
        var dir = await LocalManager().findValidDirectory(
          comicId,
          comicType,
          comic!.title,
        );
        final existed = await dir.exists();
        if (!existed) {
          await dir.create();
        }
        path = dir.path;
        _createdDownloadDirectory = !existed;
        if (!existed) {
          _ownerToken = DateTime.now().microsecondsSinceEpoch.toString();
        }
      } catch (e, s) {
        Log.error("Download", e.toString(), s);
        _failWithKind(DownloadFailureKind.finalize, e.toString());
        return;
      }
    }

    if (path == null || !LocalManager().isManagedPath(path!)) {
      _failWithKind(
        DownloadFailureKind.finalize,
        "Download path is outside local storage",
      );
      return;
    }

    if (restoringOwnedDirectory &&
        !await _matchesDirectoryOwner(await openDirectoryAsync(path!))) {
      _failWithKind(
        DownloadFailureKind.finalize,
        'Download folder has changed since the task was saved',
      );
      return;
    }
    await _writeDownloadInfo();
    await LocalManager().saveCurrentDownloadingTasks();

    if (_cover == null) {
      _message = "Downloading cover...";
      notifyListeners();
      var res = await _runWithRetry(() async {
        Uint8List? data;
        await for (var progress in ImageDownloader.loadThumbnail(
          comic!.cover,
          source.key,
        )) {
          if (progress.imageBytes != null) {
            data = progress.imageBytes;
          }
        }
        if (data == null) {
          throw "Failed to download cover";
        }
        var fileType = detectFileType(data);
        var file = await openFileAsync(
          FilePath.join(path!, "cover${fileType.ext}"),
        );
        if (!_isRunning) throw StateError("Download stopped");
        if (!await file.exists()) {
          await _recordNewFile(file);
          await file.writeAsBytes(data);
        }
        return "file://${file.path}";
      }, shouldContinue: () => _isRunning);
      if (!_isRunning) {
        return;
      }
      if (res.error) {
        Log.error("Download", res.errorMessage!);
        _failWithKind(
          DownloadFailureKind.cover,
          res.errorMessage ?? 'Failed to download cover',
          statusMessage: "Error: ${res.errorMessage}",
        );
        return;
      } else {
        _cover = res.data;
        _removeFailureWhere((item) => item.kind == DownloadFailureKind.cover);
        notifyListeners();
      }
      await LocalManager().saveCurrentDownloadingTasks();
    } else {
      _removeFailureWhere((item) => item.kind == DownloadFailureKind.cover);
    }

    _images ??= {};
    _syncPlannedChapterIds();
    for (final entry in _images!.entries) {
      if (entry.value.isNotEmpty) {
        _chapterPageCounts[entry.key] = entry.value.length;
      }
    }
    _refreshTotalCount();

    final scanned = await _scanChapters();
    if (!_isRunning || generation != _prefetchGeneration) return;
    _downloadedCount = scanned.values.fold(
      0,
      (total, pages) => total + pages.length,
    );
    _message = _formatDownloadProgressMessage();
    notifyListeners();

    while (true) {
      while (_chapter < _plannedChapterIds.length) {
        final chapterId = _plannedChapterIds[_chapter];
        _currentChapterId = chapterId;
        _currentChapterOrder = _chapter + 1;

      if (_images![chapterId]?.isNotEmpty != true) {
        _message = comic!.chapters == null
            ? "Fetching image list..."
            : "Fetching image list ($_currentChapterOrder/${_plannedChapterIds.length})...";
        notifyListeners();
        final res = await _loadChapterImages(chapterId, generation);
        if (!_isRunning || generation != _prefetchGeneration) return;
        if (res.error) {
          Log.error("Download", res.errorMessage ?? 'Failed to load image list');
          _setError("Error: ${res.errorMessage}");
          return;
        }
      }

      // Prefetch upcoming chapter(s) within the configured window using a
      // single in-flight loadComicPages request per task.
      _maybePrefetchNextChapter(_chapter, generation);

      var images = _images![chapterId]!;
      final safDirPath = _currentSaveDirectoryPath();
      final chapterStaged = _useSafStaging;
      final saveTo = chapterStaged
          ? Directory(_stagingChapterDirPath(chapterId))
          : await openDirectoryAsync(safDirPath);
      if (!await saveTo.exists()) {
        if (!chapterStaged &&
            comic!.chapters != null &&
            !_createdDownloadDirectory) {
          await _recordNewDirectoryPaths([saveTo.path]);
        }
        await saveTo.create(recursive: true);
      }
      var downloadedPages =
          scanned[chapterId] ??
          await _downloadedPageIndexes(
            safDirPath,
            images.length,
            chapterId: chapterId,
          );
      if (!scanned.containsKey(chapterId)) {
        scanned[chapterId] = downloadedPages;
        _downloadedCount += downloadedPages.length;
      }
      _currentChapterTotal = images.length;
      _currentChapterDownloaded = downloadedPages.length;
      _message = _formatDownloadProgressMessage();
      notifyListeners();

      tasks.clear();
      _resetChapterMetrics();
      var skippedExisting = false;
      while (_index < images.length) {
        if (downloadedPages.contains(_index)) {
          _removeFailureWhere(
            (item) =>
                item.kind == DownloadFailureKind.page &&
                item.chapterId == chapterId &&
                item.pageIndex == _index,
          );
          _index++;
          skippedExisting = true;
          continue;
        }
        if (skippedExisting) {
          skippedExisting = false;
          _message = _formatDownloadProgressMessage();
          LocalManager().scheduleCurrentDownloadingTasksSave();
        }
        if (!_isRunning || generation != _prefetchGeneration) {
          return;
        }
        _scheduleTasks(chapterId, downloadedPages, saveTo);
        var task = tasks[_index];
        if (task == null) {
          if (!_isRunning || generation != _prefetchGeneration) return;
          continue;
        }
        await task.wait();
        if (isPaused || generation != _prefetchGeneration) {
          return;
        }
        if (task.error != null) {
          Log.error("Download", task.error.toString());
          _recordFailure(
            DownloadFailure(
              kind: DownloadFailureKind.page,
              chapterId: chapterId,
              chapterTitle: _chapterTitleFor(chapterId),
              pageIndex: task.index,
              message: task.error!,
            ),
          );
          _setError("Error: ${task.error}");
          return;
        }
        if (task.skippedError != null) {
          _chapterSkippedCount++;
          _backgroundTask?.addError(
            'Page ${task.index + 1}: ${task.skippedError}',
          );
          Log.error("Download", "Skipped image: ${task.skippedError}");
          _recordFailure(
            DownloadFailure(
              kind: DownloadFailureKind.page,
              chapterId: chapterId,
              chapterTitle: _chapterTitleFor(chapterId),
              pageIndex: task.index,
              message: task.skippedError!,
            ),
          );
        } else {
          _removeFailureWhere(
            (item) =>
                item.kind == DownloadFailureKind.page &&
                item.chapterId == chapterId &&
                item.pageIndex == task.index,
          );
        }
        _index++;
        _downloadedCount++;
        downloadedPages.add(task.index);
        _currentChapterDownloaded = downloadedPages.length;
        _message = _formatDownloadProgressMessage();
        _updateBackgroundTask();
        LocalManager().scheduleCurrentDownloadingTasksSave();
      }
      if (skippedExisting) {
        _message = _formatDownloadProgressMessage();
        LocalManager().scheduleCurrentDownloadingTasksSave();
      }
      final hasStaged =
          chapterStaged &&
          await _hasStagingFiles(_stagingChapterDirPath(chapterId));
      _finalizeChapterDownloadMetric(chapterId, staged: hasStaged);
      if (hasStaged) {
        final meta = _pendingChapterMetrics.remove(chapterId);
        if (meta != null) {
          _pendingBatchStartTime ??= meta.startTime;
          _pendingBatchDownloadMs += meta.downloadMs;
          _pendingBatchPages += meta.pages;
          _pendingBatchBytes += meta.bytes;
          _pendingBatchRetries += meta.retries;
          _pendingBatchSkipped += meta.skipped;
          if (meta.peakBps > _pendingBatchPeakBps) {
            _pendingBatchPeakBps = meta.peakBps;
          }
          _pendingBatchWriteMs.add(meta.avgWriteMs);
          _pendingBatchChapterIds.add(chapterId);
        }
        if (_pendingBatchPages >= _safBatchPageThreshold ||
            _pendingBatchBytes >= _safBatchByteThreshold) {
          try {
            await _rotateAndStartSafBatchFlush(generation);
          } catch (e) {
            _failWithKind(DownloadFailureKind.finalize, e.toString());
            return;
          }
          if (!_isRunning || generation != _prefetchGeneration) return;
        }
      }
      _index = 0;
      _chapter++;
      }

      if (_isSafPath &&
          (_pendingSafFlush != null ||
              await _hasStagingFiles(_stagingFlushingPath) ||
              await _hasStagingFiles(_stagingActivePath))) {
        _message = "Syncing to storage...";
        notifyListeners();
        try {
          await _awaitPendingSafFlush();
          if (!_isRunning || generation != _prefetchGeneration) return;
          if (await _hasStagingFiles(_stagingFlushingPath)) {
            await _flushBatchDirToSaf(
              _stagingFlushingPath,
              generation,
              label: 'resume-flushing',
              startTime: DateTime.now(),
              downloadMs: 0,
              pages: 0,
              bytes: 0,
              avgWriteMs: 0,
              p90WriteMs: 0,
              peakBps: 0,
              retries: 0,
              skipped: 0,
            );
            final error = _safFlushError;
            if (error != null) {
              _safFlushError = null;
              throw error;
            }
          }
          if (!_isRunning || generation != _prefetchGeneration) return;
          if (await _hasStagingFiles(_stagingActivePath)) {
            await _rotateAndStartSafBatchFlush(generation);
            await _awaitPendingSafFlush();
          }
        } catch (e) {
          _failWithKind(DownloadFailureKind.finalize, e.toString());
          return;
        }
      }

      final verified = await _scanChapters(includeStaging: false);
      if (!_isRunning || generation != _prefetchGeneration) return;
      if (_chapter < _plannedChapterIds.length) {
        // Chapters were appended while verifying on disk; download them before committing.
        continue;
      }
      var completionError = _downloadCompletionError(verified);
      if (completionError != null) {
        _failWithKind(
          DownloadFailureKind.finalize,
          completionError,
          statusMessage: completionError,
        );
        return;
      }
      _removeFailureWhere((item) => item.kind == DownloadFailureKind.finalize);
      _committing = true;
      break;
    }

    try {
      await LocalManager().completeTask(this);
      await _deleteDownloadInfo();
      if (_isSafPath) {
        await Directory(_stagingRootPath).deleteIgnoreError(recursive: true);
      }
    } catch (e, s) {
      Log.error("Download", e.toString(), s);
      _failWithKind(DownloadFailureKind.finalize, e.toString());
      return;
    } finally {
      _committing = false;
    }
    _isRunning = false;
    stopRecorder();
  }

  @override
  void onNextSecond(Timer t) {
    notifyListeners();
    super.onNextSecond(t);
  }

  void _setError(String message) {
    _safCopyCancelled = true;
    _prefetchGeneration++;
    _activeImageListRequest = null;
    _activeImageListChapterId = null;
    _isRunning = false;
    _isError = true;
    _message = message;
    notifyListeners();
    stopRecorder();
    LocalManager().saveCurrentDownloadingTasks();
    LocalManager().scheduleDownloads();
  }

  @override
  int get speed => currentSpeed;

  @override
  String get title => comic?.title ?? comicTitle ?? "Loading...";

  @override
  Map<String, dynamic> toJson() {
    return {
      "type": "ImagesDownloadTask",
      "source": source.key,
      "comicId": comicId,
      "comic": comic?.toJson(),
      "chapters": _chapters,
      "plannedChapterIds": _plannedChapterIds,
      "chapterPageCounts": _chapterPageCounts,
      "failures": _failures.map((e) => e.toJson()).toList(),
      "manualPaused": _manualPaused,
      "isError": _isError,
      "message": _message,
      "path": path,
      "createdDirectory": _createdDownloadDirectory,
      "owner": _ownerToken,
      "createdFiles": _createdFiles.toList(),
      "createdDirectories": _createdDirectories.toList(),
      "cover": _cover,
      "images": _images,
      "downloadedCount": _downloadedCount,
      "skippedImageCount": _skippedImageCount,
      "totalCount": _totalCount,
      "index": _index,
      "chapter": _chapter,
    };
  }

  static ImagesDownloadTask? fromJson(Map<String, dynamic> json) {
    if (json["type"] != "ImagesDownloadTask") {
      return null;
    }

    Map<String, List<String>>? images;
    if (json["images"] != null) {
      images = {};
      for (var entry in json["images"].entries) {
        images[entry.key] = List<String>.from(entry.value);
      }
    }

    final pageCounts = <String, int>{};
    final rawCounts = json["chapterPageCounts"];
    if (rawCounts is Map) {
      for (final entry in rawCounts.entries) {
        if (entry.key is String && entry.value is num) {
          pageCounts[entry.key as String] = (entry.value as num).toInt();
        }
      }
    }
    if (images != null) {
      for (final entry in images.entries) {
        pageCounts.putIfAbsent(entry.key, () => entry.value.length);
      }
    }

    final planned = <String>[];
    final rawPlanned = json["plannedChapterIds"];
    if (rawPlanned is List) {
      planned.addAll(rawPlanned.whereType<String>());
    } else if (images != null && images.isNotEmpty) {
      planned.addAll(images.keys);
    }

    final restoredFailures = <DownloadFailure>[];
    final rawFailures = json["failures"];
    if (rawFailures is List) {
      for (final item in rawFailures) {
        final parsed = DownloadFailure.fromJson(item);
        if (parsed != null) restoredFailures.add(parsed);
      }
    }

    final source = ComicSource.find(json["source"]);
    if (source == null) return null;
    final task = ImagesDownloadTask(
        source: source,
        comicId: json["comicId"],
        comic: json["comic"] == null
            ? null
            : ComicDetails.fromJson(json["comic"]),
        chapters: ListOrNull.from(json["chapters"]),
      )
      ..path = DownloadTask.restoreManagedPath(json["path"])
      .._ownerToken = json["owner"] as String?
      .._createdDownloadDirectory =
          json["createdDirectory"] == true && json["owner"] != null
      .._createdFiles.addAll(
        List<String>.from(json["createdFiles"] ?? const []),
      )
      .._createdDirectories.addAll(
        List<String>.from(json["createdDirectories"] ?? const []),
      )
      .._cover = json["cover"]
      .._images = images
      .._plannedChapterIds = planned
      .._chapterPageCounts = pageCounts
      .._downloadedCount = json["downloadedCount"] ?? 0
      .._skippedImageCount = json["skippedImageCount"] ?? 0
      .._totalCount = json["totalCount"] ?? 0
      .._index = json["index"] ?? 0
      .._chapter = json["chapter"] ?? 0
      .._manualPaused = json["manualPaused"] == true
      .._isError = json["isError"] == true;
    if (task._isError && json["message"] is String) {
      task._message = json["message"] as String;
    }
    task._failures.addAll(restoredFailures);
    return task;
  }

  @override
  bool get isError => _isError;

  @override
  bool get isCancelling => _cancelled;

  @override
  bool get isPaused => !_isRunning;

  @override
  LocalComic toLocalComic() {
    return LocalComic(
      id: comic!.id,
      title: title,
      subtitle: comic!.subTitle ?? '',
      tags: comic!.tags.entries.expand((e) {
        return e.value.map((v) => "${e.key}:$v");
      }).toList(),
      directory: Directory(path!).name,
      chapters: comic!.chapters,
      cover: File(_cover!.split("file://").last).name,
      comicType: ComicType(source.key.hashCode),
      downloadedChapters: _verifiedChapters,
      createdAt: DateTime.now(),
    );
  }

  @override
  bool operator ==(Object other) {
    if (other is ImagesDownloadTask) {
      return other.comicId == comicId && other.source.key == source.key;
    }
    return false;
  }

  @override
  int get hashCode => Object.hash(comicId, source.key);
}

@visibleForTesting
bool forceSafPathForTest = false;

@visibleForTesting
int downloadRetryAttemptsForTest = 6;

@visibleForTesting
Duration Function(int attempt)? downloadRetryDelayForTest;

Future<Res<T>> _runWithRetry<T>(
  Future<T> Function() task, {
  int? retry,
  bool Function()? shouldContinue,
}) async {
  final attempts = retry ?? downloadRetryAttemptsForTest;
  for (var i = 0; i < attempts; i++) {
    if (shouldContinue != null && !shouldContinue()) {
      return const Res.error("Canceled");
    }
    try {
      return Res(await task());
    } catch (e) {
      if (i == attempts - 1) {
        return Res.error(formatUserError(e));
      }
      final delay =
          downloadRetryDelayForTest?.call(i) ??
          Duration(seconds: (i + 1).clamp(1, 30));
      await Future.delayed(delay);
    }
  }
  throw UnimplementedError();
}

class _ImageDownloadWrapper {
  final ImagesDownloadTask task;

  final String chapter;

  final int index;

  final String image;

  final Directory saveTo;

  _ImageDownloadWrapper(
    this.task,
    this.chapter,
    this.image,
    this.saveTo,
    this.index,
  ) {
    start();
  }

  bool isComplete = false;

  String? error;

  String? skippedError;

  bool isCancelled = false;

  void cancel() {
    isCancelled = true;
    var pendingWrite = _pendingWrite;
    if (pendingWrite == null) {
      _completeWaiters();
    } else {
      unawaited(pendingWrite.catchError((_) {}).whenComplete(_completeWaiters));
    }
  }

  var completers = <Completer<_ImageDownloadWrapper>>[];

  var retry = 6;

  Future<void>? _pendingWrite;

  void _completeWaiters() {
    for (var c in completers) {
      if (!c.isCompleted) {
        c.complete(this);
      }
    }
    completers.clear();
  }

  void start() async {
    int lastBytes = 0;
    try {
      await for (var p in ImageDownloader.loadComicImageUnwrapped(
        image,
        task.source.key,
        task.comicId,
        chapter,
        cacheResult: false,
      )) {
        if (isCancelled) {
          return;
        }
        task.onData(p.currentBytes - lastBytes);
        lastBytes = p.currentBytes;
        if (p.imageBytes != null) {
          var fileType = detectFileType(p.imageBytes!);
          final name = '$index${fileType.ext}';
          final bytes = p.imageBytes!;
          final parent = saveTo;
          final known = task._existingSafPages[parent.path];
          final checkMarker =
              task._failedPageIndexes[parent.path]?.contains(index) ?? true;
          Future<void> writePage() async {
            if (fileType.ext.length > 1 &&
                parent is AndroidDirectory &&
                task._createdDownloadDirectory &&
                !checkMarker &&
                known != null &&
                !known.contains(name)) {
              await parent.writeNewPage(
                name,
                bytes,
                concurrency: task._safDirectWriteThreads,
              );
              known.add(name);
              return;
            }
            final isStagedDir =
                !parent.path.startsWith('android://') && task._isSafPath;
            final file = await openFileAsync(FilePath.join(parent.path, name));
            if (!isStagedDir) {
              await task._recordNewFile(file);
            }
            await writeDownloadedPage(
              file,
              index,
              bytes,
              checkMarker: checkMarker,
            );
          }

          final writeSw = Stopwatch()..start();
          final pendingWrite = writePage();
          _pendingWrite = pendingWrite;
          try {
            await pendingWrite;
          } finally {
            writeSw.stop();
            _pendingWrite = null;
          }
          task._recordPageMetric(
            bytes.length,
            writeSw.elapsedMicroseconds / 1000.0,
          );
          if (isCancelled) {
            _completeWaiters();
            return;
          }
          isComplete = true;
          _completeWaiters();
        }
      }
    } catch (e, s) {
      if (isCancelled) {
        _completeWaiters();
        return;
      }
      Log.error("Download", e.toString(), s);
      task._chapterRetryCount++;
      retry--;
      if (retry > 0) {
        unawaited(
          Future.delayed(Duration(seconds: _retryDelaySeconds())).then((_) {
            if (!isCancelled) {
              start();
            }
          }),
        );
        return;
      }
      try {
        _pendingWrite = task._writeSkippedImagePlaceholder(saveTo, index, e);
        await _pendingWrite;
        _pendingWrite = null;
        skippedError = e.toString();
        isComplete = true;
      } catch (writeError, stackTrace) {
        Log.error("Download", writeError.toString(), stackTrace);
        error = "$e\nFailed to write skipped image placeholder: $writeError";
      }
      _completeWaiters();
    }
  }

  int _retryDelaySeconds() {
    var usedRetries = 6 - retry;
    return usedRetries.clamp(1, 30);
  }

  Future<_ImageDownloadWrapper> wait() {
    if (isComplete || error != null || (isCancelled && _pendingWrite == null)) {
      return Future.value(this);
    }
    var c = Completer<_ImageDownloadWrapper>();
    completers.add(c);
    return c.future;
  }
}

abstract mixin class _TransferSpeedMixin {
  int _bytesSinceLastSecond = 0;

  int _currentSpeed = 0;

  int get currentSpeed => _currentSpeed;

  Timer? timer;

  void onData(int length) {
    if (timer == null) return;
    if (length < 0) {
      return;
    }
    _bytesSinceLastSecond += length;
  }

  void onNextSecond(Timer t) {
    _currentSpeed = _bytesSinceLastSecond;
    _bytesSinceLastSecond = 0;
  }

  void runRecorder() {
    if (timer != null) {
      timer!.cancel();
    }
    _bytesSinceLastSecond = 0;
    timer = Timer.periodic(const Duration(seconds: 1), onNextSecond);
  }

  void stopRecorder() {
    timer?.cancel();
    timer = null;
    _currentSpeed = 0;
    _bytesSinceLastSecond = 0;
  }
}

class ArchiveDownloadTask extends DownloadTask {
  final String archiveUrl;

  final ComicDetails comic;

  late ComicSource source;

  /// Download comic by archive url
  ///
  /// Currently only support zip file and comics without chapters
  ArchiveDownloadTask(this.archiveUrl, this.comic) {
    source = ComicSource.find(comic.sourceKey)!;
  }

  FileDownloader? _downloader;
  Future<void>? _extracting;

  bool _createdDownloadDirectory = false;

  String get _taskKey {
    var hash = 0x811c9dc5;
    for (final codeUnit in '$id:${comicType.value}:$archiveUrl'.codeUnits) {
      hash ^= codeUnit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    return hash.toRadixString(16);
  }

  File get _archiveFile =>
      File(FilePath.join(App.dataPath, 'archive_downloading_$_taskKey.zip'));

  File get _archiveStatusFile => File('${_archiveFile.path}.download');

  String _message = "Fetching comic info...";

  bool _isRunning = false;

  bool _isError = false;

  void _setError(String message) {
    _isRunning = false;
    _isError = true;
    _message = message;
    notifyListeners();
    Log.error("Download", message);
    LocalManager().scheduleDownloads();
  }

  Future<void> _cleanupCreatedDirectory() async {
    final downloadPath = path;
    if (!_createdDownloadDirectory || downloadPath == null) return;
    if (LocalManager().isManagedPath(downloadPath)) {
      await Directory(downloadPath).deleteIgnoreError(recursive: true);
    }
    path = null;
    _createdDownloadDirectory = false;
  }

  @override
  void cancel() async {
    _requestBackgroundCancellation();
    _isRunning = false;
    try {
      await _downloader?.stop();
      try {
        await _extracting;
      } catch (_) {
        // The extraction task reports its own error; cancellation still owns
        // the cleanup that follows.
      }
      if (_createdDownloadDirectory &&
          path != null &&
          LocalManager().isManagedPath(path!)) {
        await Directory(path!).deleteIgnoreError(recursive: true);
      }
      await _archiveFile.deleteIgnoreError();
      await _archiveStatusFile.deleteIgnoreError();
      await Directory(
        FilePath.join(App.cachePath, 'archive_staging_$_taskKey'),
      ).deleteIgnoreError(recursive: true);
      path = null;
      LocalManager().removeTask(this);
    } catch (error) {
      _backgroundTask?.addError(error.toString());
      rethrow;
    } finally {
      _finishBackgroundCancellation();
    }
  }

  @override
  String get sourceKey => source.key;

  @override
  ComicType get comicType => ComicType(source.key.hashCode);

  @override
  String? get cover => comic.cover;

  @override
  String get id => comic.id;

  @override
  bool get isError => _isError;

  @override
  Future<void> retryAllFailures({bool startImmediately = true}) async {
    _isError = false;
    _manualPaused = false;
    notifyListeners();
    if (startImmediately) {
      LocalManager().startTaskManually(this);
    }
  }

  @override
  bool get isPaused => !_isRunning;

  @override
  String get message => _message;

  int _currentBytes = 0;

  int _expectedBytes = 0;

  int _speed = 0;

  @override
  void pause() {
    _resumeRequested = false;
    _isRunning = false;
    _message = "Paused";
    _downloader?.stop();
    notifyListeners();
  }

  @override
  double get progress =>
      _expectedBytes == 0 ? 0 : _currentBytes / _expectedBytes;

  @override
  int get completedUnits => _currentBytes;
  @override
  int? get totalUnits => _expectedBytes > 0 ? _expectedBytes : null;

  @override
  void resume() {
    _runSerialized(_resume, _setError);
  }

  Future<void> _resume() async {
    if (_isRunning) {
      return;
    }
    _isError = false;
    _manualPaused = false;
    _isRunning = true;
    _message = "Downloading...";
    trackBackgroundTask();
    notifyListeners();

    if (path == null) {
      var dir = await LocalManager().findValidDirectory(
        comic.id,
        comicType,
        comic.title,
      );
      final existed = await dir.exists();
      if (!existed) {
        try {
          await dir.create();
        } catch (e) {
          _setError("Error: $e");
          return;
        }
      }
      path = dir.path;
      _createdDownloadDirectory = !existed;
    }

    if (path == null || !LocalManager().isManagedPath(path!)) {
      _setError("Error: Download path is outside local storage");
      return;
    }

    final archiveFile = _archiveFile;

    Log.info("Download", "Downloading ${MyLogInterceptor.safeUrl(archiveUrl)}");

    _downloader = FileDownloader(archiveUrl, archiveFile.path);

    bool isDownloaded = false;

    try {
      await for (var status in _downloader!.start()) {
        _currentBytes = status.downloadedBytes;
        _expectedBytes = status.totalBytes;
        _message =
            "${bytesToReadableString(_currentBytes)}/${bytesToReadableString(_expectedBytes)}";
        _speed = status.bytesPerSecond;
        isDownloaded = status.isFinished;
        notifyListeners();
      }
    } catch (e) {
      await _cleanupCreatedDirectory();
      _setError("Error: $e");
      return;
    }

    if (!_isRunning) {
      return;
    }

    if (!isDownloaded) {
      await _cleanupCreatedDirectory();
      _setError("Error: Download failed");
      return;
    }

    try {
      _message = 'Extracting archive...';
      notifyListeners();
      final extracting = _extractArchive(archiveFile.path, path!, _taskKey);
      _extracting = extracting;
      await extracting;
    } catch (e) {
      await _cleanupCreatedDirectory();
      _setError("Failed to extract archive: $e");
      return;
    } finally {
      _extracting = null;
    }

    if (!_isRunning) return;
    await archiveFile.deleteIgnoreError();

    await LocalManager().completeTask(this);
    _isRunning = false;
  }

  static Future<void> _extractArchive(
    String archive,
    String outDir,
    String taskKey,
  ) async {
    if (!LocalManager().isManagedPath(outDir)) {
      throw const FileSystemException(
        'Refusing to publish archive outside local storage',
      );
    }
    final staging = Directory(
      FilePath.join(App.cachePath, 'archive_staging_$taskKey'),
    );
    try {
      await ArchiveSecurity.extract(File(archive), staging);
      await copyDirectoryIsolate(staging, Directory(outDir));
    } finally {
      await staging.deleteIgnoreError(recursive: true);
    }
  }

  @override
  int get speed => _speed;

  @override
  String get title => comic.title;

  @override
  Map<String, dynamic> toJson() {
    return {
      "type": "ArchiveDownloadTask",
      "archiveUrl": archiveUrl,
      "comic": comic.toJson(),
      "path": path,
      "manualPaused": _manualPaused,
    };
  }

  static ArchiveDownloadTask? fromJson(Map<String, dynamic> json) {
    if (json["type"] != "ArchiveDownloadTask") {
      return null;
    }
    final comic = ComicDetails.fromJson(json["comic"]);
    if (ComicSource.find(comic.sourceKey) == null) return null;
    return ArchiveDownloadTask(json["archiveUrl"], comic)
      ..path = DownloadTask.restoreManagedPath(json["path"])
      .._manualPaused = json["manualPaused"] == true;
  }

  String _findCover() {
    var files = Directory(path!).listSync();
    for (var f in files) {
      if (f.name.startsWith('cover')) {
        return f.name;
      }
    }
    files.sort((a, b) {
      return a.name.compareTo(b.name);
    });
    return files.first.name;
  }

  @override
  LocalComic toLocalComic() {
    return LocalComic(
      id: comic.id,
      title: title,
      subtitle: comic.subTitle ?? '',
      tags: comic.tags.entries.expand((e) {
        return e.value.map((v) => "${e.key}:$v");
      }).toList(),
      directory: Directory(path!).name,
      chapters: null,
      cover: _findCover(),
      comicType: ComicType(source.key.hashCode),
      downloadedChapters: [],
      createdAt: DateTime.now(),
    );
  }
}
