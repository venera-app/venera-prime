part of 'settings_page.dart';

class AppSettings extends StatefulWidget {
  const AppSettings({super.key});

  @override
  State<AppSettings> createState() => _AppSettingsState();
}

class _AppSettingsState extends State<AppSettings> {
  int? _scheduledPopupToken;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _maybeOpenPopupForSearchTarget();
  }

  void _maybeOpenPopupForSearchTarget() {
    final scope = SettingsSearchScope.maybeOf(context);
    final target = scope?.target;
    if (target == null || target.isHandled) return;
    if (target.categoryIndex != 4 || target.titleKey != 'Auto Sync Data') {
      return;
    }
    if (_scheduledPopupToken == target.token) return;
    _scheduledPopupToken = target.token;

    final query = scope!.query;
    final aliasMatchedTitles = scope.aliasMatchedTitles;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || target.isHandled) return;
      if (!target.claim()) return;
      final popupTarget = SettingsSearchTarget(
        categoryIndex: 4,
        titleKey: target.titleKey,
        token: target.token,
      );
      unawaited(
        showWebdavSettings(
          context,
          searchQuery: query,
          searchTarget: popupTarget,
          aliasMatchedTitles: aliasMatchedTitles,
        ),
      );
    });
  }

  Future<void> _cleanAbandonedDownload() async {
    try {
      final folders = await LocalManager().abandonedDownloads();
      if (!mounted) return;
      if (folders.isEmpty) {
        context.showMessage(message: 'No abandoned downloads'.tl);
        return;
      }
      final dir = await showDialog<Directory>(
        context: context,
        builder: (context) => SimpleDialog(
          title: Text('Clean abandoned downloads'.tl),
          children: [
            for (final folder in folders)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, folder),
                child: Text(folder.name),
              ),
          ],
        ),
      );
      if (dir == null || !mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Delete folder and all its files?'.tl),
          content: Text(dir.path),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text('Cancel'.tl),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text('Delete'.tl),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        await ImportComic.withLibraryLock(
          () => LocalManager().deleteAbandonedDownload(dir),
        );
      }
    } catch (error) {
      if (mounted) context.showMessage(message: formatUserError(error));
    }
  }

  Future<void> _applyStoragePath(
    BuildContext context,
    String result, {
    bool isDefaultTarget = false,
  }) async {
    String? missing;
    try {
      final old = LocalManager().directory;
      if (!await old.exists()) {
        if (!context.mounted) return;
        final proceed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(
              'Previous folder unavailable. Switch without moving files?'.tl,
            ),
            content: Text(old.path),
            actions: [
              for (final yes in [false, true])
                TextButton(
                  onPressed: () => Navigator.pop(ctx, yes),
                  child: Text((yes ? 'Continue' : 'Cancel').tl),
                ),
            ],
          ),
        );
        if (proceed != true) return;
        missing = old.path;
      }
    } catch (error) {
      if (context.mounted) {
        context.showMessage(message: formatUserError(error));
      }
      return;
    }

    String targetPath;
    if (isDefaultTarget) {
      targetPath = result;
      final defaultDir = Directory(targetPath);
      if (await defaultDir.exists()) {
        StorageDirectoryInspection inspection;
        try {
          inspection = await LocalManager().inspectStorageTarget(targetPath);
        } catch (error) {
          if (context.mounted) {
            context.showMessage(message: formatUserError(error));
          }
          return;
        }
        if (inspection.hasUserContents) {
          if (!context.mounted) return;
          final adopt = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text('Built-in folder already has files'.tl),
              content: Text(
                'The default built-in folder already contains files:\n@path\n\nSwitch to it directly without copying or deleting?'
                    .tlParams({'path': targetPath}),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text('Cancel'.tl),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text('Switch directly'.tl),
                ),
              ],
            ),
          );
          if (adopt != true) return;
          final err = await ImportComic.withLibraryLock(
            () => LocalManager().switchToExistingLibrary(targetPath),
          );
          if (!context.mounted) return;
          context.showMessage(message: err ?? 'Path set successfully'.tl);
          if (err == null) setState(() {});
          return;
        }
      }
    } else {
      StorageDirectoryInspection inspection;
      try {
        inspection = await LocalManager().inspectStorageTarget(result);
      } catch (error) {
        if (context.mounted) {
          context.showMessage(message: formatUserError(error));
        }
        return;
      }

      if (inspection.hasExistingLibrary) {
        if (!context.mounted) return;
        final action = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Existing library detected'.tl),
            content: Text(
              'An existing library may already be present at:\n@existing\n\nChoose whether to adopt it directly (no copy/delete) or create a new isolated folder:\n@next'
                  .tlParams({
                    'existing': inspection.existingLibraryPath!,
                    'next': inspection.suggestedNewPath,
                  }),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text('Cancel'.tl),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'create'),
                child: Text('Create separate folder'.tl),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, 'adopt'),
                child: Text('Use existing library'.tl),
              ),
            ],
          ),
        );
        if (action == null) return;
        if (action == 'adopt') {
          final err = await ImportComic.withLibraryLock(
            () => LocalManager().switchToExistingLibrary(
              inspection.existingLibraryPath!,
            ),
          );
          if (!context.mounted) return;
          context.showMessage(message: err ?? 'Path set successfully'.tl);
          if (err == null) setState(() {});
          return;
        }
      }
      targetPath = inspection.suggestedNewPath;
    }

    var migrateFiles = true;
    if (missing == null &&
        !LocalManager().isSameStoragePath(targetPath) &&
        await LocalManager().hasExistingDownloads()) {
      if (!context.mounted) return;
      final moveChoice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Existing downloads detected'.tl),
          content: Text(
            'Existing downloads were found at:\n@old\n\nTarget folder:\n@next\n\nChoose "Migrate" to copy, verify, and clean up the old folder, or "Do not migrate" to switch paths and keep the old files.'
                .tlParams({'old': LocalManager().path, 'next': targetPath}),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('Cancel'.tl),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'skip'),
              child: Text('Do not migrate'.tl),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'migrate'),
              child: Text('Migrate'.tl),
            ),
          ],
        ),
      );
      if (moveChoice == null) return;
      migrateFiles = moveChoice == 'migrate';
    }

    if (!migrateFiles) {
      final targetDir = Directory(targetPath);
      var createdTargetDir = false;
      try {
        if (!await targetDir.exists()) {
          await targetDir.create(recursive: true);
          createdTargetDir = true;
        }
      } catch (error) {
        if (context.mounted) {
          context.showMessage(message: formatUserError(error));
        }
        return;
      }
      final err = await ImportComic.withLibraryLock(
        () => LocalManager().switchToExistingLibrary(targetPath),
      );
      if (err != null && createdTargetDir) {
        try {
          if (await targetDir.exists()) {
            await targetDir.delete(recursive: true);
          }
        } catch (_) {}
      }
      if (!context.mounted) return;
      context.showMessage(
        message:
            err ??
            'Path switched. Existing downloads were kept at the old folder.'.tl,
      );
      if (err == null) setState(() {});
      return;
    }

    var cancelled = false;
    var loadingDialog = showLoadingDialog(
      App.rootContext,
      allowBackground: true,
      withProgress: true,
      taskKey: 'storage-migration',
      onCancel: targetPath.startsWith('android://')
          ? () => cancelled = true
          : null,
      message: "Set New Storage Path".tl,
    );
    String? cleanupWarning;
    try {
      final res = await ImportComic.withLibraryLock(
        () => LocalManager().migrateStoragePath(
          targetPath,
          confirmedUnavailablePath: missing,
          createTargetIfMissing: true,
          isCancelled: () => cancelled,
          onProgress: (completedFiles, totalFiles, completedBytes, totalBytes) {
            if (totalFiles > 0) {
              loadingDialog.setProgress(completedFiles / totalFiles);
              loadingDialog.setMessage(
                '${"Set New Storage Path".tl} ($completedFiles/$totalFiles · ${bytesToReadableString(completedBytes)}/${bytesToReadableString(totalBytes)})',
              );
            }
          },
        ),
      );
      if (!res.isSuccess) loadingDialog.fail(res.error!);
      cleanupWarning = res.cleanupWarning;
      if (context.mounted) {
        context.showMessage(message: res.error ?? "Path set successfully".tl);
        if (res.switched) setState(() {});
      }
    } catch (error) {
      loadingDialog.fail(error);
      if (context.mounted) {
        context.showMessage(message: formatUserError(error));
      }
    } finally {
      loadingDialog.close();
    }
    if (cleanupWarning != null && App.rootContext.mounted) {
      await showDialog<void>(
        context: App.rootContext,
        builder: (ctx) => AlertDialog(
          title: Text('Old folder cleanup failed'.tl),
          content: SelectableText(cleanupWarning!),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text('Close'.tl),
            ),
          ],
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return SmoothCustomScrollView(
      cacheExtent: SettingsSearchScope.cacheExtentOf(context),
      slivers: [
        SliverAppbar(title: Text("App".tl)),
        _SettingPartTitle(title: "Background tasks".tl, icon: Icons.task_alt),
        _SwitchSetting(
          title: "Floating task button".tl,
          settingKey: 'showBackgroundTaskButton',
          subtitle: "Hiding the button does not stop background tasks.".tl,
        ).toSliver(),
        ListTile(
          title: HighlightedText(text: "Background tasks".tl),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => showBackgroundTasks(context),
        ).toSliver(),
        _SettingPartTitle(title: "Data".tl, icon: Icons.storage),
        ListTile(
          title: HighlightedText(text: "Storage Path for local comics".tl),
          subtitle: Text(LocalManager().path, softWrap: false),
          trailing: IconButton(
            icon: const Icon(Icons.copy),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: LocalManager().path));
              context.showMessage(message: "Path copied to clipboard".tl);
            },
          ),
        ).toSliver(),
        _CallbackSetting(
          title: "Set New Storage Path".tl,
          subtitle:
              "Choose a folder for your local library. Finish or cancel queued downloads before moving."
                  .tl,
          actionTitle: "Set".tl,
          callback: () async {
            String? result;
            try {
              if (App.isAndroid) {
                var picker = DirectoryPicker();
                result = (await picker.pickDirectory())?.path;
              } else if (App.isIOS) {
                result = await selectDirectoryIOS();
              } else {
                result = await selectDirectory();
              }
            } catch (error) {
              if (context.mounted) {
                context.showMessage(message: formatUserError(error));
              }
              return;
            }
            if (result == null) return;
            await _applyStoragePath(context, result);
          },
        ).toSliver(),
        _CallbackSetting(
          title: "Restore default storage path".tl,
          subtitle:
              "Switch back to the app's built-in storage folder (faster downloads, cleared on uninstall)."
                  .tl,
          actionTitle: "Restore".tl,
          callback: () async {
            final defaultPath = await LocalManager().findDefaultPath();
            if (!context.mounted) return;
            if (LocalManager().isSameStoragePath(defaultPath)) {
              context.showMessage(
                message: "Already using default storage path".tl,
              );
              return;
            }
            await _applyStoragePath(context, defaultPath, isDefaultTarget: true);
          },
        ).toSliver(),
        _CallbackSetting(
          title: 'Clean abandoned downloads'.tl,
          actionTitle: 'Select'.tl,
          callback: _cleanAbandonedDownload,
        ).toSliver(),
        _CallbackSetting(
          title: "Refresh local library".tl,
          callback: () async {
            var cancelled = false;
            final loading = showLoadingDialog(
              context,
              allowBackground: true,
              withProgress: true,
              message: 'Refresh local library'.tl,
              onCancel: () => cancelled = true,
            );
            try {
              final result = await ImportComic.withLibraryLock(
                () => LocalManager().refresh(
                  isCanceled: () => cancelled,
                  onProgress: (processed, total) {
                    if (total > 0) {
                      loading.setProgress(processed / total);
                      loading.setMessage(
                        '${"Refresh local library".tl} ($processed/$total)',
                      );
                    }
                  },
                ),
              );
              if (cancelled) return;
              LocalComicsPage.clearSizeCache();
              final message = "Found @found comics, @missing missing".tlParams({
                'found': result.discovered,
                'missing': result.missing,
              });
              loading.setMessage(message);
              if (context.mounted) context.showMessage(message: message);
            } catch (error) {
              loading.fail(error);
              if (context.mounted) {
                context.showMessage(message: formatUserError(error));
              }
            } finally {
              loading.close();
            }
          },
          actionTitle: "Refresh".tl,
        ).toSliver(),
        ValueListenableBuilder<int>(
          valueListenable: CacheManager().sizeListenable,
          builder: (context, size, _) => ListTile(
            title: HighlightedText(text: "Cache Size".tl),
            subtitle: Text(bytesToReadableString(size)),
          ),
        ).toSliver(),
        const CacheRetentionSetting().toSliver(),
        const TaskStatusText(
          taskKey: 'cache-cleanup',
        ).paddingHorizontal(16).toSliver(),
        _CallbackSetting(
          title: "Clear Cache".tl,
          actionTitle: "Clear".tl,
          callback: () async {
            var loadingDialog = showLoadingDialog(
              App.rootContext,
              barrierDismissible: false,
              allowCancel: false,
              allowBackground: true,
              taskKey: 'cache-clear',
              message: 'Clear Cache'.tl,
            );
            try {
              await CacheManager().clear();
              // Also drop decoded in-memory images so corrupted/black GPU
              // textures are not reused until process restart (#49).
              PaintingBinding.instance.imageCache.clear();
              PaintingBinding.instance.imageCache.clearLiveImages();
              if (context.mounted) {
                context.showMessage(message: "Cache cleared".tl);
              }
            } catch (error) {
              loadingDialog.fail(error);
            } finally {
              loadingDialog.close();
            }
          },
        ).toSliver(),
        _CallbackSetting(
          title: "Cache Limit".tl,
          subtitle: "${appdata.settings['cacheSize']} MB",
          callback: () {
            showInputDialog(
              context: context,
              title: "Set Cache Limit".tl,
              hintText: "Size in MB".tl,
              inputValidator: RegExp(r"^\d+$"),
              onConfirm: (value) {
                appdata.settings['cacheSize'] = int.parse(value);
                appdata.saveData();
                setState(() {});
                CacheManager().setLimitSize(appdata.settings['cacheSize']);
                return null;
              },
            );
          },
          actionTitle: 'Set'.tl,
        ).toSliver(),
        _CallbackSetting(
          title: "Export App Data".tl,
          subtitle:
              "Backups contain passwords, tokens and cookies. Store them securely and do not share them."
                  .tl,
          callback: () async {
            final includeDownloads = await showDialog<bool>(
              context: context,
              builder: (context) => SimpleDialog(
                title: Text('Export App Data'.tl),
                children: [
                  for (final include in [false, true])
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(context, include),
                      child: Text(
                        (include
                                ? 'Include downloaded comics'
                                : 'Accounts and settings only')
                            .tl,
                      ),
                    ),
                ],
              ),
            );
            if (includeDownloads == null || !context.mounted) return;
            final controller = showLoadingDialog(
              context,
              allowCancel: false,
              allowBackground: true,
              message: 'Export App Data'.tl,
            );
            File? file;
            try {
              file = await ImportComic.withLibraryLock(
                () => exportAppData(false, includeDownloads),
              );
              await saveFile(filename: "data.venera", file: file);
            } catch (error) {
              controller.fail(error);
              if (context.mounted) {
                context.showMessage(message: formatUserError(error));
              }
            } finally {
              await file?.deleteIgnoreError();
              controller.close();
            }
          },
          actionTitle: 'Export'.tl,
        ).toSliver(),
        _CallbackSetting(
          title: "Import App Data".tl,
          subtitle:
              "Import only trusted backups. Saved accounts and login sessions will be restored."
                  .tl,
          callback: () async {
            final file = await selectFile(ext: ['venera', 'picadata']);
            if (file == null || !context.mounted) return;
            // Backup import replaces live databases, so keep its view modal.
            final controller = showLoadingDialog(
              context,
              allowCancel: false,
              barrierDismissible: false,
              message: 'Import App Data'.tl,
            );
            final cacheFile = File(
              FilePath.join(App.cachePath, 'import_data_temp'),
            );
            var importResult = const ImportAppDataResult();
            var importedVenera = false;
            try {
              await file.saveTo(cacheFile.path);
              if (file.name.endsWith('picadata')) {
                await importPicaData(cacheFile);
              } else {
                importedVenera = true;
                importResult = await ImportComic.withLibraryLock(
                  () => importAppDataWithReport(cacheFile),
                );
              }
            } catch (error, stack) {
              controller.fail(error);
              Log.error('Import data', error, stack);
              if (context.mounted) {
                context.showMessage(message: 'Failed to import data'.tl);
              }
            } finally {
              await cacheFile.deleteIgnoreError();
              controller.close();
              App.forceRebuild();
            }
            if (importedVenera &&
                (importResult.settingsReport != null ||
                    importResult.skippedSources.isNotEmpty)) {
              final report = importResult.settingsReport;
              final lines = <String>[];
              if (report != null) {
                lines.add(
                  'Restored settings: @count'.tlParams({
                    'count': report.restoredCount,
                  }),
                );
                if (report.preservedFields.isNotEmpty) {
                  lines.add(
                    'Preserved local fields: @fields'.tlParams({
                      'fields': report.preservedFields.join(', '),
                    }),
                  );
                }
                if (report.discardedFields.isNotEmpty) {
                  lines.add(
                    'Discarded invalid fields: @fields'.tlParams({
                      'fields': report.discardedFields.join(', '),
                    }),
                  );
                }
              }
              if (importResult.skippedSources.isNotEmpty) {
                lines.add(
                  'Skipped empty source scripts: @files'.tlParams({
                    'files': importResult.skippedSources.join('\n'),
                  }),
                );
              }
              await showDialog<void>(
                context: App.rootContext,
                builder: (context) => AlertDialog(
                  title: Text(
                    (importResult.skippedSources.isNotEmpty ||
                                (report?.discardedFields.isNotEmpty ?? false)
                            ? 'Import completed with warnings'
                            : 'Import completed')
                        .tl,
                  ),
                  scrollable: true,
                  content: SelectableText(lines.join('\n\n')),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text('Close'.tl),
                    ),
                  ],
                ),
              );
            }
          },
          actionTitle: 'Import'.tl,
        ).toSliver(),
        _CallbackSetting(
          title: "Data Sync".tl,
          subtitle:
              "WebDAV sync includes source accounts and cookies. Use a trusted HTTPS server."
                  .tl,
          callback: () async {
            showWebdavSettings(context);
          },
          actionTitle: 'Set'.tl,
        ).toSliver(),
        _CallbackSetting(
          title: "Reading statistics".tl,
          callback: () => context.to(() => const ReadingStatisticsPage()),
          actionTitle: "Open".tl,
        ).toSliver(),
        _CallbackSetting(
          title: "WebDAV config QR code".tl,
          subtitle: "Quickly migrate WebDAV settings to another device.".tl,
          callback: showWebdavConfigQrCode,
          actionTitle: 'Show'.tl,
        ).toSliver(),
        _CallbackSetting(
          title: "Scan WebDAV config QR code".tl,
          callback: scanWebdavConfigQrCode,
          actionTitle: 'Scan'.tl,
        ).toSliver(),
        _SettingPartTitle(title: "User".tl, icon: Icons.person_outline),
        SelectSetting(
          title: "Language".tl,
          settingKey: "language",
          optionTranslation: const {
            "system": "System",
            "zh-CN": "简体中文",
            "zh-TW": "繁體中文",
            "en-US": "English",
          },
          onChanged: () {
            App.forceRebuild();
          },
        ).toSliver(),
        _SwitchSetting(
          title: "Convert Traditional Chinese to Simplified".tl,
          settingKey: "convertTraditionalToSimplified",
          onChanged: () {
            App.forceRebuild();
          },
        ).toSliver(),
        if (!App.isLinux)
          _SwitchSetting(
            title: "Authorization Required".tl,
            settingKey: "authorizationRequired",
            onChanged: () async {
              var current = appdata.settings['authorizationRequired'];
              if (current) {
                final auth = LocalAuthentication();
                final bool canAuthenticateWithBiometrics =
                    await auth.canCheckBiometrics;
                final bool canAuthenticate =
                    canAuthenticateWithBiometrics ||
                    await auth.isDeviceSupported();
                if (!canAuthenticate) {
                  context.showMessage(message: "Biometrics not supported".tl);
                  setState(() {
                    appdata.settings['authorizationRequired'] = false;
                  });
                  appdata.saveData();
                  return;
                }
              }
            },
          ).toSliver(),
      ],
    );
  }

  void showWebdavConfigQrCode() {
    var config = _WebdavQrConfig.fromCurrentSettings();
    if (!config.isValid) {
      context.showMessage(message: "WebDAV is not configured.".tl);
      return;
    }
    _showWebdavConfigQrCodeDialog(context, config);
  }

  Future<void> scanWebdavConfigQrCode() async {
    if (App.isWindows || App.isLinux) {
      context.showMessage(
        message: "QR scanning is not supported on this platform.".tl,
      );
      return;
    }
    var config = await context.to<_WebdavQrConfig>(
      () => const _WebdavQrScannerPage(),
    );
    if (!mounted || config == null) {
      return;
    }
    await _applyWebdavQrConfig(config, enableAutoSync: false);
    setState(() {});
    if (!mounted) return;
    await _promptAndSyncWebdavAfterQr(context, config);
  }

  Future<void> _applyWebdavQrConfig(
    _WebdavQrConfig config, {
    required bool enableAutoSync,
  }) async {
    appdata.settings['webdav'] = [config.url, config.user, config.pass];
    appdata.settings['disableSyncFields'] = config.disableSync;
    appdata.implicitData['webdavAutoSync'] = enableAutoSync && config.autoSync;
    appdata.writeImplicitData();
    await appdata.saveData(false);
  }
}

