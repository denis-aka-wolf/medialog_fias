import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('GarClassifierRepository', () {
    late GarDatabase database;
    late GarClassifierRepository repository;

    setUp(() {
      database = GarDatabase.openInMemory();
      repository = GarClassifierRepository(database);
    });

    tearDown(() {
      database.close();
    });

    test('сохраняет адресный объект и все исходные атрибуты', () {
      final record = GarAddressObjectRecord.parse({
        'ID': '9223372036854775807',
        'OBJECTID': '000123',
        'OBJECTGUID': '113c6db9-cb8e-4707-bc75-323360207e30',
        'NAME': 'Ивантеевка',
        'TYPENAME': 'г.',
        'LEVEL': '4',
        'OPERTYPEID': '1',
        'CHANGEID': '100',
        'UPDATEDATE': '2022-02-16',
        'STARTDATE': '2022-02-16',
        'ENDDATE': '2079-01-01',
        'ISACTUAL': '1',
        'ISACTIVE': '1',
        'EXTRA_FIELD': 'сохраняется',
      });

      repository.upsertAddressObject(record);

      expect(database.addressObjectCount, 1);
      final stored = repository.findAddressObjectByGuid(
        '113c6db9-cb8e-4707-bc75-323360207e30',
      );
      expect(stored?['record_id'], '9223372036854775807');
      expect(stored?['object_id'], '000123');
      expect(
        (stored?['attributes'] as Map<String, dynamic>)['EXTRA_FIELD'],
        'сохраняется',
      );
    });

    test('обновляет адресный объект по ID записи без дубликата', () {
      final first = GarAddressObjectRecord.parse(
        _addressAttributes(name: 'Старое'),
      );
      final second = GarAddressObjectRecord.parse(
        _addressAttributes(name: 'Новое'),
      );

      repository
        ..upsertAddressObject(first)
        ..upsertAddressObject(second);

      expect(database.addressObjectCount, 1);
      expect(
        repository.findAddressObjectByGuid(
          '113c6db9-cb8e-4707-bc75-323360207e30',
        )?['name'],
        'Новое',
      );
    });

    test('потоково читает только актуальные объекты ГАР', () async {
      repository
        ..upsertAddressObject(
          GarAddressObjectRecord.parse({
            ..._addressAttributes(name: 'Актуальный'),
            'ID': '10',
          }),
        )
        ..upsertAddressObject(
          GarAddressObjectRecord.parse({
            ..._addressAttributes(name: 'Исторический'),
            'ID': '11',
            'ISACTUAL': '0',
          }),
        );

      final allRecords = await repository
          .streamAddressObjects(pageSize: 1)
          .toList();
      final records = await repository
          .streamAddressObjects(pageSize: 1, actualOnly: true)
          .toList();

      expect(allRecords, hasLength(2));
      expect(records, hasLength(1));
      expect(records.single.name, 'Актуальный');
    });

    test('находит только дубли GUID среди актуальных записей', () {
      repository
        ..upsertAddressObject(
          GarAddressObjectRecord.parse({
            ..._addressAttributes(name: 'Первый'),
            'ID': '20',
          }),
        )
        ..upsertAddressObject(
          GarAddressObjectRecord.parse({
            ..._addressAttributes(name: 'Второй'),
            'ID': '21',
          }),
        )
        ..upsertAddressObject(
          GarAddressObjectRecord.parse({
            ..._addressAttributes(name: 'Исторический'),
            'ID': '22',
            'ISACTUAL': '0',
          }),
        );

      expect(repository.findDuplicateActualObjectGuids(), {
        '113c6db9-cb8e-4707-bc75-323360207e30',
      });
    });

    test('сохраняет обе иерархии отдельно и допускает пустого родителя', () {
      final attrs = {
        'ID': '1',
        'OBJECTID': '123',
        'CHANGEID': '10',
        'ISACTIVE': '1',
        'UPDATEDATE': '2022-02-16',
        'STARTDATE': '2022-02-16',
        'ENDDATE': '2079-01-01',
        'PATH': '1/2/3',
      };
      final administrative = GarAdministrativeHierarchyRecord.parse(attrs);
      final municipal = GarMunicipalHierarchyRecord.parse(attrs);

      repository
        ..upsertAdministrativeHierarchy(administrative)
        ..upsertMunicipalHierarchy(municipal);

      expect(database.hierarchyCount('administrative'), 1);
      expect(database.hierarchyCount('municipal'), 1);
    });

    test('возвращает регионы по REGIONCODE из административной иерархии', () {
      repository.upsertAddressObject(
        GarAddressObjectRecord.parse({
          ..._addressAttributes(name: 'Республика Татарстан'),
          'ID': '101',
          'OBJECTID': '77',
          'OBJECTGUID': '213c6db9-cb8e-4707-bc75-323360207e30',
          'LEVEL': '1',
        }),
      );
      repository.upsertAdministrativeHierarchy(
        GarAdministrativeHierarchyRecord.parse({
          'ID': '201',
          'OBJECTID': '77',
          'CHANGEID': '10',
          'ISACTIVE': '1',
          'UPDATEDATE': '2022-02-16',
          'STARTDATE': '2022-02-16',
          'ENDDATE': '2079-01-01',
          'PATH': '77',
          'REGIONCODE': '16',
        }),
      );

      expect(repository.listRegions(), [
        const GarRegionInfo(code: '16', name: 'Республика Татарстан'),
      ]);
    });

    test('откатывает пакетную запись при ошибке', () {
      final valid = GarAddressObjectRecord.parse(
        _addressAttributes(name: 'Один'),
      );

      expect(
        () => database.transaction(() {
          repository.upsertAddressObject(valid);
          throw StateError('test rollback');
        }),
        throwsA(isA<StateError>()),
      );

      expect(database.addressObjectCount, 0);
    });

    test('очищает сохранённые записи', () {
      repository.upsertAddressObject(
        GarAddressObjectRecord.parse(_addressAttributes(name: 'Тест')),
      );

      database.transaction(repository.clearClassifierRecords);

      expect(database.addressObjectCount, 0);
    });
  });
}

Map<String, String> _addressAttributes({required String name}) => {
  'ID': '1',
  'OBJECTID': '123',
  'OBJECTGUID': '113c6db9-cb8e-4707-bc75-323360207e30',
  'NAME': name,
  'TYPENAME': 'г.',
  'LEVEL': '4',
  'OPERTYPEID': '1',
  'CHANGEID': '100',
  'UPDATEDATE': '2022-02-16',
  'STARTDATE': '2022-02-16',
  'ENDDATE': '2079-01-01',
  'ISACTUAL': '1',
  'ISACTIVE': '1',
};
