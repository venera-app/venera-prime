import 'package:flutter/services.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/log.dart';
import 'package:venera/init.dart';
import 'package:venera/pages/aggregated_search_page.dart';

bool _isHandling = false;

Future<bool> handleSharedText(
  String text, {
  void Function(String text)? navigate,
}) async {
  try {
    await ensureComicSourcesInitialized();
  } catch (error, stack) {
    Log.error('Text share source initialization', error, stack);
    return false;
  }
  if (navigate != null) {
    navigate(text);
    return true;
  }
  if (App.mainNavigatorKey == null ||
      App.rootNavigatorKey.currentContext == null) {
    await Future.delayed(const Duration(milliseconds: 200));
  }
  final context = App.rootNavigatorKey.currentContext;
  if (context == null || !context.mounted) {
    return false;
  }
  context.to(() => AggregatedSearchPage(keyword: text));
  return true;
}

/// Handle text share event.
/// App will navigate to [AggregatedSearchPage] with the shared text as keyword.
void handleTextShare() async {
  if (_isHandling) return;
  _isHandling = true;

  var channel = EventChannel('venera/text_share');
  await for (var event in channel.receiveBroadcastStream()) {
    if (event is String) {
      await handleSharedText(event);
    }
  }
}
