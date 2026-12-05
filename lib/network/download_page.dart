import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:venera/utils/io.dart' show openFileAsync;

/// Clear failure markers only after the replacement image is fully written.
Future<void> writeDownloadedPage(
  File target,
  int index,
  List<int> bytes, {
  bool checkMarker = true,
}) async {
  // Completion of the asynchronous write is sufficient here. Forcing a
  // physical flush for every page causes storage contention with rendering.
  await target.writeAsBytes(bytes);
  if (!checkMarker) return;
  final parentPath = p.dirname(target.path);
  final marker = await openFileAsync(p.join(parentPath, '.$index.error.txt'));
  if (await marker.exists()) {
    final placeholder = await openFileAsync(p.join(parentPath, '$index.png'));
    if (placeholder.path != target.path && await placeholder.exists()) {
      await placeholder.delete();
    }
    await marker.delete();
  }
}
