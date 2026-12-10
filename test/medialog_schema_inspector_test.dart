import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('MedialogSchemaInspector.findMissingColumns', () {
    test('возвращает пустой результат при наличии обязательных столбцов', () {
      final actual = <String, Set<String>>{
        for (final entry in MedialogSchemaInspector.requiredColumns.entries)
          entry.key: entry.value,
      };

      expect(MedialogSchemaInspector.findMissingColumns(actual), isEmpty);
    });

    test('находит отсутствующие столбцы по каждой таблице', () {
      final actual = <String, Set<String>>{
        for (final entry in MedialogSchemaInspector.requiredColumns.entries)
          entry.key: {...entry.value},
      };
      actual['FIAC_ADDROBJ']!.remove('AOID');
      actual['ADR_STREET']!.remove('OBJECTID');

      final missing = MedialogSchemaInspector.findMissingColumns(actual);

      expect(missing, {
        'ADR_STREET': ['OBJECTID'],
        'FIAC_ADDROBJ': ['AOID'],
      });
    });

    test('считает отсутствующими поля таблицы, которой нет в схеме', () {
      final missing = MedialogSchemaInspector.findMissingColumns({
        'ADR_OBLAST': {'ADR_OBLAST_ID'},
      });

      expect(missing['FIAC_ADDROBJ'], contains('AOID'));
      expect(missing['ADR_STREET'], contains('ADR_STREET_ID'));
    });

    test('сравнивает имена без учёта регистра', () {
      final actual = <String, Set<String>>{
        for (final entry in MedialogSchemaInspector.requiredColumns.entries)
          entry.key.toLowerCase(): {
            for (final column in entry.value) column.toLowerCase(),
          },
      };

      expect(MedialogSchemaInspector.findMissingColumns(actual), isEmpty);
    });

    test('не требует FIAC-таблицы и столбцы, когда FIAC отключён', () {
      final actual = <String, Set<String>>{
        for (final entry in MedialogSchemaInspector.requiredColumns.entries)
          if (!MedialogSchemaInspector.fiacTables.contains(entry.key))
            entry.key: {...entry.value},
      };

      final requiredTables = MedialogSchemaInspector.tablesFor(
        includeFiac: false,
      );
      final missing = MedialogSchemaInspector.findMissingColumns(
        actual,
        includeFiac: false,
      );

      expect(requiredTables, isNot(contains('FIAC_ADDROBJ')));
      expect(requiredTables, isNot(contains('FIAC_DADDROBJ')));
      expect(missing, isEmpty);
    });

    test(
      'поддерживает старую схему без ADR_PLAN_ELEMENT и OBJECTID у уровней',
      () {
        final actual = <String, Set<String>>{
          for (final entry in MedialogSchemaInspector.requiredColumns.entries)
            if (entry.key != 'ADR_PLAN_ELEMENT') entry.key: {...entry.value},
        };
        actual['ADR_OBLAST'] = {
          'ADR_OBLAST_ID',
          'NAME',
          'SOCR',
          'CODE',
          'AOGUID',
          'ARCHIVE',
          'KRN_GUID',
        };
        actual['ADR_REGION'] = {
          'ADR_REGION_ID',
          'NAME',
          'SOCR',
          'CODE',
          'ADR_OBLAST_ID',
          'AOGUID',
          'ARCHIVE',
          'KRN_GUID',
        };
        actual['ADR_GOROD'] = {
          'ADR_GOROD_ID',
          'PARENT_GOROD_ID',
          'NAME',
          'SOCR',
          'ADR_OBLAST_ID',
          'ADR_REGION_ID',
          'AOGUID',
          'ARCHIVE',
          'KRN_GUID',
        };
        actual['ADR_STREET'] = {
          'ADR_STREET_ID',
          'NAME',
          'SOCR',
          'ADR_GOROD_ID',
          'AOGUID',
          'ARCHIVE',
          'KRN_GUID',
        };

        expect(
          MedialogSchemaInspector.tablesFor(
            includeFiac: true,
            profile: MedialogSchemaProfile.legacy,
          ),
          isNot(contains('ADR_PLAN_ELEMENT')),
        );
        expect(MedialogSchemaInspector.findMissingColumns(actual), isEmpty);
      },
    );

    test(
      'поддерживает старую FIAC-схему без PARAMTYPES и полей OBJECTID',
      () {
        final actual = <String, Set<String>>{
          for (final entry in MedialogSchemaInspector.requiredColumns.entries)
            if (entry.key != 'ADR_PLAN_ELEMENT' &&
                entry.key != 'FIAC_PARAMTYPES')
              entry.key: {...entry.value},
        };
        actual['FIAC_ADDROBJ']!.remove('OBJECTID');
        actual['FIAC_ADDROBJ']!.remove('PARENTOBJID');

        final requiredTables = MedialogSchemaInspector.tablesFor(
          includeFiac: true,
          profile: MedialogSchemaProfile.legacy,
        );
        final missing = MedialogSchemaInspector.findMissingColumns(
          actual,
          profile: MedialogSchemaProfile.legacy,
        );

        expect(requiredTables, isNot(contains('FIAC_PARAMTYPES')));
        expect(missing, isEmpty);
      },
    );

    test('FM_ADR не требует столбцов, так как таблица не изменяется', () {
      expect(
        MedialogSchemaInspector.requiredColumns.containsKey('FM_ADR'),
        isFalse,
      );
    });
  });
}