Future<String?> _confirmOverwriteNewerRemote(
  BuildContext context,
  String message,
) {
  final detail = message.replaceFirst(DataSync.remoteNewerPrefix, '').trim();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text("Remote backup is newer".tl),
      content: Text(
        "A newer backup already exists on WebDAV (@detail).\n\nUploading now will advance the version and may prune today's previous backup. Download first to stay safe, or confirm overwrite."
            .tlParams({'detail': detail}),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text("Cancel".tl),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, 'upload'),
          child: Text("Upload anyway".tl),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, 'download'),
          child: Text("Download".tl),
        ),
      ],
    ),
  );
}

Future<String?> _showWebdavPostScanDialog(
  BuildContext context,
  String url,
) {
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text("WebDAV configuration imported".tl),
      content: Text(
        "WebDAV URL:\n@url\n\nChoose whether to upload local data, download remote data, or skip syncing for now."
            .tlParams({'url': url}),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, 'skip'),
          child: Text("Skip".tl),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, 'upload'),
          child: Text("Upload".tl),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, 'download'),
          child: Text("Download".tl),
        ),
      ],
    ),
  );
}

Future<bool> _promptAndSyncWebdavAfterQr(
  BuildContext context,
  _WebdavQrConfig config,
) async {
  final action = await _showWebdavPostScanDialog(context, config.url);
  if (!context.mounted) return false;
  if (action == null || action == 'skip') {
    appdata.implicitData['webdavAutoSync'] = false;
    appdata.writeImplicitData();
    context.showMessage(
      message:
          "WebDAV configuration imported (auto-sync paused to prevent overwriting remote backups)."
              .tl,
    );
    return true;
  }
  final sync = DataSync();
  var chosen = action;
  var allowOverwrite = false;
  while (true) {
    final loading = showLoadingDialog(
      App.rootContext,
      message: (chosen == 'upload' ? 'Uploading data...' : 'Downloading data...')
          .tl,
      trackTask: false,
    );
    Res<bool> res;
    try {
      res = chosen == 'upload'
          ? await sync.uploadData(
              force: true,
              allowOverwriteNewer: allowOverwrite,
            )
          : await sync.downloadData();
    } catch (e) {
      loading.close();
      if (context.mounted) {
        context.showMessage(message: formatUserError(e));
      }
      return false;
    }
    loading.close();
    if (!context.mounted) return false;
    if (res.error &&
        chosen == 'upload' &&
        DataSync.isRemoteNewerError(res.errorMessage)) {
      final decision = await _confirmOverwriteNewerRemote(
        context,
        res.errorMessage!,
      );
      if (!context.mounted) return false;
      if (decision == 'download') {
        chosen = 'download';
        continue;
      }
      if (decision == 'upload') {
        allowOverwrite = true;
        continue;
      }
      return false;
    }
    if (res.error) {
      context.showMessage(message: res.errorMessage ?? "Sync failed".tl);
      return false;
    }
    if (config.autoSync) {
      appdata.implicitData['webdavAutoSync'] = true;
      appdata.writeImplicitData();
    }
    context.showMessage(
      message: (chosen == 'upload' ? 'Upload completed' : 'Download completed')
          .tl,
    );
    return true;
  }
}

