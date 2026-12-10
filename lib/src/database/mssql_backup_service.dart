import 'mssql_database.dart';
import '../update/update_contracts.dart';

/// First release backs up the full set of address and FIAC source tables.
/// FM_ADR is intentionally excluded: the loader must never rewrite it.
class MssqlBackupService {
  MssqlBackupService(this.database);

  final MssqlDatabase database;

  static const backupTables = <String>[
    'ADR_OBLAST',
    'ADR_REGION',
    'ADR_GOROD',
    'ADR_PLAN_ELEMENT',
    'ADR_STREET',
    'FIAC_ADDROBJ',
    'FIAC_DADDROBJ',
    'FIAC_CENTERST',
    'FIAC_CURENTST',
    'FIAC_OPERSTAT',
    'FIAC_PARAMTYPES',
    'FIAC_SOCRBASE',
  ];

  Future<BackupReceipt> create(String runId) async {
    if (!RegExp(r'^[0-9]{1,24}$').hasMatch(runId)) {
      throw ArgumentError.value(runId, 'runId', 'Expected numeric run ID.');
    }

    final backupId = 'FIAS_$runId';
    final counts = <String, int>{};
    final conn = database.connection;

    await conn.execute(
      '''
      INSERT INTO dbo.FIAS_BACKUP_SET
        (BACKUP_ID, RUN_ID, CREATED_AT, STATUS)
      VALUES
        (@backupId, @runId, GETDATE(), 'CREATING')
      ''',
      parameters: {'backupId': backupId, 'runId': runId},
    );

    try {
      final existing = await conn.queryRows('''
        SELECT name FROM sys.tables
        WHERE schema_id = SCHEMA_ID('dbo')
          AND name IN (${backupTables.map((t) => "'$t'").join(', ')})
      ''');
      final existingNames = existing
          .map((row) => row['name']?.toString().toUpperCase())
          .whereType<String>()
          .toSet();
      const requiredAddressTables = {
        'ADR_OBLAST', 'ADR_REGION', 'ADR_GOROD', 'ADR_STREET'
      };
      final missingRequired = requiredAddressTables.difference(existingNames);
      if (missingRequired.isNotEmpty) {
        throw StateError(
          'Не найдены обязательные таблицы: ${missingRequired.join(', ')}',
        );
      }
      final tablesToCopy = backupTables
          .where((table) => existingNames.contains(table))
          .toList(growable: false);
      for (final table in tablesToCopy) {
        final backupTable = 'FIAS_BAK_${runId}_$table';
        final backupExists = await conn.queryScalar<int>(
          "SELECT COUNT(*) FROM sys.tables "
          "WHERE schema_id = SCHEMA_ID('dbo') AND name = @table",
          parameters: {'table': backupTable},
        );
        if (backupExists != 0) {
          throw StateError('Backup table dbo.$backupTable already exists.');
        }

        final sourceRows = await conn.queryScalar<int>(
          'SELECT COUNT(*) FROM dbo.[$table]',
        );

        // Table names are drawn only from the fixed allowlist above; runId is
        // restricted to digits. No user-provided SQL identifier is accepted.
        await conn.execute(
          'SELECT * INTO dbo.[$backupTable] FROM dbo.[$table]',
        );

        final copiedRows = await conn.queryScalar<int>(
          'SELECT COUNT(*) FROM dbo.[$backupTable]',
        );
        if (copiedRows == null) {
          throw StateError('Could not verify backup row count for $table.');
        }
        if (sourceRows != copiedRows) {
          throw StateError(
            'Backup verification failed for $table: '
            'source=$sourceRows, backup=$copiedRows.',
          );
        }

        await conn.execute(
          '''
          INSERT INTO dbo.FIAS_BACKUP_TABLE
            (BACKUP_ID, SOURCE_TABLE, BACKUP_TABLE,
             SOURCE_ROWS, BACKUP_ROWS, VERIFIED_AT)
          VALUES
            (@backupId, @sourceTable, @backupTable,
             @sourceRows, @backupRows, GETDATE())
          ''',
          parameters: {
            'backupId': backupId,
            'sourceTable': table,
            'backupTable': backupTable,
            'sourceRows': sourceRows,
            'backupRows': copiedRows,
          },
        );
        counts[table] = copiedRows;
      }

      await conn.execute(
        "UPDATE dbo.FIAS_BACKUP_SET SET STATUS = 'VERIFIED' "
        'WHERE BACKUP_ID = @backupId',
        parameters: {'backupId': backupId},
      );

      return BackupReceipt(
        backupId: backupId,
        createdAt: DateTime.now(),
        tableRowCounts: counts,
      );
    } catch (_) {
      await conn.execute(
        "UPDATE dbo.FIAS_BACKUP_SET SET STATUS = 'FAILED' "
        'WHERE BACKUP_ID = @backupId',
        parameters: {'backupId': backupId},
      );
      rethrow;
    }
  }
}
