import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  final fullRelease = FiasRelease(
    id: 'full-release',
    version: '04.12.2026',
    publishedAt: DateTime.utc(2026, 12, 4),
    downloadUri: Uri.https('fias.nalog.ru', '/gar_xml.zip'),
    isDelta: false,
  );

  final deltaRelease = FiasRelease(
    id: 'delta-release',
    version: '04.12.2026',
    publishedAt: DateTime.utc(2026, 12, 4),
    downloadUri: Uri.https('fias.nalog.ru', '/gar_delta_xml.zip'),
    isDelta: true,
  );

  test('распознаёт основные семейства и несколько частей региональных XML', () {
    final rows = <String, int>{
      '01/AS_ADDR_OBJ_20261204_1.xml': 10,
      '02/AS_ADDR_OBJ_20261204_2.xml': 20,
      '01/AS_ADM.HIERARCHY_20261204_1.xml': 10,
      '01/AS_MUN.HIERARCHY_20261204_1.xml': 9,
      'AS_OBJECT_LEVELS_20261204_1.XML': 15,
      'AS_OPERATION_TYPES_20261204_1.xml': 5,
      'AS_PARAM_TYPES_20261204_1.xml': 7,
      'AS_ADDR_OBJ_TYPES_20261204_1.xml': 8,
      'AS_HOUSE_TYPES_20261204_1.xml': 6,
      '01/AS_ADDR_OBJ_DIVISION_20261204_1.xml': 4,
      '01/AS_CHANGE_HISTORY_20261204_1.xml': 3,
      'AS_NORMATIVE_DOCS_TYPES_20261204_1.xml': 2,
      'AS_NORMATIVE_DOCS_KINDS_20261204_1.xml': 2,
      '01/AS_CARPLACES_PARAMS_20261204_1.xml': 1,
      '01/AS_DEL_HOUSE_20261204_1.xml': 1,
      'metadata/UNRECOGNIZED.XML': 1,
    };
    final roots = <String, String>{
      '01/AS_ADDR_OBJ_20261204_1.xml': 'ADDRESSOBJECTS',
      '02/AS_ADDR_OBJ_20261204_2.xml': 'ADDRESSOBJECTS',
      '01/AS_ADM.HIERARCHY_20261204_1.xml': 'ITEMS',
      '01/AS_MUN.HIERARCHY_20261204_1.xml': 'ITEMS',
    };
    final records = <String, String>{
      '01/AS_ADDR_OBJ_20261204_1.xml': 'OBJECT',
      '02/AS_ADDR_OBJ_20261204_2.xml': 'OBJECT',
      '01/AS_ADM.HIERARCHY_20261204_1.xml': 'ITEM',
      '01/AS_MUN.HIERARCHY_20261204_1.xml': 'ITEM',
    };

    final manifest = GarPackageManifest.inspect(
      release: fullRelease,
      rowCounts: rows,
      rootElementNames: roots,
      recordElementNames: records,
    );

    expect(manifest.isValid, isTrue);
    expect(manifest.xmlFileCount, 16);
    expect(manifest.fileCount(GarXmlFamily.addressObjects), 2);
    expect(manifest.rowCount(GarXmlFamily.addressObjects, rows), 30);
    expect(manifest.fileCount(GarXmlFamily.administrativeHierarchy), 1);
    expect(manifest.fileCount(GarXmlFamily.municipalHierarchy), 1);
    expect(manifest.fileCount(GarXmlFamily.objectLevels), 1);
    expect(manifest.fileCount(GarXmlFamily.operationTypes), 1);
    expect(manifest.fileCount(GarXmlFamily.parameterTypes), 1);
    expect(manifest.fileCount(GarXmlFamily.addressObjectTypes), 1);
    expect(manifest.fileCount(GarXmlFamily.houseTypes), 1);
    expect(manifest.fileCount(GarXmlFamily.addressObjectDivisions), 1);
    expect(manifest.fileCount(GarXmlFamily.changeHistory), 1);
    expect(manifest.fileCount(GarXmlFamily.normativeDocumentTypes), 1);
    expect(manifest.fileCount(GarXmlFamily.normativeDocumentKinds), 1);
    expect(manifest.fileCount(GarXmlFamily.carPlaceParameters), 1);
    expect(manifest.fileCount(GarXmlFamily.deletedRecords), 1);
    expect(manifest.regionCodes, ['01', '02']);
    expect(manifest.unknownFiles, ['metadata/UNRECOGNIZED.XML']);
    expect(manifest.warnings, isNotEmpty);
  });

  test('отклоняет полный выпуск без обеих иерархий', () {
    final manifest = GarPackageManifest.inspect(
      release: fullRelease,
      rowCounts: const {'AS_ADDR_OBJ_20261204_1.xml': 1},
      rootElementNames: const {'AS_ADDR_OBJ_20261204_1.xml': 'ADDRESSOBJECTS'},
      recordElementNames: const {'AS_ADDR_OBJ_20261204_1.xml': 'OBJECT'},
    );

    expect(manifest.isValid, isFalse);
    expect(
      manifest.errors,
      contains(
        'Полный выпуск не содержит ни административную AS_ADM.HIERARCHY, '
        'ни муниципальную AS_MUN.HIERARCHY.',
      ),
    );
  });

  test(
    'принимает полный выпуск с муниципальной иерархией без административной',
    () {
      final manifest = GarPackageManifest.inspect(
        release: fullRelease,
        rowCounts: const {
          'AS_ADDR_OBJ_20261204_1.xml': 1,
          'AS_MUN.HIERARCHY_20261204_1.xml': 1,
        },
        rootElementNames: const {
          'AS_ADDR_OBJ_20261204_1.xml': 'ADDRESSOBJECTS',
          'AS_MUN.HIERARCHY_20261204_1.xml': 'ITEMS',
        },
        recordElementNames: const {
          'AS_ADDR_OBJ_20261204_1.xml': 'OBJECT',
          'AS_MUN.HIERARCHY_20261204_1.xml': 'ITEM',
        },
      );

      expect(manifest.isValid, isTrue);
      expect(manifest.fileCount(GarXmlFamily.administrativeHierarchy), 0);
      expect(manifest.fileCount(GarXmlFamily.municipalHierarchy), 1);
    },
  );

  test('не требует полный набор файлов от дельта-выпуска', () {
    final manifest = GarPackageManifest.inspect(
      release: deltaRelease,
      rowCounts: const {'AS_ADDR_OBJ_20261204_1.xml': 1},
      rootElementNames: const {'AS_ADDR_OBJ_20261204_1.xml': 'ADDRESSOBJECTS'},
      recordElementNames: const {'AS_ADDR_OBJ_20261204_1.xml': 'OBJECT'},
    );

    expect(manifest.isValid, isTrue);
    expect(manifest.isDelta, isTrue);
  });

  test('отклоняет неверный корневой элемент адресного набора', () {
    final manifest = GarPackageManifest.inspect(
      release: fullRelease,
      rowCounts: const {
        'AS_ADDR_OBJ_20261204_1.xml': 1,
        'AS_ADM.HIERARCHY_20261204_1.xml': 1,
      },
      rootElementNames: const {
        'AS_ADDR_OBJ_20261204_1.xml': 'WRONG_ROOT',
        'AS_ADM.HIERARCHY_20261204_1.xml': 'ITEMS',
      },
      recordElementNames: const {
        'AS_ADDR_OBJ_20261204_1.xml': 'OBJECT',
        'AS_ADM.HIERARCHY_20261204_1.xml': 'ITEM',
      },
    );

    expect(manifest.isValid, isFalse);
    expect(
      manifest.errors.any((error) => error.contains('ADDRESSOBJECTS')),
      isTrue,
    );
  });

  test('распознаёт нормативное имя AS_ADDR.OBJ и legacy alias', () {
    expect(
      GarPackageManifest.classifyFileName('AS_ADDR.OBJ_20261204_1.xml'),
      GarXmlFamily.addressObjects,
    );
    expect(
      GarPackageManifest.classifyFileName('AS_ADM_HIERARCHY_20261204_1.xml'),
      GarXmlFamily.administrativeHierarchy,
    );
    expect(
      GarPackageManifest.classifyFileName('AS_ADDR_OBJ_PARAMS_20261204_1.xml'),
      GarXmlFamily.addressObjectParameters,
    );
  });

  test('не принимает пустые обязательные наборы полного выпуска', () {
    final manifest = GarPackageManifest.inspect(
      release: fullRelease,
      rowCounts: const {
        'AS_ADDR_OBJ_20261204_1.xml': 0,
        'AS_ADM.HIERARCHY_20261204_1.xml': 0,
      },
      rootElementNames: const {
        'AS_ADDR_OBJ_20261204_1.xml': 'ADDRESSOBJECTS',
        'AS_ADM.HIERARCHY_20261204_1.xml': 'ITEMS',
      },
      recordElementNames: const {},
    );

    expect(manifest.isValid, isFalse);
    expect(manifest.errors, hasLength(2));
  });
}