void _showWebdavConfigQrCodeDialog(
  BuildContext context,
  _WebdavQrConfig config,
) {
  var data = config.toQrData();
  showDialog(
    context: context,
    builder: (context) {
      return ContentDialog(
        title: "WebDAV config QR code".tl,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              "Scan this QR code on another device to import the WebDAV configuration."
                  .tl,
            ).paddingHorizontal(16),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
              ),
              child: QrImageView(
                data: data,
                version: QrVersions.auto,
                size: math.min(context.width - 96, 280),
                backgroundColor: Colors.white,
                errorCorrectionLevel: QrErrorCorrectLevel.M,
              ),
            ).toCenter(),
            const SizedBox(height: 12),
            Text(
              "The QR code contains your WebDAV password. Only show it to trusted devices."
                  .tl,
              style: ts.s14,
            ).paddingHorizontal(16),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: data));
              context.showMessage(message: "Copied to clipboard".tl);
            },
            child: Text("Copy".tl),
          ),
          TextButton(onPressed: context.pop, child: Text("Close".tl)),
        ],
      );
    },
  );
}

class _WebdavQrConfig {
  const _WebdavQrConfig({
    required this.url,
    required this.user,
    required this.pass,
    required this.disableSync,
    required this.autoSync,
  });

  static const _type = "venera.webdav";
  static const _version = 1;

