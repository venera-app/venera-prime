import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';
import 'package:venera/foundation/comic_type.dart';
import 'package:venera/foundation/favorites.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/foundation/log.dart';
import 'package:sqlite3/sqlite3.dart' as sql;
import 'package:path/path.dart' as path_utils;
import 'package:venera/utils/error_message.dart';
import 'package:venera/utils/ext.dart';
import 'package:venera/utils/translations.dart';
import 'cbz.dart';
import 'io.dart';
import 'natural_sort.dart';
import 'pdf_import.dart';

class _ImportDialogSession {
  _ImportDialogSession({bool withProgress = false}) {
    controller = showLoadingDialog(
      App.rootContext,
      allowCancel: true,
      allowBackground: true,
      withProgress: withProgress,
      message: 'Importing'.tl,
      onCancel: () {
        cancelled = true;
      },
    );
  }

  bool cancelled = false;
  late final LoadingDialogController controller;
}

class ImportComic {
  final String? selectedFolder;
  final bool copyToLocal;

  /// Called right before opening the background loading dialog. Return `false`
  /// to abort starting the import (for example if the caller already closed the
  /// import picker dialog while waiting for file selection).
  final bool Function()? onStarted;

  const ImportComic({
    this.selectedFolder,
    this.copyToLocal = true,
    this.onStarted,
  });

  _ImportDialogSession? _beginSession({bool withProgress = false}) {
    if (onStarted?.call() == false) {
      return null;
    }
    return _ImportDialogSession(withProgress: withProgress);
  }

  static Future<void> _libraryWork = Future.value();

  /// Import, rescan and path changes all mutate the same local library.
  /// Keep them ordered even when their progress views are minimized.
  static Future<T> withLibraryLock<T>(Future<T> Function() action) {
    final operation = _libraryWork.then((_) => action());
    _libraryWork = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return operation;
  }

  static bool _importing = false;
  static bool get isImporting => _importing;

  Future<bool> _exclusive(Future<bool> Function() action) async {
    if (_importing) {
      App.rootContext.showMessage(
        message: 'A comic import is already running'.tl,
      );
      return false;
    }
    _importing = true;
    try {
      return await withLibraryLock(action);
    } finally {
      _importing = false;
    }
  }

  Future<bool> cbz() => _exclusive(_cbz);
  Future<bool> multipleCbz() => _exclusive(_multipleCbz);
  Future<bool> pdf() => _exclusive(_pdf);
  Future<bool> multiplePdf() => _exclusive(_multiplePdf);
  Future<bool> ehViewer() => _exclusive(_ehViewer);
  Future<bool> directory(bool single) => _exclusive(() => _directory(single));
  Future<bool> localDownloads() => _exclusive(_localDownloads);

  Future<bool> _cbz() async {
    final file = await selectFile(ext: ['cbz', 'zip', '7z', 'cb7']);
    if (file == null) return false;
    final session = _beginSession();
    if (session == null) return false;
    final controller = session.controller;
    try {
      final comic = await CBZ.import(File(file.path));
      if (session.cancelled) return false;
      return await registerComics(
        {
          selectedFolder: [comic],
        },
        false,
        controller: controller,
        isCancelled: () => session.cancelled,
      );
    } catch (error, stack) {
      controller.fail(error);
      Log.error('Import Comic', error, stack);
      App.rootContext.showMessage(message: formatUserError(error));
      return false;
    } finally {
      controller.close();
    }
  }

