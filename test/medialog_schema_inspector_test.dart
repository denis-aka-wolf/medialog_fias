import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('MedialogSchemaInspector.findMissingColumns', () {
    test('возвращает пустой результат при наличии обязательных столбцов', () {
      final actual = <String, Set<String>>{
        for (final entry in MedialogSchemaInspector.requiredColumns.entries)
          entry.key: entry.value,
      };

      expect(
        MedialogSchemaInspector.findMissingColumns(actual),
        isEmpty,
      );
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

      expect(
        MedialogSchemaInspector.findMissingColumns(actual),
        isEmpty,
      );
    });

    test('FM_ADR не требует столбцов, так как таблица не изменяется', () {
      expect(
        MedialogSchemaInspector.requiredColumns.containsKey('FM_ADR'),
        isFalse,
      );
    });
  });
}
