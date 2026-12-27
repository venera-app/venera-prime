part of 'settings_page.dart';

Future<void> showErrorLogDialog(BuildContext context) async {
  String text;
  try {
    text = await Log.readErrorLogTail();
  } catch (e) {
    if (context.mounted) {
      context.showMessage(message: e.toString());
    }
    return;
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text("Error log (errors.txt)".tl),
      content: SizedBox(
        width: double.maxFinite,
        height: 420,
        child: SingleChildScrollView(
          child: SelectableText(
            text.isEmpty ? "No error logs recorded yet.".tl : text,
            style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
          ),
        ),
      ),
      actions: [
        if (text.isNotEmpty)
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
              ctx.showMessage(message: "Copied".tl);
            },
            child: Text("Copy".tl),
          ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text("Close".tl),
        ),
      ],
    ),
  );
}

class DebugPage extends StatefulWidget {
  const DebugPage({super.key});

  @override
  State<DebugPage> createState() => DebugPageState();
}

class DebugPageState extends State<DebugPage> {
  final controller = TextEditingController();

  var result = "";
  Timer? _refreshTimer;
  String _defaultPath = "";
  int? _stagingFiles;
  int? _stagingBytes;
  int? _cacheFiles;
  int? _cacheBytes;
  bool _measuringDisk = false;
  bool _cleaningStaging = false;

  @override
  void initState() {
    super.initState();
    _loadDefaultPath();
    _refreshTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    controller.dispose();
    super.dispose();
  }

  Future<void> _loadDefaultPath() async {
    try {
      final path = await LocalManager().findDefaultPath();
      if (mounted) setState(() => _defaultPath = path);
    } catch (_) {}
  }

  String get _stagingDirPath =>
      FilePath.join(App.cachePath, 'saf_download_staging');

