import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/src/config/app_settings.dart';
import 'package:medialog_fias/src/config/app_settings_service.dart';

void main() {
  late Directory directory;
  late AppSettingsService service;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'medialog-fias-settings-',
    );
    service = AppSettingsService(directory: directory);
  });

  tearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  test('returns defaults when shared settings do not exist', () async {
    final settings = await service.load();

    expect(settings.sqlServer, 'localhost');
    expect(settings.sqlDatabase, 'Medialog');
    expect(settings.sqlAllowLegacyTlsLogin, isFalse);
    expect(settings.verifyArchiveSha256, isTrue);
    expect(settings.deleteUnusedArchiveFilesAfterSha, isTrue);
    expect(settings.downloadAllRegions, isTrue);
    expect(settings.selectedRegionCodes, isEmpty);
    expect(
      settings.archiveProcessingMode,
      GarArchiveProcessingMode.deleteArchiveAfterAllImports,
    );
    expect(await service.hasSavedSettings, isFalse);
  });

  test('migrates the previous per-XML archive strategy', () {
    final settings = AppSettings.fromJson({
      'archiveProcessingMode': 'rewriteAfterEachXml',
    });

    expect(
      settings.archiveProcessingMode,
      GarArchiveProcessingMode.deleteXmlAfterEachImport,
    );
    expect(settings.deleteUnusedArchiveFilesAfterSha, isTrue);
  });

  test('stores alternate Windows password in a separate DPAPI file', () async {
    await service.saveWindowsPassword('windows-secret');

    final file = File(
      '${directory.path}/${AppSettingsService.windowsCredentialsFileName}',
    );
    expect(await file.exists(), isTrue);
    expect(await service.loadWindowsPassword(), 'windows-secret');
    expect(await file.readAsBytes(), isNot(utf8.encode('windows-secret')));
  }, skip: !Platform.isWindows);

  test(
    'round-trips SQL connection settings and Windows account selection',
    () async {
      const settings = AppSettings(
        sqlServer: 'MEDIALOG',
        sqlPort: '1433',
        sqlDatabase: 'Medialog',
        sqlIntegratedSecurity: false,
        sqlUsername: 'medialog_user',
        sqlWindowsUseCurrentAccount: false,
        sqlWindowsUsername: r'DOMAIN\fias-user',
        sqlEncrypt: true,
        sqlTrustServerCertificate: false,
        sqlAllowLegacyTlsLogin: true,
        schedule: <String, Object?>{'enabled': true, 'hour': 3, 'minute': 45},
        dataDirectory: r'F:\Medialog\FiasData',
        verifyArchiveSha256: false,
        deleteUnusedArchiveFilesAfterSha: false,
        downloadAllRegions: false,
        selectedRegionCodes: ['77', '50'],
        archiveProcessingMode:
            GarArchiveProcessingMode.deleteXmlAfterEachImport,
      );

      await service.save(settings);
      final loaded = await service.load();

      expect(await service.hasSavedSettings, isTrue);
      expect(loaded.sqlServer, settings.sqlServer);
      expect(loaded.sqlPort, settings.sqlPort);
      expect(loaded.sqlDatabase, settings.sqlDatabase);
      expect(loaded.sqlIntegratedSecurity, isFalse);
      expect(loaded.sqlUsername, settings.sqlUsername);
      expect(
        loaded.sqlWindowsUseCurrentAccount,
        settings.sqlWindowsUseCurrentAccount,
      );
      expect(loaded.sqlWindowsUsername, settings.sqlWindowsUsername);
      expect(loaded.sqlEncrypt, isTrue);
      expect(loaded.sqlTrustServerCertificate, isFalse);
      expect(loaded.sqlAllowLegacyTlsLogin, isTrue);
      expect(loaded.schedule, settings.schedule);
      expect(loaded.dataDirectory, settings.dataDirectory);
      expect(loaded.verifyArchiveSha256, isFalse);
      expect(loaded.deleteUnusedArchiveFilesAfterSha, isFalse);
      expect(loaded.downloadAllRegions, isFalse);
      expect(loaded.selectedRegionCodes, ['77', '50']);
      expect(
        loaded.archiveProcessingMode,
        GarArchiveProcessingMode.deleteXmlAfterEachImport,
      );

      final rawJson = await File(
        '${directory.path}/${AppSettingsService.settingsFileName}',
      ).readAsString();
      expect(rawJson, isNot(contains('password')));
      expect(rawJson, contains('"sqlAllowLegacyTlsLogin": true'));
    },
  );
}
