import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/appdata.dart';

void main() {
  test('restoreBackupData restores non-sync fields, keeps deviceId, fills defaults', () {
    appdata.settings['deviceId'] = 'local-device-123';
    appdata.settings['cacheRetentionDays'] = 30;
    final report = appdata.restoreBackupData({
      'settings': {
        'deviceId': 'backup-device-999',
        'proxy': 'direct',
        'cacheRetentionDays': null,
        'downloadThreads': 'not-a-number',
        'cacheSize': 4096,
      },
    }, persist: false);
    expect(appdata.settings['deviceId'], 'local-device-123');
    expect(appdata.settings['proxy'], 'direct');
    expect(appdata.settings['cacheSize'], 4096);
    expect(appdata.settings['cacheRetentionDays'], 7);
    expect(report.preservedFields, contains('deviceId'));
    expect(report.discardedFields, contains('downloadThreads'));
    expect(report.restoredCount, greaterThanOrEqualTo(2));
  });
}
