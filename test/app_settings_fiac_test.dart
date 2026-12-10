import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('AppSettings FIAC configuration', () {
    test('old configuration remains compatible and FIAC is opt-in', () {
      final settings = AppSettings.fromJson(const <String, Object?>{
        'sqlServer': 'sql01',
      });

      expect(settings.sqlServer, 'sql01');
      expect(settings.loadAdr, isFalse);
      expect(settings.useFiac, isFalse);
      expect(settings.fiacCleanupPending, isFalse);
      expect(settings.removeKladr, isFalse);
      expect(settings.kladrCleanupPending, isFalse);
      expect(settings.isFiacAvailable, isFalse);
      expect(settings.hierarchyKind, 'municipal');
      expect(settings.backupMode, 'none');
      expect(settings.loggingLevel, 'info');
      expect(settings.loadApartments, isTrue);
    });

    test('settings survive JSON serialization', () {
      final settings = const AppSettings().copyWith(
        loadAdr: true,
        useFiac: true,
        removeKladr: true,
        hierarchyKind: 'administrative',
        backupMode: 'sqlFile',
        loggingLevel: 'error',
        dataDirectory: r'D:\MedialogFias',
        loadApartments: false,
      );

      final restored = AppSettings.fromJson(settings.toJson());

      expect(restored.loadAdr, isTrue);
      expect(restored.useFiac, isTrue);
      expect(restored.isFiacAvailable, isTrue);
      expect(restored.removeKladr, isTrue);
      expect(restored.kladrCleanupPending, isFalse);
      expect(restored.hierarchyKind, 'administrative');
      expect(restored.backupMode, 'sqlFile');
      expect(restored.loggingLevel, 'error');
      expect(restored.dataDirectory, r'D:\MedialogFias');
      expect(restored.loadApartments, isFalse);
    });
  });

  group('AppSettingsService FIAC cleanup marker', () {
    late Directory temporaryDirectory;
    late AppSettingsService service;

    setUp(() async {
      temporaryDirectory = await Directory.systemTemp.createTemp(
        'medialog_fias_settings_test_',
      );
      service = AppSettingsService(directory: temporaryDirectory);
    });

    tearDown(() async {
      if (await temporaryDirectory.exists()) {
        await temporaryDirectory.delete(recursive: true);
      }
    });

    test(
      'explicit KLADR cleanup request is durable until acknowledged',
      () async {
        await service.save(const AppSettings(removeKladr: true));

        var settings = await service.load();
        expect(settings.removeKladr, isTrue);
        expect(settings.kladrCleanupPending, isTrue);

        await service.save(settings.copyWith(loggingLevel: 'error'));
        expect((await service.load()).kladrCleanupPending, isTrue);

        await service.markKladrCleanupCompleted();
        settings = await service.load();
        expect(settings.removeKladr, isTrue);
        expect(settings.kladrCleanupPending, isFalse);
      },
    );

    test(
      'turning KLADR cleanup option off and on requests cleanup again',
      () async {
        await service.save(const AppSettings(removeKladr: true));
        await service.markKladrCleanupCompleted();
        await service.save((await service.load()).copyWith(removeKladr: false));
        await service.save((await service.load()).copyWith(removeKladr: true));

        expect((await service.load()).kladrCleanupPending, isTrue);
      },
    );

    test(
      'legacy settings without FIAC option request a one-time cleanup',
      () async {
        final file = File(
          '${temporaryDirectory.path}/${AppSettingsService.settingsFileName}',
        );
        await temporaryDirectory.create(recursive: true);
        await file.writeAsString('{"sqlServer":"legacy-server"}');

        final settings = await service.load();

        expect(settings.sqlServer, 'legacy-server');
        expect(settings.useFiac, isFalse);
        expect(settings.fiacCleanupPending, isTrue);
      },
    );

    test(
      'first-time opt-out schedules cleanup of pre-existing FIAC data',
      () async {
        await service.save(const AppSettings(useFiac: false));

        final settings = await service.load();
        expect(settings.useFiac, isFalse);
        expect(settings.fiacCleanupPending, isTrue);
        expect(settings.isFiacAvailable, isFalse);
      },
    );

    test('disabling previously enabled FIAC schedules cleanup', () async {
      await service.save(const AppSettings(useFiac: true));

      await service.save(const AppSettings(useFiac: false));

      final settings = await service.load();
      expect(settings.useFiac, isFalse);
      expect(settings.fiacCleanupPending, isTrue);
      expect(settings.isFiacAvailable, isFalse);
    });

    test('pending cleanup cannot be lost by saving other settings', () async {
      await service.save(const AppSettings(useFiac: true));
      await service.save(const AppSettings(useFiac: false));

      await service.save(
        (await service.load()).copyWith(loggingLevel: 'error'),
      );

      expect((await service.load()).fiacCleanupPending, isTrue);
    });

    test(
      'cleanup marker is cleared only after explicit acknowledgement',
      () async {
        await service.save(const AppSettings(useFiac: true));
        await service.save(const AppSettings(useFiac: false));

        await service.markFiacCleanupCompleted();

        final settings = await service.load();
        expect(settings.fiacCleanupPending, isFalse);
        expect(settings.isFiacAvailable, isFalse);
      },
    );

    test(
      're-enabling FIAC cancels pending cleanup and restores availability',
      () async {
        await service.save(const AppSettings(useFiac: true));
        await service.save(const AppSettings(useFiac: false));
        await service.save((await service.load()).copyWith(useFiac: true));

        final settings = await service.load();
        expect(settings.useFiac, isTrue);
        expect(settings.fiacCleanupPending, isFalse);
        expect(settings.isFiacAvailable, isTrue);
      },
    );
  });
}
