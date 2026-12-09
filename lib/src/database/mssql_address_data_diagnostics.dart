import 'mssql_database.dart';
import 'sql_server_bridge_client.dart' show MssqlSession;

/// Таблица прикладного адресного классификатора.
class AddressClassifierTable {
  const AddressClassifierTable({
    required this.name,
    required this.idColumn,
    required this.displayName,
  });

  final String name;
  final String idColumn;
  final String displayName;
}

/// Белый список таблиц. Имена используются для формирования SQL и не
/// принимаются от пользователя.
const addressClassifierTables = <AddressClassifierTable>[
  AddressClassifierTable(
    name: 'ADR_OBLAST',
    idColumn: 'ADR_OBLAST_ID',
    displayName: 'Область',
  ),
  AddressClassifierTable(
    name: 'ADR_REGION',
    idColumn: 'ADR_REGION_ID',
    displayName: 'Район',
  ),
  AddressClassifierTable(
    name: 'ADR_GOROD',
    idColumn: 'ADR_GOROD_ID',
    displayName: 'Город / населённый пункт',
  ),
  AddressClassifierTable(
    name: 'ADR_PLAN_ELEMENT',
    idColumn: 'ADR_PLAN_ELEMENT_ID',
    displayName: 'Элемент планировочной структуры',
  ),
  AddressClassifierTable(
    name: 'ADR_STREET',
    idColumn: 'ADR_STREET_ID',
    displayName: 'Улица',
  ),
];

class AddressTableGroup {
  const AddressTableGroup({required this.name, required this.tables});

  final String name;
  final List<String> tables;
}

const addressTableGroups = <AddressTableGroup>[
  AddressTableGroup(
    name: 'Основные таблицы',
    tables: [
      'ADR_GOROD',
      'ADR_OBLAST',
      'ADR_PLAN_ELEMENT',
      'ADR_REGION',
      'ADR_STREET',
    ],
  ),
  AddressTableGroup(
    name: 'Внутренние ФИАС',
    tables: [
      'FIAC_ADDROBJ',
      'FIAC_CENTERST',
      'FIAC_CURENTST',
      'FIAC_DADDROBJ',
      'FIAC_OPERSTAT',
      'FIAC_PARAMTYPES',
      'FIAC_SOCRBASE',
    ],
  ),
  AddressTableGroup(
    name: 'Резервные таблицы',
    tables: [
      'ADR_GOROD_BACKUP',
      'ADR_OBLAST_BACKUP',
      'ADR_PLAN_ELEMENT_BACKUP',
      'ADR_REGION_BACKUP',
      'ADR_STREET_BACKUP',
    ],
  ),
];

enum AddressDuplicateKind { aoguid, objectId }

class AddressTableStorageSummary {
  const AddressTableStorageSummary({
    required this.tableName,
    required this.groupName,
    required this.exists,
    required this.rowCount,
    required this.sizeBytes,
  });

  final String tableName;
  final String groupName;
  final bool exists;
  final int rowCount;
  final int sizeBytes;
}

class AddressDuplicateRecord {
  const AddressDuplicateRecord({
    required this.tableName,
    required this.recordId,
    required this.name,
    required this.aoguid,
    required this.objectId,
    required this.duplicateKind,
    required this.duplicateValue,
    required this.groupSize,
  });

  final String tableName;
  final int recordId;
  final String? name;
  final String? aoguid;
  final int? objectId;
  final AddressDuplicateKind duplicateKind;
  final String duplicateValue;
  final int groupSize;
}

class AddressDuplicateUsage {
  const AddressDuplicateUsage({
    required this.tableName,
    required this.rmTablesIds,
    required this.keyField,
    required this.usageCount,
  });

  final String tableName;
  final List<int> rmTablesIds;
  final String keyField;
  final int usageCount;
}

class AddressDuplicateUsageSummary {
  const AddressDuplicateUsageSummary({
    required this.recordId,
    required this.usages,
  });

  final int recordId;
  final List<AddressDuplicateUsage> usages;

  int get totalUsageCount =>
      usages.fold(0, (total, usage) => total + usage.usageCount);

  bool get canDelete => totalUsageCount == 0;
}

class AddressUnmatchedRecord {
  const AddressUnmatchedRecord({
    required this.tableName,
    required this.recordId,
    required this.name,
    required this.socr,
    required this.aoguid,
    required this.objectId,
    required this.candidateObjectId,
    required this.candidateAoguid,
    required this.candidateName,
    required this.candidateShortName,
    required this.candidateParentObjectId,
    this.contextObjectId,
    this.contextName,
    required this.matchScore,
    required this.matchReason,
  });

  final String tableName;
  final int recordId;
  final String? name;
  final String? socr;
  final String? aoguid;
  final int? objectId;

  /// Поля кандидата будут null, если по названию не найдено совпадений.
  final int? candidateObjectId;
  final String? candidateAoguid;
  final String? candidateName;
  final String? candidateShortName;
  final int? candidateParentObjectId;

  /// OBJECTID родительской записи Medialog, если он известен.
  final int? contextObjectId;

  /// Название родительской записи Medialog, если оно известно.
  final String? contextName;
  final int? matchScore;
  final String? matchReason;

  bool get hasCandidate => candidateObjectId != null || candidateAoguid != null;
}

class AddressTableDiagnosticSummary {
  const AddressTableDiagnosticSummary({
    required this.tableName,
    required this.totalRows,
    required this.rowsWithAoguid,
    required this.rowsWithObjectId,
    required this.distinctAoguid,
    required this.distinctObjectId,
  });

  final String tableName;
  final int totalRows;
  final int rowsWithAoguid;
  final int rowsWithObjectId;
  final int distinctAoguid;
  final int distinctObjectId;

  int get duplicateAoguidOccurrences => rowsWithAoguid - distinctAoguid;

  int get duplicateObjectIdOccurrences => rowsWithObjectId - distinctObjectId;
}

class AddressDatabaseDiagnosticReport {
  const AddressDatabaseDiagnosticReport({
    required this.tables,
    required this.duplicateGroupsCount,
    required this.unmatchedRowsCount,
  });

  final List<AddressTableDiagnosticSummary> tables;
  final int duplicateGroupsCount;
  final int unmatchedRowsCount;

  int get totalRows => tables.fold(0, (sum, item) => sum + item.totalRows);
}

class _DuplicateUsageMetadata {
  _DuplicateUsageMetadata({required this.tableName, required this.keyField});

  final String tableName;
  final String keyField;
  final Set<int> rmTablesIds = {};
}

/// Диагностика прикладных адресных таблиц относительно FIAC_ADDROBJ.
/// Имена таблиц и столбцов для динамических запросов проверяются по схеме dbo.
class MssqlAddressDataDiagnostics {
  MssqlAddressDataDiagnostics(this.database);

  final MssqlDatabase database;

  static int _intValue(Object? value) =>
      value is num ? value.toInt() : int.tryParse(value?.toString() ?? '') ?? 0;

  static int? _nullableInt(Object? value) {
    if (value == null) return null;
    return value is num ? value.toInt() : int.tryParse(value.toString());
  }

  static String? _nullableString(Object? value) => value?.toString();

  /// Ищет использования записей по связям, описанным в RM_LINKS.
  ///
  /// RM_TABLES_ID и KEY_FIELDS берутся из метаданных Medialog. Повторяющиеся
  /// связи из разных схем объединяются по имени таблицы и полю.
  Future<AddressDuplicateUsageSummary> loadDuplicateUsages({
    required String tableName,
    required int recordId,
  }) async {
    return _loadDuplicateUsages(
      database.connection,
      tableName: tableName,
      recordId: recordId,
    );
  }

  Future<AddressDuplicateUsageSummary> _loadDuplicateUsages(
    MssqlSession session, {
    required String tableName,
    required int recordId,
  }) async {
    final source = addressClassifierTables.where(
      (table) => table.name == tableName,
    );
    if (source.length != 1) {
      throw ArgumentError.value(tableName, 'tableName', 'Неизвестная таблица.');
    }

    final metadata = await session.queryRows(
      '''
      SELECT DISTINCT
        child.RM_TABLES_ID AS rm_tables_id,
        child.TABLE_NAME AS table_name,
        LTRIM(RTRIM(link.KEY_FIELDS)) AS key_field
      FROM dbo.RM_LINKS AS link
      INNER JOIN dbo.RM_TABLES AS child
        ON child.RM_TABLES_ID = link.RM_TABLES_ID
      INNER JOIN dbo.RM_TABLES AS master
        ON master.RM_TABLES_ID = link.MASTER_TABLE_ID
      WHERE UPPER(master.TABLE_NAME) = @table_name
        AND NULLIF(LTRIM(RTRIM(link.KEY_FIELDS)), '') IS NOT NULL
      ''',
      parameters: {'table_name': tableName},
    );

    final grouped = <String, _DuplicateUsageMetadata>{};
    for (final row in metadata) {
      final childTable = row['table_name']?.toString().trim() ?? '';
      final keyField = row['key_field']?.toString().trim() ?? '';
      final rmTablesId = _intValue(row['rm_tables_id']);
      if (!_isSafeSqlIdentifier(childTable) ||
          !_isSafeSqlIdentifier(keyField)) {
        continue;
      }

      final columnRows = await session.queryRows(
        '''
        SELECT COUNT(*) AS column_count
        FROM sys.tables AS t
        INNER JOIN sys.columns AS c ON c.object_id = t.object_id
        WHERE t.schema_id = SCHEMA_ID('dbo')
          AND t.name = @table_name
          AND c.name = @column_name
        ''',
        parameters: {
          'table_name': childTable,
          'column_name': keyField,
        },
      );
      if (columnRows.isEmpty ||
          _intValue(columnRows.first['column_count']) == 0) {
        continue;
      }

      final key = '${childTable.toUpperCase()}.${keyField.toUpperCase()}';
      final item = grouped.putIfAbsent(
        key,
        () => _DuplicateUsageMetadata(
          tableName: childTable,
          keyField: keyField,
        ),
      );
      item.rmTablesIds.add(rmTablesId);
    }

    final usages = <AddressDuplicateUsage>[];
    for (final item in grouped.values) {
      final rows = await session.queryRows(
        '''
        SELECT COUNT_BIG(*) AS usage_count
        FROM dbo.[${item.tableName}]
        WHERE [${item.keyField}] = @record_id
        ''',
        parameters: {'record_id': recordId},
      );
      final count = rows.isEmpty ? 0 : _intValue(rows.first['usage_count']);
      if (count > 0) {
        final ids = item.rmTablesIds.toList()..sort();
        usages.add(
          AddressDuplicateUsage(
            tableName: item.tableName,
            rmTablesIds: ids,
            keyField: item.keyField,
            usageCount: count,
          ),
        );
      }
    }

    usages.sort((a, b) {
      final tableOrder = a.tableName.compareTo(b.tableName);
      return tableOrder != 0 ? tableOrder : a.keyField.compareTo(b.keyField);
    });
    return AddressDuplicateUsageSummary(recordId: recordId, usages: usages);
  }

