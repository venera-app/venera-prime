import 'package:flutter/material.dart';
import 'package:venera/components/components.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/image_provider/cached_image.dart';
import 'package:venera/foundation/local.dart';
import 'package:venera/network/download.dart';
import 'package:venera/utils/io.dart';
import 'package:venera/utils/translations.dart';

class DownloadingPage extends StatefulWidget {
  const DownloadingPage({super.key});

  @override
  State<DownloadingPage> createState() => _DownloadingPageState();
}

class _DownloadingPageState extends State<DownloadingPage> {
  @override
  void initState() {
    LocalManager().addListener(update);
    super.initState();
  }

  @override
  void dispose() {
    LocalManager().removeListener(update);
    for (final task in _listenedTasks) {
      task.removeListener(update);
    }
    _listenedTasks.clear();
    super.dispose();
  }

  final _listenedTasks = <DownloadTask>{};

  void _syncListeners() {
    final current = LocalManager().downloadingTasks.toSet();
    for (final removed in _listenedTasks.difference(current).toList()) {
      removed.removeListener(update);
      _listenedTasks.remove(removed);
    }
    for (final added in current.difference(_listenedTasks).toList()) {
      added.addListener(update);
      _listenedTasks.add(added);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncListeners();
  }

  void update() {
    _syncListeners();
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final tasks = LocalManager().downloadingTasks;
    return PopUpWidgetScaffold(
      title: "",
      body: ListView.builder(
        itemCount: tasks.length + 1,
        itemBuilder: (BuildContext context, int i) {
          if (i == 0) {
            return buildTop();
          }
          i--;

          return _DownloadTaskTile(
            key: ValueKey(tasks[i]),
            task: tasks[i],
          );
        },
      ),
    );
  }

  Widget buildTop() {
    final manager = LocalManager();
    final tasks = manager.downloadingTasks;
    var speed = 0;
    var runningCount = 0;
    for (final task in tasks) {
      if (task.isRunning) {
        runningCount++;
        speed += task.speed;
      }
    }
    final allBlockedOrPaused = tasks.isNotEmpty && runningCount == 0;
    final hasErrors = tasks.any((task) => task.isError);
    final allErrorsOnly =
        tasks.isNotEmpty &&
        runningCount == 0 &&
        !manager.isDownloadQueuePaused &&
        tasks.every((task) => task.isError);
    return Container(
      height: 52,
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: context.colorScheme.outlineVariant,
            width: 0.6,
          ),
        ),
      ),
      child: Row(
        children: [
          if (tasks.isEmpty)
            Text("Download".tl, style: ts.s18.bold)
          else if (runningCount > 0)
            Expanded(
              child: Text(
                "${bytesToReadableString(speed)}/s · $runningCount ${'Running'.tl}",
                style: ts.s16.bold,
                overflow: TextOverflow.ellipsis,
              ),
            )
          else if (hasErrors && manager.isDownloadQueuePaused == false)
            Expanded(
              child: Text("Error".tl, style: ts.s18.bold),
            )
          else
            Expanded(
              child: Text("Paused".tl, style: ts.s18.bold),
            ),
          if (tasks.isEmpty) const Spacer(),
          if (tasks.isNotEmpty) ...[
            const SizedBox(width: 8),
            if (allErrorsOnly)
              OutlinedButton(
                onPressed: manager.retryAllErroredDownloads,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.refresh, size: 18),
                    const SizedBox(width: 4),
                    Text("Retry All".tl),
                  ],
                ),
              )
            else if (manager.isDownloadQueuePaused || allBlockedOrPaused)
              OutlinedButton(
                onPressed: manager.resumeAllDownloads,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.play_arrow, size: 18),
                    const SizedBox(width: 4),
                    Text("Resume All".tl),
                  ],
                ),
              )
            else
              OutlinedButton(
                onPressed: manager.pauseAllDownloads,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.pause, size: 18),
                    const SizedBox(width: 4),
                    Text("Pause All".tl),
                  ],
                ),
              ),
          ],
        ],
      ).paddingHorizontal(16),
    );
  }
}

class _DownloadTaskTile extends StatefulWidget {
  const _DownloadTaskTile({required this.task, super.key});

  final DownloadTask task;

  @override
  State<_DownloadTaskTile> createState() => _DownloadTaskTileState();
}

class _DownloadTaskTileState extends State<_DownloadTaskTile> {
  late DownloadTask task;

  @override
  void initState() {
    task = widget.task;
    task.addListener(update);
    super.initState();
  }

