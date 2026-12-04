import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('GarPackageValidator', () {
    late Directory temporaryDirectory;

    Future<PreparedImport> prepare({
      required String objectId,
      required String parentObjectId,
      bool duplicateObjectId = false,
    }) async {
      const addressXml = 'GAR/AS_ADDR_OBJ.XML';
      const hierarchyXml = 'GAR/AS_ADM_HIERARCHY.XML';
      const addressJsonl = '$addressXml.records.jsonl';
      const hierarchyJsonl = '$hierarchyXml.records.jsonl';
      final addressFile = File('${temporaryDirectory.path}/$addressJsonl');
      final hierarchyFile = File('${temporaryDirectory.path}/$hierarchyJsonl');
      await addressFile.parent.create(recursive: true);

      final addressRecord = {
        'ID': '1',
        'OBJECTID': objectId,
        'OBJECTGUID': '113c6db9-cb8e-4707-bc75-323360207e30',
        'NAME': 'Тест',
        'TYPENAME': 'г.',
        'LEVEL': '4',
        'OPERTYPEID': '1',
      };
      final hierarchyRecord = {
        'OBJECTID': objectId,
        'PARENTOBJID': parentObjectId,
      };
      final addressRecords = [
        addressRecord,
        if (duplicateObjectId) {...addressRecord, 'ID': '2'},
      ];
      final hierarchyRecords = [
        hierarchyRecord,
        if (duplicateObjectId) hierarchyRecord,
      ];
      final lineSeparator = String.fromCharCode(10);
      await addressFile.writeAsString(
        '${addressRecords.map(jsonEncode).join(lineSeparator)}$lineSeparator',
      );
      await hierarchyFile.writeAsString(
        '${hierarchyRecords.map(jsonEncode).join(lineSeparator)}$lineSeparator',
      );

      return PreparedImport(
        directoryPath: temporaryDirectory.path,
        release: FiasRelease(
          id: 'validator-test',
          version: 'test',
          publishedAt: DateTime.utc(2026, 12, 4),
          downloadUri: Uri.https('fias.nalog.ru', '/test.zip'),
          isDelta: false,
        ),
        rowCounts: {
          addressXml: addressRecords.length,
          hierarchyXml: hierarchyRecords.length,
        },
        recordFiles: const {
          addressXml: addressJsonl,
          hierarchyXml: hierarchyJsonl,
        },
        recordFileSha256: {
          addressXml: (await sha256.bind(addressFile.openRead()).first)
              .toString(),
          hierarchyXml: (await sha256.bind(hierarchyFile.openRead()).first)
              .toString(),
        },
        rootElementNames: const {addressXml: 'ADDRESSOBJECTS'},
        recordElementNames: const {addressXml: 'OBJECT'},
      );
    }

    setUp(() async {
      temporaryDirectory = await Directory.systemTemp.createTemp(
        'gar_package_validator_test_',
      );
    });

    tearDown(() async {
      if (await temporaryDirectory.exists()) {
        await temporaryDirectory.delete(recursive: true);
      }
    });

    test('принимает идентификаторы в диапазоне SQL int', () async {
      final prepared = await prepare(
        objectId: '2147483647',
        parentObjectId: '0',
      );

      final report = await const GarPackageValidator().validate(prepared);

      expect(report.isValid, isTrue);
      expect(report.addressObjectCount, 1);
      expect(report.administrativeHierarchyCount, 1);
      expect(report.errors, isEmpty);
    });

    test(
      'диагностирует повторы OBJECTID без отказа и с внешней сортировкой',
      () async {
        final prepared = await prepare(
          objectId: '123',
          parentObjectId: '456',
          duplicateObjectId: true,
        );

        final report = await const GarPackageValidator(
          duplicateSortChunkSize: 1,
        ).validate(prepared);

        expect(report.isValid, isTrue);
        expect(report.duplicateAddressObjectIds, 1);
        expect(report.duplicateHierarchyObjectIds, 1);
        expect(
          report.warnings.any(
            (warning) => warning.contains('AS_ADDR_OBJ.XML'),
          ),
          isTrue,
        );
        expect(
          report.warnings.any(
            (warning) => warning.contains('AS_ADM_HIERARCHY.XML'),
          ),
          isTrue,
        );
      },
    );

    test('отклоняет идентификаторы за пределами SQL int', () async {
      final prepared = await prepare(
        objectId: '2147483648',
        parentObjectId: '999999999999999999999',
      );

      final report = await const GarPackageValidator().validate(prepared);

      expect(report.isValid, isFalse);
      expect(report.errors, hasLength(3));
      expect(report.errors[0], contains('AS_ADDR_OBJ.XML: OBJECTID'));
      expect(report.errors[1], contains('AS_ADM_HIERARCHY.XML: OBJECTID'));
      expect(report.errors[2], contains('AS_ADM_HIERARCHY.XML: PARENTOBJID'));
    });
  });
}