  final String url;
  final String user;
  final String pass;
  final String disableSync;
  final bool autoSync;

  bool get isValid => url.trim().isNotEmpty;

  factory _WebdavQrConfig.fromCurrentSettings() {
    var configs = appdata.settings['webdav'];
    var url = "";
    var user = "";
    var pass = "";
    if (configs is List && configs.whereType<String>().length == 3) {
      url = configs[0];
      user = configs[1];
      pass = configs[2];
    }
    var disableSync = appdata.settings['disableSyncFields'];
    return _WebdavQrConfig(
      url: url,
      user: user,
      pass: pass,
      disableSync: disableSync is String ? disableSync : "",
      autoSync: appdata.implicitData['webdavAutoSync'] ?? true,
    );
  }

  factory _WebdavQrConfig.fromFields({
    required String url,
    required String user,
    required String pass,
    required String disableSync,
    required bool autoSync,
  }) {
    return _WebdavQrConfig(
      url: url,
      user: user,
      pass: pass,
      disableSync: disableSync,
      autoSync: autoSync,
    );
  }

  String toQrData() {
    return jsonEncode({
      "type": _type,
      "version": _version,
      "webdav": {
        "url": url,
        "user": user,
        "pass": pass,
        "autoSync": autoSync,
        "disableSyncFields": disableSync,
      },
    });
  }

