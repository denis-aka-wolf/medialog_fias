import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('GarStagingReader', () {
    late Directory temporaryDirectory;
    late PreparedImport prepared;

    setUp(() async {
      temporaryDirectory = await Directory.systemTemp.createTemp(
        'gar_staging_reader_test_',
      );
      final garDirectory = Directory(
        '${temporaryDirectory.path}/GAR',
      );
      await garDirectory.create(recursive: true);

      const addressPath = 'GAR/AS_ADDR_OBJ.XML.records.jsonl';
      const hierarchyPath =
          'GAR/AS_ADM_HIERARCHY.XML.records.jsonl';

      final addressFile = File(
        '${temporaryDirectory.path}/$addressPath',
      );
      final hierarchyFile = File(
        '${temporaryDirectory.path}/$hierarchyPath',
      );

      await addressFile.writeAsString(
        '${jsonEncode({
          'ID': '1001',
          'OBJECTID': '000123',
          'OBJECTGUID': '113c6db9-cb8e-4707-bc75-323360207e30',
          'NAME': 'Ивантеевка',
          'TYPENAME': 'г.',
          'LEVEL': '4',
          'OPERTYPEID': '1',
          'UPDATEDATE': '2022-02-16',
        })}\n',
      );
      await hierarchyFile.writeAsString(
        '${jsonEncode({
          'OBJECTID': '000123',
          'PARENTOBJID': '000456',
          'ISACTIVE': '1',
        })}\n',
      );

      prepared = PreparedImport(
        directoryPath: temporaryDirectory.path,
        release: FiasRelease(
          id: 'test-release',
          version: '04.12.2026',
          publishedAt: DateTime.utc(2026, 12, 4),
          downloadUri: Uri.https('fias.nalog.ru', '/test.zip'),
          isDelta: false,
        ),
        rowCounts: const {
          'GAR/AS_ADDR_OBJ.XML': 1,
          'GAR/AS_ADM_HIERARCHY.XML': 1,
        },
        recordFiles: const {
          'GAR/AS_ADDR_OBJ.XML': addressPath,
          'GAR/AS_ADM_HIERARCHY.XML': hierarchyPath,
        },
        recordFileSha256: {
          'GAR/AS_ADDR_OBJ.XML':
              (await sha256.bind(addressFile.openRead()).first).toString(),
          'GAR/AS_ADM_HIERARCHY.XML':
              (await sha256.bind(hierarchyFile.openRead()).first).toString(),
        },
        rootElementNames: const {
          'GAR/AS_ADDR_OBJ.XML': 'ADDRESSOBJECTS',
        },
        recordElementNames: const {
          'GAR/AS_ADDR_OBJ.XML': 'OBJECT',
        },
      );
    });

    tearDown(() async {
      if (await temporaryDirectory.exists()) {
        await temporaryDirectory.delete(recursive: true);
      }
    });

    test('потоково читает и типизирует объекты адреса', () async {
      final records = await const GarStagingReader()
          .readAddressObjects(prepared)
          .toList();

      expect(records, hasLength(1));
      expect(records.single.objectId, '000123');
      expect(records.single.name, 'Ивантеевка');
    });

    test('читает административные связи отдельно от объектов', () async {
      final records = await const GarStagingReader()
          .readAdministrativeHierarchy(prepared)
          .toList();

      expect(records, hasLength(1));
      expect(records.single.objectId, '000123');
      expect(records.single.parentObjectId, '000456');
    });

    test('отклоняет JSONL с изменённой контрольной суммой', () async {
      final file = File(
        '${temporaryDirectory.path}/'
        '${prepared.recordFiles['GAR/AS_ADDR_OBJ.XML']}',
      );
      await file.writeAsString('{}\n');

      await expectLater(
        const GarStagingReader().readAddressObjects(prepared).toList(),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
