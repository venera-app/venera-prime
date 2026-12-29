import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:flutter_saf/flutter_saf.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/utils/ext.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart' as s;
import 'package:file_selector/file_selector.dart' as file_selector;
import 'package:venera/utils/file_type.dart';

export 'dart:io';
export 'dart:typed_data';

class IO {
  /// A global flag used to indicate whether the app is selecting files.
  ///
  /// Select file and other similar file operations will launch external programs,
  /// causing the app to lose focus. AppLifecycleState will be set to paused.
  static bool get isSelectingFiles => _isSelectingFiles;

  static bool _isSelectingFiles = false;
}

class FilePath {
  const FilePath._();

  static String join(
    String path1,
    String path2, [
    String? path3,
    String? path4,
    String? path5,
  ]) {
    return p.join(path1, path2, path3, path4, path5);
  }
}

bool _isCacheChild(String candidate) {
  try {
    final root = p.canonicalize(App.cachePath);
    final target = p.canonicalize(candidate);
    return target != root && p.isWithin(root, target);
  } catch (_) {
    return false;
  }
}

extension FileSystemEntityExt on FileSystemEntity {
  /// Get the base name of the file or directory.
  String get name {
    return p.basename(path);
  }

  /// Delete the file or directory and ignore errors.
  Future<void> deleteIgnoreError({bool recursive = false}) async {
    try {
      await delete(recursive: recursive);
    } catch (e) {
      // ignore
    }
  }

  /// Delete the file or directory if it exists.
  Future<void> deleteIfExists({bool recursive = false}) async {
    if (existsSync()) {
      await delete(recursive: recursive);
    }
  }

  /// Delete the file or directory if it exists.
  void deleteIfExistsSync({bool recursive = false}) {
    if (existsSync()) {
      deleteSync(recursive: recursive);
    }
  }
}

extension FileExtension on File {
  /// Get the file extension, not including the dot.
  String get extension => path.split('.').last;

  /// Copy the file to the specified path using memory.
  ///
  /// This method prevents errors caused by files from different file systems.
  Future<void> copyMem(String newPath) async {
    var newFile = File(newPath);
    // Stream is not usable since [AndroidFile] does not support [openRead].
    await newFile.writeAsBytes(await readAsBytes());
  }

  /// Get the base name of the file without the extension.
  String get basenameWithoutExt {
    return p.basenameWithoutExtension(path);
  }
}

extension DirectoryExtension on Directory {
  /// Calculate the size of the directory.
  Future<int> get size async {
    if (!existsSync()) return 0;
    int total = 0;
    for (var f in listSync(recursive: true)) {
      if (f is File) {
        total += await f.length();
      }
    }
    return total;
  }

  /// Change the base name of the directory.
  Directory renameX(String newName) {
    newName = sanitizeFileName(newName);
    return renameSync(path.replaceLast(name, newName));
  }

  File joinFile(String name) {
    return File(FilePath.join(path, name));
  }

  /// Delete the contents of the directory.
  void deleteContentsSync({recursive = true}) {
    if (!existsSync()) return;
    for (var f in listSync()) {
      f.deleteIfExistsSync(recursive: recursive);
    }
  }

  /// Delete the contents of the directory.
  Future<void> deleteContents({recursive = true}) async {
    if (!existsSync()) return;
    for (var f in listSync()) {
      await f.deleteIfExists(recursive: recursive);
    }
  }

  /// Create the directory. If the directory already exists, delete it first.
  void forceCreateSync() {
    if (existsSync()) {
      deleteSync(recursive: true);
    }
    createSync(recursive: true);
  }
}

