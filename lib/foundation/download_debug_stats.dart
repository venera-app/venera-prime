class ChapterDownloadMetric {
  const ChapterDownloadMetric({
    required this.timestamp,
    required this.comicTitle,
    required this.chapterId,
    required this.mode,
    required this.pageCount,
    required this.totalBytes,
    required this.downloadDurationMs,
    required this.avgPageWriteMs,
    required this.p90PageWriteMs,
    this.safFlushDurationMs,
    this.safFlushBytes,
    this.safConcurrency,
    required this.endToEndDurationMs,
    required this.peakBytesPerSec,
    required this.retryCount,
    required this.skippedCount,
  });

  final DateTime timestamp;
  final String comicTitle;
  final String chapterId;
  final String mode;
  final int pageCount;
  final int totalBytes;
  final int downloadDurationMs;
  final double avgPageWriteMs;
  final double p90PageWriteMs;
  final int? safFlushDurationMs;
  final int? safFlushBytes;
  final int? safConcurrency;
  final int endToEndDurationMs;
  final double peakBytesPerSec;
  final int retryCount;
  final int skippedCount;

  double get downloadBytesPerSec =>
      downloadDurationMs <= 0 ? 0 : totalBytes * 1000.0 / downloadDurationMs;

  double get safFlushBytesPerSec =>
      (safFlushDurationMs == null || safFlushDurationMs! <= 0)
      ? 0
      : (safFlushBytes ?? totalBytes) * 1000.0 / safFlushDurationMs!;

  double get endToEndBytesPerSec =>
      endToEndDurationMs <= 0 ? 0 : totalBytes * 1000.0 / endToEndDurationMs;
}

class DownloadDebugStats {
  DownloadDebugStats._();

  static const int maxEntries = 20;

  static final List<ChapterDownloadMetric> _entries = [];

  static List<ChapterDownloadMetric> get entries => List.unmodifiable(_entries);

  static void record(ChapterDownloadMetric metric) {
    _entries.insert(0, metric);
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
  }

  static void clear() {
    _entries.clear();
  }

  static double percentile(List<double> values, double p) {
    if (values.isEmpty) return 0;
    final sorted = List<double>.from(values)..sort();
    final idx = (sorted.length - 1) * p;
    final lo = idx.floor();
    final hi = (lo + 1).clamp(0, sorted.length - 1);
    final frac = idx - lo;
    return sorted[lo] * (1.0 - frac) + sorted[hi] * frac;
  }
}
