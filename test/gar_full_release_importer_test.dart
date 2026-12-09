// ignore_for_file: prefer_interpolation_to_compose_strings

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('GarFullReleaseImporter', () {
    late Directory temporaryDirectory;
    late Directory stagingDirectory;
    late Directory dataDirectory;

    setUp(() async {
      temporaryDirectory = await Directory.systemTemp.createTemp(
        'gar_full_release_importer_',
      );
      stagingDirectory = Directory('${temporaryDirectory.path}/staging');
      dataDirectory = Directory('${temporaryDirectory.path}/data');
      await stagingDirectory.create(recursive: true);
      await dataDirectory.create(recursive: true);
    });

    tearDown(() async {
      if (await temporaryDirectory.exists()) {
        await temporaryDirectory.delete(recursive: true);
      }
    });

    test(
      'импортирует полный выпуск в отдельную SQLite и публикует его',
      () async {
        final prepared = await _prepare(
          stagingDirectory,
          releaseId: 'release-1',
        );
        final result = await GarFullReleaseImporter(batchSize: 1).import(
          prepared: prepared,
          structuralValidation: const ImportValidation(
            isValid: true,
            errors: [],
          ),
          validation: const GarPackageValidationReport(
            isValid: true,
            addressObjectCount: 1,
            administrativeHierarchyCount: 1,
            errors: [],
            warnings: [],
          ),
          dataDirectory: dataDirectory,
        );

        expect(result.addressObjectCount, 1);
        expect(result.administrativeHierarchyCount, 1);
        expect(result.otherFamilyRecordCount, 1);
        expect(result.backupPath, isNull);

        final database = GarDatabase.openInDataDirectory(dataDirectory);
        try {
          expect(database.getMetadata('current_release_id'), 'release-1');
          expect(database.addressObjectCount, 1);
          expect(database.hierarchyCount('administrative'), 1);
          expect(
            database.database
                .select('SELECT archive_sha256 FROM gar_releases')
                .single['archive_sha256'],
            'a' * 64,
          );
          expect(
            database.database
                .select('SELECT COUNT(*) AS count FROM gar_source_files')
                .single['count'],
            3,
          );
          final raw = database.database.select(
            'SELECT family, record_id FROM gar_family_records',
          );
          expect(raw, hasLength(1));
          expect(raw.single['family'], 'houseTypes');
          expect(raw.single['record_id'], '77');
          expect(database.verifyIntegrity().isValid, isTrue);
        } finally {
          database.checkpointAndClose();
        }
      },
    );

    test('ошибка кандидата не повреждает опубликованную базу', () async {
      final first = await _prepare(stagingDirectory, releaseId: 'release-1');
      await GarFullReleaseImporter().import(
        prepared: first,
        structuralValidation: const ImportValidation(isValid: true, errors: []),
        validation: const GarPackageValidationReport(
          isValid: true,
          addressObjectCount: 1,
          administrativeHierarchyCount: 1,
          errors: [],
          warnings: [],
        ),
        dataDirectory: dataDirectory,
      );

      final secondDirectory = Directory('${temporaryDirectory.path}/bad');
      await secondDirectory.create();
      final invalid = await _prepare(
        secondDirectory,
        releaseId: 'release-2',
        invalidAddress: true,
      );
      await expectLater(
        GarFullReleaseImporter().import(
          prepared: invalid,
          structuralValidation: const ImportValidation(
            isValid: true,
            errors: [],
          ),
          validation: const GarPackageValidationReport(
            isValid: true,
            addressObjectCount: 1,
            administrativeHierarchyCount: 1,
            errors: [],
            warnings: [],
          ),
          dataDirectory: dataDirectory,
        ),
        throwsA(isA<FormatException>()),
      );

      final active = GarDatabase.openInDataDirectory(dataDirectory);
      try {
        expect(active.getMetadata('current_release_id'), 'release-1');
        expect(active.addressObjectCount, 1);
      } finally {
        active.checkpointAndClose();
      }
    });

    test('не принимает дельта-выпуск', () async {
      final prepared = await _prepare(
        stagingDirectory,
        releaseId: 'delta-1',
        isDelta: true,
      );
      await expectLater(
        GarFullReleaseImporter().import(
          prepared: prepared,
          structuralValidation: const ImportValidation(
            isValid: true,
            errors: [],
          ),
          validation: const GarPackageValidationReport(
            isValid: true,
            addressObjectCount: 1,
            administrativeHierarchyCount: 1,
            errors: [],
            warnings: [],
          ),
          dataDirectory: dataDirectory,
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}

Future<PreparedImport> _prepare(
  Directory directory, {
  required String releaseId,
  bool isDelta = false,
  bool invalidAddress = false,
}) async {
  const addressPath = '01/AS_ADDR_OBJ.XML';
  const hierarchyPath = '01/AS_ADM_HIERARCHY.XML';
  const houseTypePath = 'AS_HOUSE_TYPES.XML';

  final address = <String, String>{
    'ID': '1',
    'OBJECTID': '123',
    'OBJECTGUID': '113c6db9-cb8e-4707-bc75-323360207e30',
    'NAME': 'Тест',
    'TYPENAME': 'г.',
    'LEVEL': '4',
    'OPERTYPEID': '1',
    'CHANGEID': '10',
    'UPDATEDATE': '2022-02-16',
    'STARTDATE': '2022-02-16',
    'ENDDATE': '2079-01-01',
    'ISACTUAL': '1',
    'ISACTIVE': '1',
  };
  if (invalidAddress) address.remove('OBJECTGUID');

  final hierarchy = <String, String>{
    'ID': '2',
    'OBJECTID': '123',
    'PARENTOBJID': '0',
    'CHANGEID': '10',
    'ISACTIVE': '1',
    'UPDATEDATE': '2022-02-16',
    'STARTDATE': '2022-02-16',
    'ENDDATE': '2079-01-01',
    'PATH': '1/2',
  };
  final houseType = <String, String>{
    'ID': '77',
    'NAME': 'Дом',
    'SHORTNAME': 'д.',
  };

  final rows = <String, Map<String, String>>{
    addressPath: address,
    hierarchyPath: hierarchy,
    houseTypePath: houseType,
  };
  final recordFiles = <String, String>{};
  final hashes = <String, String>{};
  for (final entry in rows.entries) {
    final xmlFile = File('${directory.path}/${entry.key}');
    await xmlFile.parent.create(recursive: true);
    await xmlFile.writeAsString('<fixture/>');
    final jsonPath = entry.key + '.records.jsonl';
    final file = File('${directory.path}/$jsonPath');
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(entry.value) + '\n');
    recordFiles[entry.key] = jsonPath;
    hashes[entry.key] = (await sha256.bind(file.openRead()).first).toString();
  }

  final release = FiasRelease(
    id: releaseId,
    version: 'v-test',
    publishedAt: DateTime.utc(2026, 12, 9),
    downloadUri: Uri.https('fias.nalog.ru', '/test.zip'),
    isDelta: isDelta,
  );
  final rowCounts = {for (final path in rows.keys) path: 1};
  return PreparedImport(
    directoryPath: directory.path,
    release: release,
    rowCounts: rowCounts,
    recordFiles: recordFiles,
    recordFileSha256: hashes,
    archiveSha256: 'a' * 64,
    rootElementNames: const {
      addressPath: 'ADDRESSOBJECTS',
      hierarchyPath: 'ITEMS',
      houseTypePath: 'ITEMS',
    },
    recordElementNames: const {
      addressPath: 'OBJECT',
      hierarchyPath: 'ITEM',
      houseTypePath: 'ITEM',
    },
    manifest: GarPackageManifest.inspect(
      release: release,
      rowCounts: rowCounts,
      rootElementNames: const {
        addressPath: 'ADDRESSOBJECTS',
        hierarchyPath: 'ITEMS',
        houseTypePath: 'ITEMS',
      },
      recordElementNames: const {
        addressPath: 'OBJECT',
        hierarchyPath: 'ITEM',
        houseTypePath: 'ITEM',
      },
    ),
  );
}
