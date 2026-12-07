import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/src/config/app_settings.dart';
import 'package:medialog_fias/src/config/app_settings_service.dart';

void main() {
  late Directory directory;
  late AppSettingsService service;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('medialog-fias-settings-');
    service = AppSettingsService(directory: directory);
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('returns defaults when shared settings do not exist', () async {
    final settings = await service.load();

    expect(settings.sqlServer, 'localhost');
    expect(settings.sqlDatabase, 'Medialog');
  });

  test('round-trips SQL connection settings without persisting TLS mode', () async {
    const settings = AppSettings(
      sqlServer: 'MEDIALOG',
      sqlPort: '1433',
      sqlDatabase: 'Medialog',
      sqlIntegratedSecurity: false,
      sqlUsername: 'medialog_user',
      sqlWindowsUseCurrentAccount: false,
      sqlWindowsUsername: r'DOMAIN\\fias-user',
      schedule: <String, Object?>{'enabled': true, 'hour': 3},
    );

    await service.save(settings);
    final loaded = await service.load();

    expect(loaded.sqlServer, settings.sqlServer);
    expect(loaded.sqlPort, settings.sqlPort);
    expect(loaded.sqlDatabase, settings.sqlDatabase);
    expect(loaded.sqlIntegratedSecurity, isFalse);
    expect(loaded.sqlUsername, settings.sqlUsername);
    expect(loaded.sqlWindowsUseCurrentAccount, settings.sqlWindowsUseCurrentAccount);
    expect(loaded.sqlWindowsUsername, settings.sqlWindowsUsername);
    expect(loaded.schedule, settings.schedule);

    final rawJson = await File(
      '${directory.path}/${AppSettingsService.settingsFileName}',
    ).readAsString();
    expect(rawJson, isNot(contains('password')));
    expect(rawJson, isNot(contains('allowLegacyTlsLogin')));
  });
}