  Future<(int, int)> _measureDir(String dirPath) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) return (0, 0);
    var files = 0;
    var bytes = 0;
    Future<void> walk(Directory current) async {
      await for (final entity in current.list(followLinks: false)) {
        if (entity is File) {
          files++;
          try {
            bytes += await entity.length();
          } catch (_) {}
        } else if (entity is Directory) {
          await walk(entity);
        }
      }
    }

    await walk(dir);
    return (files, bytes);
  }

  Future<void> _refreshDiskSizes() async {
    if (_measuringDisk) return;
    setState(() => _measuringDisk = true);
    try {
      final staging = await _measureDir(_stagingDirPath);
      final cache = await _measureDir(App.cachePath);
      if (!mounted) return;
      setState(() {
        _stagingFiles = staging.$1;
        _stagingBytes = staging.$2;
        _cacheFiles = cache.$1;
        _cacheBytes = cache.$2;
      });
    } catch (e) {
      if (mounted) context.showMessage(message: e.toString());
    } finally {
      if (mounted) setState(() => _measuringDisk = false);
    }
  }

  Future<void> _cleanStagingDir() async {
    if (_cleaningStaging) return;
    _cleaningStaging = true;
    try {
      final ready = await LocalManager().ensureDownloadQueueReady();
      if (!mounted) return;
      if (!ready) {
        context.showMessage(
          message: "${'Initialize comic sources'.tl}: ${'Failed'.tl}",
        );
        return;
      }
      if (LocalManager().downloadingTasks.isNotEmpty) {
        context.showMessage(
          message: "Finish or cancel unfinished downloads first.".tl,
        );
        return;
      }
      final dir = Directory(_stagingDirPath);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      if (!mounted) return;
      setState(() {
        _stagingFiles = 0;
        _stagingBytes = 0;
      });
      context.showMessage(message: "Staging cache cleared.".tl);
    } catch (e) {
      if (mounted) context.showMessage(message: e.toString());
    } finally {
      _cleaningStaging = false;
    }
  }

  String _formatSpeed(double bytesPerSec) {
    return "${bytesToReadableString(bytesPerSec.round())}/s";
  }

  String _storageModeText(bool isSaf, bool isStaging) {
    if (!isSaf) return "Local Storage (NATIVE)".tl;
    return isStaging
        ? "SAF (Cache First, Batch Copy)".tl
        : "SAF (Direct Write)".tl;
  }

  String _buildDiagnosticSnapshot() {
    final lm = LocalManager();
    final tasks = lm.downloadingTasks;
    final runningTasks = tasks.where((t) => t.isRunning).toList();
    final totalSpeed = runningTasks.fold<int>(0, (sum, t) => sum + t.speed);
    final isSaf = lm.path.startsWith('android://');
    final safMode = appdata.settings['safDownloadMode'] == 'staging'
        ? 'staging'
        : 'direct';
    final imageCache = PaintingBinding.instance.imageCache;
    final buf = StringBuffer()
      ..writeln("# Venera Prime Debug Snapshot")
      ..writeln("- Time: ${DateTime.now().toIso8601String()}")
      ..writeln("- Version: ${App.version}")
      ..writeln("- CPU Cores: ${Platform.numberOfProcessors} (default half: ${Settings.defaultHalfCpuThreads})")
      ..writeln("- Storage Mode: ${isSaf ? 'SAF ($safMode)' : 'NATIVE'}")
      ..writeln("- Local Path: ${lm.path}")
      ..writeln("- Default Path: $_defaultPath")
      ..writeln("- Data Path: ${App.dataPath}")
      ..writeln("- Cache Path: ${App.cachePath}")
      ..writeln("- Log Path: ${Log.logFilePath() ?? '-'}")
      ..writeln("- Error Log Path: ${Log.errorLogFilePath() ?? '-'}")
      ..writeln("- Local Comics: ${lm.count}")
      ..writeln(
        "- Queue: total=${tasks.length}, running=${runningTasks.length}, paused=${lm.isDownloadQueuePaused}, speed=${_formatSpeed(totalSpeed.toDouble())}",
      )
      ..writeln(
        "- Download Settings: maxConcurrent=${lm.maxConcurrentDownloads}, threads=${appdata.settings['downloadThreads']}, prefetch=${appdata.settings['chapterPrefetchWindow']}, safMode=$safMode, safDirectWrite=${appdata.settings['safDirectWriteThreads']}, safCopy=${appdata.settings['safCopyThreads']}",
      )
      ..writeln(
        "- Logs: normal=${bytesToReadableString(Log.normalLogSizeBytes())} (1MB cap), error=${bytesToReadableString(Log.errorLogSizeBytes())} (4MB cap), pending=${bytesToReadableString(Log.pendingLogBytes())}, total=${bytesToReadableString(Log.totalLogSizeBytes())}",
      )
      ..writeln(
        "- Session Log Counts: mem=${Log.logs.length}/500, info=${Log.sessionInfoCount}, warn=${Log.sessionWarningCount}, error=${Log.sessionErrorCount}, network=${Log.sessionNetworkCount}, logNetworkInfo=${appdata.settings['logNetworkInfo'] != false}",
      )
      ..writeln(
        "- ImageCache: ${imageCache.currentSize} items, ${bytesToReadableString(imageCache.currentSizeBytes)} / ${bytesToReadableString(imageCache.maximumSizeBytes)}",
      );
    if (_stagingBytes != null) {
      buf.writeln(
        "- SAF Staging: $_stagingFiles files, ${bytesToReadableString(_stagingBytes!)}",
      );
    }
    if (_cacheBytes != null) {
      buf.writeln(
        "- Disk Cache: $_cacheFiles files, ${bytesToReadableString(_cacheBytes!)}",
      );
    }
    final metrics = DownloadDebugStats.entries;
    if (metrics.isNotEmpty) {
      buf.writeln("\n## Recent Chapter Download Metrics (${metrics.length})");
      for (final m in metrics) {
        buf.write(
          "- [${m.mode}] ${m.comicTitle} / ${m.chapterId}: ${m.pageCount}p ${bytesToReadableString(m.totalBytes)}, "
          "dl=${(m.downloadDurationMs / 1000).toStringAsFixed(1)}s (${_formatSpeed(m.downloadBytesPerSec)}), "
          "writeAvg=${m.avgPageWriteMs.toStringAsFixed(1)}ms p90=${m.p90PageWriteMs.toStringAsFixed(1)}ms",
        );
        if (m.safFlushDurationMs != null) {
          buf.write(
            ", saf=${(m.safFlushDurationMs! / 1000).toStringAsFixed(1)}s (${_formatSpeed(m.safFlushBytesPerSec)}, x${m.safConcurrency ?? '-'})",
          );
        }
        buf.writeln(
          ", e2e=${_formatSpeed(m.endToEndBytesPerSec)}, peak=${_formatSpeed(m.peakBytesPerSec)}, retry=${m.retryCount}, skip=${m.skippedCount}",
        );
      }
    }
    return buf.toString();
  }

  Widget _kvRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 128,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: context.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionCard(String title, List<Widget> children) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            HighlightedText(
              text: title,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            ...children,
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lm = LocalManager();
    final tasks = lm.downloadingTasks;
    final runningTasks = tasks.where((t) => t.isRunning).toList();
    final totalSpeed = runningTasks.fold<int>(0, (sum, t) => sum + t.speed);
    final isSaf = lm.path.startsWith('android://');
    final isStaging = appdata.settings['safDownloadMode'] == 'staging';
    final imageCache = PaintingBinding.instance.imageCache;
    final metrics = DownloadDebugStats.entries;

    return SmoothCustomScrollView(
      slivers: [
        SliverAppbar(title: Text("Debug".tl)),
        _SwitchSetting(
          title: "Record Network success logs".tl,
          subtitle:
              "Log HTTP requests and <400 responses (1 MB cap). Errors are always logged to errors.txt (4 MB cap)."
                  .tl,
          settingKey: "logNetworkInfo",
        ).toSliver(),
        _CallbackSetting(
          title: "Reload Configs".tl,
          actionTitle: "Reload".tl,
          callback: () {
            ComicSourceManager().reload();
          },
        ).toSliver(),
        _CallbackSetting(
          title: "Open Log".tl,
          callback: () {
            context.to(() => const LogsPage());
          },
          actionTitle: 'Open'.tl,
        ).toSliver(),
        _SwitchSetting(
          title: "Ignore Certificate Errors".tl,
          settingKey: "ignoreBadCertificate",
        ).toSliver(),
        SliverToBoxAdapter(
          child: Column(
            children: [
              const SizedBox(height: 8),
              const HighlightedText(
                text: "JS Evaluator",
                style: TextStyle(fontSize: 16),
              ).toAlign(Alignment.centerLeft).paddingLeft(16),
              Container(
                width: double.infinity,
                height: 200,
                margin: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
                child: TextField(
                  controller: controller,
                  maxLines: null,
                  expands: true,
                  textAlign: TextAlign.start,
                  textAlignVertical: TextAlignVertical.top,
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    contentPadding: const EdgeInsets.all(8),
                  ),
                ),
              ),
              TextButton(
                onPressed: () {
                  try {
                    var res = JsEngine().runCode(controller.text, "<debug>");
                    setState(() {
                      result = res.toString();
                    });
                  } catch (e) {
                    setState(() {
                      result = e.toString();
                    });
                  }
                },
                child: Text("Run".tl),
              ).toAlign(Alignment.centerRight).paddingRight(16),
              Text(
                "Result".tl,
                style: const TextStyle(fontSize: 16),
              ).toAlign(Alignment.centerLeft).paddingLeft(16),
              Container(
                width: double.infinity,
                height: 200,
                margin: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
                decoration: BoxDecoration(
                  border: Border.all(color: context.colorScheme.outline),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: SingleChildScrollView(
                  child: Text(result).paddingAll(4),
                ),
              ),
              const SizedBox(height: 8),
              _sectionCard("Runtime & Storage Status".tl, [
                _kvRow("Version".tl, App.version),
                _kvRow("Storage mode".tl, _storageModeText(isSaf, isStaging)),
                _kvRow("Local path".tl, lm.path),
                _kvRow(
                  "Default path".tl,
                  _defaultPath.isEmpty ? "Loading...".tl : _defaultPath,
                ),
                _kvRow("Data path".tl, App.dataPath),
                _kvRow("Cache path".tl, App.cachePath),
                _kvRow("Local comics".tl, "${lm.count}"),
                _kvRow(
                  "Download queue".tl,
                  "Total @total · Running @running · Paused @paused".tlParams({
                    'total': tasks.length,
                    'running': runningTasks.length,
                    'paused': lm.isDownloadQueuePaused ? "Yes".tl : "No".tl,
                  }),
                ),
                _kvRow(
                  "Network concurrency".tl,
                  "Comics @comics · Images/comic @images · Prefetch @prefetch"
                      .tlParams({
                        'comics': lm.maxConcurrentDownloads,
                        'images': appdata.settings['downloadThreads'],
                        'prefetch': appdata.settings['chapterPrefetchWindow'],
                      }),
                ),
                if (App.isAndroid)
                  _kvRow(
                    "SAF write concurrency".tl,
                    "Direct write @write · Batch copy @copy (@cores CPU cores)"
                        .tlParams({
                          'write': appdata.settings['safDirectWriteThreads'],
                          'copy': appdata.settings['safCopyThreads'],
                          'cores': Platform.numberOfProcessors,
                        }),
                  ),
              ]),
              _sectionCard("Download & SAF Performance".tl, [
                _kvRow(
                  "Live speed".tl,
                  "@speed (@count running)".tlParams({
                    'speed': _formatSpeed(totalSpeed.toDouble()),
                    'count': runningTasks.length,
                  }),
                ),
                _kvRow(
                  "SAF staging cache".tl,
                  _stagingBytes == null
                      ? "Tap Measure disk below".tl
                      : "@files files / @size".tlParams({
                          'files': _stagingFiles!,
                          'size': bytesToReadableString(_stagingBytes!),
                        }),
                ),
                if (runningTasks.isNotEmpty) ...[
                  const Divider(height: 12),
                  for (final t in runningTasks.take(5))
                    _kvRow(
                      t.title,
                      "${t.currentChapterLabel ?? t.message} · ${_formatSpeed(t.speed.toDouble())} · ${'Failed'.tl} ${t.failures.length}",
                    ),
                ],
                const Divider(height: 12),
                Row(
                  children: [
                    Text(
                      "Recent chapters (@count/@max)".tlParams({
                        'count': metrics.length,
                        'max': DownloadDebugStats.maxEntries,
                      }),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const Spacer(),
                    if (metrics.isNotEmpty)
                      TextButton(
                        onPressed: () =>
                            setState(() => DownloadDebugStats.clear()),
                        child: Text("Clear stats".tl),
                      ),
                  ],
                ),
                if (metrics.isEmpty)
                  Text(
                    "No completed chapters in this session yet.".tl,
                    style: TextStyle(
                      fontSize: 12,
                      color: context.colorScheme.onSurfaceVariant,
                    ),
                  )
                else
                  for (final m in metrics.take(10))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: SelectableText(
                        "[${m.mode}] ${m.comicTitle} (${m.chapterId}) · ${m.pageCount}p ${bytesToReadableString(m.totalBytes)}\n"
                        "  ${'Download'.tl} ${(m.downloadDurationMs / 1000).toStringAsFixed(1)}s (${_formatSpeed(m.downloadBytesPerSec)}) · "
                        "${'Write avg'.tl} ${m.avgPageWriteMs.toStringAsFixed(1)}ms / P90 ${m.p90PageWriteMs.toStringAsFixed(1)}ms"
                        "${m.safFlushDurationMs != null ? '\n  ${'SAF copy'.tl} ${(m.safFlushDurationMs! / 1000).toStringAsFixed(1)}s (${_formatSpeed(m.safFlushBytesPerSec)}, x${m.safConcurrency ?? '-'})' : ''}"
                        "\n  ${'End-to-end'.tl} ${_formatSpeed(m.endToEndBytesPerSec)} · ${'Peak'.tl} ${_formatSpeed(m.peakBytesPerSec)} · ${'Retry'.tl} ${m.retryCount} · ${'Skipped'.tl} ${m.skippedCount}",
                        style: const TextStyle(
                          fontSize: 11,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
              ]),
              _sectionCard("Logs, Memory & Cache".tl, [
                _kvRow(
                  "logs.txt (1 MB)",
                  bytesToReadableString(Log.normalLogSizeBytes()),
                ),
                _kvRow(
                  "errors.txt (4 MB)",
                  bytesToReadableString(Log.errorLogSizeBytes()),
                ),
                _kvRow(
                  "Pending flush".tl,
                  bytesToReadableString(Log.pendingLogBytes()),
                ),
                _kvRow(
                  "Session logs".tl,
                  "Memory @mem/500 · Info @info · Warn @warn · Error @err · Network @net"
                      .tlParams({
                        'mem': Log.logs.length,
                        'info': Log.sessionInfoCount,
                        'warn': Log.sessionWarningCount,
                        'err': Log.sessionErrorCount,
                        'net': Log.sessionNetworkCount,
                      }),
                ),
                _kvRow(
                  "Image cache".tl,
                  "@items items · @used / @max".tlParams({
                    'items': imageCache.currentSize,
                    'used': bytesToReadableString(imageCache.currentSizeBytes),
                    'max': bytesToReadableString(imageCache.maximumSizeBytes),
                  }),
                ),
                _kvRow(
                  "Disk cache".tl,
                  _cacheBytes == null
                      ? "Tap Measure disk below".tl
                      : "@files files / @size".tlParams({
                          'files': _cacheFiles!,
                          'size': bytesToReadableString(_cacheBytes!),
                        }),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    OutlinedButton(
                      onPressed: _measuringDisk ? null : _refreshDiskSizes,
                      child: Text(
                        _measuringDisk ? "Measuring...".tl : "Measure disk".tl,
                      ),
                    ),
                    OutlinedButton(
                      onPressed: () {
                        Clipboard.setData(
                          ClipboardData(text: _buildDiagnosticSnapshot()),
                        );
                        context.showMessage(message: "Snapshot copied".tl);
                      },
                      child: Text("Copy snapshot".tl),
                    ),
                    OutlinedButton(
                      onPressed: () => showErrorLogDialog(context),
                      child: Text("View error log".tl),
                    ),
                    OutlinedButton(
                      onPressed: () async {
                        await Log.flush();
                        if (!mounted) return;
                        setState(() {});
                        context.showMessage(message: "Logs flushed".tl);
                      },
                      child: Text("Flush logs".tl),
                    ),
                    OutlinedButton(
                      onPressed: () {
                        Log.clear();
                        setState(() {});
                        context.showMessage(message: "Logs cleared".tl);
                      },
                      child: Text("Clear logs".tl),
                    ),
                    OutlinedButton(
                      onPressed: () {
                        PaintingBinding.instance.imageCache.clear();
                        PaintingBinding.instance.imageCache.clearLiveImages();
                        setState(() {});
                        context.showMessage(message: "Image cache cleared".tl);
                      },
                      child: Text("Clear image cache".tl),
                    ),
                    OutlinedButton(
                      onPressed: _cleanStagingDir,
                      child: HighlightedText(text: "Clean staging cache".tl),
                    ),
                  ],
                ),
              ]),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ],
    );
  }
}
