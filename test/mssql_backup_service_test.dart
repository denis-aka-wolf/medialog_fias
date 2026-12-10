import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('MssqlBackupService.formatSqlLiteral', () {
    test('formats null, booleans and numbers', () {
      expect(MssqlBackupService.formatSqlLiteral(null), 'NULL');
      expect(MssqlBackupService.formatSqlLiteral(true), '1');
      expect(MssqlBackupService.formatSqlLiteral(false), '0');
      expect(MssqlBackupService.formatSqlLiteral(42), '42');
      expect(MssqlBackupService.formatSqlLiteral(12.5), '12.5');
    });

    test('escapes strings for SQL Server Unicode literals', () {
      expect(
        MssqlBackupService.formatSqlLiteral("O'Brien"),
        "N'O''Brien'",
      );
    });

    test('formats date-time values as ISO datetime2 expressions', () {
      expect(
        MssqlBackupService.formatSqlLiteral(DateTime.utc(2025, 1, 2, 3, 4, 5)),
        "CONVERT(datetime2, N'2025-01-02T03:04:05.000Z', 126)",
      );
    });

    test('formats decoded binary values as hexadecimal literals', () {
      expect(MssqlBackupService.formatSqlBinary([0, 15, 255]), '0x000fff');
    });

    test('formats binary values as hexadecimal literals', () {
      expect(
        MssqlBackupService.formatSqlLiteral(<int>[0, 15, 255]),
        '0x000fff',
      );
    });
  });
}
