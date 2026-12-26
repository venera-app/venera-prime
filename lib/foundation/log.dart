import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/utils/ext.dart';
import 'package:venera/utils/io.dart';

class LogItem {
  final LogLevel level;
  final String title;
  final String content;
  final DateTime time = DateTime.now();

  @override
  toString() => "${level.name} $title $time \n$content\n\n";

  LogItem(this.level, this.title, this.content);
}

enum LogLevel { error, warning, info }

class Log {
  static final List<LogItem> _logs = <LogItem>[];

  static List<LogItem> get logs => _logs;

  static const maxLogLength = 3000;

  static const maxLogNumber = 500;

  static const maxLogFileBytes = 1024 * 1024;

  static const maxErrorLogFileBytes = 4 * 1024 * 1024;

  static const logFileName = "logs.txt";

  static const rotatedLogFileName = "logs.old.txt";

  static const errorLogFileName = "errors.txt";

  static const rotatedErrorLogFileName = "errors.old.txt";

  static bool ignoreLimitation = false;

  static bool isMuted = false;

  static String? _overrideLogDir;

  static final List<String> _pendingWrites = <String>[];
  static final List<String> _pendingErrorWrites = <String>[];
  static int _pendingBytes = 0;
  static int _pendingErrorBytes = 0;
  static int _currentFileBytes = 0;
  static int _rotatedFileBytes = 0;
  static int _currentErrorFileBytes = 0;
  static int _rotatedErrorFileBytes = 0;
  static bool _bytesInitialized = false;
  static bool _errorBytesInitialized = false;
  static int _sessionInfoCount = 0;
  static int _sessionWarningCount = 0;
  static int _sessionErrorCount = 0;
  static int _sessionNetworkCount = 0;
  static Timer? _flushTimer;
  static Future<void> _ioChain = Future<void>.value();

  static String? _logDirectoryPath() {
    if (_overrideLogDir != null) return _overrideLogDir;
    if (!App.isInitialized) return null;
    return App.isAndroid ? App.externalStoragePath : App.dataPath;
  }

  static File? _logFile() {
    final dirPath = _logDirectoryPath();
    if (dirPath == null || dirPath.isEmpty) return null;
    return Directory(dirPath).joinFile(logFileName);
  }

  static File? _rotatedLogFile() {
    final dirPath = _logDirectoryPath();
    if (dirPath == null || dirPath.isEmpty) return null;
    return Directory(dirPath).joinFile(rotatedLogFileName);
  }

  static File? _errorLogFile() {
    final dirPath = _logDirectoryPath();
    if (dirPath == null || dirPath.isEmpty) return null;
    return Directory(dirPath).joinFile(errorLogFileName);
  }

  static File? _rotatedErrorLogFile() {
    final dirPath = _logDirectoryPath();
    if (dirPath == null || dirPath.isEmpty) return null;
    return Directory(dirPath).joinFile(rotatedErrorLogFileName);
  }

  static String? logFilePath() => _logFile()?.path;
  static String? errorLogFilePath() => _errorLogFile()?.path;

  static void setLogDirectoryForTesting(String? path) {
    _flushTimer?.cancel();
    _flushTimer = null;
    _pendingWrites.clear();
    _pendingErrorWrites.clear();
    _pendingBytes = 0;
    _pendingErrorBytes = 0;
    _currentFileBytes = 0;
    _rotatedFileBytes = 0;
    _currentErrorFileBytes = 0;
    _rotatedErrorFileBytes = 0;
    _bytesInitialized = false;
    _errorBytesInitialized = false;
    _sessionInfoCount = 0;
    _sessionWarningCount = 0;
    _sessionErrorCount = 0;
    _sessionNetworkCount = 0;
    _overrideLogDir = path;
  }

  static Future<void> _ensureSizesInitialized(File file, File? rotated) async {
    if (_bytesInitialized) return;
    _currentFileBytes = await file.exists() ? await file.length() : 0;
    _rotatedFileBytes = (rotated != null && await rotated.exists())
        ? await rotated.length()
        : 0;
    _bytesInitialized = true;
  }

  static Future<void> _ensureErrorSizesInitialized(
    File file,
    File? rotated,
  ) async {
    if (_errorBytesInitialized) return;
    _currentErrorFileBytes = await file.exists() ? await file.length() : 0;
    _rotatedErrorFileBytes = (rotated != null && await rotated.exists())
        ? await rotated.length()
        : 0;
    _errorBytesInitialized = true;
  }

