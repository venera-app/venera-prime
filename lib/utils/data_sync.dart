import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import 'package:venera/components/components.dart';
import 'package:venera/components/window_frame.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/background_tasks.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/network/app_dio.dart';
import 'package:venera/utils/data.dart';
import 'package:venera/utils/error_message.dart';
import 'package:webdav_client/webdav_client.dart' hide File;
import 'package:webdav_client/webdav_client.dart' as webdav show File;
import 'package:venera/utils/translations.dart';

import 'io.dart';

final _backupNamePattern = RegExp(r'^(\d+)-(\d+)(?:-(.+))?\.venera$');
final _uniqueBackupNamePattern = RegExp(
  r'^\d+-\d+-\d{20}-[0-9a-f]{32}\.venera$',
);

@visibleForTesting
int compareBackupNames(String a, String b) {
  final left = _backupNamePattern.firstMatch(a);
  final right = _backupNamePattern.firstMatch(b);
  if (left == null || right == null) {
    if (left != null) return 1;
    if (right != null) return -1;
    return a.compareTo(b);
  }
  // Revisions advance past the remote maximum; device clocks can move back.
  for (final group in [2, 1]) {
    final result = BigInt.parse(
      left[group]!,
    ).compareTo(BigInt.parse(right[group]!));
    if (result != 0) return result;
  }
  return (left[3] ?? '').compareTo(right[3] ?? '');
}

@visibleForTesting
int nextBackupVersion(int currentVersion, Iterable<String> existingNames) {
  var version = currentVersion;
  for (final name in existingNames) {
    final match = _backupNamePattern.firstMatch(name);
    final remoteVersion = int.tryParse(match?[2] ?? '');
    if (remoteVersion != null && remoteVersion > version) {
      version = remoteVersion;
    }
  }
  return version + 1;
}

@visibleForTesting
List<String> backupFilesToPrune({
  required Iterable<String> existingNames,
  required String dayPrefix,
  required String uploadedFilename,
}) {
  final uploadedVersion = _backupNamePattern.firstMatch(uploadedFilename)?[2];
  final obsoleteForDay = existingNames.where((name) {
    final match = _backupNamePattern.firstMatch(name);
    // Keep concurrent snapshots with the same counter and newer backups
    // that another device may have published while this upload was running.
    return name.startsWith(dayPrefix) &&
        match != null &&
        uploadedVersion != null &&
        BigInt.parse(match[2]!) < BigInt.parse(uploadedVersion);
  }).toList();
  final remainingFiles = existingNames
      .where(
        (name) => name != uploadedFilename && !obsoleteForDay.contains(name),
      )
      .toList();
  final excessCount = remainingFiles.length + 1 - 10;
  if (excessCount > 0) {
    remainingFiles.sort(compareBackupNames);
    obsoleteForDay.addAll(remainingFiles.take(excessCount));
  }
  return obsoleteForDay;
}

class DataSync with ChangeNotifier {
  DataSync._() {
    if (isEnabled) {
      downloadData();
    }
    LocalFavoritesManager().addListener(onDataChanged);
    if (App.isDesktop) {
      Future.delayed(const Duration(seconds: 1), () {
        final context = App.rootNavigatorKey.currentContext;
        if (context == null || !context.mounted) return;
        var controller = WindowFrame.of(context);
        controller.addCloseListener(_handleWindowClose);
      });
    }
  }

  void onDataChanged() {
    if (isEnabled && !_isRestoringBackup) {
      uploadData();
    }
  }

  bool _handleWindowClose() {
    if (_isUploading) {
      _showWindowCloseDialog();
      return false;
    }
    return true;
  }

  void _showWindowCloseDialog() async {
    showLoadingDialog(
      App.rootContext,
      cancelButtonText: "Shut Down".tl,
      trackTask: false,
      onCancel: () => exit(0),
      barrierDismissible: false,
      message: "Uploading data...".tl,
    );
    while (_isUploading) {
      await Future.delayed(const Duration(milliseconds: 50));
    }
    exit(0);
  }