  /// Удаляет запись только если повторная проверка RM_LINKS не находит ссылок.
  /// Ограничения внешних ключей SQL Server остаются дополнительной защитой.
  Future<void> deleteUnusedDuplicateRecord({
    required String tableName,
    required int recordId,
    required AddressDuplicateKind duplicateKind,
    required String duplicateValue,
  }) async {
    final table = addressClassifierTables.where((item) => item.name == tableName);
    if (table.length != 1) {
      throw ArgumentError.value(tableName, 'tableName', 'Неизвестная таблица.');
    }
    await database.connection.transaction((transaction) async {
      final usage = await _loadDuplicateUsages(
        transaction,
        tableName: tableName,
        recordId: recordId,
      );
      if (!usage.canDelete) {
        throw StateError(
          'Удаление отменено: найдены использования (${usage.totalUsageCount}).',
        );
      }
      final duplicateColumn = duplicateKind == AddressDuplicateKind.aoguid
          ? 'AOGUID'
          : 'OBJECTID';
      final expectedValue = duplicateKind == AddressDuplicateKind.aoguid
          ? duplicateValue
          : int.tryParse(duplicateValue);
      if (expectedValue == null) {
        throw StateError('Некорректное значение OBJECTID для удаления.');
      }
      final affected = await transaction.execute(
        '''
        DELETE FROM dbo.$tableName
        WHERE ${table.single.idColumn} = @record_id
          AND $duplicateColumn = @duplicate_value
          AND (
            SELECT COUNT(*)
            FROM dbo.$tableName
            WHERE $duplicateColumn = @duplicate_value
          ) > 1
        ''',
        parameters: {
          'record_id': recordId,
          'duplicate_value': expectedValue,
        },
      );
      if (affected != 1) {
        throw StateError(
          'Запись не удалена: она уже отсутствует или изменилась.',
        );
      }
    });
  }

  static bool _isSafeSqlIdentifier(String value) =>
      RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(value);

  /// Сводка по пяти таблицам. COUNT(DISTINCT) не считает NULL, поэтому
  /// количество повторных вхождений рассчитывается только среди заполненных
  /// идентификаторов.
  Future<List<AddressTableDiagnosticSummary>> loadSummary() async {
    final selects = addressClassifierTables
        .map((table) {
          return '''
        SELECT
          '${table.name}' AS table_name,
          COUNT(*) AS total_rows,
          COUNT(AOGUID) AS rows_with_aoguid,
          COUNT(OBJECTID) AS rows_with_objectid,
          COUNT(DISTINCT AOGUID) AS distinct_aoguid,
          COUNT(DISTINCT OBJECTID) AS distinct_objectid
        FROM dbo.${table.name}
      ''';
        })
        .join('\nUNION ALL\n');

    final rows = await database.connection.queryRows(selects);
    return rows
        .map((row) {
          return AddressTableDiagnosticSummary(
            tableName: row['table_name']?.toString() ?? '',
            totalRows: _intValue(row['total_rows']),
            rowsWithAoguid: _intValue(row['rows_with_aoguid']),
            rowsWithObjectId: _intValue(row['rows_with_objectid']),
            distinctAoguid: _intValue(row['distinct_aoguid']),
            distinctObjectId: _intValue(row['distinct_objectid']),
          );
        })
        .toList(growable: false);
  }

  /// Reads row counts and allocated storage from SQL Server catalog views.
  Future<List<AddressTableStorageSummary>> loadTableInventory() async {
    final expectedTables = <String>[
      for (final group in addressTableGroups)
        for (final table in group.tables)
          "SELECT '$table' AS table_name, N'${group.name}' AS group_name",
    ].join('\nUNION ALL\n');
    final rows = await database.connection.queryRows('''
      WITH expected_tables AS (
        $expectedTables
      ),
      row_counts AS (
        SELECT object_id, SUM(CONVERT(bigint, rows)) AS row_count
        FROM sys.partitions
        WHERE index_id IN (0, 1)
        GROUP BY object_id
      ),
      table_sizes AS (
        SELECT p.object_id,
               SUM(CONVERT(bigint, au.used_pages)) * 8192 AS size_bytes
        FROM sys.partitions AS p
        INNER JOIN sys.allocation_units AS au
          ON (au.type IN (1, 3) AND au.container_id = p.hobt_id)
          OR (au.type = 2 AND au.container_id = p.partition_id)
        GROUP BY p.object_id
      )
      SELECT e.table_name, e.group_name,
             CASE WHEN t.object_id IS NULL THEN 0 ELSE 1 END AS table_exists,
             ISNULL(rc.row_count, 0) AS row_count,
             ISNULL(ts.size_bytes, 0) AS size_bytes
      FROM expected_tables AS e
      LEFT JOIN sys.tables AS t
        ON t.schema_id = SCHEMA_ID('dbo') AND t.name = e.table_name
      LEFT JOIN row_counts AS rc ON rc.object_id = t.object_id
      LEFT JOIN table_sizes AS ts ON ts.object_id = t.object_id
      ORDER BY CASE e.group_name
                 WHEN N'Основные таблицы' THEN 1
                 WHEN N'Внутренние ФИАС' THEN 2
                 ELSE 3
               END, e.table_name
    ''');
    return rows
        .map(
          (row) => AddressTableStorageSummary(
            tableName: row['table_name']?.toString() ?? '',
            groupName: row['group_name']?.toString() ?? '',
            exists: _intValue(row['table_exists']) == 1,
            rowCount: _intValue(row['row_count']),
            sizeBytes: _intValue(row['size_bytes']),
          ),
        )
        .toList(growable: false);
  }

  /// Возвращает строки, входящие в группы повторяющихся AOGUID или OBJECTID.
  ///
  /// offset/limit ограничивают объём результата. Повтор одного значения
  /// выводится отдельной строкой для каждой записи группы.
  Future<List<AddressDuplicateRecord>> loadDuplicates({
    int offset = 0,
    int limit = 500,
  }) async {
    _validatePage(offset, limit);
    final branches = <String>[];

    for (final table in addressClassifierTables) {
      branches
        ..add('''
          SELECT
            '${table.name}' AS table_name,
            CAST(t.${table.idColumn} AS bigint) AS record_id,
            CAST(t.NAME AS nvarchar(255)) AS record_name,
            CAST(t.AOGUID AS varchar(36)) AS aoguid,
            CAST(t.OBJECTID AS int) AS objectid,
            CAST('AOGUID' AS varchar(20)) AS duplicate_kind,
            CAST(t.AOGUID AS varchar(100)) AS duplicate_value,
            d.group_size
          FROM dbo.${table.name} AS t
          INNER JOIN (
            SELECT AOGUID AS duplicate_value, COUNT(*) AS group_size
            FROM dbo.${table.name}
            WHERE AOGUID IS NOT NULL AND LTRIM(RTRIM(AOGUID)) <> ''
            GROUP BY AOGUID
            HAVING COUNT(*) > 1
          ) AS d ON d.duplicate_value = t.AOGUID
        ''')
        ..add('''
          SELECT
            '${table.name}' AS table_name,
            CAST(t.${table.idColumn} AS bigint) AS record_id,
            CAST(t.NAME AS nvarchar(255)) AS record_name,
            CAST(t.AOGUID AS varchar(36)) AS aoguid,
            CAST(t.OBJECTID AS int) AS objectid,
            CAST('OBJECTID' AS varchar(20)) AS duplicate_kind,
            CAST(t.OBJECTID AS varchar(100)) AS duplicate_value,
            d.group_size
          FROM dbo.${table.name} AS t
          INNER JOIN (
            SELECT OBJECTID AS duplicate_value, COUNT(*) AS group_size
            FROM dbo.${table.name}
            WHERE OBJECTID IS NOT NULL
            GROUP BY OBJECTID
            HAVING COUNT(*) > 1
          ) AS d ON d.duplicate_value = t.OBJECTID
        ''');
    }

    final sql =
        '''
      WITH duplicate_rows AS (
        ${branches.join('\nUNION ALL\n')}
      ),
      numbered AS (
        SELECT *,
          ROW_NUMBER() OVER (
            ORDER BY table_name, duplicate_kind, duplicate_value, record_id
          ) AS row_number
        FROM duplicate_rows
      )
      SELECT table_name, record_id, record_name, aoguid, objectid,
             duplicate_kind, duplicate_value, group_size
      FROM numbered
      WHERE row_number > $offset AND row_number <= ${offset + limit}
      ORDER BY row_number
    ''';

    final rows = await database.connection.queryRows(sql);
    return rows
        .map((row) {
          return AddressDuplicateRecord(
            tableName: row['table_name']?.toString() ?? '',
            recordId: _intValue(row['record_id']),
            name: _nullableString(row['record_name']),
            aoguid: _nullableString(row['aoguid']),
            objectId: _nullableInt(row['objectid']),
            duplicateKind: row['duplicate_kind'] == 'AOGUID'
                ? AddressDuplicateKind.aoguid
                : AddressDuplicateKind.objectId,
            duplicateValue: row['duplicate_value']?.toString() ?? '',
            groupSize: _intValue(row['group_size']),
          );
        })
        .toList(growable: false);
  }