  Future<bool> _multipleCbz() async {
    final picker = DirectoryPicker();
    final dir = await picker.pickDirectory(directAccess: true);
    if (dir == null) return false;
    final session = _beginSession(withProgress: true);
    if (session == null) return false;
    final controller = session.controller;
    try {
      const supported = ['cbz', 'zip', '7z', 'cb7'];
      final files = (await dir.list().toList())
          .whereType<File>()
          .where((f) => supported.contains(f.extension.toLowerCase()))
          .toList();
      final comics = <LocalComic>[];
      for (var i = 0; i < files.length; i++) {
        if (session.cancelled) return false;
        final file = files[i];
        try {
          comics.add(await CBZ.import(file));
        } catch (error, stack) {
          controller.addError('${file.name}: $error');
          Log.error('Import Comic', error, stack);
        }
        controller.setProgress((i + 1) / files.length);
      }
      if (session.cancelled) return false;
      if (comics.isEmpty) {
        controller.addError('No valid comics found'.tl);
        App.rootContext.showMessage(message: 'No valid comics found'.tl);
      }
      return await registerComics(
        {selectedFolder: comics},
        false,
        controller: controller,
        isCancelled: () => session.cancelled,
      );
    } catch (error, stack) {
      controller.fail(error);
      Log.error('Import Comic', error, stack);
      return false;
    } finally {
      controller.close();
    }
  }

