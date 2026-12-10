import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('GarClassificationProfileService', () {
    late GarDatabase database;
    late GarClassifierRepository repository;

    setUp(() {
      database = GarDatabase.openInMemory();
      repository = GarClassifierRepository(database);
    });

    tearDown(() => database.close());

    test('строит распределение LEVEL/TYPENAME и считает дубли OBJECTID', () {
      repository
        ..upsertAddressObject(_address(id: '1', objectId: '100'))
        ..upsertAddressObject(
          _address(id: '2', objectId: '200', level: '4', typeName: 'г.'),
        )
        ..upsertAddressObject(
          _address(id: '3', objectId: '200', level: '4', typeName: 'г.'),
        )
        ..upsertAddressObject(
          _address(
            id: '4',
            objectId: '300',
            level: '4',
            typeName: 'г.',
            actual: '0',
          ),
        );

      final report = GarClassificationProfileService(database).inspect();

      expect(report.totalAddressObjects, 4);
      expect(report.actualAddressObjects, 3);
      expect(report.activeActualAddressObjects, 3);
      expect(report.duplicateActualObjectIdGroups, 1);
      expect(report.groups, hasLength(2));
      final cityGroup = report.groups.singleWhere(
        (item) => item.level == '4' && item.typeName == 'г.',
      );
      expect(cityGroup.totalCount, 3);
      expect(cityGroup.actualCount, 2);
      expect(cityGroup.samples, contains('Объект 200'));
    });

    test('проверяет обе иерархии и показывает проблемы разрешения ссылок', () {
      repository
        ..upsertAddressObject(_address(id: '1', objectId: '100'))
        ..upsertAddressObject(
          _address(id: '2', objectId: '200', actual: '0'),
        )
        ..upsertAddressObject(_address(id: '3', objectId: '300'))
        ..upsertAddressObject(_address(id: '4', objectId: '300'));

      repository
        ..upsertAdministrativeHierarchy(
          _hierarchy(
            id: '10',
            objectId: '100',
            parentObjectId: '300',
          ),
        )
        ..upsertAdministrativeHierarchy(
          _hierarchy(
            id: '11',
            objectId: '999',
            parentObjectId: '888',
          ),
        )
        ..upsertAdministrativeHierarchy(
          _hierarchy(id: '12', objectId: '200'),
        )
        ..upsertAdministrativeHierarchy(
          _hierarchy(
            id: '13',
            objectId: '777',
            parentObjectId: '666',
            isActive: '0',
          ),
        );

      final report = GarClassificationProfileService(database).inspect();
      final admin = report.hierarchies.singleWhere(
        (item) => item.kind == 'administrative',
      );

      expect(admin.totalCount, 4);
      expect(admin.activeCount, 3);
      expect(admin.withParentCount, 3);
      expect(admin.missingChildCount, 1);
      expect(admin.historicalOnlyChildCount, 1);
      expect(admin.ambiguousChildCount, 0);
      expect(admin.missingParentCount, 1);
      expect(admin.ambiguousParentCount, 1);
      expect(admin.issues, isNotEmpty);
      expect(
        report.hierarchies
            .singleWhere((item) => item.kind == 'municipal')
            .totalCount,
        0,
      );
    });

    test('читает справочники из raw XML-семейств без догадок о полях', () {
      database.database.execute(
        '''
        INSERT INTO gar_releases (
          release_id, version, is_delta, status, created_at
        ) VALUES ('release-1', '1', 0, 'applied', '2026-01-01')
        ''',
      );
      database.setMetadata('current_release_id', 'release-1');
      database.database.execute(
        '''
        INSERT INTO gar_family_records (
          release_id, family, source_path, row_number, attributes_json
        ) VALUES (?, ?, ?, ?, ?)
        ''',
        [
          'release-1',
          'objectLevels',
          'AS_OBJECT_LEVELS.XML',
          1,
          '{"LEVEL":"4","NAME":"Город","EXTRA":"value"}',
        ],
      );
      database.database.execute(
        '''
        INSERT INTO gar_family_records (
          release_id, family, source_path, row_number, attributes_json
        ) VALUES (?, ?, ?, ?, ?)
        ''',
        [
          'release-1',
          'addressObjectTypes',
          'AS_ADDR_OBJ_TYPES.XML',
          1,
          '{"KIND":"город","SHORTNAME":"г.","NAME":"город"}',
        ],
      );

      final report = GarClassificationProfileService(database).inspect();

      expect(report.releaseId, 'release-1');
      expect(report.hasDictionaryData, isTrue);
      final levels = report.dictionaries.singleWhere(
        (item) => item.family == 'objectLevels',
      );
      expect(levels.recordCount, 1);
      expect(levels.samples.single['EXTRA'], 'value');
      final types = report.dictionaries.singleWhere(
        (item) => item.family == 'addressObjectTypes',
      );
      expect(types.samples.single['SHORTNAME'], 'г.');
    });
  });
}

GarAddressObjectRecord _address({
  required String id,
  required String objectId,
  String level = '1',
  String typeName = 'обл.',
  String actual = '1',
}) {
  return GarAddressObjectRecord.parse({
    'ID': id,
    'OBJECTID': objectId,
    'OBJECTGUID': '113c6db9-cb8e-4707-bc75-${id.padLeft(12, '0')}',
    'NAME': 'Объект $objectId',
    'TYPENAME': typeName,
    'LEVEL': level,
    'OPERTYPEID': '1',
    'CHANGEID': '100',
    'UPDATEDATE': '2022-02-16',
    'STARTDATE': '2022-02-16',
    'ENDDATE': '2079-01-01',
    'ISACTUAL': actual,
    'ISACTIVE': '1',
  });
}

GarAdministrativeHierarchyRecord _hierarchy({
  required String id,
  required String objectId,
  String? parentObjectId,
  String isActive = '1',
}) {
  return GarAdministrativeHierarchyRecord.parse({
    'ID': id,
    'OBJECTID': objectId,
    if (parentObjectId != null) 'PARENTOBJID': parentObjectId,
    'CHANGEID': '100',
    'ISACTIVE': isActive,
    'UPDATEDATE': '2022-02-16',
    'STARTDATE': '2022-02-16',
    'ENDDATE': '2079-01-01',
    'PATH': '1/2/$objectId',
  });
}
