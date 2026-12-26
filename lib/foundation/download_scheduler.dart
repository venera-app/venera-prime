/// Pure scheduling logic for the local download queue.
///
/// Entries are evaluated strictly in queue order:
/// - At most one task per [sourceKey] may run simultaneously.
/// - Error and manually paused tasks ([isBlocked]) are never auto-started.
/// - When [globalPaused] is true, no new tasks are auto-started.
/// - [maxConcurrent] == 0 means unlimited concurrent tasks.
class DownloadQueueEntry {
  const DownloadQueueEntry({
    required this.sourceKey,
    required this.isRunning,
    required this.isBlocked,
  });

  final String sourceKey;
  final bool isRunning;
  final bool isBlocked;
}

/// Returns the indices in [entries] that should be started automatically.
List<int> selectDownloadsToStart(
  List<DownloadQueueEntry> entries, {
  required int maxConcurrent,
  required bool globalPaused,
}) {
  if (globalPaused) return const [];
  final activeSources = <String>{};
  var runningCount = 0;
  for (final entry in entries) {
    if (entry.isRunning) {
      runningCount++;
      activeSources.add(entry.sourceKey);
    }
  }
  final unlimited = maxConcurrent <= 0;
  final toStart = <int>[];
  for (var i = 0; i < entries.length; i++) {
    if (!unlimited && runningCount >= maxConcurrent) break;
    final entry = entries[i];
    if (entry.isRunning || entry.isBlocked) continue;
    if (activeSources.contains(entry.sourceKey)) continue;
    toStart.add(i);
    activeSources.add(entry.sourceKey);
    runningCount++;
  }
  return toStart;
}
