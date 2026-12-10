import 'dart:convert';
import 'dart:io';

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
        'ADR_OBLAST',
        'ADR_REGION',
        'ADR_GOROD',
        'ADR_STREET',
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

  /// Lists verified and failed database snapshots created by this application.
  Future<List<DatabaseBackupInfo>> listBackups({int limit = 50}) async {
    final safeLimit = limit.clamp(1, 200).toInt();
    final rows = await database.connection.queryRows('''
      SELECT TOP ($safeLimit)
        s.BACKUP_ID, s.RUN_ID, s.CREATED_AT, s.STATUS,
        COUNT(t.BACKUP_TABLE_ID) AS TABLE_COUNT,
        COALESCE(SUM(t.SOURCE_ROWS), 0) AS ROW_COUNT
      FROM dbo.FIAS_BACKUP_SET AS s
      LEFT JOIN dbo.FIAS_BACKUP_TABLE AS t
        ON t.BACKUP_ID = s.BACKUP_ID
      GROUP BY s.BACKUP_ID, s.RUN_ID, s.CREATED_AT, s.STATUS
      ORDER BY s.CREATED_AT DESC
    ''');
    return rows
        .map((row) {
          final created = row['CREATED_AT'];
          return DatabaseBackupInfo(
            backupId: row['BACKUP_ID'].toString(),
            runId: row['RUN_ID'].toString(),
            createdAt: created is DateTime
                ? created
                : DateTime.parse(created.toString()),
            status: row['STATUS'].toString(),
            tableCount: (row['TABLE_COUNT'] as num).toInt(),
            rowCount: (row['ROW_COUNT'] as num).toInt(),
          );
        })
        .toList(growable: false);
  }

  /// Writes a self-contained SQL restore script in bounded batches.
  Future<SqlFileBackupReceipt> exportSqlFile(
    String path, {
    int batchSize = 500,
  }) async {
    final conn = database.connection;
    final safeBatchSize = batchSize.clamp(50, 2000).toInt();
    final tableRows = await conn.queryRows('''
      SELECT name
      FROM sys.tables
      WHERE schema_id = SCHEMA_ID('dbo')
        AND name IN (${backupTables.map((t) => "'$t'").join(', ')})
      ORDER BY CASE name
        WHEN 'ADR_OBLAST' THEN 1
        WHEN 'ADR_REGION' THEN 2
        WHEN 'ADR_GOROD' THEN 3
        WHEN 'ADR_PLAN_ELEMENT' THEN 4
        WHEN 'ADR_STREET' THEN 5
        ELSE 10 END
    ''');
    final tables = tableRows.map((row) => row['name'].toString()).toList();
    const required = {'ADR_OBLAST', 'ADR_REGION', 'ADR_GOROD', 'ADR_STREET'};
    if (!tables.toSet().containsAll(required)) {
      throw StateError('В базе отсутствуют обязательные таблицы ADR.');
    }

    final file = File(path);
    await file.parent.create(recursive: true);
    final sink = file.openWrite();
    var totalRows = 0;
    try {
      sink
        ..writeln('-- Medialog address classifier backup')
        ..writeln('-- Created at: ${DateTime.now().toIso8601String()}')
        ..writeln('SET NOCOUNT ON;')
        ..writeln('SET XACT_ABORT ON;')
        ..writeln('BEGIN TRANSACTION;');
      final foreignKeys = await conn.queryRows('''
        SELECT ps.name AS schema_name, pt.name AS table_name, fk.name AS fk_name
        FROM sys.foreign_keys AS fk
        INNER JOIN sys.tables AS pt ON pt.object_id = fk.parent_object_id
        INNER JOIN sys.schemas AS ps ON ps.schema_id = pt.schema_id
        WHERE fk.parent_object_id IN (
          SELECT object_id FROM sys.tables
          WHERE schema_id = SCHEMA_ID('dbo')
            AND name IN (${tables.map((t) => "'$t'").join(', ')})
        )
        OR fk.referenced_object_id IN (
          SELECT object_id FROM sys.tables
          WHERE schema_id = SCHEMA_ID('dbo')
            AND name IN (${tables.map((t) => "'$t'").join(', ')})
        )
      ''');
      final affectedConstraints = <String>[];
      for (final fk in foreignKeys) {
        final schema = fk['schema_name'].toString().replaceAll(']', ']]');
        final table = fk['table_name'].toString().replaceAll(']', ']]');
        final name = fk['fk_name'].toString().replaceAll(']', ']]');
        final statement = 'ALTER TABLE [$schema].[$table]';
        sink.writeln('$statement NOCHECK CONSTRAINT [$name];');
        affectedConstraints.add(
          '$statement WITH CHECK CHECK CONSTRAINT [$name];',
        );
      }
      for (final table in tables) {
        final metadata = await conn.queryRows(
          '''
          SELECT c.name, c.is_identity, c.is_computed,
            TYPE_NAME(c.user_type_id) AS type_name,
            CASE WHEN pk.column_id IS NULL THEN 0 ELSE 1 END AS is_primary_key
          FROM sys.columns AS c
          INNER JOIN sys.tables AS t ON t.object_id = c.object_id
          LEFT JOIN (
            SELECT ic.object_id, ic.column_id
            FROM sys.indexes AS i
            INNER JOIN sys.index_columns AS ic
              ON ic.object_id = i.object_id AND ic.index_id = i.index_id
            WHERE i.is_primary_key = 1
          ) AS pk ON pk.object_id = c.object_id AND pk.column_id = c.column_id
          WHERE t.schema_id = SCHEMA_ID('dbo') AND t.name = @table
          ORDER BY c.column_id
        ''',
          parameters: {'table': table},
        );
        final columns = metadata
            .where(
              (row) =>
                  row['is_computed'] != true &&
                  !{
                    'timestamp',
                    'rowversion',
                  }.contains(row['type_name'].toString().toLowerCase()),
            )
            .map((row) => row['name'].toString())
            .toList();
        final binaryColumns = metadata
            .where(
              (row) => {
                'binary',
                'varbinary',
                'image',
              }.contains(row['type_name'].toString().toLowerCase()),
            )
            .map((row) => row['name'].toString())
            .toSet();
        if (columns.isEmpty) continue;
        final identity = metadata.any((row) => row['is_identity'] == true);
        final primaryKey = metadata
            .where((row) => (row['is_primary_key'] as num).toInt() == 1)
            .map((row) => row['name'].toString())
            .toList();
        final orderBy = primaryKey.isEmpty
            ? '(SELECT NULL)'
            : primaryKey
                  .map((name) => '[${name.replaceAll(']', ']]')}]')
                  .join(', ');
        final quotedColumns = columns
            .map((name) => '[${name.replaceAll(']', ']]')}]')
            .join(', ');
        final count =
            await conn.queryScalar<int>(
              'SELECT COUNT_BIG(*) FROM dbo.[$table]',
            ) ??
            0;
        totalRows += count;
        sink
          ..writeln('')
          ..writeln('-- dbo.$table: $count rows')
          ..writeln('DELETE FROM dbo.[$table];');
        if (identity) sink.writeln('SET IDENTITY_INSERT dbo.[$table] ON;');
        for (var offset = 0; offset < count; offset += safeBatchSize) {
          final batch = await conn.queryRows('''
            SELECT $quotedColumns
            FROM dbo.[$table]
            ORDER BY $orderBy
            OFFSET $offset ROWS FETCH NEXT $safeBatchSize ROWS ONLY
          ''');
          if (batch.isEmpty) break;
          for (final row in batch) {
            final values = columns
                .map((name) {
                  final value = row[name];
                  if (binaryColumns.contains(name) && value is String) {
                    return formatSqlBinary(base64Decode(value));
                  }
                  return formatSqlLiteral(value);
                })
                .join(', ');
            sink.writeln(
              'INSERT INTO dbo.[$table] ($quotedColumns) VALUES ($values);',
            );
          }
        }
        if (identity) sink.writeln('SET IDENTITY_INSERT dbo.[$table] OFF;');
      }
      for (final statement in affectedConstraints) {
        sink.writeln(statement);
      }
      sink
        ..writeln('COMMIT TRANSACTION;')
        ..writeln('-- End of backup');
      await sink.flush();
      await sink.close();
      return SqlFileBackupReceipt(
        path: file.absolute.path,
        tableCount: tables.length,
        rowCount: totalRows,
        byteLength: await file.length(),
      );
    } catch (_) {
      await sink.close();
      if (await file.exists()) await file.delete();
      rethrow;
    }
  }

  static String formatSqlBinary(List<int> bytes) =>
      '0x${bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';

  static String formatSqlLiteral(Object? value) {
    if (value == null) return 'NULL';
    if (value is bool) return value ? '1' : '0';
    if (value is num) return value.toString();
    if (value is DateTime) {
      return "CONVERT(datetime2, N'${value.toIso8601String()}', 126)";
    }
    if (value is List<int>) {
      return '0x${value.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';
    }
    return "N'${value.toString().replaceAll("'", "''")}'";
  }
}

class DatabaseBackupInfo {
  const DatabaseBackupInfo({
    required this.backupId,
    required this.runId,
    required this.createdAt,
    required this.status,
    required this.tableCount,
    required this.rowCount,
  });

  final String backupId;
  final String runId;
  final DateTime createdAt;
  final String status;
  final int tableCount;
  final int rowCount;
}

class SqlFileBackupReceipt {
  const SqlFileBackupReceipt({
    required this.path,
    required this.tableCount,
    required this.rowCount,
    required this.byteLength,
  });

  final String path;
  final int tableCount;
  final int rowCount;
  final int byteLength;
}
