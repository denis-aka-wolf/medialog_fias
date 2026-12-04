import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('GarAdministrativeHierarchyRecord', () {
    final validAttributes = <String, String>{
      'OBJECTID': '123456789',
      'PARENTOBJID': '987654321',
      'CHANGEID': '456789',
      'ISACTIVE': '1',
      'UPDATEDATE': '2022-02-16',
      'STARTDATE': '2022-02-16',
      'ENDDATE': '2079-01-01',
    };

    test('разбирает идентификатор объекта и родителя', () {
      final record = GarAdministrativeHierarchyRecord.parse(validAttributes);

      expect(record.objectId, '123456789');
      expect(record.parentObjectId, '987654321');
      expect(record.changeId, '456789');
      expect(record.isActive, '1');
    });

    test('сохраняет числовые идентификаторы строками', () {
      final source = Map<String, String>.from(validAttributes)
        ..['OBJECTID'] = '0000123'
        ..['PARENTOBJID'] = '0000456';

      final record = GarAdministrativeHierarchyRecord.parse(source);

      expect(record.objectId, '0000123');
      expect(record.parentObjectId, '0000456');
    });

    test('отклоняет отсутствие родителя', () {
      final source = Map<String, String>.from(validAttributes)
        ..remove('PARENTOBJID');

      expect(
        () => GarAdministrativeHierarchyRecord.parse(source),
        throwsA(isA<FormatException>()),
      );
    });

    test('отклоняет нечисловой идентификатор родителя', () {
      final source = Map<String, String>.from(validAttributes)
        ..['PARENTOBJID'] = 'parent';

      expect(
        () => GarAdministrativeHierarchyRecord.parse(source),
        throwsA(isA<FormatException>()),
      );
    });

    test('отклоняет невозможную дату', () {
      final source = Map<String, String>.from(validAttributes)
        ..['STARTDATE'] = '2026-02-31';

      expect(
        () => GarAdministrativeHierarchyRecord.parse(source),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