  static Future<void> _writeBatch(
    File file,
    File? rotated,
    String chunk,
  ) async {
    await _ensureSizesInitialized(file, rotated);
    final bytes = utf8.encode(chunk);
    if (_currentFileBytes + bytes.length > maxLogFileBytes &&
        _currentFileBytes > 0) {
      try {
        if (rotated != null && await rotated.exists()) {
          await rotated.delete();
        }
        if (rotated != null && await file.exists()) {
          await file.rename(rotated.path);
          _rotatedFileBytes = _currentFileBytes;
        }
        _currentFileBytes = 0;
        await file.writeAsBytes(bytes, mode: FileMode.write);
        _currentFileBytes = bytes.length;
      } catch (_) {
        // Fall back to truncating the active file so logs cannot grow unbounded.
        await file.writeAsBytes(bytes, mode: FileMode.write);
        _currentFileBytes = bytes.length;
      }
      return;
    }
    await file.writeAsBytes(bytes, mode: FileMode.append);
    _currentFileBytes += bytes.length;
  }

  static Future<void> _writeErrorBatch(
    File file,
    File? rotated,
    String chunk,
  ) async {
    await _ensureErrorSizesInitialized(file, rotated);
    final bytes = utf8.encode(chunk);
    if (_currentErrorFileBytes + bytes.length > maxErrorLogFileBytes &&
        _currentErrorFileBytes > 0) {
      try {
        if (rotated != null && await rotated.exists()) {
          await rotated.delete();
        }
        if (rotated != null && await file.exists()) {
          await file.rename(rotated.path);
          _rotatedErrorFileBytes = _currentErrorFileBytes;
        }
        _currentErrorFileBytes = 0;
        await file.writeAsBytes(bytes, mode: FileMode.write);
        _currentErrorFileBytes = bytes.length;
      } catch (_) {
        await file.writeAsBytes(bytes, mode: FileMode.write);
        _currentErrorFileBytes = bytes.length;
      }
      return;
    }
    await file.writeAsBytes(bytes, mode: FileMode.append);
    _currentErrorFileBytes += bytes.length;
  }

  static void _scheduleFlush({bool immediate = false}) {
    if (_pendingWrites.isEmpty && _pendingErrorWrites.isEmpty) return;
    if (immediate) {
      _flushTimer?.cancel();
      _flushTimer = null;
      unawaited(flush());
      return;
    }
    _flushTimer ??= Timer(const Duration(milliseconds: 500), () {
      _flushTimer = null;
      unawaited(flush());
    });
  }

