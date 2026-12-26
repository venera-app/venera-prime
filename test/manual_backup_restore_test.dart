import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/search_history.dart';

void main() {
  test('restoreBackupData restores non-sync fields, keeps deviceId, fills defaults', () {
    appdata.settings['deviceId'] = 'local-device-123';
    appdata.settings['authorizationRequired'] = false;
    appdata.settings['cacheRetentionDays'] = 30;
    appdata.searchRecords = [SearchHistoryEntry(keyword: 'stale-local-query')];
    expect(appdata.searchRecords, isNotEmpty);
    final report = appdata.restoreBackupData({
      'settings': {
        'deviceId': 'backup-device-999',
        'authorizationRequired': true,
        'proxy': 'direct',
        'cacheRetentionDays': null,
        'downloadThreads': 'not-a-number',
        'dataVersion': 1.5,
        'cacheSize': 4096,
      },
      'searchHistory': ['restored-query'],
    }, persist: false);
    expect(appdata.settings['deviceId'], 'local-device-123');
    expect(appdata.settings['authorizationRequired'], isFalse);
    expect(appdata.settings['proxy'], 'direct');
    expect(appdata.settings['cacheSize'], 4096);
    expect(appdata.settings['cacheRetentionDays'], 7);
    expect(appdata.settings['dataVersion'], 0);
    expect(appdata.searchHistory, ['restored-query']);
    expect(appdata.searchRecords, isEmpty);
    expect(report.preservedFields, containsAll(['deviceId', 'authorizationRequired']));
    expect(report.discardedFields, containsAll(['downloadThreads', 'dataVersion']));
    expect(report.restoredCount, greaterThanOrEqualTo(2));
  });
}
