import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('GarAddressObjectRecord', () {
    final validAttributes = <String, String>{
      'ID': '987654321',
      'OBJECTID': '123456789',
      'OBJECTGUID': '113c6db9-cb8e-4707-bc75-323360207e30',
      'NAME': 'Ивантеевка',
      'TYPENAME': 'г.',
      'LEVEL': '4',
      'OPERTYPEID': '1',
      'CHANGEID': '987654321',
      'PREVID': '123',
      'NEXTID': '124',
      'UPDATEDATE': '2022-02-16',
      'STARTDATE': '2022-02-16',
      'ENDDATE': '2079-01-01',
      'ISACTUAL': '1',
      'ISACTIVE': '1',
    };

    test('разбирает обязательные и дополнительные атрибуты', () {
      final record = GarAddressObjectRecord.parse(validAttributes);

      expect(record.recordId, '987654321');
      expect(record.objectId, '123456789');
      expect(record.objectGuid, '113c6db9-cb8e-4707-bc75-323360207e30');
      expect(record.name, 'Ивантеевка');
      expect(record.typeName, 'г.');
      expect(record.level, '4');
      expect(record.operationTypeId, '1');
      expect(record.previousObjectId, '123');
      expect(record.nextObjectId, '124');
      expect(record.attributes['ISACTIVE'], '1');
    });

    test('нормализует регистр имён атрибутов, не меняя значения', () {
      final source = {
        for (final entry in validAttributes.entries)
          entry.key.toLowerCase(): entry.value,
      };

      final record = GarAddressObjectRecord.parse(source);

      expect(record.objectId, '123456789');
      expect(record.attributes['OBJECTGUID'], validAttributes['OBJECTGUID']);
    });

    test('отклоняет отсутствие обязательных полей из XSD', () {
      for (final field in [
        'CHANGEID',
        'UPDATEDATE',
        'STARTDATE',
        'ENDDATE',
        'ISACTUAL',
        'ISACTIVE',
      ]) {
        final source = Map<String, String>.from(validAttributes)..remove(field);

        expect(
          () => GarAddressObjectRecord.parse(source),
          throwsA(isA<FormatException>()),
          reason: 'Поле $field обязательно по XSD.',
        );
      }
    });

    test('отклоняет ISACTUAL и ISACTIVE вне диапазона 0/1', () {
      for (final field in ['ISACTUAL', 'ISACTIVE']) {
        final source = Map<String, String>.from(validAttributes)
          ..[field] = '2';

        expect(
          () => GarAddressObjectRecord.parse(source),
          throwsA(isA<FormatException>()),
        );
      }
    });

    test('отклоняет отсутствие обязательного OBJECTGUID', () {
      final source = Map<String, String>.from(validAttributes)
        ..remove('OBJECTGUID');

      expect(
        () => GarAddressObjectRecord.parse(source),
        throwsA(isA<FormatException>()),
      );
    });

    test('отклоняет некорректный ID записи', () {
      final source = Map<String, String>.from(validAttributes)
        ..['ID'] = 'record-id';

      expect(
        () => GarAddressObjectRecord.parse(source),
        throwsA(isA<FormatException>()),
      );
    });

    test('отклоняет некорректный OBJECTID', () {
      final source = Map<String, String>.from(validAttributes)
        ..['OBJECTID'] = '12x';

      expect(
        () => GarAddressObjectRecord.parse(source),
        throwsA(isA<FormatException>()),
      );
    });

    test('отклоняет некорректный GUID', () {
      final source = Map<String, String>.from(validAttributes)
        ..['OBJECTGUID'] = 'not-a-guid';

      expect(
        () => GarAddressObjectRecord.parse(source),
        throwsA(isA<FormatException>()),
      );
    });

    test('отклоняет некорректную дату', () {
      final source = Map<String, String>.from(validAttributes)
        ..['UPDATEDATE'] = '32.13.2026';

      expect(
        () => GarAddressObjectRecord.parse(source),
        throwsA(isA<FormatException>()),
      );
    });

    test('отклоняет календарно невозможную дату', () {
      final source = Map<String, String>.from(validAttributes)
        ..['UPDATEDATE'] = '2026-02-31';

      expect(
        () => GarAddressObjectRecord.parse(source),
        throwsA(isA<FormatException>()),
      );
    });

    test('сохраняет исходные значения без числового преобразования', () {
      final source = Map<String, String>.from(validAttributes)
        ..['OBJECTID'] = '0000123';

      final record = GarAddressObjectRecord.parse(source);

      expect(record.objectId, '0000123');
    });
  });
}