  static _WebdavQrConfig? tryParse(String data) {
    try {
      var json = jsonDecode(data);
      if (json is! Map ||
          json["type"] != _type ||
          json["version"] != _version ||
          json["webdav"] is! Map) {
        return null;
      }
      var webdav = json["webdav"] as Map;
      var url = webdav["url"];
      var user = webdav["user"];
      var pass = webdav["pass"];
      if (url is! String || user is! String || pass is! String) {
        return null;
      }
      var disableSync = webdav["disableSyncFields"];
      var autoSync = webdav["autoSync"];
      return _WebdavQrConfig(
        url: url,
        user: user,
        pass: pass,
        disableSync: disableSync is String ? disableSync : "",
        autoSync: autoSync is bool ? autoSync : true,
      );
    } catch (_) {
      return null;
    }
  }
}

class _WebdavQrScannerPage extends StatefulWidget {
  const _WebdavQrScannerPage();

  @override
  State<_WebdavQrScannerPage> createState() => _WebdavQrScannerPageState();
}

class _WebdavQrScannerPageState extends State<_WebdavQrScannerPage> {
  final controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
  );

  bool handled = false;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void handleDetect(BarcodeCapture capture) {
    if (handled) {
      return;
    }
    for (var barcode in capture.barcodes) {
      var data = barcode.rawValue;
      if (data == null) {
        continue;
      }
      var config = _WebdavQrConfig.tryParse(data);
      if (config == null || !config.isValid) {
        context.showMessage(message: "Invalid WebDAV config QR code.".tl);
        continue;
      }
      handled = true;
      controller.stop();
      context.pop(config);
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: Appbar(title: Text("Scan WebDAV config QR code".tl)),
      body: Stack(
        children: [
          MobileScanner(
            controller: controller,
            onDetect: handleDetect,
            onDetectError: (error, stackTrace) {
              context.showMessage(message: formatUserError(error));
            },
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              color: Colors.black.withValues(alpha: 0.6),
              child: Text(
                "Point the camera at a Venera WebDAV config QR code.".tl,
                style: const TextStyle(color: Colors.white),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class LogsPage extends StatefulWidget {
  const LogsPage({super.key});

  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  String logLevelToShow = "all";

  @override
  Widget build(BuildContext context) {
    var logToShow = logLevelToShow == "all"
        ? Log.logs
        : Log.logs.where((log) => log.level.name == logLevelToShow).toList();
    return Scaffold(
      appBar: Appbar(
        title: Text(
          "${'Logs'.tl} (${bytesToReadableString(Log.totalLogSizeBytes())})",
        ),
        actions: [
          IconButton(
            onPressed: () => setState(() {
              final RelativeRect position = RelativeRect.fromLTRB(
                MediaQuery.of(context).size.width,
                MediaQuery.of(context).padding.top + kToolbarHeight,
                0.0,
                0.0,
              );
              showMenu(
                context: context,
                position: position,
                items: [
                  PopupMenuItem(
                    child: Text("all"),
                    onTap: () => setState(() => logLevelToShow = "all"),
                  ),
                  PopupMenuItem(
                    child: Text("info"),
                    onTap: () => setState(() => logLevelToShow = "info"),
                  ),
                  PopupMenuItem(
                    child: Text("warning"),
                    onTap: () => setState(() => logLevelToShow = "warning"),
                  ),
                  PopupMenuItem(
                    child: Text("error"),
                    onTap: () => setState(() => logLevelToShow = "error"),
                  ),
                ],
              );
            }),
            icon: const Icon(Icons.filter_list_outlined),
          ),
          IconButton(
            onPressed: () => setState(() {
              final RelativeRect position = RelativeRect.fromLTRB(
                MediaQuery.of(context).size.width,
                MediaQuery.of(context).padding.top + kToolbarHeight,
                0.0,
                0.0,
              );
              showMenu(
                context: context,
                position: position,
                items: [
                  PopupMenuItem(
                    child: Text("Clear".tl),
                    onTap: () => setState(() => Log.clear()),
                  ),
                  PopupMenuItem(
                    child: Text("Disable Length Limitation".tl),
                    onTap: () {
                      Log.ignoreLimitation = true;
                      context.showMessage(
                        message: "Only valid for this run".tl,
                      );
                    },
                  ),
                  PopupMenuItem(
                    child: Text("View error log".tl),
                    onTap: () => showErrorLogDialog(context),
                  ),
                  PopupMenuItem(
                    child: Text("Export".tl),
                    onTap: () => saveLog(Log().toString()),
                  ),
                ],
              );
            }),
            icon: const Icon(Icons.more_horiz),
          ),
        ],
      ),
      body: ListView.builder(
        reverse: true,
        controller: ScrollController(),
        itemCount: logToShow.length,
        itemBuilder: (context, index) {
          index = logToShow.length - index - 1;
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: SelectionArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        decoration: BoxDecoration(
                          color: Theme.of(
                            context,
                          ).colorScheme.surfaceContainerHighest,
                          borderRadius: const BorderRadius.all(
                            Radius.circular(16),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(5, 0, 5, 1),
                          child: Text(logToShow[index].title),
                        ),
                      ),
                      const SizedBox(width: 3),
                      Container(
                        decoration: BoxDecoration(
                          color: [
                            Theme.of(context).colorScheme.error,
                            Theme.of(context).colorScheme.errorContainer,
                            Theme.of(context).colorScheme.primaryContainer,
                          ][logToShow[index].level.index],
                          borderRadius: const BorderRadius.all(
                            Radius.circular(16),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(5, 0, 5, 1),
                          child: Text(
                            logToShow[index].level.name,
                            style: TextStyle(
                              color: logToShow[index].level.index == 0
                                  ? Colors.white
                                  : Colors.black,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  Text(logToShow[index].content),
                  Text(
                    logToShow[index].time.toString().replaceAll(
                      RegExp(r"\.\w+"),
                      "",
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      Clipboard.setData(
                        ClipboardData(text: logToShow[index].content),
                      );
                    },
                    child: Text("Copy".tl),
                  ),
                  const Divider(),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void saveLog(String log) async {
    saveFile(data: utf8.encode(log), filename: 'log.txt');
  }
}

Future<void> showWebdavSettings(
  BuildContext context, {
  String searchQuery = '',
  SettingsSearchTarget? searchTarget,
  Map<int, Set<String>> aliasMatchedTitles = const {},
}) => showPopUpWidget<void>(
  context,
  SettingsSearchScope(
    query: searchQuery,
    target: searchTarget,
    aliasMatchedTitles: aliasMatchedTitles,
    child: const _SettingsCategoryScope(
      categoryIndex: 4,
      child: _WebdavSetting(),
    ),
  ),
);

class _WebdavSetting extends StatefulWidget {
  const _WebdavSetting();

  @override
  State<_WebdavSetting> createState() => _WebdavSettingState();
}

class _WebdavSettingState extends State<_WebdavSetting> {
  String url = "";
  String user = "";
  String pass = "";
  String disableSync = "";

  bool autoSync = true;

  bool isTesting = false;
  bool upload = true;

  @override
  void initState() {
    super.initState();
    if (appdata.settings['webdav'] is! List) {
      appdata.settings['webdav'] = [];
    }
    final rawDisableSync = appdata.settings['disableSyncFields'];
    if (rawDisableSync is String && rawDisableSync.trim().isNotEmpty) {
      disableSync = rawDisableSync;
    }
    var configs = appdata.settings['webdav'] as List;
    if (configs.length != 3 || configs.any((value) => value is! String)) {
      return;
    }
    url = configs[0];
    user = configs[1];
    pass = configs[2];
    autoSync = appdata.implicitData['webdavAutoSync'] ?? true;
  }

  void onAutoSyncChanged(bool value) {
    setState(() {
      autoSync = value;
    });
  }

  _WebdavQrConfig get currentConfig => _WebdavQrConfig.fromFields(
    url: url,
    user: user,
    pass: pass,
    disableSync: disableSync,
    autoSync: autoSync,
  );

  void showQrCode() {
    var config = currentConfig;
    if (!config.isValid) {
      context.showMessage(message: "WebDAV is not configured.".tl);
      return;
    }
    _showWebdavConfigQrCodeDialog(context, config);
  }

  Future<void> scanQrCode() async {
    if (App.isWindows || App.isLinux) {
      context.showMessage(
        message: "QR scanning is not supported on this platform.".tl,
      );
      return;
    }
    var config = await context.to<_WebdavQrConfig>(
      () => const _WebdavQrScannerPage(),
    );
    if (!mounted || config == null) {
      return;
    }
    setState(() {
      url = config.url;
      user = config.user;
      pass = config.pass;
      disableSync = config.disableSync;
      autoSync = false;
    });
    appdata.settings['webdav'] = [config.url, config.user, config.pass];
    appdata.settings['disableSyncFields'] = config.disableSync;
    appdata.implicitData['webdavAutoSync'] = false;
    appdata.writeImplicitData();
    await appdata.saveData(false);
    if (!mounted) return;
    final shouldClose = await _promptAndSyncWebdavAfterQr(context, config);
    if (shouldClose && mounted) {
      App.rootPop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopUpWidgetScaffold(
      title: "Webdav",
      body: SingleChildScrollView(
        child: Column(
          children: [
            const SizedBox(height: 12),
            TextField(
              decoration: InputDecoration(
                labelText: "URL",
                hintText: "A valid WebDav directory URL".tl,
                border: OutlineInputBorder(),
              ),
              controller: TextEditingController(text: url),
              onChanged: (value) => url = value,
            ),
            const SizedBox(height: 12),
            TextField(
              decoration: InputDecoration(
                labelText: "Username".tl,
                border: const OutlineInputBorder(),
              ),
              controller: TextEditingController(text: user),
              onChanged: (value) => user = value,
            ),
            const SizedBox(height: 12),
            TextField(
              decoration: InputDecoration(
                labelText: "Password".tl,
                border: const OutlineInputBorder(),
              ),
              controller: TextEditingController(text: pass),
              onChanged: (value) => pass = value,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.qr_code_2),
                    label: Text("Config QR code".tl),
                    onPressed: showQrCode,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.qr_code_scanner),
                    label: Text("Scan config".tl),
                    onPressed: scanQrCode,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              decoration: InputDecoration(
                labelText: "Skip Setting Fields (Optional)".tl,
                hintText: "field0, field1, field2, ...",
                hintStyle: TextStyle(color: Theme.of(context).hintColor),
                border: OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(Icons.help_outline),
                  onPressed: () {
                    showDialog(
                      context: context,
                      builder: (_) => AlertDialog(
                        title: Text("Skip Setting Fields".tl),
                        content: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              "When sync data, skip certain setting fields, which means these won't be uploaded / override."
                                  .tl,
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    "See source code for available fields.".tl,
                                  ),
                                ),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: IconButton(
                                    icon: const Icon(Icons.open_in_new),
                                    onPressed: () {
                                      launchUrlString(
                                        "https://github.com/venera-app/venera/blob/b08f11f6ac49bd07d34b4fcde233ed07e86efbc9/lib/foundation/appdata.dart#L138",
                                      );
                                    },
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              controller: TextEditingController(text: disableSync),
              onChanged: (value) => disableSync = value,
            ),
            const SizedBox(height: 12),
            ListTile(
              leading: Icon(Icons.sync),
              title: HighlightedText(text: "Auto Sync Data".tl),
              contentPadding: EdgeInsets.zero,
              trailing: Switch(value: autoSync, onChanged: onAutoSyncChanged),
            ),
            const SizedBox(height: 12),
            RadioGroup<bool>(
              groupValue: upload,
              onChanged: (value) {
                setState(() {
                  upload = value ?? upload;
                });
              },
              child: Row(
                children: [
                  Text("Operation".tl),
                  Radio<bool>(value: true),
                  Text("Upload".tl),
                  Radio<bool>(value: false),
                  Text("Download".tl),
                ],
              ),
            ),
            const SizedBox(height: 16),
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              child: autoSync
                  ? Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primaryContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.info_outline, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              "Once the operation is successful, app will automatically sync data with the server."
                                  .tl,
                            ),
                          ),
                        ],
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            const SizedBox(height: 16),
            Center(
              child: Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.save_outlined),
                    label: Text('Save'.tl),
                    onPressed: isTesting
                        ? null
                        : () async {
                            appdata.settings['webdav'] =
                                url.trim().isEmpty &&
                                    user.trim().isEmpty &&
                                    pass.trim().isEmpty
                                ? []
                                : [url.trim(), user, pass];
                            appdata.settings['disableSyncFields'] = disableSync;
                            appdata.implicitData['webdavAutoSync'] = autoSync;
                            appdata.writeImplicitData();
                            await appdata.saveData(false);
                            if (!context.mounted) return;
                            context.showMessage(message: 'Saved'.tl);
                            App.rootPop();
                          },
                  ),
                  Button.filled(
                    isLoading: isTesting,
                    onPressed: () async {
                      var oldConfig = appdata.settings['webdav'];
                      var oldAutoSync = appdata.implicitData['webdavAutoSync'];
                      var oldDisableSync =
                          appdata.settings['disableSyncFields'];
                      final sync = DataSync();

                      if (url.trim().isEmpty &&
                          user.trim().isEmpty &&
                          pass.trim().isEmpty) {
                        appdata.settings['webdav'] = [];
                        appdata.implicitData['webdavAutoSync'] = false;
                        appdata.writeImplicitData();
                        appdata.saveData(false);
                        context.showMessage(message: "Saved".tl);
                        App.rootPop();
                        return;
                      }

                      void restoreOldConfig() {
                        appdata.settings['webdav'] = oldConfig;
                        appdata.settings['disableSyncFields'] = oldDisableSync;
                        appdata.implicitData['webdavAutoSync'] = oldAutoSync;
                        appdata.writeImplicitData();
                        appdata.saveData(false);
                      }

                      appdata.settings['webdav'] = [url.trim(), user, pass];
                      appdata.settings['disableSyncFields'] = disableSync;
                      appdata.implicitData['webdavAutoSync'] = autoSync;
                      appdata.writeImplicitData();

                      setState(() {
                        isTesting = true;
                      });
                      var testResult = upload
                          ? await sync.uploadData(force: true)
                          : await sync.downloadData();
                      if (!mounted) {
                        restoreOldConfig();
                        return;
                      }
                      if (testResult.error &&
                          upload &&
                          DataSync.isRemoteNewerError(
                            testResult.errorMessage,
                          )) {
                        final decision = await _confirmOverwriteNewerRemote(
                          context,
                          testResult.errorMessage!,
                        );
                        if (!mounted) {
                          restoreOldConfig();
                          return;
                        }
                        if (decision == 'download') {
                          testResult = await sync.downloadData();
                        } else if (decision == 'upload') {
                          testResult = await sync.uploadData(
                            force: true,
                            allowOverwriteNewer: true,
                          );
                        } else {
                          restoreOldConfig();
                          setState(() {
                            isTesting = false;
                          });
                          return;
                        }
                      }
                      if (!mounted) {
                        if (testResult.error) {
                          restoreOldConfig();
                        }
                        return;
                      }
                      if (testResult.error) {
                        setState(() {
                          isTesting = false;
                        });
                        restoreOldConfig();
                        context.showMessage(message: testResult.errorMessage!);
                        context.showMessage(message: "Saved Failed".tl);
                      } else {
                        appdata.saveData(false);
                        context.showMessage(message: "Saved".tl);
                        App.rootPop();
                      }
                    },
                    child: Text("Continue".tl),
                  ),
                ],
              ),
            ),
          ],
        ).paddingHorizontal(16),
      ),
    );
  }
}