  /// Ищет записи без точного совпадения по AOGUID и OBJECTID.
  ///
  /// Кандидаты подбираются по нормализованному названию и, если оно заполнено,
  /// сокращённому типу объекта. Совпадение только по названию не считается
  /// подтверждённой связью. На одну исходную запись возвращается до пяти
  /// кандидатов; если кандидатов нет, исходная запись всё равно присутствует.
  Future<List<AddressUnmatchedRecord>> loadUnmatched({
    int offset = 0,
    int limit = 200,
  }) async {
    _validatePage(offset, limit);
    // Поднимаем ближайший доступный контекст Medialog для ранжирования.
    final branches = <String>[
      '''
        SELECT 'ADR_OBLAST' AS table_name,
          CAST(a.ADR_OBLAST_ID AS bigint) AS record_id,
          CAST(a.NAME AS nvarchar(255)) AS record_name,
          CAST(a.SOCR AS nvarchar(50)) AS socr,
          CAST(a.AOGUID AS varchar(36)) AS aoguid,
          CAST(a.OBJECTID AS int) AS objectid,
          CAST(NULL AS int) AS context_objectid,
          CAST(NULL AS nvarchar(255)) AS context_name
        FROM dbo.ADR_OBLAST AS a
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_REGION',
          CAST(a.ADR_REGION_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(parent.OBJECTID AS int),
          CAST(parent.NAME AS nvarchar(255))
        FROM dbo.ADR_REGION AS a
        LEFT JOIN dbo.ADR_OBLAST AS parent
          ON parent.ADR_OBLAST_ID = a.ADR_OBLAST_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_GOROD',
          CAST(a.ADR_GOROD_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(COALESCE(region.OBJECTID, oblast.OBJECTID) AS int),
          CAST(COALESCE(region.NAME, oblast.NAME) AS nvarchar(255))
        FROM dbo.ADR_GOROD AS a
        LEFT JOIN dbo.ADR_REGION AS region
          ON region.ADR_REGION_ID = a.ADR_REGION_ID
        LEFT JOIN dbo.ADR_OBLAST AS oblast
          ON oblast.ADR_OBLAST_ID = a.ADR_OBLAST_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_PLAN_ELEMENT',
          CAST(a.ADR_PLAN_ELEMENT_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(city.OBJECTID AS int),
          CAST(city.NAME AS nvarchar(255))
        FROM dbo.ADR_PLAN_ELEMENT AS a
        LEFT JOIN dbo.ADR_GOROD AS city
          ON city.ADR_GOROD_ID = a.ADR_GOROD_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_STREET',
          CAST(a.ADR_STREET_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(city.OBJECTID AS int),
          CAST(city.NAME AS nvarchar(255))
        FROM dbo.ADR_STREET AS a
        LEFT JOIN dbo.ADR_GOROD AS city
          ON city.ADR_GOROD_ID = a.ADR_GOROD_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
    ];

    final boundedBranches = branches
        .map(
          (branch) =>
              '''
        SELECT *
        FROM (
          SELECT TOP (${offset + limit}) *
          FROM (
            $branch
          ) AS branch_source (
            table_name, record_id, record_name, socr, aoguid, objectid,
            context_objectid, context_name
          )
          ORDER BY record_id
        ) AS branch_page
      ''',
        )
        .join('\nUNION ALL\n');

    final sql =
        '''
      WITH unmatched AS (
        $boundedBranches
      ),
      numbered AS (
        SELECT *,
          ROW_NUMBER() OVER (ORDER BY table_name, record_id) AS row_number
        FROM unmatched
      ),
      page AS (
        SELECT *
        FROM numbered
        WHERE row_number > $offset AND row_number <= ${offset + limit}
      )
      , candidate_matches AS (
        SELECT
          p.row_number AS page_row_number,
          f.OBJECTID,
          f.AOGUID,
          f.FORMALNAME,
          f.SHORTNAME,
          f.PARENTOBJID,
          CASE
            WHEN UPPER(LTRIM(RTRIM(ISNULL(f.SHORTNAME, '')))) =
                 UPPER(LTRIM(RTRIM(ISNULL(p.socr, ''))))
                 AND NULLIF(LTRIM(RTRIM(p.socr)), '') IS NOT NULL
              THEN 100
            ELSE 80
          END + CASE
            WHEN p.context_objectid IS NOT NULL
             AND f.PARENTOBJID = p.context_objectid THEN 20
            ELSE 0
          END AS match_score,
          CASE
            WHEN UPPER(LTRIM(RTRIM(ISNULL(f.SHORTNAME, '')))) =
                 UPPER(LTRIM(RTRIM(ISNULL(p.socr, ''))))
                 AND NULLIF(LTRIM(RTRIM(p.socr)), '') IS NOT NULL
              THEN N'Совпало название и сокращённый тип'
            ELSE N'Совпало только название'
          END + CASE
            WHEN p.context_objectid IS NOT NULL
             AND f.PARENTOBJID = p.context_objectid
              THEN N'; совпал родительский объект'
            ELSE N''
          END AS match_reason,
          ROW_NUMBER() OVER (
            PARTITION BY p.row_number
            ORDER BY
              CASE
                WHEN UPPER(LTRIM(RTRIM(ISNULL(f.SHORTNAME, '')))) =
                     UPPER(LTRIM(RTRIM(ISNULL(p.socr, ''))))
                     AND NULLIF(LTRIM(RTRIM(p.socr)), '') IS NOT NULL
                  THEN 0
                ELSE 1
              END,
              CASE WHEN p.context_objectid IS NOT NULL
                        AND f.PARENTOBJID = p.context_objectid
                   THEN 0 ELSE 1 END,
              f.OBJECTID
          ) AS candidate_rank
        FROM page AS p
        INNER HASH JOIN dbo.FIAC_ADDROBJ AS f
          ON NULLIF(LTRIM(RTRIM(p.record_name)), '') IS NOT NULL
         AND UPPER(LTRIM(RTRIM(f.FORMALNAME))) =
             UPPER(LTRIM(RTRIM(p.record_name)))
      ),
      candidates AS (
        SELECT *
        FROM candidate_matches
        WHERE candidate_rank <= 5
      )
      SELECT
        p.table_name, p.record_id, p.record_name, p.socr, p.aoguid, p.objectid,
        p.context_objectid, p.context_name,
        c.OBJECTID AS candidate_objectid,
        c.AOGUID AS candidate_aoguid,
        c.FORMALNAME AS candidate_name,
        c.SHORTNAME AS candidate_short_name,
        c.PARENTOBJID AS candidate_parent_objectid,
        c.match_score,
        c.match_reason
      FROM page AS p
      LEFT JOIN candidates AS c ON c.page_row_number = p.row_number
      ORDER BY p.row_number, c.match_score DESC, c.OBJECTID
    ''';

    final rows = await database.connection.queryRows(sql);
    return rows
        .map((row) {
          return AddressUnmatchedRecord(
            tableName: row['table_name']?.toString() ?? '',
            recordId: _intValue(row['record_id']),
            name: _nullableString(row['record_name']),
            socr: _nullableString(row['socr']),
            aoguid: _nullableString(row['aoguid']),
            objectId: _nullableInt(row['objectid']),
            candidateObjectId: _nullableInt(row['candidate_objectid']),
            candidateAoguid: _nullableString(row['candidate_aoguid']),
            candidateName: _nullableString(row['candidate_name']),
            candidateShortName: _nullableString(row['candidate_short_name']),
            candidateParentObjectId: _nullableInt(
              row['candidate_parent_objectid'],
            ),
            contextObjectId: _nullableInt(row['context_objectid']),
            contextName: _nullableString(row['context_name']),
            matchScore: _nullableInt(row['match_score']),
            matchReason: _nullableString(row['match_reason']),
          );
        })
        .toList(growable: false);
  }

  static void _validatePage(int offset, int limit) {
    if (offset < 0) throw ArgumentError.value(offset, 'offset');
    if (limit < 1 || limit > 2000) {
      throw ArgumentError.value(limit, 'limit', 'Допустимо от 1 до 2000.');
    }
  }
}
).hasMatch(value);

  /// Сводка по пяти таблицам. COUNT(DISTINCT) не считает NULL, поэтому
  /// количество повторных вхождений рассчитывается только среди заполненных
  /// идентификаторов.
  Future<List<AddressTableDiagnosticSummary>> loadSummary() async {
    final selects = addressClassifierTables
        .map((table) {
          return '''
        SELECT
          '${table.name}' AS table_name,
          COUNT(*) AS total_rows,
          COUNT(AOGUID) AS rows_with_aoguid,
          COUNT(OBJECTID) AS rows_with_objectid,
          COUNT(DISTINCT AOGUID) AS distinct_aoguid,
          COUNT(DISTINCT OBJECTID) AS distinct_objectid
        FROM dbo.${table.name}
      ''';
        })
        .join('\nUNION ALL\n');

    final rows = await database.connection.queryRows(selects);
    return rows
        .map((row) {
          return AddressTableDiagnosticSummary(
            tableName: row['table_name']?.toString() ?? '',
            totalRows: _intValue(row['total_rows']),
            rowsWithAoguid: _intValue(row['rows_with_aoguid']),
            rowsWithObjectId: _intValue(row['rows_with_objectid']),
            distinctAoguid: _intValue(row['distinct_aoguid']),
            distinctObjectId: _intValue(row['distinct_objectid']),
          );
        })
        .toList(growable: false);
  }

  /// Reads row counts and allocated storage from SQL Server catalog views.
  Future<List<AddressTableStorageSummary>> loadTableInventory() async {
    final expectedTables = <String>[
      for (final group in addressTableGroups)
        for (final table in group.tables)
          "SELECT '$table' AS table_name, N'${group.name}' AS group_name",
    ].join('\nUNION ALL\n');
    final rows = await database.connection.queryRows('''
      WITH expected_tables AS (
        $expectedTables
      ),
      row_counts AS (
        SELECT object_id, SUM(CONVERT(bigint, rows)) AS row_count
        FROM sys.partitions
        WHERE index_id IN (0, 1)
        GROUP BY object_id
      ),
      table_sizes AS (
        SELECT p.object_id,
               SUM(CONVERT(bigint, au.used_pages)) * 8192 AS size_bytes
        FROM sys.partitions AS p
        INNER JOIN sys.allocation_units AS au
          ON (au.type IN (1, 3) AND au.container_id = p.hobt_id)
          OR (au.type = 2 AND au.container_id = p.partition_id)
        GROUP BY p.object_id
      )
      SELECT e.table_name, e.group_name,
             CASE WHEN t.object_id IS NULL THEN 0 ELSE 1 END AS table_exists,
             ISNULL(rc.row_count, 0) AS row_count,
             ISNULL(ts.size_bytes, 0) AS size_bytes
      FROM expected_tables AS e
      LEFT JOIN sys.tables AS t
        ON t.schema_id = SCHEMA_ID('dbo') AND t.name = e.table_name
      LEFT JOIN row_counts AS rc ON rc.object_id = t.object_id
      LEFT JOIN table_sizes AS ts ON ts.object_id = t.object_id
      ORDER BY CASE e.group_name
                 WHEN N'Основные таблицы' THEN 1
                 WHEN N'Внутренние ФИАС' THEN 2
                 ELSE 3
               END, e.table_name
    ''');
    return rows
        .map(
          (row) => AddressTableStorageSummary(
            tableName: row['table_name']?.toString() ?? '',
            groupName: row['group_name']?.toString() ?? '',
            exists: _intValue(row['table_exists']) == 1,
            rowCount: _intValue(row['row_count']),
            sizeBytes: _intValue(row['size_bytes']),
          ),
        )
        .toList(growable: false);
  }

  /// Возвращает строки, входящие в группы повторяющихся AOGUID или OBJECTID.
  ///
  /// offset/limit ограничивают объём результата. Повтор одного значения
  /// выводится отдельной строкой для каждой записи группы.
  Future<List<AddressDuplicateRecord>> loadDuplicates({
    int offset = 0,
    int limit = 500,
  }) async {
    _validatePage(offset, limit);
    final branches = <String>[];

    for (final table in addressClassifierTables) {
      branches
        ..add('''
          SELECT
            '${table.name}' AS table_name,
            CAST(t.${table.idColumn} AS bigint) AS record_id,
            CAST(t.NAME AS nvarchar(255)) AS record_name,
            CAST(t.AOGUID AS varchar(36)) AS aoguid,
            CAST(t.OBJECTID AS int) AS objectid,
            CAST('AOGUID' AS varchar(20)) AS duplicate_kind,
            CAST(t.AOGUID AS varchar(100)) AS duplicate_value,
            d.group_size
          FROM dbo.${table.name} AS t
          INNER JOIN (
            SELECT AOGUID AS duplicate_value, COUNT(*) AS group_size
            FROM dbo.${table.name}
            WHERE AOGUID IS NOT NULL AND LTRIM(RTRIM(AOGUID)) <> ''
            GROUP BY AOGUID
            HAVING COUNT(*) > 1
          ) AS d ON d.duplicate_value = t.AOGUID
        ''')
        ..add('''
          SELECT
            '${table.name}' AS table_name,
            CAST(t.${table.idColumn} AS bigint) AS record_id,
            CAST(t.NAME AS nvarchar(255)) AS record_name,
            CAST(t.AOGUID AS varchar(36)) AS aoguid,
            CAST(t.OBJECTID AS int) AS objectid,
            CAST('OBJECTID' AS varchar(20)) AS duplicate_kind,
            CAST(t.OBJECTID AS varchar(100)) AS duplicate_value,
            d.group_size
          FROM dbo.${table.name} AS t
          INNER JOIN (
            SELECT OBJECTID AS duplicate_value, COUNT(*) AS group_size
            FROM dbo.${table.name}
            WHERE OBJECTID IS NOT NULL
            GROUP BY OBJECTID
            HAVING COUNT(*) > 1
          ) AS d ON d.duplicate_value = t.OBJECTID
        ''');
    }

    final sql =
        '''
      WITH duplicate_rows AS (
        ${branches.join('\nUNION ALL\n')}
      ),
      numbered AS (
        SELECT *,
          ROW_NUMBER() OVER (
            ORDER BY table_name, duplicate_kind, duplicate_value, record_id
          ) AS row_number
        FROM duplicate_rows
      )
      SELECT table_name, record_id, record_name, aoguid, objectid,
             duplicate_kind, duplicate_value, group_size
      FROM numbered
      WHERE row_number > $offset AND row_number <= ${offset + limit}
      ORDER BY row_number
    ''';

    final rows = await database.connection.queryRows(sql);
    return rows
        .map((row) {
          return AddressDuplicateRecord(
            tableName: row['table_name']?.toString() ?? '',
            recordId: _intValue(row['record_id']),
            name: _nullableString(row['record_name']),
            aoguid: _nullableString(row['aoguid']),
            objectId: _nullableInt(row['objectid']),
            duplicateKind: row['duplicate_kind'] == 'AOGUID'
                ? AddressDuplicateKind.aoguid
                : AddressDuplicateKind.objectId,
            duplicateValue: row['duplicate_value']?.toString() ?? '',
            groupSize: _intValue(row['group_size']),
          );
        })
        .toList(growable: false);
  }

  /// Ищет записи без точного совпадения по AOGUID и OBJECTID.
  ///
  /// Кандидаты подбираются по нормализованному названию и, если оно заполнено,
  /// сокращённому типу объекта. Совпадение только по названию не считается
  /// подтверждённой связью. На одну исходную запись возвращается до пяти
  /// кандидатов; если кандидатов нет, исходная запись всё равно присутствует.
  Future<List<AddressUnmatchedRecord>> loadUnmatched({
    int offset = 0,
    int limit = 200,
  }) async {
    _validatePage(offset, limit);
    // Поднимаем ближайший доступный контекст Medialog для ранжирования.
    final branches = <String>[
      '''
        SELECT 'ADR_OBLAST' AS table_name,
          CAST(a.ADR_OBLAST_ID AS bigint) AS record_id,
          CAST(a.NAME AS nvarchar(255)) AS record_name,
          CAST(a.SOCR AS nvarchar(50)) AS socr,
          CAST(a.AOGUID AS varchar(36)) AS aoguid,
          CAST(a.OBJECTID AS int) AS objectid,
          CAST(NULL AS int) AS context_objectid,
          CAST(NULL AS nvarchar(255)) AS context_name
        FROM dbo.ADR_OBLAST AS a
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_REGION',
          CAST(a.ADR_REGION_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(parent.OBJECTID AS int),
          CAST(parent.NAME AS nvarchar(255))
        FROM dbo.ADR_REGION AS a
        LEFT JOIN dbo.ADR_OBLAST AS parent
          ON parent.ADR_OBLAST_ID = a.ADR_OBLAST_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_GOROD',
          CAST(a.ADR_GOROD_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(COALESCE(region.OBJECTID, oblast.OBJECTID) AS int),
          CAST(COALESCE(region.NAME, oblast.NAME) AS nvarchar(255))
        FROM dbo.ADR_GOROD AS a
        LEFT JOIN dbo.ADR_REGION AS region
          ON region.ADR_REGION_ID = a.ADR_REGION_ID
        LEFT JOIN dbo.ADR_OBLAST AS oblast
          ON oblast.ADR_OBLAST_ID = a.ADR_OBLAST_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_PLAN_ELEMENT',
          CAST(a.ADR_PLAN_ELEMENT_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(city.OBJECTID AS int),
          CAST(city.NAME AS nvarchar(255))
        FROM dbo.ADR_PLAN_ELEMENT AS a
        LEFT JOIN dbo.ADR_GOROD AS city
          ON city.ADR_GOROD_ID = a.ADR_GOROD_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_STREET',
          CAST(a.ADR_STREET_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(city.OBJECTID AS int),
          CAST(city.NAME AS nvarchar(255))
        FROM dbo.ADR_STREET AS a
        LEFT JOIN dbo.ADR_GOROD AS city
          ON city.ADR_GOROD_ID = a.ADR_GOROD_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
    ];

    final boundedBranches = branches
        .map(
          (branch) =>
              '''
        SELECT *
        FROM (
          SELECT TOP (${offset + limit}) *
          FROM (
            $branch
          ) AS branch_source (
            table_name, record_id, record_name, socr, aoguid, objectid,
            context_objectid, context_name
          )
          ORDER BY record_id
        ) AS branch_page
      ''',
        )
        .join('\nUNION ALL\n');

    final sql =
        '''
      WITH unmatched AS (
        $boundedBranches
      ),
      numbered AS (
        SELECT *,
          ROW_NUMBER() OVER (ORDER BY table_name, record_id) AS row_number
        FROM unmatched
      ),
      page AS (
        SELECT *
        FROM numbered
        WHERE row_number > $offset AND row_number <= ${offset + limit}
      )
      , candidate_matches AS (
        SELECT
          p.row_number AS page_row_number,
          f.OBJECTID,
          f.AOGUID,
          f.FORMALNAME,
          f.SHORTNAME,
          f.PARENTOBJID,
          CASE
            WHEN UPPER(LTRIM(RTRIM(ISNULL(f.SHORTNAME, '')))) =
                 UPPER(LTRIM(RTRIM(ISNULL(p.socr, ''))))
                 AND NULLIF(LTRIM(RTRIM(p.socr)), '') IS NOT NULL
              THEN 100
            ELSE 80
          END + CASE
            WHEN p.context_objectid IS NOT NULL
             AND f.PARENTOBJID = p.context_objectid THEN 20
            ELSE 0
          END AS match_score,
          CASE
            WHEN UPPER(LTRIM(RTRIM(ISNULL(f.SHORTNAME, '')))) =
                 UPPER(LTRIM(RTRIM(ISNULL(p.socr, ''))))
                 AND NULLIF(LTRIM(RTRIM(p.socr)), '') IS NOT NULL
              THEN N'Совпало название и сокращённый тип'
            ELSE N'Совпало только название'
          END + CASE
            WHEN p.context_objectid IS NOT NULL
             AND f.PARENTOBJID = p.context_objectid
              THEN N'; совпал родительский объект'
            ELSE N''
          END AS match_reason,
          ROW_NUMBER() OVER (
            PARTITION BY p.row_number
            ORDER BY
              CASE
                WHEN UPPER(LTRIM(RTRIM(ISNULL(f.SHORTNAME, '')))) =
                     UPPER(LTRIM(RTRIM(ISNULL(p.socr, ''))))
                     AND NULLIF(LTRIM(RTRIM(p.socr)), '') IS NOT NULL
                  THEN 0
                ELSE 1
              END,
              CASE WHEN p.context_objectid IS NOT NULL
                        AND f.PARENTOBJID = p.context_objectid
                   THEN 0 ELSE 1 END,
              f.OBJECTID
          ) AS candidate_rank
        FROM page AS p
        INNER HASH JOIN dbo.FIAC_ADDROBJ AS f
          ON NULLIF(LTRIM(RTRIM(p.record_name)), '') IS NOT NULL
         AND UPPER(LTRIM(RTRIM(f.FORMALNAME))) =
             UPPER(LTRIM(RTRIM(p.record_name)))
      ),
      candidates AS (
        SELECT *
        FROM candidate_matches
        WHERE candidate_rank <= 5
      )
      SELECT
        p.table_name, p.record_id, p.record_name, p.socr, p.aoguid, p.objectid,
        p.context_objectid, p.context_name,
        c.OBJECTID AS candidate_objectid,
        c.AOGUID AS candidate_aoguid,
        c.FORMALNAME AS candidate_name,
        c.SHORTNAME AS candidate_short_name,
        c.PARENTOBJID AS candidate_parent_objectid,
        c.match_score,
        c.match_reason
      FROM page AS p
      LEFT JOIN candidates AS c ON c.page_row_number = p.row_number
      ORDER BY p.row_number, c.match_score DESC, c.OBJECTID
    ''';

    final rows = await database.connection.queryRows(sql);
    return rows
        .map((row) {
          return AddressUnmatchedRecord(
            tableName: row['table_name']?.toString() ?? '',
            recordId: _intValue(row['record_id']),
            name: _nullableString(row['record_name']),
            socr: _nullableString(row['socr']),
            aoguid: _nullableString(row['aoguid']),
            objectId: _nullableInt(row['objectid']),
            candidateObjectId: _nullableInt(row['candidate_objectid']),
            candidateAoguid: _nullableString(row['candidate_aoguid']),
            candidateName: _nullableString(row['candidate_name']),
            candidateShortName: _nullableString(row['candidate_short_name']),
            candidateParentObjectId: _nullableInt(
              row['candidate_parent_objectid'],
            ),
            contextObjectId: _nullableInt(row['context_objectid']),
            contextName: _nullableString(row['context_name']),
            matchScore: _nullableInt(row['match_score']),
            matchReason: _nullableString(row['match_reason']),
          );
        })
        .toList(growable: false);
  }

  static void _validatePage(int offset, int limit) {
    if (offset < 0) throw ArgumentError.value(offset, 'offset');
    if (limit < 1 || limit > 2000) {
      throw ArgumentError.value(limit, 'limit', 'Допустимо от 1 до 2000.');
    }
  }
}
).hasMatch(value);

  /// количество повторных вхождений рассчитывается только среди заполненных
  /// идентификаторов.
  Future<List<AddressTableDiagnosticSummary>> loadSummary() async {
    final selects = addressClassifierTables
        .map((table) {
          return '''
        SELECT
          '${table.name}' AS table_name,
          COUNT(*) AS total_rows,
          COUNT(AOGUID) AS rows_with_aoguid,
          COUNT(OBJECTID) AS rows_with_objectid,
          COUNT(DISTINCT AOGUID) AS distinct_aoguid,
          COUNT(DISTINCT OBJECTID) AS distinct_objectid
        FROM dbo.${table.name}
      ''';
        })
        .join('\nUNION ALL\n');

    final rows = await database.connection.queryRows(selects);
    return rows
        .map((row) {
          return AddressTableDiagnosticSummary(
            tableName: row['table_name']?.toString() ?? '',
            totalRows: _intValue(row['total_rows']),
            rowsWithAoguid: _intValue(row['rows_with_aoguid']),
            rowsWithObjectId: _intValue(row['rows_with_objectid']),
            distinctAoguid: _intValue(row['distinct_aoguid']),
            distinctObjectId: _intValue(row['distinct_objectid']),
          );
        })
        .toList(growable: false);
  }

  /// Reads row counts and allocated storage from SQL Server catalog views.
  Future<List<AddressTableStorageSummary>> loadTableInventory() async {
    final expectedTables = <String>[
      for (final group in addressTableGroups)
        for (final table in group.tables)
          "SELECT '$table' AS table_name, N'${group.name}' AS group_name",
    ].join('\nUNION ALL\n');
    final rows = await database.connection.queryRows('''
      WITH expected_tables AS (
        $expectedTables
      ),
      row_counts AS (
        SELECT object_id, SUM(CONVERT(bigint, rows)) AS row_count
        FROM sys.partitions
        WHERE index_id IN (0, 1)
        GROUP BY object_id
      ),
      table_sizes AS (
        SELECT p.object_id,
               SUM(CONVERT(bigint, au.used_pages)) * 8192 AS size_bytes
        FROM sys.partitions AS p
        INNER JOIN sys.allocation_units AS au
          ON (au.type IN (1, 3) AND au.container_id = p.hobt_id)
          OR (au.type = 2 AND au.container_id = p.partition_id)
        GROUP BY p.object_id
      )
      SELECT e.table_name, e.group_name,
             CASE WHEN t.object_id IS NULL THEN 0 ELSE 1 END AS table_exists,
             ISNULL(rc.row_count, 0) AS row_count,
             ISNULL(ts.size_bytes, 0) AS size_bytes
      FROM expected_tables AS e
      LEFT JOIN sys.tables AS t
        ON t.schema_id = SCHEMA_ID('dbo') AND t.name = e.table_name
      LEFT JOIN row_counts AS rc ON rc.object_id = t.object_id
      LEFT JOIN table_sizes AS ts ON ts.object_id = t.object_id
      ORDER BY CASE e.group_name
                 WHEN N'Основные таблицы' THEN 1
                 WHEN N'Внутренние ФИАС' THEN 2
                 ELSE 3
               END, e.table_name
    ''');
    return rows
        .map(
          (row) => AddressTableStorageSummary(
            tableName: row['table_name']?.toString() ?? '',
            groupName: row['group_name']?.toString() ?? '',
            exists: _intValue(row['table_exists']) == 1,
            rowCount: _intValue(row['row_count']),
            sizeBytes: _intValue(row['size_bytes']),
          ),
        )
        .toList(growable: false);
  }

  /// Возвращает строки, входящие в группы повторяющихся AOGUID или OBJECTID.
  ///
  /// offset/limit ограничивают объём результата. Повтор одного значения
  /// выводится отдельной строкой для каждой записи группы.
  Future<List<AddressDuplicateRecord>> loadDuplicates({
    int offset = 0,
    int limit = 500,
  }) async {
    _validatePage(offset, limit);
    final branches = <String>[];

    for (final table in addressClassifierTables) {
      branches
        ..add('''
          SELECT
            '${table.name}' AS table_name,
            CAST(t.${table.idColumn} AS bigint) AS record_id,
            CAST(t.NAME AS nvarchar(255)) AS record_name,
            CAST(t.AOGUID AS varchar(36)) AS aoguid,
            CAST(t.OBJECTID AS int) AS objectid,
            CAST('AOGUID' AS varchar(20)) AS duplicate_kind,
            CAST(t.AOGUID AS varchar(100)) AS duplicate_value,
            d.group_size
          FROM dbo.${table.name} AS t
          INNER JOIN (
            SELECT AOGUID AS duplicate_value, COUNT(*) AS group_size
            FROM dbo.${table.name}
            WHERE AOGUID IS NOT NULL AND LTRIM(RTRIM(AOGUID)) <> ''
            GROUP BY AOGUID
            HAVING COUNT(*) > 1
          ) AS d ON d.duplicate_value = t.AOGUID
        ''')
        ..add('''
          SELECT
            '${table.name}' AS table_name,
            CAST(t.${table.idColumn} AS bigint) AS record_id,
            CAST(t.NAME AS nvarchar(255)) AS record_name,
            CAST(t.AOGUID AS varchar(36)) AS aoguid,
            CAST(t.OBJECTID AS int) AS objectid,
            CAST('OBJECTID' AS varchar(20)) AS duplicate_kind,
            CAST(t.OBJECTID AS varchar(100)) AS duplicate_value,
            d.group_size
          FROM dbo.${table.name} AS t
          INNER JOIN (
            SELECT OBJECTID AS duplicate_value, COUNT(*) AS group_size
            FROM dbo.${table.name}
            WHERE OBJECTID IS NOT NULL
            GROUP BY OBJECTID
            HAVING COUNT(*) > 1
          ) AS d ON d.duplicate_value = t.OBJECTID
        ''');
    }

    final sql =
        '''
      WITH duplicate_rows AS (
        ${branches.join('\nUNION ALL\n')}
      ),
      numbered AS (
        SELECT *,
          ROW_NUMBER() OVER (
            ORDER BY table_name, duplicate_kind, duplicate_value, record_id
          ) AS row_number
        FROM duplicate_rows
      )
      SELECT table_name, record_id, record_name, aoguid, objectid,
             duplicate_kind, duplicate_value, group_size
      FROM numbered
      WHERE row_number > $offset AND row_number <= ${offset + limit}
      ORDER BY row_number
    ''';

    final rows = await database.connection.queryRows(sql);
    return rows
        .map((row) {
          return AddressDuplicateRecord(
            tableName: row['table_name']?.toString() ?? '',
            recordId: _intValue(row['record_id']),
            name: _nullableString(row['record_name']),
            aoguid: _nullableString(row['aoguid']),
            objectId: _nullableInt(row['objectid']),
            duplicateKind: row['duplicate_kind'] == 'AOGUID'
                ? AddressDuplicateKind.aoguid
                : AddressDuplicateKind.objectId,
            duplicateValue: row['duplicate_value']?.toString() ?? '',
            groupSize: _intValue(row['group_size']),
          );
        })
        .toList(growable: false);
  }

  /// Ищет записи без точного совпадения по AOGUID и OBJECTID.
  ///
  /// Кандидаты подбираются по нормализованному названию и, если оно заполнено,
  /// сокращённому типу объекта. Совпадение только по названию не считается
  /// подтверждённой связью. На одну исходную запись возвращается до пяти
  /// кандидатов; если кандидатов нет, исходная запись всё равно присутствует.
  Future<List<AddressUnmatchedRecord>> loadUnmatched({
    int offset = 0,
    int limit = 200,
  }) async {
    _validatePage(offset, limit);
    // Поднимаем ближайший доступный контекст Medialog для ранжирования.
    final branches = <String>[
      '''
        SELECT 'ADR_OBLAST' AS table_name,
          CAST(a.ADR_OBLAST_ID AS bigint) AS record_id,
          CAST(a.NAME AS nvarchar(255)) AS record_name,
          CAST(a.SOCR AS nvarchar(50)) AS socr,
          CAST(a.AOGUID AS varchar(36)) AS aoguid,
          CAST(a.OBJECTID AS int) AS objectid,
          CAST(NULL AS int) AS context_objectid,
          CAST(NULL AS nvarchar(255)) AS context_name
        FROM dbo.ADR_OBLAST AS a
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_REGION',
          CAST(a.ADR_REGION_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(parent.OBJECTID AS int),
          CAST(parent.NAME AS nvarchar(255))
        FROM dbo.ADR_REGION AS a
        LEFT JOIN dbo.ADR_OBLAST AS parent
          ON parent.ADR_OBLAST_ID = a.ADR_OBLAST_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_GOROD',
          CAST(a.ADR_GOROD_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(COALESCE(region.OBJECTID, oblast.OBJECTID) AS int),
          CAST(COALESCE(region.NAME, oblast.NAME) AS nvarchar(255))
        FROM dbo.ADR_GOROD AS a
        LEFT JOIN dbo.ADR_REGION AS region
          ON region.ADR_REGION_ID = a.ADR_REGION_ID
        LEFT JOIN dbo.ADR_OBLAST AS oblast
          ON oblast.ADR_OBLAST_ID = a.ADR_OBLAST_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_PLAN_ELEMENT',
          CAST(a.ADR_PLAN_ELEMENT_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(city.OBJECTID AS int),
          CAST(city.NAME AS nvarchar(255))
        FROM dbo.ADR_PLAN_ELEMENT AS a
        LEFT JOIN dbo.ADR_GOROD AS city
          ON city.ADR_GOROD_ID = a.ADR_GOROD_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_STREET',
          CAST(a.ADR_STREET_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(city.OBJECTID AS int),
          CAST(city.NAME AS nvarchar(255))
        FROM dbo.ADR_STREET AS a
        LEFT JOIN dbo.ADR_GOROD AS city
          ON city.ADR_GOROD_ID = a.ADR_GOROD_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
    ];

    final boundedBranches = branches
        .map(
          (branch) =>
              '''
        SELECT *
        FROM (
          SELECT TOP (${offset + limit}) *
          FROM (
            $branch
          ) AS branch_source (
            table_name, record_id, record_name, socr, aoguid, objectid,
            context_objectid, context_name
          )
          ORDER BY record_id
        ) AS branch_page
      ''',
        )
        .join('\nUNION ALL\n');

    final sql =
        '''
      WITH unmatched AS (
        $boundedBranches
      ),
      numbered AS (
        SELECT *,
          ROW_NUMBER() OVER (ORDER BY table_name, record_id) AS row_number
        FROM unmatched
      ),
      page AS (
        SELECT *
        FROM numbered
        WHERE row_number > $offset AND row_number <= ${offset + limit}
      )
      , candidate_matches AS (
        SELECT
          p.row_number AS page_row_number,
          f.OBJECTID,
          f.AOGUID,
          f.FORMALNAME,
          f.SHORTNAME,
          f.PARENTOBJID,
          CASE
            WHEN UPPER(LTRIM(RTRIM(ISNULL(f.SHORTNAME, '')))) =
                 UPPER(LTRIM(RTRIM(ISNULL(p.socr, ''))))
                 AND NULLIF(LTRIM(RTRIM(p.socr)), '') IS NOT NULL
              THEN 100
            ELSE 80
          END + CASE
            WHEN p.context_objectid IS NOT NULL
             AND f.PARENTOBJID = p.context_objectid THEN 20
            ELSE 0
          END AS match_score,
          CASE
            WHEN UPPER(LTRIM(RTRIM(ISNULL(f.SHORTNAME, '')))) =
                 UPPER(LTRIM(RTRIM(ISNULL(p.socr, ''))))
                 AND NULLIF(LTRIM(RTRIM(p.socr)), '') IS NOT NULL
              THEN N'Совпало название и сокращённый тип'
            ELSE N'Совпало только название'
          END + CASE
            WHEN p.context_objectid IS NOT NULL
             AND f.PARENTOBJID = p.context_objectid
              THEN N'; совпал родительский объект'
            ELSE N''
          END AS match_reason,
          ROW_NUMBER() OVER (
            PARTITION BY p.row_number
            ORDER BY
              CASE
                WHEN UPPER(LTRIM(RTRIM(ISNULL(f.SHORTNAME, '')))) =
                     UPPER(LTRIM(RTRIM(ISNULL(p.socr, ''))))
                     AND NULLIF(LTRIM(RTRIM(p.socr)), '') IS NOT NULL
                  THEN 0
                ELSE 1
              END,
              CASE WHEN p.context_objectid IS NOT NULL
                        AND f.PARENTOBJID = p.context_objectid
                   THEN 0 ELSE 1 END,
              f.OBJECTID
          ) AS candidate_rank
        FROM page AS p
        INNER HASH JOIN dbo.FIAC_ADDROBJ AS f
          ON NULLIF(LTRIM(RTRIM(p.record_name)), '') IS NOT NULL
         AND UPPER(LTRIM(RTRIM(f.FORMALNAME))) =
             UPPER(LTRIM(RTRIM(p.record_name)))
      ),
      candidates AS (
        SELECT *
        FROM candidate_matches
        WHERE candidate_rank <= 5
      )
      SELECT
        p.table_name, p.record_id, p.record_name, p.socr, p.aoguid, p.objectid,
        p.context_objectid, p.context_name,
        c.OBJECTID AS candidate_objectid,
        c.AOGUID AS candidate_aoguid,
        c.FORMALNAME AS candidate_name,
        c.SHORTNAME AS candidate_short_name,
        c.PARENTOBJID AS candidate_parent_objectid,
        c.match_score,
        c.match_reason
      FROM page AS p
      LEFT JOIN candidates AS c ON c.page_row_number = p.row_number
      ORDER BY p.row_number, c.match_score DESC, c.OBJECTID
    ''';

    final rows = await database.connection.queryRows(sql);
    return rows
        .map((row) {
          return AddressUnmatchedRecord(
            tableName: row['table_name']?.toString() ?? '',
            recordId: _intValue(row['record_id']),
            name: _nullableString(row['record_name']),
            socr: _nullableString(row['socr']),
            aoguid: _nullableString(row['aoguid']),
            objectId: _nullableInt(row['objectid']),
            candidateObjectId: _nullableInt(row['candidate_objectid']),
            candidateAoguid: _nullableString(row['candidate_aoguid']),
            candidateName: _nullableString(row['candidate_name']),
            candidateShortName: _nullableString(row['candidate_short_name']),
            candidateParentObjectId: _nullableInt(
              row['candidate_parent_objectid'],
            ),
            contextObjectId: _nullableInt(row['context_objectid']),
            contextName: _nullableString(row['context_name']),
            matchScore: _nullableInt(row['match_score']),
            matchReason: _nullableString(row['match_reason']),
          );
        })
        .toList(growable: false);
  }

  static void _validatePage(int offset, int limit) {
    if (offset < 0) throw ArgumentError.value(offset, 'offset');
    if (limit < 1 || limit > 2000) {
      throw ArgumentError.value(limit, 'limit', 'Допустимо от 1 до 2000.');
    }
  }
}
).hasMatch(value);

  /// Сводка по пяти таблицам. COUNT(DISTINCT) не считает NULL, поэтому
  /// количество повторных вхождений рассчитывается только среди заполненных
  /// идентификаторов.
  Future<List<AddressTableDiagnosticSummary>> loadSummary() async {
    final selects = addressClassifierTables
        .map((table) {
          return '''
        SELECT
          '${table.name}' AS table_name,
          COUNT(*) AS total_rows,
          COUNT(AOGUID) AS rows_with_aoguid,
          COUNT(OBJECTID) AS rows_with_objectid,
          COUNT(DISTINCT AOGUID) AS distinct_aoguid,
          COUNT(DISTINCT OBJECTID) AS distinct_objectid
        FROM dbo.${table.name}
      ''';
        })
        .join('\nUNION ALL\n');

    final rows = await database.connection.queryRows(selects);
    return rows
        .map((row) {
          return AddressTableDiagnosticSummary(
            tableName: row['table_name']?.toString() ?? '',
            totalRows: _intValue(row['total_rows']),
            rowsWithAoguid: _intValue(row['rows_with_aoguid']),
            rowsWithObjectId: _intValue(row['rows_with_objectid']),
            distinctAoguid: _intValue(row['distinct_aoguid']),
            distinctObjectId: _intValue(row['distinct_objectid']),
          );
        })
        .toList(growable: false);
  }

  /// Reads row counts and allocated storage from SQL Server catalog views.
  Future<List<AddressTableStorageSummary>> loadTableInventory() async {
    final expectedTables = <String>[
      for (final group in addressTableGroups)
        for (final table in group.tables)
          "SELECT '$table' AS table_name, N'${group.name}' AS group_name",
    ].join('\nUNION ALL\n');
    final rows = await database.connection.queryRows('''
      WITH expected_tables AS (
        $expectedTables
      ),
      row_counts AS (
        SELECT object_id, SUM(CONVERT(bigint, rows)) AS row_count
        FROM sys.partitions
        WHERE index_id IN (0, 1)
        GROUP BY object_id
      ),
      table_sizes AS (
        SELECT p.object_id,
               SUM(CONVERT(bigint, au.used_pages)) * 8192 AS size_bytes
        FROM sys.partitions AS p
        INNER JOIN sys.allocation_units AS au
          ON (au.type IN (1, 3) AND au.container_id = p.hobt_id)
          OR (au.type = 2 AND au.container_id = p.partition_id)
        GROUP BY p.object_id
      )
      SELECT e.table_name, e.group_name,
             CASE WHEN t.object_id IS NULL THEN 0 ELSE 1 END AS table_exists,
             ISNULL(rc.row_count, 0) AS row_count,
             ISNULL(ts.size_bytes, 0) AS size_bytes
      FROM expected_tables AS e
      LEFT JOIN sys.tables AS t
        ON t.schema_id = SCHEMA_ID('dbo') AND t.name = e.table_name
      LEFT JOIN row_counts AS rc ON rc.object_id = t.object_id
      LEFT JOIN table_sizes AS ts ON ts.object_id = t.object_id
      ORDER BY CASE e.group_name
                 WHEN N'Основные таблицы' THEN 1
                 WHEN N'Внутренние ФИАС' THEN 2
                 ELSE 3
               END, e.table_name
    ''');
    return rows
        .map(
          (row) => AddressTableStorageSummary(
            tableName: row['table_name']?.toString() ?? '',
            groupName: row['group_name']?.toString() ?? '',
            exists: _intValue(row['table_exists']) == 1,
            rowCount: _intValue(row['row_count']),
            sizeBytes: _intValue(row['size_bytes']),
          ),
        )
        .toList(growable: false);
  }

  /// Возвращает строки, входящие в группы повторяющихся AOGUID или OBJECTID.
  ///
  /// offset/limit ограничивают объём результата. Повтор одного значения
  /// выводится отдельной строкой для каждой записи группы.
  Future<List<AddressDuplicateRecord>> loadDuplicates({
    int offset = 0,
    int limit = 500,
  }) async {
    _validatePage(offset, limit);
    final branches = <String>[];

    for (final table in addressClassifierTables) {
      branches
        ..add('''
          SELECT
            '${table.name}' AS table_name,
            CAST(t.${table.idColumn} AS bigint) AS record_id,
            CAST(t.NAME AS nvarchar(255)) AS record_name,
            CAST(t.AOGUID AS varchar(36)) AS aoguid,
            CAST(t.OBJECTID AS int) AS objectid,
            CAST('AOGUID' AS varchar(20)) AS duplicate_kind,
            CAST(t.AOGUID AS varchar(100)) AS duplicate_value,
            d.group_size
          FROM dbo.${table.name} AS t
          INNER JOIN (
            SELECT AOGUID AS duplicate_value, COUNT(*) AS group_size
            FROM dbo.${table.name}
            WHERE AOGUID IS NOT NULL AND LTRIM(RTRIM(AOGUID)) <> ''
            GROUP BY AOGUID
            HAVING COUNT(*) > 1
          ) AS d ON d.duplicate_value = t.AOGUID
        ''')
        ..add('''
          SELECT
            '${table.name}' AS table_name,
            CAST(t.${table.idColumn} AS bigint) AS record_id,
            CAST(t.NAME AS nvarchar(255)) AS record_name,
            CAST(t.AOGUID AS varchar(36)) AS aoguid,
            CAST(t.OBJECTID AS int) AS objectid,
            CAST('OBJECTID' AS varchar(20)) AS duplicate_kind,
            CAST(t.OBJECTID AS varchar(100)) AS duplicate_value,
            d.group_size
          FROM dbo.${table.name} AS t
          INNER JOIN (
            SELECT OBJECTID AS duplicate_value, COUNT(*) AS group_size
            FROM dbo.${table.name}
            WHERE OBJECTID IS NOT NULL
            GROUP BY OBJECTID
            HAVING COUNT(*) > 1
          ) AS d ON d.duplicate_value = t.OBJECTID
        ''');
    }

    final sql =
        '''
      WITH duplicate_rows AS (
        ${branches.join('\nUNION ALL\n')}
      ),
      numbered AS (
        SELECT *,
          ROW_NUMBER() OVER (
            ORDER BY table_name, duplicate_kind, duplicate_value, record_id
          ) AS row_number
        FROM duplicate_rows
      )
      SELECT table_name, record_id, record_name, aoguid, objectid,
             duplicate_kind, duplicate_value, group_size
      FROM numbered
      WHERE row_number > $offset AND row_number <= ${offset + limit}
      ORDER BY row_number
    ''';

    final rows = await database.connection.queryRows(sql);
    return rows
        .map((row) {
          return AddressDuplicateRecord(
            tableName: row['table_name']?.toString() ?? '',
            recordId: _intValue(row['record_id']),
            name: _nullableString(row['record_name']),
            aoguid: _nullableString(row['aoguid']),
            objectId: _nullableInt(row['objectid']),
            duplicateKind: row['duplicate_kind'] == 'AOGUID'
                ? AddressDuplicateKind.aoguid
                : AddressDuplicateKind.objectId,
            duplicateValue: row['duplicate_value']?.toString() ?? '',
            groupSize: _intValue(row['group_size']),
          );
        })
        .toList(growable: false);
  }

  /// Ищет записи без точного совпадения по AOGUID и OBJECTID.
  ///
  /// Кандидаты подбираются по нормализованному названию и, если оно заполнено,
  /// сокращённому типу объекта. Совпадение только по названию не считается
  /// подтверждённой связью. На одну исходную запись возвращается до пяти
  /// кандидатов; если кандидатов нет, исходная запись всё равно присутствует.
  Future<List<AddressUnmatchedRecord>> loadUnmatched({
    int offset = 0,
    int limit = 200,
  }) async {
    _validatePage(offset, limit);
    // Поднимаем ближайший доступный контекст Medialog для ранжирования.
    final branches = <String>[
      '''
        SELECT 'ADR_OBLAST' AS table_name,
          CAST(a.ADR_OBLAST_ID AS bigint) AS record_id,
          CAST(a.NAME AS nvarchar(255)) AS record_name,
          CAST(a.SOCR AS nvarchar(50)) AS socr,
          CAST(a.AOGUID AS varchar(36)) AS aoguid,
          CAST(a.OBJECTID AS int) AS objectid,
          CAST(NULL AS int) AS context_objectid,
          CAST(NULL AS nvarchar(255)) AS context_name
        FROM dbo.ADR_OBLAST AS a
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_REGION',
          CAST(a.ADR_REGION_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(parent.OBJECTID AS int),
          CAST(parent.NAME AS nvarchar(255))
        FROM dbo.ADR_REGION AS a
        LEFT JOIN dbo.ADR_OBLAST AS parent
          ON parent.ADR_OBLAST_ID = a.ADR_OBLAST_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_GOROD',
          CAST(a.ADR_GOROD_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(COALESCE(region.OBJECTID, oblast.OBJECTID) AS int),
          CAST(COALESCE(region.NAME, oblast.NAME) AS nvarchar(255))
        FROM dbo.ADR_GOROD AS a
        LEFT JOIN dbo.ADR_REGION AS region
          ON region.ADR_REGION_ID = a.ADR_REGION_ID
        LEFT JOIN dbo.ADR_OBLAST AS oblast
          ON oblast.ADR_OBLAST_ID = a.ADR_OBLAST_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_PLAN_ELEMENT',
          CAST(a.ADR_PLAN_ELEMENT_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(city.OBJECTID AS int),
          CAST(city.NAME AS nvarchar(255))
        FROM dbo.ADR_PLAN_ELEMENT AS a
        LEFT JOIN dbo.ADR_GOROD AS city
          ON city.ADR_GOROD_ID = a.ADR_GOROD_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
      '''
        SELECT 'ADR_STREET',
          CAST(a.ADR_STREET_ID AS bigint),
          CAST(a.NAME AS nvarchar(255)),
          CAST(a.SOCR AS nvarchar(50)),
          CAST(a.AOGUID AS varchar(36)),
          CAST(a.OBJECTID AS int),
          CAST(city.OBJECTID AS int),
          CAST(city.NAME AS nvarchar(255))
        FROM dbo.ADR_STREET AS a
        LEFT JOIN dbo.ADR_GOROD AS city
          ON city.ADR_GOROD_ID = a.ADR_GOROD_ID
        WHERE NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.AOGUID IS NOT NULL AND f.AOGUID = a.AOGUID
        )
        AND NOT EXISTS (
          SELECT 1 FROM dbo.FIAC_ADDROBJ AS f
          WHERE a.OBJECTID IS NOT NULL AND f.OBJECTID = a.OBJECTID
        )
      ''',
    ];

    final boundedBranches = branches
        .map(
          (branch) =>
              '''
        SELECT *
        FROM (
          SELECT TOP (${offset + limit}) *
          FROM (
            $branch
          ) AS branch_source (
            table_name, record_id, record_name, socr, aoguid, objectid,
            context_objectid, context_name
          )
          ORDER BY record_id
        ) AS branch_page
      ''',
        )
        .join('\nUNION ALL\n');

    final sql =
        '''
      WITH unmatched AS (
        $boundedBranches
      ),
      numbered AS (
        SELECT *,
          ROW_NUMBER() OVER (ORDER BY table_name, record_id) AS row_number
        FROM unmatched
      ),
      page AS (
        SELECT *
        FROM numbered
        WHERE row_number > $offset AND row_number <= ${offset + limit}
      )
      , candidate_matches AS (
        SELECT
          p.row_number AS page_row_number,
          f.OBJECTID,
          f.AOGUID,
          f.FORMALNAME,
          f.SHORTNAME,
          f.PARENTOBJID,
          CASE
            WHEN UPPER(LTRIM(RTRIM(ISNULL(f.SHORTNAME, '')))) =
                 UPPER(LTRIM(RTRIM(ISNULL(p.socr, ''))))
                 AND NULLIF(LTRIM(RTRIM(p.socr)), '') IS NOT NULL
              THEN 100
            ELSE 80
          END + CASE
            WHEN p.context_objectid IS NOT NULL
             AND f.PARENTOBJID = p.context_objectid THEN 20
            ELSE 0
          END AS match_score,
          CASE
            WHEN UPPER(LTRIM(RTRIM(ISNULL(f.SHORTNAME, '')))) =
                 UPPER(LTRIM(RTRIM(ISNULL(p.socr, ''))))
                 AND NULLIF(LTRIM(RTRIM(p.socr)), '') IS NOT NULL
              THEN N'Совпало название и сокращённый тип'
            ELSE N'Совпало только название'
          END + CASE
            WHEN p.context_objectid IS NOT NULL
             AND f.PARENTOBJID = p.context_objectid
              THEN N'; совпал родительский объект'
            ELSE N''
          END AS match_reason,
          ROW_NUMBER() OVER (
            PARTITION BY p.row_number
            ORDER BY
              CASE
                WHEN UPPER(LTRIM(RTRIM(ISNULL(f.SHORTNAME, '')))) =
                     UPPER(LTRIM(RTRIM(ISNULL(p.socr, ''))))
                     AND NULLIF(LTRIM(RTRIM(p.socr)), '') IS NOT NULL
                  THEN 0
                ELSE 1
              END,
              CASE WHEN p.context_objectid IS NOT NULL
                        AND f.PARENTOBJID = p.context_objectid
                   THEN 0 ELSE 1 END,
              f.OBJECTID
          ) AS candidate_rank
        FROM page AS p
        INNER HASH JOIN dbo.FIAC_ADDROBJ AS f
          ON NULLIF(LTRIM(RTRIM(p.record_name)), '') IS NOT NULL
         AND UPPER(LTRIM(RTRIM(f.FORMALNAME))) =
             UPPER(LTRIM(RTRIM(p.record_name)))
      ),
      candidates AS (
        SELECT *
        FROM candidate_matches
        WHERE candidate_rank <= 5
      )
      SELECT
        p.table_name, p.record_id, p.record_name, p.socr, p.aoguid, p.objectid,
        p.context_objectid, p.context_name,
        c.OBJECTID AS candidate_objectid,
        c.AOGUID AS candidate_aoguid,
        c.FORMALNAME AS candidate_name,
        c.SHORTNAME AS candidate_short_name,
        c.PARENTOBJID AS candidate_parent_objectid,
        c.match_score,
        c.match_reason
      FROM page AS p
      LEFT JOIN candidates AS c ON c.page_row_number = p.row_number
      ORDER BY p.row_number, c.match_score DESC, c.OBJECTID
    ''';

    final rows = await database.connection.queryRows(sql);
    return rows
        .map((row) {
          return AddressUnmatchedRecord(
            tableName: row['table_name']?.toString() ?? '',
            recordId: _intValue(row['record_id']),
            name: _nullableString(row['record_name']),
            socr: _nullableString(row['socr']),
            aoguid: _nullableString(row['aoguid']),
            objectId: _nullableInt(row['objectid']),
            candidateObjectId: _nullableInt(row['candidate_objectid']),
            candidateAoguid: _nullableString(row['candidate_aoguid']),
            candidateName: _nullableString(row['candidate_name']),
            candidateShortName: _nullableString(row['candidate_short_name']),
            candidateParentObjectId: _nullableInt(
              row['candidate_parent_objectid'],
            ),
            contextObjectId: _nullableInt(row['context_objectid']),
            contextName: _nullableString(row['context_name']),
            matchScore: _nullableInt(row['match_score']),
            matchReason: _nullableString(row['match_reason']),
          );
        })
        .toList(growable: false);
  }

  static void _validatePage(int offset, int limit) {
    if (offset < 0) throw ArgumentError.value(offset, 'offset');
    if (limit < 1 || limit > 2000) {
      throw ArgumentError.value(limit, 'limit', 'Допустимо от 1 до 2000.');
    }
  }
}