  /// Flushes all queued log writes asynchronously without blocking the UI thread.
  static Future<void> flush() {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_pendingWrites.isEmpty && _pendingErrorWrites.isEmpty) {
      return _ioChain;
    }
    final file = _logFile();
    final rotated = _rotatedLogFile();
    final errFile = _errorLogFile();
    final errRotated = _rotatedErrorLogFile();
    final chunk = _pendingWrites.join();
    final errChunk = _pendingErrorWrites.join();
    _pendingWrites.clear();
    _pendingErrorWrites.clear();
    _pendingBytes = 0;
    _pendingErrorBytes = 0;
    final next = _ioChain.then((_) async {
      if (file != null && chunk.isNotEmpty) {
        try {
          await _writeBatch(file, rotated, chunk);
        } catch (_) {}
      }
      if (errFile != null && errChunk.isNotEmpty) {
        try {
          await _writeErrorBatch(errFile, errRotated, errChunk);
        } catch (_) {}
      }
    });
    _ioChain = next.catchError((_) {});
    return next;
  }

  static int normalLogSizeBytes() =>
      _currentFileBytes + _rotatedFileBytes + _pendingBytes;

  static int errorLogSizeBytes() =>
      _currentErrorFileBytes + _rotatedErrorFileBytes + _pendingErrorBytes;

  static int pendingLogBytes() => _pendingBytes + _pendingErrorBytes;

  static int totalLogSizeBytes() => normalLogSizeBytes() + errorLogSizeBytes();

  static int get sessionInfoCount => _sessionInfoCount;
  static int get sessionWarningCount => _sessionWarningCount;
  static int get sessionErrorCount => _sessionErrorCount;
  static int get sessionNetworkCount => _sessionNetworkCount;

  static Future<String> readErrorLogTail({int maxBytes = 256 * 1024}) async {
    await flush();
    final errFile = _errorLogFile();
    if (errFile == null || !await errFile.exists()) {
      return '';
    }
    final length = await errFile.length();
    if (length == 0) return '';
    final raf = await errFile.open();
    try {
      final start = length > maxBytes ? length - maxBytes : 0;
      await raf.setPosition(start);
      final bytes = await raf.read(length - start);
      final text = utf8.decode(bytes, allowMalformed: true);
      return start > 0 ? '... (truncated earlier logs)\n$text' : text;
    } finally {
      await raf.close();
    }
  }

  static void printWarning(String text) {
    debugPrint('\x1B[33m$text\x1B[0m');
  }

  static void printError(String text) {
    debugPrint('\x1B[31m$text\x1B[0m');
  }

  static void addLog(LogLevel level, String title, String content) {
    if (isMuted) return;

    if (!ignoreLimitation && content.length > maxLogLength) {
      content = "${content.substring(0, maxLogLength)}...";
    }

    switch (level) {
      case LogLevel.error:
        printError(content);
      case LogLevel.warning:
        printWarning(content);
      case LogLevel.info:
        if (kDebugMode) {
          debugPrint(content);
        }
    }

    var newLog = LogItem(level, title, content);

    if (newLog == _logs.lastOrNull) {
      return;
    }

    _logs.add(newLog);
    switch (level) {
      case LogLevel.info:
        _sessionInfoCount++;
      case LogLevel.warning:
        _sessionWarningCount++;
      case LogLevel.error:
        _sessionErrorCount++;
    }
    if (title == "Network") {
      _sessionNetworkCount++;
    }
    final line = newLog.toString();
    final lineBytes = utf8.encode(line).length;
    _pendingWrites.add(line);
    _pendingBytes += lineBytes;
    if (level == LogLevel.error) {
      _pendingErrorWrites.add(line);
      _pendingErrorBytes += lineBytes;
    }
    _scheduleFlush(
      immediate:
          level == LogLevel.error ||
          _pendingBytes >= 64 * 1024 ||
          _pendingErrorBytes >= 64 * 1024,
    );
    if (_logs.length > maxLogNumber) {
      var res = _logs.remove(
          _logs.firstWhereOrNull((element) => element.level == LogLevel.info));
      if (!res) {
        _logs.removeAt(0);
      }
    }
  }

  static info(String title, String content) {
    addLog(LogLevel.info, title, content);
  }

  static warning(String title, String content) {
    addLog(LogLevel.warning, title, content);
  }

  static error(String title, Object content, [Object? stackTrace]) {
    var info = content.toString();
    if(stackTrace != null) {
      info += "\n${stackTrace.toString()}";
    }
    addLog(LogLevel.error, title, info);
  }

  static void clear() {
    _flushTimer?.cancel();
    _flushTimer = null;
    _logs.clear();
    _pendingWrites.clear();
    _pendingErrorWrites.clear();
    _pendingBytes = 0;
    _pendingErrorBytes = 0;
    _currentFileBytes = 0;
    _rotatedFileBytes = 0;
    _currentErrorFileBytes = 0;
    _rotatedErrorFileBytes = 0;
    _bytesInitialized = false;
    _errorBytesInitialized = false;
    _sessionInfoCount = 0;
    _sessionWarningCount = 0;
    _sessionErrorCount = 0;
    _sessionNetworkCount = 0;
    final targets = [
      _logFile(),
      _rotatedLogFile(),
      _errorLogFile(),
      _rotatedErrorLogFile(),
    ];
    final next = _ioChain.then((_) async {
      for (final target in targets) {
        if (target == null) continue;
        try {
          if (await target.exists()) {
            await target.delete();
          }
        } catch (_) {}
      }
      _currentFileBytes = 0;
      _rotatedFileBytes = 0;
      _currentErrorFileBytes = 0;
      _rotatedErrorFileBytes = 0;
      _bytesInitialized = false;
      _errorBytesInitialized = false;
    });
    _ioChain = next.catchError((_) {});
  }

  @override
  String toString() {
    var res = "Logs\n\n";
    for (var log in _logs) {
      res += log.toString();
    }
    return res;
  }
}