  static DataSync? instance;

  factory DataSync() => instance ?? (instance = DataSync._());

  bool _isDownloading = false;
  bool _isRestoringBackup = false;

  bool get isDownloading => _isDownloading;

  bool _isUploading = false;

  bool get isUploading => _isUploading;

  bool _haveWaitingTask = false;

  // At most one trailing upload is retained while another transfer runs.
  // A manual request promotes that batch and waits for its actual result.
  Future<Res<bool>>? _pendingUpload;
  bool _pendingUploadForced = false;
  bool _pendingUploadAllowOverwriteNewer = false;

  /// Minimum interval between consecutive automatic uploads.
  /// Prevents high-frequency runtime writes (e.g. comic source JS `saveData`
  /// during API calls or post-restore `init()`) from flooding WebDAV.
  @visibleForTesting
  static Duration automaticUploadCooldown = const Duration(seconds: 5);

  DateTime? _cooldownStartedAt;
  DateTime? _lastAutomaticRequestAt;
  Completer<void>? _cooldownWake;

  int _automaticUploadBatches = 0;
  bool _batchChanged = false;

  /// Runs [action] inside [batchAutomaticUploads] when [DataSync] has been
  /// initialized, coalescing any automatic sync triggers into at most one upload.
  static Future<T> runBatched<T>(FutureOr<T> Function() action) async {
    final sync = instance;
    if (sync == null) {
      return await action();
    }
    return sync.batchAutomaticUploads(() async => await action());
  }

  Duration _remainingCooldown({DateTime? pendingSince}) {
    final cooldown = automaticUploadCooldown;
    if (cooldown <= Duration.zero) return Duration.zero;
    final now = DateTime.now();
    var remaining = Duration.zero;
    if (_cooldownStartedAt != null) {
      final elapsed = now.difference(_cooldownStartedAt!);
      if (elapsed < cooldown) {
        remaining = cooldown - elapsed;
      }
    }
    if (pendingSince != null && _lastAutomaticRequestAt != null) {
      final maxWait = cooldown * 2;
      final waited = now.difference(pendingSince);
      if (waited < maxWait) {
        final quietWindow = cooldown <= const Duration(seconds: 3)
            ? Duration(milliseconds: cooldown.inMilliseconds ~/ 3)
            : const Duration(milliseconds: 1500);
        final quietElapsed = now.difference(_lastAutomaticRequestAt!);
        if (quietElapsed < quietWindow) {
          var quietRemaining = quietWindow - quietElapsed;
          final maxExtra = maxWait - waited;
          if (quietRemaining > maxExtra) {
            quietRemaining = maxExtra;
          }
          if (quietRemaining > remaining) {
            remaining = quietRemaining;
          }
        }
      }
    }
    return remaining;
  }

  void _wakePendingCooldown() {
    final wake = _cooldownWake;
    if (wake != null && !wake.isCompleted) {
      wake.complete();
    }
  }

  /// Source requests can persist tokens while a folder is being checked.
  /// Keep those changes local until all overlapping checks have finished.
  Future<T> batchAutomaticUploads<T>(Future<T> Function() action) async {
    _automaticUploadBatches++;
    try {
      return await action();
    } finally {
      _automaticUploadBatches--;
      if (_automaticUploadBatches == 0 && _batchChanged) {
        _batchChanged = false;
        unawaited(uploadData());
      }
    }
  }

  bool get uploadQueued => _pendingUpload != null;

  String? _lastError;

  String? get lastError => _lastError;

  bool get isConfigured => _validateConfig()?.isNotEmpty == true;

  bool get isEnabled {
    var autoSync = appdata.implicitData['webdavAutoSync'] ?? false;
    return autoSync == true && isConfigured;
  }

  List<String>? _validateConfig() {
    var config = appdata.settings['webdav'];
    if (config is! List) {
      return null;
    }
    if (config.isEmpty) {
      return [];
    }
    if (config.length != 3 || config.whereType<String>().length != 3) {
      return null;
    }
    return List.from(config);
  }

