import 'mssql_database.dart';

/// Safely removes the optional FIAC compatibility dataset from Medialog.
///
/// Only the seven FIAC tables used by the loader are in the allowlist. The
/// operation runs in one SQL transaction and uses TRUNCATE so that the
/// Medialog delete-audit triggers do not generate millions of audit rows.
class MssqlFiacMaintenanceService {
  MssqlFiacMaintenanceService(this.database);

  final MssqlDatabase database;

  static const fiacTables = <String>[
    'FIAC_ADDROBJ',
    'FIAC_DADDROBJ',
    'FIAC_CENTERST',
    'FIAC_CURENTST',
    'FIAC_OPERSTAT',
    'FIAC_PARAMTYPES',
    'FIAC_SOCRBASE',
  ];

  Future<FiacClearResult> clear() async {
    return database.connection.transaction((transaction) async {
      final rows = await transaction.queryRows('''
        SELECT name
        FROM sys.tables
        WHERE schema_id = SCHEMA_ID('dbo')
          AND name IN (
            'FIAC_ADDROBJ',
            'FIAC_DADDROBJ',
            'FIAC_CENTERST',
            'FIAC_CURENTST',
            'FIAC_OPERSTAT',
            'FIAC_PARAMTYPES',
            'FIAC_SOCRBASE'
          )
      ''');
      final existing = rows
          .map((row) => row['name']?.toString())
          .whereType<String>()
          .toSet();
      final tables = fiacTables.where(existing.contains).toList();

      if (tables.isEmpty) {
        return FiacClearResult(
          clearedRowCounts: const {},
          missingTables: fiacTables,
        );
      }

      final foreignKeys = await transaction.queryRows('''
        SELECT
          fk.name AS foreign_key_name,
          OBJECT_SCHEMA_NAME(fk.parent_object_id) AS parent_schema,
          OBJECT_NAME(fk.parent_object_id) AS parent_table,
          OBJECT_NAME(fk.referenced_object_id) AS referenced_table
        FROM sys.foreign_keys AS fk
        WHERE fk.referenced_object_id IN (
          SELECT t.object_id
          FROM sys.tables AS t
          WHERE t.schema_id = SCHEMA_ID('dbo')
            AND t.name IN (
              'FIAC_ADDROBJ',
              'FIAC_DADDROBJ',
              'FIAC_CENTERST',
              'FIAC_CURENTST',
              'FIAC_OPERSTAT',
              'FIAC_PARAMTYPES',
              'FIAC_SOCRBASE'
            )
        )
      ''');

      if (foreignKeys.isNotEmpty) {
        final descriptions = foreignKeys
            .map((row) {
              final source = '${row['parent_schema']}.${row['parent_table']}';
              final target = row['referenced_table']?.toString() ?? 'FIAC';
              final name = row['foreign_key_name']?.toString() ?? 'unknown';
              return '$source -> $target ($name)';
            })
            .join('; ');
        throw StateError(
          'Очистка FIAC отменена: на таблицы FIAC ссылаются внешние ключи. '
          'Сначала требуется отдельная проверка зависимостей: $descriptions',
        );
      }

      final counts = <String, int>{};
      for (final table in tables) {
        final count = await transaction.queryRows(
          'SELECT COUNT_BIG(*) AS row_count FROM dbo.[$table]',
        );
        counts[table] = (count.single['row_count'] as num).toInt();
      }

      for (final table in tables) {
        // Identifiers come only from the fixed allowlist above.
        await transaction.execute('TRUNCATE TABLE dbo.[$table]');
      }

      for (final table in tables) {
        final remaining = await transaction.queryRows(
          'SELECT COUNT_BIG(*) AS row_count FROM dbo.[$table]',
        );
        final count = (remaining.single['row_count'] as num).toInt();
        if (count != 0) {
          throw StateError(
            'Проверка очистки dbo.$table не пройдена: осталось строк $count.',
          );
        }
      }

      return FiacClearResult(
        clearedRowCounts: counts,
        missingTables: fiacTables
            .where((table) => !existing.contains(table))
            .toList(),
      );
    });
  }
}

class FiacClearResult {
  const FiacClearResult({
    required this.clearedRowCounts,
    required this.missingTables,
  });

  final Map<String, int> clearedRowCounts;
  final List<String> missingTables;

  int get totalDeleted =>
      clearedRowCounts.values.fold(0, (total, count) => total + count);

  int get clearedTableCount => clearedRowCounts.length;
}
