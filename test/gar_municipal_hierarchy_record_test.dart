import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('GarMunicipalHierarchyRecord', () {
    final validAttributes = <String, String>{
      'ID': '987654321',
      'OBJECTID': '123456789',
      'PARENTOBJID': '456789',
      'CHANGEID': '456789',
      'ISACTIVE': '1',
      'UPDATEDATE': '2022-02-16',
      'STARTDATE': '2022-02-16',
      'ENDDATE': '2079-01-01',
      'PATH': '1/2/3',
      'OKTMO': '12345678',
    };

    test('разбирает поля, обязательные по XSD, и необязательный OKTMO', () {
      final record = GarMunicipalHierarchyRecord.parse(validAttributes);

      expect(record.id, '987654321');
      expect(record.objectId, '123456789');
      expect(record.parentObjectId, '456789');
      expect(record.changeId, '456789');
      expect(record.isActive, '1');
      expect(record.path, '1/2/3');
      expect(record.oktmo, '12345678');
    });

    test('принимает запись без необязательных PARENTOBJID и OKTMO', () {
      final source = Map<String, String>.from(validAttributes)
        ..remove('PARENTOBJID')
        ..remove('OKTMO');

      final record = GarMunicipalHierarchyRecord.parse(source);

      expect(record.parentObjectId, isNull);
      expect(record.oktmo, isNull);
    });

    test('сохраняет длинные идентификаторы строками', () {
      final source = Map<String, String>.from(validAttributes)
        ..['OBJECTID'] = '0000123'
        ..['PARENTOBJID'] = '0000456';

      final record = GarMunicipalHierarchyRecord.parse(source);

      expect(record.objectId, '0000123');
      expect(record.parentObjectId, '0000456');
    });

    test('отклоняет отсутствие обязательного PATH', () {
      final source = Map<String, String>.from(validAttributes)..remove('PATH');

      expect(
        () => GarMunicipalHierarchyRecord.parse(source),
        throwsA(isA<FormatException>()),
      );
    });

    test('отклоняет некорректный OKTMO', () {
      final source = Map<String, String>.from(validAttributes)
        ..['OKTMO'] = '123';

      expect(
        () => GarMunicipalHierarchyRecord.parse(source),
        throwsA(isA<FormatException>()),
      );
    });

    test('отклоняет невозможную дату', () {
      final source = Map<String, String>.from(validAttributes)
        ..['STARTDATE'] = '2026-02-31';

      expect(
        () => GarMunicipalHierarchyRecord.parse(source),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