  String _targetKey(List<String> config) =>
      sha256.convert(utf8.encode(jsonEncode(config))).toString();

  String _remoteIdentity(webdav.File file) => jsonEncode([
    file.name,
    if (!_uniqueBackupNamePattern.hasMatch(file.name!)) ...[
      file.eTag,
      file.mTime?.toUtc().toIso8601String(),
      file.size,
    ],
  ]);

  void _rememberBackup(List<String> config, String name, String identity) {
    appdata.implicitData['webdavLastBackup'] = {
      'target': _targetKey(config),
      'name': name,
      'identity': identity,
    };
    appdata.writeImplicitData();
  }

  static bool isRemoteNewerError(String? message) =>
      message != null && message.startsWith(remoteNewerPrefix);

  static const String remoteNewerPrefix = remoteNewerBackupPrefix;

  Future<Res<bool>> uploadData({
    bool force = false,
    bool allowOverwriteNewer = false,
  }) {
    // Gate every automatic caller before exporting, incrementing dataVersion,
    // notifying listeners, or retaining a pending task.
    if (!force && (_isRestoringBackup || !isEnabled)) {
      return Future.value(const Res(true));
    }
    if (!force && _automaticUploadBatches > 0) {
      _batchChanged = true;
      return Future.value(const Res(true));
    }
    if (!force) {
      _lastAutomaticRequestAt = DateTime.now();
    }
    if (_pendingUpload != null) {
      _pendingUploadForced |= force;
      _pendingUploadAllowOverwriteNewer |= allowOverwriteNewer;
      if (force) {
        _wakePendingCooldown();
      }
      return _pendingUpload!;
    }
    final needCooldown = !force && _remainingCooldown() > Duration.zero;
    if (isUploading || isDownloading || needCooldown) {
      final completion = Completer<Res<bool>>();
      _pendingUpload = completion.future;
      _pendingUploadForced = force;
      _pendingUploadAllowOverwriteNewer = allowOverwriteNewer;
      notifyListeners();
      unawaited(_runPendingUpload(completion));
      return completion.future;
    }
    return _uploadDataNow(
      force: force,
      allowOverwriteNewer: allowOverwriteNewer,
    );
  }

  Future<void> _runPendingUpload(Completer<Res<bool>> completion) async {
    try {
      final pendingSince = DateTime.now();
      while (true) {
        while (isUploading || isDownloading) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        if (!_pendingUploadForced) {
          if (_isRestoringBackup || !isEnabled || _automaticUploadBatches > 0) {
            break;
          }
          final remaining = _remainingCooldown(pendingSince: pendingSince);
          if (remaining > Duration.zero) {
            final wake = Completer<void>();
            _cooldownWake = wake;
            try {
              await Future.any([
                Future<void>.delayed(remaining),
                wake.future,
              ]);
            } finally {
              if (identical(_cooldownWake, wake)) {
                _cooldownWake = null;
              }
            }
            continue;
          }
        }
        break;
      }
      final force = _pendingUploadForced;
      final allowOverwriteNewer = _pendingUploadAllowOverwriteNewer;
      _pendingUpload = null;
      _pendingUploadForced = false;
      _pendingUploadAllowOverwriteNewer = false;
      // Recheck the switch: it may have been turned off during the transfer.
      final result = uploadData(
        force: force,
        allowOverwriteNewer: allowOverwriteNewer,
      );
      notifyListeners();
      completion.complete(await result);
    } catch (error, stack) {
      // A new batch may already have queued behind the transfer we awaited.
      completion.completeError(error, stack);
    }
  }

