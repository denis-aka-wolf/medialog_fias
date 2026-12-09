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
      final garDirectory = Directory('${temporaryDirectory.path}/GAR');
      await garDirectory.create(recursive: true);

      const addressPath = 'GAR/AS_ADDR_OBJ.XML.records.jsonl';
      const addressSplitPath =
          'GAR/AS_ADDR_OBJ_20261204_test.xml.records.jsonl';
      const hierarchyPath = 'GAR/AS_ADM_HIERARCHY.XML.records.jsonl';
      const hierarchySplitPath =
          'GAR/AS_ADM.HIERARCHY_20261204_test.xml.records.jsonl';

      final addressFile = File('${temporaryDirectory.path}/$addressPath');
      final addressSplitFile = File(
        '${temporaryDirectory.path}/$addressSplitPath',
      );
      final hierarchyFile = File('${temporaryDirectory.path}/$hierarchyPath');
      final hierarchySplitFile = File(
        '${temporaryDirectory.path}/$hierarchySplitPath',
      );

      await addressFile.writeAsString(
        '${jsonEncode({'ID': '1001', 'OBJECTID': '000123', 'OBJECTGUID': '113c6db9-cb8e-4707-bc75-323360207e30', 'NAME': 'Ивантеевка', 'TYPENAME': 'г.', 'LEVEL': '4', 'OPERTYPEID': '1', 'CHANGEID': '1', 'UPDATEDATE': '2022-02-16', 'STARTDATE': '2022-02-16', 'ENDDATE': '2079-01-01', 'ISACTUAL': '1', 'ISACTIVE': '1'})}\n',
      );
      await addressSplitFile.writeAsString(
        '${jsonEncode({'ID': '1002', 'OBJECTID': '000124', 'OBJECTGUID': '213c6db9-cb8e-4707-bc75-323360207e30', 'NAME': 'Москва', 'TYPENAME': 'г.', 'LEVEL': '1', 'OPERTYPEID': '1', 'CHANGEID': '2', 'UPDATEDATE': '2022-02-16', 'STARTDATE': '2022-02-16', 'ENDDATE': '2079-01-01', 'ISACTUAL': '1', 'ISACTIVE': '1'})}\n',
      );
      await hierarchyFile.writeAsString(
        '${jsonEncode({'ID': '11', 'OBJECTID': '000123', 'PARENTOBJID': '000456', 'CHANGEID': '1', 'ISACTIVE': '1', 'UPDATEDATE': '2022-02-16', 'STARTDATE': '2022-02-16', 'ENDDATE': '2079-01-01', 'PATH': '1/2/3'})}\n',
      );
      await hierarchySplitFile.writeAsString(
        '${jsonEncode({'ID': '12', 'OBJECTID': '000124', 'PARENTOBJID': '000457', 'CHANGEID': '2', 'ISACTIVE': '1', 'UPDATEDATE': '2022-02-16', 'STARTDATE': '2022-02-16', 'ENDDATE': '2079-01-01', 'PATH': '1/2/4'})}\n',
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
          'GAR/AS_ADDR_OBJ_20261204_test.xml': 1,
          'GAR/AS_ADM_HIERARCHY.XML': 1,
          'GAR/AS_ADM.HIERARCHY_20261204_test.xml': 1,
        },
        recordFiles: const {
          'GAR/AS_ADDR_OBJ.XML': addressPath,
          'GAR/AS_ADDR_OBJ_20261204_test.xml': addressSplitPath,
          'GAR/AS_ADM_HIERARCHY.XML': hierarchyPath,
          'GAR/AS_ADM.HIERARCHY_20261204_test.xml': hierarchySplitPath,
        },
        recordFileSha256: {
          'GAR/AS_ADDR_OBJ.XML':
              (await sha256.bind(addressFile.openRead()).first).toString(),
          'GAR/AS_ADDR_OBJ_20261204_test.xml':
              (await sha256.bind(addressSplitFile.openRead()).first).toString(),
          'GAR/AS_ADM_HIERARCHY.XML':
              (await sha256.bind(hierarchyFile.openRead()).first).toString(),
          'GAR/AS_ADM.HIERARCHY_20261204_test.xml':
              (await sha256.bind(hierarchySplitFile.openRead()).first)
                  .toString(),
        },
        rootElementNames: const {
          'GAR/AS_ADDR_OBJ.XML': 'ADDRESSOBJECTS',
          'GAR/AS_ADDR_OBJ_20261204_test.xml': 'ADDRESSOBJECTS',
          'GAR/AS_ADM_HIERARCHY.XML': 'ITEMS',
          'GAR/AS_ADM.HIERARCHY_20261204_test.xml': 'ITEMS',
        },
        recordElementNames: const {
          'GAR/AS_ADDR_OBJ.XML': 'OBJECT',
          'GAR/AS_ADDR_OBJ_20261204_test.xml': 'OBJECT',
          'GAR/AS_ADM_HIERARCHY.XML': 'ITEM',
          'GAR/AS_ADM.HIERARCHY_20261204_test.xml': 'ITEM',
        },
      );
    });

    tearDown(() async {
      if (await temporaryDirectory.exists()) {
        await temporaryDirectory.delete(recursive: true);
      }
    });

    test('читает несколько XML-файлов адресных объектов', () async {
      final records = await const GarStagingReader()
          .readAddressObjects(prepared)
          .toList();

      expect(records, hasLength(2));
      expect(
        records.map((record) => record.objectId),
        containsAll(['000123', '000124']),
      );
      expect(
        records.map((record) => record.name),
        containsAll(['Ивантеевка', 'Москва']),
      );
    });

    test('читает несколько XML-файлов административной иерархии', () async {
      final records = await const GarStagingReader()
          .readAdministrativeHierarchy(prepared)
          .toList();

      expect(records, hasLength(2));
      expect(
        records.map((record) => record.objectId),
        containsAll(['000123', '000124']),
      );
      expect(
        records.map((record) => record.parentObjectId),
        containsAll(['000456', '000457']),
      );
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