/// Sanitize the file name. Remove invalid characters and trim the file name.
String sanitizeFileName(String fileName, {String? dir, int? maxLength}) {
  while (fileName.endsWith('.')) {
    fileName = fileName.substring(0, fileName.length - 1);
  }
  var length = maxLength ?? 255;
  if (dir != null) {
    if (!dir.endsWith('/') && !dir.endsWith('\\')) {
      dir = "$dir/";
    }
    length -= dir.length;
  }
  final invalidChars = RegExp(r'[<>:"/\\|?*]');
  final sanitizedFileName = fileName.replaceAll(invalidChars, ' ');
  var trimmedFileName = sanitizedFileName.trim();
  if (trimmedFileName.isEmpty) {
    throw Exception('Invalid File Name: Empty length.');
  }
  if (length <= 0) {
    throw Exception('Invalid File Name: Max length is less than 0.');
  }
  if (trimmedFileName.length > length) {
    trimmedFileName = trimmedFileName.substring(0, length);
  }
  // Ensure UTF-8 byte length fits POSIX/Android NAME_MAX (255 bytes) for CJK names.
  final maxBytes = maxLength != null ? length : length.clamp(1, 255);
  if (utf8.encode(trimmedFileName).length > maxBytes) {
    final buffer = StringBuffer();
    var usedBytes = 0;
    for (final rune in trimmedFileName.runes) {
      final char = String.fromCharCode(rune);
      final charBytes = utf8.encode(char).length;
      if (usedBytes + charBytes > maxBytes) break;
      buffer.write(char);
      usedBytes += charBytes;
    }
    trimmedFileName = buffer.toString().trim();
    while (trimmedFileName.endsWith('.')) {
      trimmedFileName = trimmedFileName.substring(0, trimmedFileName.length - 1);
    }
  }
  if (trimmedFileName.isEmpty) {
    throw Exception('Invalid File Name: Empty length.');
  }
  // Prefix Windows reserved device names (CON, PRN, AUX, NUL, COM1-9, LPT1-9).
  final baseStem = trimmedFileName.split('.').first.trim().toUpperCase();
  if (RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$').hasMatch(baseStem)) {
    final prefixed = '_$trimmedFileName';
    if (utf8.encode(prefixed).length <= maxBytes) {
      trimmedFileName = prefixed;
    } else {
      trimmedFileName = '_${trimmedFileName.substring(0, trimmedFileName.length - 1)}';
    }
  }
  return trimmedFileName;
}