  Future<Res<bool>> _uploadDataNow({
    bool force = false,
    bool allowOverwriteNewer = false,
  }) async {
    _isUploading = true;
    _lastError = null;
    final task = BackgroundTasks.instance.start(
      'webdav-upload',
      'WebDAV upload',
    );
    task.update(completed: 0, total: 3, message: 'Preparing backup');
    notifyListeners();
    try {
      var config = _validateConfig();
      if (config == null) {
        final message = formatUserError('Invalid WebDAV configuration');
        _lastError = message;
        return Res.error(message);
      }
      if (config.isEmpty) {
        task.update(message: 'WebDAV is not configured');
        return const Res(true);
      }
      String url = config[0];
      String user = config[1];
      String pass = config[2];

      var client =
          newClient(url, user: user, password: pass, adapter: RHttpAdapter())
            ..setConnectTimeout(15000)
            ..setSendTimeout(60000)
            ..setReceiveTimeout(60000);

      File? backupFile;
      final previousVersion = appdata.settings['dataVersion'] as int;
      int? uploadingVersion;
      var uploaded = false;
      try {
        var files = await client.readDir('/');
        files = files
            .where(
              (e) => e.isDir != true && e.name?.endsWith('.venera') == true,
            )
            .toList();
        int? maxRemoteVersion;
        for (final file in files) {
          final match = _backupNamePattern.firstMatch(file.name!);
          final remoteVersion = int.tryParse(match?[2] ?? '');
          if (remoteVersion != null &&
              (maxRemoteVersion == null || remoteVersion > maxRemoteVersion)) {
            maxRemoteVersion = remoteVersion;
          }
        }
        if (!allowOverwriteNewer &&
            maxRemoteVersion != null &&
            maxRemoteVersion > previousVersion) {
          final detail = 'v$maxRemoteVersion > local v$previousVersion';
          final msg = '$remoteNewerPrefix$detail';
          Log.warning(
            'Upload Data',
            'Blocked upload because remote backup is newer ($msg).',
          );
          if (force) {
            task.update(message: 'Remote backup is newer ($detail)');
            return Res.error(msg);
          }
          _lastError = trUserError(
            'Remote backup is newer (@detail). Download first or upload manually.',
            {'detail': detail},
          );
          return const Res(true);
        }
        uploadingVersion = nextBackupVersion(
          previousVersion,
          files.map((file) => file.name!),
        );
        appdata.settings['dataVersion'] = uploadingVersion;
        await appdata.saveData(false);
        var data = await exportAppData(true);
        backupFile = data;
        task.update(completed: 1, message: 'Uploading backup');
        var time = (DateTime.now().millisecondsSinceEpoch ~/ 86400000)
            .toString();
        var filename = time;
        filename += '-';
        filename += appdata.settings['dataVersion'].toString();
        filename +=
            '-${DateTime.now().microsecondsSinceEpoch.toString().padLeft(20, '0')}';
        filename += '-${const Uuid().v4().replaceAll('-', '')}.venera';
        await client.write(filename, await data.readAsBytes());
        uploaded = true;
        _rememberBackup(config, filename, jsonEncode([filename]));
        task.update(completed: 2, message: 'Cleaning old backups');
        Log.info("Upload Data", "Data uploaded successfully");
        // Keep the previous backup until the new remote file is safely written.
        try {
          final namesToPrune = backupFilesToPrune(
            existingNames: files.map((file) => file.name!).toList(),
            dayPrefix: '$time-',
            uploadedFilename: filename,
          );
          for (final name in namesToPrune) {
            await client.remove(name);
          }
        } catch (e, s) {
          final formatted = formatUserError(e);
          task.addError(
            'Uploaded backup but failed to prune old backups: $formatted',
          );
          Log.error(
            "Upload Data",
            "Uploaded backup but failed to prune old backups: $e",
            s,
          );
        }
        task.update(completed: 3, message: 'Backup uploaded');
        return const Res(true);
      } catch (e, s) {
        Log.error("Upload Data", e, s);
        final message = formatUserError(e);
        _lastError = message;
        return Res.error(message);
      } finally {
        if (!uploaded &&
            uploadingVersion != null &&
            appdata.settings['dataVersion'] == uploadingVersion) {
          appdata.settings['dataVersion'] = previousVersion;
          await appdata.saveData(false);
        }
        await backupFile?.deleteIgnoreError();
      }
    } catch (error) {
      task.fail(error);
      rethrow;
    } finally {
      if (_lastError != null) {
        task.fail(_lastError!);
      } else {
        task.finish();
      }
      _cooldownStartedAt = DateTime.now();
      _isUploading = false;
      notifyListeners();
    }
  }

