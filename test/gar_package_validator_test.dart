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
      int duplicateCount = 1,
      bool isDelta = false,
      bool duplicateRecordId = false,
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
        'CHANGEID': '1',
        'UPDATEDATE': '2022-02-16',
        'STARTDATE': '2022-02-16',
        'ENDDATE': '2079-01-01',
        'ISACTUAL': '1',
        'ISACTIVE': '1',
      };
      final hierarchyRecord = {
        'ID': '10',
        'OBJECTID': objectId,
        'PARENTOBJID': parentObjectId,
        'CHANGEID': '1',
        'ISACTIVE': '1',
        'UPDATEDATE': '2022-02-16',
        'STARTDATE': '2022-02-16',
        'ENDDATE': '2079-01-01',
        'PATH': '1/2/3',
      };
      final addressRecords = List.generate(
        duplicateCount,
        (index) => {
          ...addressRecord,
          'ID': duplicateRecordId ? '1' : '${index + 1}',
        },
      );
      final hierarchyRecords = List.generate(
        duplicateCount,
        (index) => {
          ...hierarchyRecord,
          'ID': duplicateRecordId ? '10' : '${index + 10}',
        },
      );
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
          isDelta: isDelta,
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
        rootElementNames: const {
          addressXml: 'ADDRESSOBJECTS',
          hierarchyXml: 'ITEMS',
        },
        recordElementNames: const {addressXml: 'OBJECT', hierarchyXml: 'ITEM'},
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
          duplicateCount: 65,
        );

        final report = await const GarPackageValidator(
          duplicateSortChunkSize: 1,
        ).validate(prepared);

        expect(report.isValid, isTrue);
        expect(report.duplicateAddressObjectIds, 64);
        expect(report.duplicateHierarchyObjectIds, 64);
        expect(report.unresolvedParentReferenceCount, 65);
        expect(report.parentReferenceCheckPerformed, isTrue);
        expect(
          report.warnings.any((warning) => warning.contains('AS_ADDR_OBJ.XML')),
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

    test(
      'отклоняет повторяющиеся ID записей, но не повторы OBJECTID',
      () async {
        final prepared = await prepare(
          objectId: '123',
          parentObjectId: '0',
          duplicateCount: 2,
          duplicateRecordId: true,
        );

        final report = await const GarPackageValidator().validate(prepared);

        expect(report.isValid, isFalse);
        expect(report.duplicateAddressRecordIds, 1);
        expect(report.duplicateAdministrativeHierarchyRecordIds, 1);
        expect(
          report.errors.any(
            (error) =>
                error.contains('AS_ADDR_OBJ.XML') &&
                error.contains('ключей ID'),
          ),
          isTrue,
        );
        expect(
          report.errors.any((error) => error.contains('AS_ADM.HIERARCHY')),
          isTrue,
        );
      },
    );

    test('диагностирует отсутствующего родителя в полном выпуске', () async {
      final prepared = await prepare(objectId: '123', parentObjectId: '999');

      final report = await const GarPackageValidator().validate(prepared);

      expect(report.isValid, isTrue);
      expect(report.unresolvedParentReferenceCount, 1);
      expect(report.parentReferenceCheckPerformed, isTrue);
      expect(
        report.warnings.any(
          (warning) => warning.contains('не найден OBJECTID'),
        ),
        isTrue,
      );
    });

    test('не проверяет ссылки родителей в дельта-выпуске', () async {
      final prepared = await prepare(
        objectId: '123',
        parentObjectId: '999',
        isDelta: true,
      );

      final report = await const GarPackageValidator().validate(prepared);

      expect(report.isValid, isTrue);
      expect(report.unresolvedParentReferenceCount, 0);
      expect(report.parentReferenceCheckPerformed, isFalse);
      expect(
        report.warnings.any((warning) => warning.contains('дельта-выпуск')),
        isTrue,
      );
    });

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
