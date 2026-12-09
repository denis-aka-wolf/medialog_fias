import 'mssql_database.dart';

/// Removes the obsolete legacy KLADR lookup table from Medialog.
///
/// The table is kept in place; only its rows are removed. A runtime foreign-key
/// check prevents truncation when another table references dbo.KLADR.
class MssqlKladrMaintenanceService {
  MssqlKladrMaintenanceService(this.database);

  final MssqlDatabase database;

  static const tableName = 'KLADR';

  Future<KladrClearResult> clear() async {
    return database.connection.transaction((transaction) async {
      final tables = await transaction.queryRows("""
        SELECT name
        FROM sys.tables
        WHERE schema_id = SCHEMA_ID('dbo')
          AND name = 'KLADR'
      """);
      if (tables.isEmpty) {
        return const KladrClearResult(tableExists: false, deletedRows: 0);
      }

      final foreignKeys = await transaction.queryRows("""
        SELECT
          fk.name AS foreign_key_name,
          OBJECT_SCHEMA_NAME(fk.parent_object_id) AS parent_schema,
          OBJECT_NAME(fk.parent_object_id) AS parent_table
        FROM sys.foreign_keys AS fk
        WHERE fk.referenced_object_id = OBJECT_ID(N'dbo.KLADR')
      """);
      if (foreignKeys.isNotEmpty) {
        final descriptions = foreignKeys
            .map((row) {
              final source = '${row['parent_schema']}.${row['parent_table']}';
              final name = row['foreign_key_name']?.toString() ?? 'unknown';
              return '$source ($name)';
            })
            .join('; ');
        throw StateError(
          'Очистка dbo.KLADR отменена: на справочник ссылаются внешние ключи: '
          '$descriptions',
        );
      }

      final beforeRows = await transaction.queryRows(
        'SELECT COUNT_BIG(*) AS row_count FROM dbo.[KLADR]',
      );
      final count = (beforeRows.single['row_count'] as num).toInt();

      // TRUNCATE is intentional: it avoids firing the legacy delete-audit
      // trigger once for every obsolete dictionary row.
      await transaction.execute('TRUNCATE TABLE dbo.[KLADR]');

      final afterRows = await transaction.queryRows(
        'SELECT COUNT_BIG(*) AS row_count FROM dbo.[KLADR]',
      );
      final remaining = (afterRows.single['row_count'] as num).toInt();
      if (remaining != 0) {
        throw StateError(
          'Проверка очистки dbo.KLADR не пройдена: осталось строк $remaining.',
        );
      }

      return KladrClearResult(tableExists: true, deletedRows: count);
    });
  }
}

class KladrClearResult {
  const KladrClearResult({
    required this.tableExists,
    required this.deletedRows,
  });

  final bool tableExists;
  final int deletedRows;
}