  Future<Res<bool>> downloadData() async {
    if (_haveWaitingTask) return const Res(true);
    while (isDownloading || isUploading) {
      _haveWaitingTask = true;
      await Future.delayed(const Duration(milliseconds: 100));
    }
    _haveWaitingTask = false;
    _isDownloading = true;
    _lastError = null;
    final task = BackgroundTasks.instance.start(
      'webdav-download',
      'WebDAV download',
    );
    task.update(completed: 0, total: 3, message: 'Checking remote backups');
    notifyListeners();
    try {
      var config = _validateConfig();
      if (config == null) {
        final message = formatUserError('Invalid WebDAV configuration');
        _lastError = message;
        return Res.error(message);
      }
      if (config.isEmpty) {
        task.update(message: 'WebDAV is not configured');
        return const Res(true);
      }
      String url = config[0];
      String user = config[1];
      String pass = config[2];

      var client =
          newClient(url, user: user, password: pass, adapter: RHttpAdapter())
            ..setConnectTimeout(15000)
            ..setSendTimeout(60000)
            ..setReceiveTimeout(60000);

      Directory? downloadDirectory;
      try {
        var files = await client.readDir('/');
        files = files
            .where(
              (e) => e.isDir != true && e.name?.endsWith('.venera') == true,
            )
            .toList();
        files.sort((a, b) => compareBackupNames(b.name!, a.name!));
        var file = files.firstOrNull;
        if (file == null) {
          throw 'No data file found';
        }
        final identity = _remoteIdentity(file);
        final hasStableIdentity =
            _uniqueBackupNamePattern.hasMatch(file.name!) ||
            file.eTag?.isNotEmpty == true ||
            file.mTime != null;
        final lastBackup = appdata.implicitData['webdavLastBackup'];
        if (lastBackup is Map && lastBackup['target'] == _targetKey(config)) {
          final lastName = lastBackup['name'];
          if ((hasStableIdentity && lastBackup['identity'] == identity) ||
              (lastName is String &&
                  compareBackupNames(file.name!, lastName) < 0)) {
            Log.info("Data Sync", 'No new data to download');
            task.update(completed: 3, message: 'No new data to download');
            return const Res(true);
          }
        }
        Log.info("Data Sync", "Downloading data from WebDAV server");
        task.update(completed: 1, message: 'Downloading backup');
        downloadDirectory = await Directory(
          App.cachePath,
        ).createTemp('webdav-');
        var localFile = File(
          FilePath.join(downloadDirectory.path, 'backup.venera'),
        );
        await client.read2File(file.name!, localFile.path);
        task.update(completed: 2, message: 'Restoring backup');
        // Opening the restored databases emits change notifications. They are
        // remote changes, so must not immediately publish the backup again.
        _isRestoringBackup = true;
        late List<String> skippedSources;
        try {
          skippedSources = await importAppData(localFile, sync: true);
        } finally {
          _isRestoringBackup = false;
          _cooldownStartedAt = DateTime.now();
        }
        _rememberBackup(config, file.name!, identity);
        task.update(
          completed: 3,
          message: skippedSources.isEmpty
              ? 'Backup restored'
              : 'Backup restored. Skipped empty source scripts: @files'
                    .tlParams({'files': skippedSources.join('\n')}),
        );
        Log.info("Data Sync", "Data downloaded successfully");
        return const Res(true);
      } catch (e, s) {
        Log.error("Data Sync", e, s);
        final message = formatUserError(e);
        _lastError = message;
        return Res.error(message);
      } finally {
        await downloadDirectory?.deleteIgnoreError(recursive: true);
      }
    } catch (error) {
      task.fail(error);
      rethrow;
    } finally {
      if (_lastError != null) {
        task.fail(_lastError!);
      } else {
        task.finish();
      }
      _isDownloading = false;
      notifyListeners();
    }
  }
}