  @override
  void dispose() {
    task.removeListener(update);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _DownloadTaskTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.task != widget.task) {
      task.removeListener(update);
      task = widget.task;
      task.addListener(update);
    }
  }

  void update() {
    if (mounted) setState(() {});
  }

  Future<void> _showFailuresDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AnimatedBuilder(
        animation: task,
        builder: (dialogContext, _) {
          final failures = task.failures;
          final chapterCounts = <String, int>{};
          for (final item in failures) {
            final cid = item.chapterId;
            if (cid != null && cid.isNotEmpty) {
              chapterCounts[cid] = (chapterCounts[cid] ?? 0) + 1;
            }
          }
          return AlertDialog(
            title: Text(
              "${'Download Errors'.tl} (${failures.length})",
            ),
            content: SizedBox(
              width: 420,
              child: failures.isEmpty
                  ? Text("No errors".tl)
                  : ListView.separated(
                      shrinkWrap: true,
                      itemCount: failures.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final failure = failures[index];
                        final cid = failure.chapterId;
                        final showChapterRetry =
                            cid != null &&
                            cid.isNotEmpty &&
                            (chapterCounts[cid] ?? 0) > 1;
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(failure.displayTarget),
                          subtitle: Text(
                            failure.message,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (showChapterRetry)
                                IconButton(
                                  tooltip: "Retry Chapter".tl,
                                  icon: const Icon(Icons.replay_circle_filled),
                                  onPressed: () => task.retryChapter(cid),
                                ),
                              IconButton(
                                tooltip: "Retry".tl,
                                icon: const Icon(Icons.refresh),
                                onPressed: () => task.retryFailure(failure),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text("Close".tl),
              ),
              if (failures.isNotEmpty || task.isError)
                FilledButton(
                  onPressed: () {
                    Navigator.of(dialogContext).pop();
                    task.retryAllFailures();
                  },
                  child: Text("Retry All".tl),
                ),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final chapterLabel = task.currentChapterLabel;
    final failureCount = task.failures.length;
    return Container(
      height: 148,
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
      child: Row(
        children: [
          Container(
            width: 82,
            height: double.infinity,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: context.colorScheme.primaryContainer,
            ),
            clipBehavior: Clip.antiAlias,
            child: widget.task.cover == null
                ? null
                : Image(
                    image: CachedImageProvider(widget.task.cover!),
                    filterQuality: FilterQuality.medium,
                    fit: BoxFit.cover,
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.task.title,
                        style: Theme.of(context).textTheme.bodyMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (failureCount > 0)
                      IconButton(
                        tooltip: "Download Errors".tl,
                        icon: Badge(
                          label: Text('$failureCount'),
                          child: Icon(
                            Icons.error_outline,
                            color: context.colorScheme.error,
                          ),
                        ),
                        onPressed: () => _showFailuresDialog(context),
                      ),
                    if (task.isCancelling)
                      const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    else if (task.isError)
                      IconButton(
                        tooltip: "Retry".tl,
                        icon: const Icon(Icons.refresh),
                        onPressed: () => LocalManager().retryTask(task),
                      )
                    else if (task.isRunning)
                      IconButton(
                        tooltip: "Pause".tl,
                        icon: const Icon(Icons.pause),
                        onPressed: () => LocalManager().pauseTaskManually(task),
                      )
                    else
                      IconButton(
                        tooltip: "Start".tl,
                        icon: const Icon(Icons.play_arrow),
                        onPressed: () => LocalManager().startTaskManually(task),
                      ),
                    MenuButton(
                      entries: [
                        if (failureCount > 0)
                          MenuEntry(
                            icon: Icons.error_outline,
                            text: "Error Details".tl,
                            onClick: () => _showFailuresDialog(context),
                          ),
                        MenuEntry(
                          icon: Icons.close,
                          text: "Cancel".tl,
                          onClick: () {
                            widget.task.cancel();
                          },
                        ),
                        MenuEntry(
                          icon: Icons.vertical_align_top,
                          text: "Move To First".tl,
                          onClick: () {
                            LocalManager().moveToFirst(widget.task);
                          },
                        ),
                      ],
                    ),
                  ],
                ),
                const Spacer(),
                if (chapterLabel != null)
                  Text(
                    chapterLabel,
                    style: ts.s12.withColor(
                      context.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (task.isRunning)
                  Text(
                    "${widget.task.message} · ${bytesToReadableString(widget.task.speed)}/s",
                    style: ts.s12,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  )
                else if (task.isManuallyPaused)
                  Text(
                    "Paused".tl,
                    style: ts.s12,
                    maxLines: 1,
                  )
                else
                  Text(
                    widget.task.message,
                    style: ts.s12,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                const SizedBox(height: 4),
                LinearProgressIndicator(
                  value: task.isCancelling ? null : widget.task.progress,
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
