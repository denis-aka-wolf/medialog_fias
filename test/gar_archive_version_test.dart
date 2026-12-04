import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  test('разбирает дату и номер версии из стандартного version.txt', () {
    final version = GarArchiveVersion.parse('2026.03.10\nv.238\n');

    expect(version.asOfDate, DateTime.utc(2026, 3, 10));
    expect(version.label, 'v.238');
    expect(version.sequence, 238);
    expect(version.hasSameDateAs(DateTime.utc(2026, 3, 10)), isTrue);
    expect(version.hasSameDateAs(DateTime.utc(2026, 3, 11)), isFalse);
  });

  test('поддерживает UTF-8 BOM, CRLF и пробелы вокруг строк', () {
    final version = GarArchiveVersion.parse(
      '\uFEFF 2026.03.10 \r\n v.238 \r\n',
    );

    expect(version.label, 'v.238');
    expect(version.asOfDate, DateTime.utc(2026, 3, 10));
  });

  test('отклоняет отсутствие одной из двух строк', () {
    expect(
      () => GarArchiveVersion.parse('2026.03.10\n'),
      throwsFormatException,
    );
  });

  test('отклоняет неверный формат даты', () {
    expect(
      () => GarArchiveVersion.parse('10.03.2026\nv.238'),
      throwsFormatException,
    );
  });

  test('отклоняет несуществующую календарную дату', () {
    expect(
      () => GarArchiveVersion.parse('2026.02.30\nv.238'),
      throwsFormatException,
    );
  });

  test('отклоняет неверную метку версии', () {
    expect(
      () => GarArchiveVersion.parse('2026.03.10\n238'),
      throwsFormatException,
    );
  });

  test('не принимает дополнительные непустые строки', () {
    expect(
      () => GarArchiveVersion.parse('2026.03.10\nv.238\nextra'),
      throwsFormatException,
    );
  });
}