/// Copy the **contents** of the source directory to the destination directory.
Future<void> copyDirectory(Directory source, Directory destination) async {
  List<FileSystemEntity> contents = source.listSync();
  for (FileSystemEntity content in contents) {
    if (FileSystemEntity.typeSync(content.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const FileSystemException(
        'Refusing to copy a symbolic link from an archive',
      );
    }
    String newPath = FilePath.join(destination.path, content.name);

    if (content is File) {
      // Reopen listing handles and copy in bounded chunks; SAF may return
      // short reads and libraries can contain files larger than available RAM.
      final input = File(content.path).openSync();
      try {
        final target = File(newPath)..createSync();
        final output = target.openSync(mode: FileMode.write);
        try {
          while (true) {
            final bytes = input.readSync(64 * 1024);
            if (bytes.isEmpty) break;
            output.writeFromSync(bytes);
          }
          output.flushSync();
        } finally {
          output.closeSync();
        }
      } finally {
        input.closeSync();
      }
    } else if (content is Directory) {
      Directory newDirectory = Directory(newPath);
      newDirectory.createSync();
      await copyDirectory(content.absolute, newDirectory.absolute);
    }
  }
}

typedef CopyProgressCallback = void Function(
  int completedFiles,
  int totalFiles,
  int completedBytes,
  int totalBytes,
);

class CopyCancelledException implements Exception {
  const CopyCancelledException();

  @override
  String toString() => 'Copy cancelled';
}

const _safMetadataChannel = MethodChannel('flutter_saf/metadata');

class SafComicScanResult {
  const SafComicScanResult({
    this.invalid = false,
    this.invalidChapter,
    this.rootImages = const [],
    this.chapterFirstImages = const {},
  });

  final bool invalid;
  final String? invalidChapter;
  final List<String> rootImages;
  final Map<String, String> chapterFirstImages;

  factory SafComicScanResult.fromMap(Map<String, dynamic> map) {
    final invalid = map['invalid'] == true;
    if (invalid) {
      return SafComicScanResult(
        invalid: true,
        invalidChapter: map['invalidChapter'] as String?,
      );
    }
    final rootImages = (map['rootImages'] as List?)?.whereType<String>().toList() ?? const [];
    final chapterFirstImages = <String, String>{};
    final rawChapters = map['chapterFirstImages'] as Map?;
    if (rawChapters != null) {
      rawChapters.forEach((key, value) {
        if (key is String && value is String && value.isNotEmpty) {
          chapterFirstImages[key] = value;
        }
      });
    }
    return SafComicScanResult(
      rootImages: rootImages,
      chapterFirstImages: chapterFirstImages,
    );
  }
}

bool _canUseNativeSafMetadata(String path) =>
    App.isAndroid && path.startsWith('android://') && _usesAppSafOverrides;

bool canScanSafComicDirectory(String path) => _canUseNativeSafMetadata(path);

Future<SafComicScanResult?> scanSafComicDirectory(
  String path,
  Set<String> imageExtensions,
) async {
  final map = await _safMetadataChannel.invokeMapMethod<String, dynamic>(
    'scanComicDirectory',
    {
      'path': path,
      'imageExtensions': imageExtensions.toList(growable: false),
    },
  );
  if (map == null) return null;
  return SafComicScanResult.fromMap(map);
}

bool canGetSafDirectorySize(String path) => _canUseNativeSafMetadata(path);

Future<int?> getSafDirectorySize(String path) async {
  final size = await _safMetadataChannel.invokeMethod<num>(
    'directorySize',
    path,
  );
  return size?.toInt();
}

Future<int> readDirectorySize(String path) async {
  if (canGetSafDirectorySize(path)) {
    final bytes = await getSafDirectorySize(path);
    if (bytes == null) {
      throw PathNotFoundException(
        path,
        const OSError('SAF directory not found'),
      );
    }
    return bytes;
  }
  var bytes = 0;
  await for (final entity in Directory(
    path,
  ).list(recursive: true, followLinks: false)) {
    if (entity is File) bytes += await entity.length();
  }
  return bytes;
}

Future<void> copyDirectoryToSafNative(
  String srcPath,
  String dstPath, {
  CopyProgressCallback? onProgress,
  bool Function()? isCancelled,
  int concurrency = 6,
}) async {
  final opId = await _safMetadataChannel.invokeMethod<String>('startCopyToSaf', {
    'src': srcPath,
    'dst': dstPath,
    'concurrency': concurrency.clamp(1, 8),
  });
  if (opId == null) {
    throw StateError('Failed to start SAF directory copy');
  }
  var cancelSent = false;
  while (true) {
    if (!cancelSent && (isCancelled?.call() ?? false)) {
      cancelSent = true;
      await _safMetadataChannel.invokeMethod<void>('cancelCopy', opId);
    }
    final status = await _safMetadataChannel.invokeMapMethod<String, dynamic>(
      'copyStatus',
      opId,
    );
    if (status == null) {
      throw StateError('Missing SAF copy status');
    }
    final scanning = status['scanning'] == true;
    final totalFiles = (status['totalFiles'] as num?)?.toInt() ?? 0;
    final totalBytes = (status['totalBytes'] as num?)?.toInt() ?? 0;
    final completedFiles = (status['completedFiles'] as num?)?.toInt() ?? 0;
    final completedBytes = (status['completedBytes'] as num?)?.toInt() ?? 0;
    if (!scanning) {
      onProgress?.call(completedFiles, totalFiles, completedBytes, totalBytes);
    }
    if (status['done'] == true) {
      final error = status['error'] as String?;
      if (error != null && error.isNotEmpty) {
        throw FileSystemException(error, dstPath);
      }
      if (status['cancelled'] == true) {
        throw const CopyCancelledException();
      }
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

/// Copy the **contents** of the source directory to the destination directory.
/// This function is executed in an isolate to prevent the UI from freezing.
Future<void> copyDirectoryIsolate(
  Directory source,
  Directory destination, {
  CopyProgressCallback? onProgress,
  bool Function()? isCancelled,
}) async {
  if (App.isAndroid && destination.path.startsWith('android://')) {
    await copyDirectoryToSafNative(
      source.path,
      destination.path,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
    return;
  }
  final sourcePath = source.path;
  final destPath = destination.path;
  final needsSaf =
      sourcePath.startsWith('android://') || destPath.startsWith('android://');
  await Isolate.run(() async {
    if (needsSaf) {
      await SAFTaskWorker().init();
    }
    try {
      await overrideIO(
        () => copyDirectory(Directory(sourcePath), Directory(destPath)),
      );
    } finally {
      if (needsSaf) {
        SAFTaskWorker().dispose();
      }
    }
  });
}

String findValidDirectoryName(String path, String directory) {
  var name = sanitizeFileName(directory);
  var dir = Directory("$path/$name");
  var i = 1;
  while (dir.existsSync() && dir.listSync().isNotEmpty) {
    name = sanitizeFileName("$directory($i)");
    dir = Directory("$path/$name");
    i++;
  }
  return name;
}

class DirectoryPicker {
  /// Pick a directory.
  ///
  /// The directory may not be usable after the instance is GCed.
  DirectoryPicker();

  static final _finalizer = Finalizer<String>((path) {
    if (_isCacheChild(path)) {
      Directory(path).deleteIgnoreError();
    }
    if (App.isIOS || App.isMacOS) {
      _methodChannel.invokeMethod("stopAccessingSecurityScopedResource");
    }
  });

  static const _methodChannel = MethodChannel("venera/method_channel");

  Future<Directory?> pickDirectory({bool directAccess = false}) async {
    IO._isSelectingFiles = true;
    try {
      String? directory;
      if (App.isWindows || App.isLinux) {
        directory = await file_selector.getDirectoryPath();
      } else if (App.isAndroid) {
        directory = (await AndroidDirectory.pickDirectory())?.path;
        if (directory != null && directAccess) {
          // Native library does not have access to the directory. Copy it to cache.
          var cache = FilePath.join(App.cachePath, "selected_directory");
          if (Directory(cache).existsSync()) {
            Directory(cache).deleteSync(recursive: true);
          }
          Directory(cache).createSync();
          await copyDirectoryIsolate(Directory(directory), Directory(cache));
          directory = cache;
        }
      } else {
        // ios, macos
        directory = await _methodChannel.invokeMethod<String?>(
          "getDirectoryPath",
        );
      }
      if (directory == null) return null;
      _finalizer.attach(this, directory);
      return Directory(directory);
    } finally {
      Future.delayed(const Duration(milliseconds: 100), () {
        IO._isSelectingFiles = false;
      });
    }
  }
}

class IOSDirectoryPicker {
  static const MethodChannel _channel = MethodChannel("venera/method_channel");

  // 调用 iOS 目录选择方法
  static Future<String?> selectDirectory() async {
    IO._isSelectingFiles = true;
    try {
      final String? path = await _channel.invokeMethod('selectDirectory');
      return path;
    } catch (e) {
      // 返回报错信息
      return e.toString();
    } finally {
      Future.delayed(const Duration(milliseconds: 100), () {
        IO._isSelectingFiles = false;
      });
    }
  }
}

Future<FileSelectResult?> selectFile({required List<String> ext}) async {
  IO._isSelectingFiles = true;
  try {
    var extensions = App.isMacOS || App.isIOS ? null : ext;
    file_selector.XTypeGroup typeGroup = file_selector.XTypeGroup(
      label: 'files',
      extensions: extensions,
    );
    FileSelectResult? file;
    if (App.isAndroid) {
      const selectFileChannel = MethodChannel("venera/select_file");
      String mimeType = "*/*";
      if (ext.length == 1) {
        mimeType = FileType.fromExtension(ext[0]).mime;
        if (mimeType == "application/octet-stream") {
          mimeType = "*/*";
        }
      }
      var filePath = await selectFileChannel.invokeMethod(
        "selectFile",
        mimeType,
      );
      if (filePath == null) return null;
      file = FileSelectResult(filePath);
    } else {
      var xFile = await file_selector.openFile(
        acceptedTypeGroups: <file_selector.XTypeGroup>[typeGroup],
      );
      if (xFile == null) return null;
      file = FileSelectResult(xFile.path);
    }
    final selectedExt = file.path.split('.').last.toLowerCase();
    if (!ext.any((e) => e.toLowerCase() == selectedExt)) {
      App.rootContext.showMessage(
        message: "Invalid file type: $selectedExt",
      );
      return null;
    }
    return file;
  } finally {
    Future.delayed(const Duration(milliseconds: 100), () {
      IO._isSelectingFiles = false;
    });
  }
}

Future<String?> selectDirectory() async {
  IO._isSelectingFiles = true;
  try {
    var path = await file_selector.getDirectoryPath();
    return path;
  } finally {
    Future.delayed(const Duration(milliseconds: 100), () {
      IO._isSelectingFiles = false;
    });
  }
}

// selectDirectoryIOS
Future<String?> selectDirectoryIOS() async {
  return IOSDirectoryPicker.selectDirectory();
}

/// Sanitize a file name for saving/sharing into cache or user storage.
/// Preserves a valid extension, replaces path separators and illegal characters,
/// and caps total UTF-8 byte length so long CJK titles never exceed FS limits.
String sanitizeSaveFileName(
  String fileName, {
  String fallback = 'file',
  int maxBytes = 200,
}) {
  String normalizeStem(String value) {
    var result = value.trim();
    while (result.startsWith('.')) {
      result = result.substring(1).trim();
    }
    while (result.endsWith('.')) {
      result = result.substring(0, result.length - 1).trim();
    }
    if (result.isEmpty || RegExp(r'^[_.\s]+$').hasMatch(result)) {
      return fallback;
    }
    return result;
  }

  final trimmedInput = fileName.trim();
  var stem = trimmedInput;
  var ext = '';
  final lastDot = trimmedInput.lastIndexOf('.');
  if (lastDot > 0 && lastDot < trimmedInput.length - 1) {
    final candidateExt = trimmedInput.substring(lastDot);
    if (candidateExt.length <= 16 &&
        RegExp(r'^\.[A-Za-z0-9]+$').hasMatch(candidateExt)) {
      stem = trimmedInput.substring(0, lastDot);
      ext = candidateExt;
    }
  }
  stem = normalizeStem(
    stem
        .replaceAll(RegExp(r'[<>:"/\\|?*~：\x00-\x1F\x7F]'), '_')
        .replaceAll(RegExp(r'\s+'), ' '),
  );
  final maxStemBytes = (maxBytes - utf8.encode(ext).length).clamp(1, maxBytes);
  if (utf8.encode(stem).length > maxStemBytes) {
    final buffer = StringBuffer();
    var usedBytes = 0;
    for (final rune in stem.runes) {
      final char = String.fromCharCode(rune);
      final charBytes = utf8.encode(char).length;
      if (usedBytes + charBytes > maxStemBytes) break;
      buffer.write(char);
      usedBytes += charBytes;
    }
    stem = normalizeStem(buffer.toString());
  }
  return '$stem$ext';
}

Future<void> saveFile({
  Uint8List? data,
  required String filename,
  File? file,
}) async {
  if (data == null && file == null) {
    throw Exception("data and file cannot be null at the same time");
  }
  final safeFilename = sanitizeSaveFileName(filename);
  IO._isSelectingFiles = true;
  try {
    if (data != null) {
      final cacheFile = File(FilePath.join(App.cachePath, safeFilename));
      await cacheFile.parent.create(recursive: true);
      await cacheFile.writeAsBytes(data, flush: true);
      file = cacheFile;
    }
    if (App.isMobile) {
      final params = SaveFileDialogParams(sourceFilePath: file!.path);
      await FlutterFileDialog.saveFile(params: params);
    } else {
      final result = await file_selector.getSaveLocation(
        suggestedName: safeFilename,
      );
      if (result != null) {
        var xFile = file_selector.XFile(file!.path);
        await xFile.saveTo(result.path);
      }
    }
  } finally {
    Future.delayed(const Duration(milliseconds: 100), () {
      IO._isSelectingFiles = false;
    });
  }
}

final class _IOOverrides extends IOOverrides {
  // Dart's base IOOverrides omits the native path terminator for type checks.
  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) =>
      App.isAndroid && path.startsWith('android://')
      ? AndroidFile.fromPath(path).then(
          (file) async => await file!.exists()
              ? (await file.stat()).type
              : FileSystemEntityType.notFound,
        )
      : super.fseGetType('$path\x00', followLinks);

  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) =>
      App.isAndroid && path.startsWith('android://')
      ? _safTypeSync(path)
      : super.fseGetTypeSync('$path\x00', followLinks);

  FileSystemEntityType _safTypeSync(String path) {
    final file = AndroidFile.fromPathSync(path)!;
    return file.existsSync()
        ? file.statSync().type
        : FileSystemEntityType.notFound;
  }

  @override
  Directory createDirectory(String path) {
    if (App.isAndroid) {
      var dir = AndroidDirectory.fromPathSync(path);
      if (dir == null) {
        return super.createDirectory(path);
      }
      return dir;
    } else {
      return super.createDirectory(path);
    }
  }

  @override
  File createFile(String path) {
    if (path.startsWith("file://")) {
      path = path.substring(7);
    }
    if (App.isAndroid) {
      var f = AndroidFile.fromPathSync(path);
      if (f == null) {
        return super.createFile(path);
      }
      return f;
    } else {
      return super.createFile(path);
    }
  }
}

bool get _usesAppSafOverrides => IOOverrides.current is _IOOverrides;

/// True when a custom (typically test) [IOOverrides] is active rather than the
/// app's own SAF [_IOOverrides].
bool get hasCustomIOOverrides =>
    IOOverrides.current != null && !_usesAppSafOverrides;

/// Resolve a [File] without synchronous SAF queries when app IO overrides
/// handle `android://` paths. Returns `null` when an `android://` file cannot
/// be resolved asynchronously instead of falling back to synchronous `File()`.
Future<File?> openFileAsyncOrNull(String path) async {
  if (path.startsWith('file://')) {
    path = path.substring(7);
  }
  if (App.isAndroid && path.startsWith('android://') && _usesAppSafOverrides) {
    return await AndroidFile.fromPath(path);
  }
  return File(path);
}

/// Resolve a [File] without synchronous SAF queries when app IO overrides
/// handle `android://` paths.
Future<File> openFileAsync(String path) async {
  if (path.startsWith('file://')) {
    path = path.substring(7);
  }
  if (App.isAndroid && path.startsWith('android://') && _usesAppSafOverrides) {
    final file = await AndroidFile.fromPath(path);
    if (file != null) return file;
  }
  return File(path);
}

/// Reads a local or SAF (`android://`) file without synchronous UI-thread
/// SAF resolution or redundant `exists()` scans.
Future<Uint8List> readLocalFileBytes(String uriOrPath) async {
  final file = await openFileAsyncOrNull(uriOrPath);
  if (file == null) {
    throw FileSystemException('File not found', uriOrPath);
  }
  return await file.readAsBytes();
}

/// Resolve a [Directory] without synchronous SAF queries when app IO overrides
/// handle `android://` paths.
Future<Directory> openDirectoryAsync(String path) async {
  if (App.isAndroid && path.startsWith('android://') && _usesAppSafOverrides) {
    final dir = await AndroidDirectory.fromPath(path);
    if (dir != null) return dir;
  }
  return Directory(path);
}

T overrideIO<T>(T Function() f) {
  return IOOverrides.runWithIOOverrides<T>(f, _IOOverrides());
}

class Share {
  static void shareFile({
    required Uint8List data,
    required String filename,
    required String mime,
  }) {
    final safeFilename = sanitizeSaveFileName(filename);
    if (!App.isWindows) {
      s.SharePlus.instance.share(
        s.ShareParams(
          files: [s.XFile.fromData(data, mimeType: mime)],
          fileNameOverrides: [safeFilename],
        ),
      );
    } else {
      // write to cache
      var file = File(FilePath.join(App.cachePath, safeFilename));
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(data);
      s.SharePlus.instance.share(s.ShareParams(files: [s.XFile(file.path)]));
    }
  }

  static void shareText(String text) {
    s.SharePlus.instance.share(s.ShareParams(text: text));
  }
}

String bytesToReadableString(int bytes) {
  if (bytes < 1024) {
    return "$bytes B";
  } else if (bytes < 1024 * 1024) {
    return "${(bytes / 1024).toStringAsFixed(2)} KB";
  } else if (bytes < 1024 * 1024 * 1024) {
    return "${(bytes / 1024 / 1024).toStringAsFixed(2)} MB";
  } else {
    return "${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB";
  }
}

class FileSelectResult {
  final String path;

  static final _finalizer = Finalizer<String>((path) {
    if (_isCacheChild(path)) {
      File(path).deleteIgnoreError();
    }
  });

  FileSelectResult(this.path) {
    _finalizer.attach(this, path);
  }

  Future<void> saveTo(String path) async {
    await File(this.path).copy(path);
  }

  Future<Uint8List> readAsBytes() {
    return File(path).readAsBytes();
  }

  String get name => File(path).name;
}