  Future<String?> _promptPdfPassword(
    String fileName, {
    required bool wrongPassword,
  }) async {
    final context = App.rootContext;
    if (!context.mounted) return null;
    final textController = TextEditingController();
    var obscure = true;
    try {
      return await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (dialogContext, setState) {
              return ContentDialog(
                title: 'Enter PDF password'.tl,
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Password for @name'.tlParams({'name': fileName}),
                    ).paddingHorizontal(16).paddingBottom(12),
                    TextField(
                      controller: textController,
                      obscureText: obscure,
                      autofocus: true,
                      onSubmitted: (value) {
                        Navigator.of(dialogContext).pop(value);
                      },
                      decoration: InputDecoration(
                        labelText: 'Password'.tl,
                        border: const OutlineInputBorder(),
                        errorText: wrongPassword
                            ? 'Incorrect password. Please try again.'.tl
                            : null,
                        suffixIcon: IconButton(
                          icon: Icon(
                            obscure
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          onPressed: () {
                            setState(() {
                              obscure = !obscure;
                            });
                          },
                        ),
                      ),
                    ).paddingHorizontal(16),
                  ],
                ),
                actions: [
                  Button.text(
                    onPressed: () => Navigator.of(dialogContext).pop(null),
                    child: Text('Cancel'.tl),
                  ),
                  const SizedBox(width: 8),
                  Button.filled(
                    onPressed: () =>
                        Navigator.of(dialogContext).pop(textController.text),
                    child: Text('Confirm'.tl),
                  ),
                ],
              );
            },
          );
        },
      );
    } finally {
      textController.dispose();
    }
  }

  Future<void> _showPasswordProtectedPdfNotice(List<String> fileNames) async {
    if (fileNames.isEmpty) return;
    final context = App.rootContext;
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return ContentDialog(
          title: 'Password-protected PDFs skipped'.tl,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'The following PDF files require a password. Please import them individually to enter the password:'
                    .tl,
              ).paddingHorizontal(16).paddingBottom(8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: SingleChildScrollView(
                  child: SelectableText(
                    fileNames.map((name) => '• $name').join('\n'),
                  ).paddingHorizontal(16),
                ),
              ),
            ],
          ),
          actions: [
            Button.filled(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text('Confirm'.tl),
            ),
          ],
        );
      },
    );
  }

  Future<bool> _pdf() async {
    final file = await selectFile(ext: ['pdf']);
    if (file == null) return false;
    final session = _beginSession(withProgress: true);
    if (session == null) return false;
    final controller = session.controller;
    LocalComic? importedComic;
    var registered = false;
    var passwordAttempt = 0;
    try {
      final comic = await PdfImport.import(
        File(file.path),
        onProgress: (current, total) {
          if (total > 0) {
            controller.setProgress(current / total);
          }
        },
        isCancelled: () => session.cancelled,
        passwordProvider: () => _promptPdfPassword(
          file.name,
          wrongPassword: passwordAttempt++ > 0,
        ),
      );
      importedComic = comic;
      if (session.cancelled) return false;
      final ok = await registerComics(
        {
          selectedFolder: [comic],
        },
        false,
        controller: controller,
        isCancelled: () => session.cancelled,
      );
      registered = ok;
      return ok;
    } on PdfImportCancelledException {
      return false;
    } on PdfPasswordRequiredException {
      final message = trUserError(
        'Failed to unlock PDF @name. Please check the password and try again.',
        {'name': file.name},
      );
      controller.fail(message);
      App.rootContext.showMessage(message: message);
      return false;
    } catch (error, stack) {
      controller.fail(error);
      Log.error('Import Comic', error, stack);
      App.rootContext.showMessage(message: formatUserError(error));
      return false;
    } finally {
      if (!registered && importedComic != null) {
        await Directory(importedComic.baseDir).deleteIgnoreError(recursive: true);
      }
      // Keep FileSelectResult alive until import completes so its finalizer
      // cannot delete a cached copy while PDFium is still reading it.
      if (file.path.isEmpty) {
        Log.warning('Import Comic', 'Selected PDF path became empty');
      }
      controller.close();
    }
  }

  Future<bool> _multiplePdf() async {
    final picker = DirectoryPicker();
    final dir = await picker.pickDirectory(directAccess: false);
    if (dir == null) return false;
    final session = _beginSession(withProgress: true);
    if (session == null) return false;
    final controller = session.controller;
    final comics = <LocalComic>[];
    final passwordProtectedFiles = <String>[];
    var registered = false;
    try {
      final files = (await dir.list().toList())
          .whereType<File>()
          .where((f) => f.extension.toLowerCase() == 'pdf')
          .toList()
        ..sort((a, b) => naturalCompare(a.name, b.name));
      for (var i = 0; i < files.length; i++) {
        if (session.cancelled) return false;
        final file = files[i];
        try {
          comics.add(
            await PdfImport.import(
              file,
              onProgress: (current, total) {
                if (total > 0) {
                  controller.setProgress((i + current / total) / files.length);
                }
              },
              isCancelled: () => session.cancelled,
            ),
          );
        } on PdfImportCancelledException {
          return false;
        } on PdfPasswordRequiredException {
          passwordProtectedFiles.add(file.name);
          Log.info(
            'Import Comic',
            'Skipped password-protected PDF: ${file.name}',
          );
        } catch (error, stack) {
          controller.addError('${file.name}: ${formatUserError(error)}');
          Log.error('Import Comic', error, stack);
        }
        controller.setProgress((i + 1) / files.length);
      }
      if (session.cancelled) return false;
      if (comics.isEmpty) {
        if (passwordProtectedFiles.isNotEmpty) {
          controller.close();
          await _showPasswordProtectedPdfNotice(passwordProtectedFiles);
        } else {
          controller.addError('No valid comics found'.tl);
          App.rootContext.showMessage(message: 'No valid comics found'.tl);
        }
        return false;
      }
      final ok = await registerComics(
        {selectedFolder: comics},
        false,
        controller: controller,
        isCancelled: () => session.cancelled,
      );
      registered = ok;
      if (!session.cancelled && passwordProtectedFiles.isNotEmpty) {
        await _showPasswordProtectedPdfNotice(passwordProtectedFiles);
      }
      return ok;
    } catch (error, stack) {
      controller.fail(error);
      Log.error('Import Comic', error, stack);
      return false;
    } finally {
      if (!registered && comics.isNotEmpty) {
        for (final comic in comics) {
          await Directory(comic.baseDir).deleteIgnoreError(recursive: true);
        }
      }
      controller.close();
    }
  }

  Future<bool> _ehViewer() async {
    var dbFile = await selectFile(ext: ['db']);
    final picker = DirectoryPicker();
    final comicSrc = await picker.pickDirectory();
    Map<String?, List<LocalComic>> imported = {};
    if (dbFile == null || comicSrc == null) {
      return false;
    }

    final session = _beginSession();
    if (session == null) return false;
    final controller = session.controller;

    sql.Database? openedDatabase;
    try {
      final db = openedDatabase = sql.sqlite3.open(dbFile.path);

      Future<List<LocalComic>> validateComics(List<sql.Row> comics) async {
        List<LocalComic> imported = [];
        final sourceRoot = path_utils.canonicalize(comicSrc.path);
        for (var comic in comics) {
          if (session.cancelled) {
            return imported;
          }
          final rawDirectory = comic['DIRNAME'];
          if (rawDirectory is! String || rawDirectory.isEmpty) continue;
          final candidatePath = path_utils.canonicalize(
            FilePath.join(comicSrc.path, rawDirectory),
          );
          if (candidatePath == sourceRoot ||
              !path_utils.isWithin(sourceRoot, candidatePath)) {
            Log.warning(
              "Import Comic",
              "Ignoring EhViewer directory outside the selected root",
            );
            continue;
          }
          var comicDir = Directory(candidatePath);
          String titleJP = comic['TITLE_JPN'] == null
              ? ""
              : comic['TITLE_JPN'] as String;
          String title = titleJP == "" ? comic['TITLE'] as String : titleJP;
          int timeStamp = comic['TIME'] as int;
          DateTime downloadTime = timeStamp != 0
              ? DateTime.fromMillisecondsSinceEpoch(timeStamp)
              : DateTime.now();
          var comicObj = await _checkSingleComic(
            comicDir,
            title: title,
            tags: [
              //1 >> x
              [
                "MISC",
                "DOUJINSHI",
                "MANGA",
                "ARTISTCG",
                "GAMECG",
                "IMAGE SET",
                "COSPLAY",
                "ASIAN PORN",
                "NON-H",
                "WESTERN",
              ][(log(comic['CATEGORY'] as int) / ln2).floor()],
            ],
            createTime: downloadTime,
            isCancelled: () => session.cancelled,
          );
          if (comicObj == null) {
            continue;
          }
          imported.add(comicObj);
        }
        return imported;
      }

      var tags = <String>[""];
      tags.addAll(
        db
            .select("""
            SELECT * FROM DOWNLOAD_LABELS LB
            ORDER BY  LB.TIME DESC;
          """)
            .map((r) => r['LABEL'] as String)
            .toList(),
      );

      for (var tag in tags) {
        if (session.cancelled) {
          break;
        }
        var folderName = tag == '' ? '(EhViewer)Default'.tl : '(EhViewer)$tag';
        final comicList = db.select("""
              SELECT * 
              FROM DOWNLOAD_DIRNAME DN
              LEFT JOIN DOWNLOADS DL
              ON DL.GID = DN.GID
              WHERE DL.LABEL ${tag == '' ? 'IS NULL' : '= ?'} AND DL.STATE = 3
              ORDER BY DL.TIME ASC
            """, tag == '' ? const [] : [tag]).toList();

        var validComics = await validateComics(comicList);
        if (session.cancelled) {
          break;
        }
        imported[folderName] = validComics;
        if (validComics.isNotEmpty &&
            !LocalFavoritesManager().existsFolder(folderName)) {
          LocalFavoritesManager().createFolder(folderName);
        }
      }
      db.dispose();
      openedDatabase = null;
      //Android specific
      var cache = FilePath.join(App.cachePath, dbFile.name);
      await File(cache).deleteIgnoreError();
    } catch (e, s) {
      controller.fail(e);
      Log.error("Import Comic", e.toString(), s);
      App.rootContext.showMessage(message: formatUserError(e));
      return false;
    } finally {
      openedDatabase?.dispose();
    }
    if (session.cancelled) {
      controller.close();
      return false;
    }
    return registerComics(
      imported,
      copyToLocal,
      controller: controller,
      isCancelled: () => session.cancelled,
      preserveCreateTime: true,
    );
  }

  Future<bool> _directory(bool single) async {
    final picker = DirectoryPicker();
    final path = await picker.pickDirectory();
    if (path == null) {
      return false;
    }
    final session = _beginSession(withProgress: !single);
    if (session == null) return false;
    final controller = session.controller;
    Map<String?, List<LocalComic>> imported = {selectedFolder: []};
    try {
      if (single) {
        var result = await _checkSingleComic(
          path,
          isCancelled: () => session.cancelled,
        );
        if (session.cancelled) {
          controller.close();
          return false;
        }
        if (result != null) {
          imported[selectedFolder]!.add(result);
        } else {
          controller.fail('Invalid Comic'.tl);
          App.rootContext.showMessage(message: "Invalid Comic".tl);
          return false;
        }
      } else {
        final entries = (await path.list().toList())
            .whereType<Directory>()
            .toList();
        for (var i = 0; i < entries.length; i++) {
          if (session.cancelled) break;
          var result = await _checkSingleComic(
            entries[i],
            isCancelled: () => session.cancelled,
          );
          if (session.cancelled) break;
          if (result != null) {
            imported[selectedFolder]!.add(result);
          }
          controller.setProgress((i + 1) / entries.length);
        }
      }
    } catch (e, s) {
      controller.fail(e);
      Log.error("Import Comic", e.toString(), s);
      App.rootContext.showMessage(message: formatUserError(e));
      return false;
    }
    if (session.cancelled) {
      controller.close();
      return false;
    }
    return registerComics(
      imported,
      copyToLocal,
      controller: controller,
      isCancelled: () => session.cancelled,
    );
  }

  Future<bool> _localDownloads() async {
    var localDir = LocalManager().directory;
    Map<String?, List<LocalComic>> imported = {null: []};
    final session = _beginSession(withProgress: true);
    if (session == null) return false;
    final controller = session.controller;
    try {
      if (!await localDir.exists()) {
        if (!session.cancelled) {
          App.rootContext.showMessage(message: "Local path not found".tl);
          controller.fail('Local path not found'.tl);
        } else {
          controller.close();
        }
        return false;
      }
      final entries = (await localDir.list().toList())
          .whereType<Directory>()
          .toList();
      for (var i = 0; i < entries.length; i++) {
        if (session.cancelled) break;
        final entry = entries[i];
        if (LocalManager().findByName(entry.name) != null) {
          Log.info("Import Comic", "Comic already exists: ${entry.name}");
          controller.setProgress((i + 1) / entries.length);
          continue;
        }
        var result = await _checkSingleComic(
          entry,
          useRelativePath: true,
          isCancelled: () => session.cancelled,
        );
        if (session.cancelled) break;
        if (result != null) {
          imported[null]!.add(result);
        }
        controller.setProgress((i + 1) / entries.length);
      }
      if (!session.cancelled && imported[null]!.isEmpty) {
        App.rootContext.showMessage(message: "No valid comics found".tl);
      }
    } catch (e, s) {
      controller.fail(e);
      Log.error("Import Comic", e.toString(), s);
      App.rootContext.showMessage(message: formatUserError(e));
      return false;
    }
    if (session.cancelled) {
      controller.close();
      return false;
    }
    return registerComics(
      imported,
      false,
      controller: controller,
      isCancelled: () => session.cancelled,
    );
  }

  static const Set<String> _imageExtensions = {
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'jpe',
    'avif',
    'bmp',
  };

  static bool _isImageFileName(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0) return false;
    return _imageExtensions.contains(name.substring(dot + 1).toLowerCase());
  }

  @visibleForTesting
  Future<LocalComic?> checkSingleComicForTest(
    Directory directory, {
    bool Function()? isCancelled,
  }) => _checkSingleComic(directory, isCancelled: isCancelled);

  //Automatically search for cover image and chapters
  Future<LocalComic?> _checkSingleComic(
    Directory directory, {
    String? id,
    String? title,
    String? subtitle,
    List<String>? tags,
    DateTime? createTime,
    bool useRelativePath = false,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) return null;
    var name = title ?? directory.name;
    if (LocalManager().findByName(name) != null) {
      Log.info("Import Comic", "Comic already exists: $name");
      return null;
    }
    var chapters = <String>[];
    var chapterFirstImages = <String, String>{};
    var coverPath = ''; // relative path to the cover image
    var fileList = <String>[];

    if (canScanSafComicDirectory(directory.path)) {
      final scan = await scanSafComicDirectory(
        directory.path,
        _imageExtensions,
      );
      if (isCancelled?.call() == true || scan == null) return null;
      if (scan.invalid) {
        Log.info(
          "Import Comic",
          "Invalid Chapter: ${scan.invalidChapter}\nA directory is found in the chapter directory.",
        );
        return null;
      }
      fileList.addAll(scan.rootImages);
      chapters.addAll(scan.chapterFirstImages.keys);
      chapterFirstImages.addAll(scan.chapterFirstImages);
    } else {
      if (!(await directory.exists())) return null;
      if (isCancelled?.call() == true) return null;
      await for (var entry in directory.list()) {
        if (isCancelled?.call() == true) return null;
        if (entry is Directory) {
          String? firstImage;
          await for (var file in entry.list()) {
            if (isCancelled?.call() == true) return null;
            if (file is Directory) {
              Log.info(
                "Import Comic",
                "Invalid Chapter: ${entry.name}\nA directory is found in the chapter directory.",
              );
              return null;
            }
            if (firstImage == null && file is File && _isImageFileName(file.name)) {
              firstImage = file.name;
            }
          }
          if (firstImage != null) {
            chapters.add(entry.name);
            chapterFirstImages[entry.name] = firstImage;
          }
        } else if (entry is File) {
          if (_isImageFileName(entry.name)) {
            fileList.add(entry.name);
          }
        }
      }
    }

    final hasChapters = chapters.isNotEmpty;
    if (fileList.isEmpty && !hasChapters) {
      return null;
    }

    fileList.sort(naturalCompare);
    if (fileList.isNotEmpty) {
      coverPath =
          fileList.firstWhereOrNull(
            (l) => l.toLowerCase().startsWith('cover'),
          ) ??
          fileList.first;
    }

    final chapterNames = await LocalManager.readChapterNames(directory);
    LocalManager.sortChapterNamesBy(chapters, (name) => name, chapterNames);
    if (hasChapters && coverPath == '') {
      // Reuse the first image already captured during chapter validation.
      coverPath = chapterFirstImages[chapters.first] ?? '';
    }
    if (coverPath == '') {
      Log.info("Import Comic", "Invalid Comic: $name\nNo cover image found.");
      return null;
    }
    var directoryPath = useRelativePath ? directory.name : directory.path;
    return LocalComic(
      id: id ?? '0',
      title: name,
      subtitle: subtitle ?? '',
      tags: tags ?? [],
      directory: directoryPath,
      chapters: hasChapters
          ? ComicChapters({
              for (final dirName in chapters)
                dirName: chapterNames[dirName] ?? dirName,
            })
          : null,
      cover: coverPath,
      comicType: ComicType.local,
      downloadedChapters: chapters,
      createdAt: createTime ?? DateTime.now(),
    );
  }

  static Future<Map<String, String>> _copyDirectories(
    Map<String, dynamic> data,
  ) async {
    return overrideIO(() async {
      var toBeCopied = data['toBeCopied'] as List<String>;
      var destination = data['destination'] as String;
      Map<String, String> result = {};
      for (var dir in toBeCopied) {
        var source = Directory(dir);
        var dest = Directory("$destination/${source.name}");
        if (dest.existsSync()) {
          // The destination directory already exists, and it is not managed by the app.
          // Rename the old directory to avoid conflicts.
          Log.info(
            "Import Comic",
            "Directory already exists: ${source.name}\nRenaming the old directory.",
          );
          dest.renameSync(
            findValidDirectoryName(dest.parent.path, "${dest.path}_old"),
          );
        }
        dest.createSync();
        await copyDirectory(source, dest);
        result[source.path] = dest.path;
      }
      return result;
    });
  }

  Future<Map<String?, List<LocalComic>>> _copyComicsToLocalDir(
    Map<String?, List<LocalComic>> comics, {
    LoadingDialogController? controller,
    bool Function()? isCancelled,
  }) async {
    var destPath = LocalManager().path;
    final canonicalDest = path_utils.canonicalize(destPath);
    bool isInLocalStorage(LocalComic comic) {
      final candidate = path_utils.canonicalize(comic.baseDir);
      return candidate != canonicalDest &&
          path_utils.isWithin(canonicalDest, candidate);
    }

    Map<String?, List<LocalComic>> result = {};
    for (var favoriteFolder in comics.keys) {
      if (isCancelled?.call() == true) {
        return result;
      }
      result[favoriteFolder] = comics[favoriteFolder]!
          .where(isInLocalStorage)
          .toList();
      comics[favoriteFolder]!.removeWhere(isInLocalStorage);

      if (comics[favoriteFolder]!.isEmpty) {
        continue;
      }

      try {
        // copy the comics to the local directory
        var pathMap = await compute<Map<String, dynamic>, Map<String, String>>(
          _copyDirectories,
          {
            'toBeCopied': comics[favoriteFolder]!
                .map((e) => e.directory)
                .toList(),
            'destination': destPath,
          },
        );
        //Construct a new object since LocalComic.directory is a final String
        for (var c in comics[favoriteFolder]!) {
          result[favoriteFolder]!.add(
            LocalComic(
              id: c.id,
              title: c.title,
              subtitle: c.subtitle,
              descriptionText: c.descriptionText,
              tags: c.tags,
              directory: pathMap[c.directory]!,
              chapters: c.chapters,
              cover: c.cover,
              comicType: c.comicType,
              downloadedChapters: c.downloadedChapters,
              createdAt: c.createdAt,
              managedByApp: true,
            ),
          );
        }
      } catch (e, s) {
        controller?.addError(e);
        App.rootContext.showMessage(message: "Failed to copy comics".tl);
        Log.error("Import Comic", e.toString(), s);
        return result;
      }
    }
    return result;
  }

  Future<bool> registerComics(
    Map<String?, List<LocalComic>> importedComics,
    bool copy, {
    LoadingDialogController? controller,
    bool Function()? isCancelled,
    bool preserveCreateTime = false,
  }) async {
    final _ImportDialogSession? defaultSession = controller == null
        ? _ImportDialogSession()
        : null;
    controller ??= defaultSession!.controller;
    final effectiveIsCancelled =
        isCancelled ?? (() => defaultSession?.cancelled ?? false);
    try {
      if (effectiveIsCancelled()) return false;
      controller.setProgress(null);
      if (copy) {
        importedComics = await _copyComicsToLocalDir(
          importedComics,
          controller: controller,
          isCancelled: effectiveIsCancelled,
        );
      }
      if (effectiveIsCancelled()) return false;
      int importedCount = 0;
      for (var folder in importedComics.keys) {
        for (var comic in importedComics[folder]!) {
          if (effectiveIsCancelled()) {
            if (importedCount > 0) {
              controller.setMessage(
                "Imported @a comics".tlParams({'a': importedCount}),
              );
            }
            return false;
          }
          var id = LocalManager().findValidId(ComicType.local);
          final localRoot = path_utils.canonicalize(LocalManager().path);
          final comicPath = path_utils.canonicalize(comic.baseDir);
          final managed =
              comicPath != localRoot &&
              path_utils.isWithin(localRoot, comicPath);
          final createdAt = preserveCreateTime
              ? comic.createdAt
              : DateTime.now();
          final toStore =
              managed == comic.managedByApp && createdAt == comic.createdAt
              ? comic
              : LocalComic(
                  id: comic.id,
                  title: comic.title,
                  subtitle: comic.subtitle,
                  descriptionText: comic.descriptionText,
                  tags: comic.tags,
                  directory: comic.directory,
                  chapters: comic.chapters,
                  cover: comic.cover,
                  comicType: comic.comicType,
                  downloadedChapters: comic.downloadedChapters,
                  createdAt: createdAt,
                  managedByApp: managed,
                );
          LocalManager().add(toStore, id);
          importedCount++;
          if (folder != null) {
            LocalFavoritesManager().addComic(
              folder,
              FavoriteItem(
                id: id,
                name: comic.title,
                coverPath: comic.cover,
                author: comic.subtitle,
                type: comic.comicType,
                tags: comic.tags,
                favoriteTime: createdAt,
              ),
            );
          }
        }
      }
      final message = "Imported @a comics".tlParams({'a': importedCount});
      controller.setMessage(message);
      App.rootContext.showMessage(message: message);
    } catch (e, s) {
      controller.fail(e);
      App.rootContext.showMessage(message: "Failed to register comics".tl);
      Log.error("Import Comic", e.toString(), s);
      return false;
    } finally {
      controller.close();
    }
    return true;
  }
}
