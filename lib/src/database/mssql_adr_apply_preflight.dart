import 'mssql_database.dart';
import 'medialog_schema_inspector.dart';

/// Read-only inventory of an ADR table relevant to a future GAR apply.
class AdrApplyTableSnapshot {
  const AdrApplyTableSnapshot({
    required this.name,
    required this.exists,
    required this.rowCount,
    required this.nullAoguidRows,
    required this.duplicateAoguidGroups,
    required this.duplicateObjectIdGroups,
    required this.primaryKeyColumns,
    required this.columns,
    required this.triggers,
  });

  final String name;
  final bool exists;
  final int rowCount;
  final int nullAoguidRows;
  final int duplicateAoguidGroups;
  final int duplicateObjectIdGroups;
  final List<String> primaryKeyColumns;
  final Map<String, AdrApplyColumnSnapshot> columns;
  final List<AdrApplyTriggerSnapshot> triggers;

  bool get hasIdentityPrimaryKey =>
      primaryKeyColumns.any((name) => columns[name]?.isIdentity == true);

  bool get hasNonIdentityPrimaryKey =>
      primaryKeyColumns.isNotEmpty &&
      primaryKeyColumns.every((name) => columns[name]?.isIdentity == false);
}

class AdrApplyColumnSnapshot {
  const AdrApplyColumnSnapshot({
    required this.name,
    required this.typeName,
    required this.maxLength,
    required this.isNullable,
    required this.isIdentity,
    required this.isComputed,
    required this.hasDefault,
  });

  final String name;
  final String typeName;
  final int maxLength;
  final bool isNullable;
  final bool isIdentity;
  final bool isComputed;
  final bool hasDefault;
}

class AdrApplyTriggerSnapshot {
  const AdrApplyTriggerSnapshot({
    required this.name,
    required this.isDisabled,
    required this.isInsteadOf,
  });

  final String name;
  final bool isDisabled;
  final bool isInsteadOf;
}

class AdrApplyForeignKeySnapshot {
  const AdrApplyForeignKeySnapshot({
    required this.name,
    required this.childTable,
    required this.parentTable,
    required this.childColumn,
    required this.parentColumn,
  });

  final String name;
  final String childTable;
  final String parentTable;
  final String childColumn;
  final String parentColumn;

  bool get pointsIntoAdr =>
      AdrApplyPreflightService.addressTables.contains(parentTable);
}

/// Read-only inspection of Medialog's internal integer-key allocator.
class AdrIdAllocatorSnapshot {
  const AdrIdAllocatorSnapshot({
    required this.procedureExists,
    required this.valuesTableExists,
    required this.methodFunctionExists,
    required this.allocatorMethod,
    required this.procedureDefinitionAvailable,
    required this.usesUpdateLock,
    required this.usesRowLock,
    required this.keyValuesReadable,
    required this.keyValues,
  });

  final bool procedureExists;
  final bool valuesTableExists;
  final bool methodFunctionExists;

  /// 1 = ID_VALUES, 2 = IDENTITY, 3 = SEQUENCES, null = unknown.
  final int? allocatorMethod;
  final bool procedureDefinitionAvailable;
  final bool usesUpdateLock;
  final bool usesRowLock;
  final bool keyValuesReadable;
  final Map<String, int> keyValues;

  bool get hasObservedIdValuesLockingContract =>
      procedureExists &&
      valuesTableExists &&
      procedureDefinitionAvailable &&
      usesUpdateLock &&
      usesRowLock &&
      (!methodFunctionExists || allocatorMethod == 1);

  List<String> get knownAdrKeys => keyValues.keys.toList(growable: false);
}

/// A conservative preflight report. It deliberately does not authorize writes.
class AdrApplyPreflightReport {
  const AdrApplyPreflightReport({
    required this.databaseName,
    required this.profile,
    required this.tables,
    required this.foreignKeys,
    this.idAllocator = const AdrIdAllocatorSnapshot(
      procedureExists: false,
      valuesTableExists: false,
      methodFunctionExists: false,
      allocatorMethod: null,
      procedureDefinitionAvailable: false,
      usesUpdateLock: false,
      usesRowLock: false,
      keyValuesReadable: false,
      keyValues: <String, int>{},
    ),
  });

  final String databaseName;
  final MedialogSchemaProfile profile;
  final Map<String, AdrApplyTableSnapshot> tables;
  final List<AdrApplyForeignKeySnapshot> foreignKeys;
  final AdrIdAllocatorSnapshot idAllocator;

  List<AdrApplyForeignKeySnapshot> get externalReferences => foreignKeys
      .where(
        (foreignKey) =>
            foreignKey.pointsIntoAdr &&
            !AdrApplyPreflightService.addressTables.contains(
              foreignKey.childTable,
            ),
      )
      .toList(growable: false);

  List<String> get missingTables {
    final required = AdrApplyPreflightService.requiredTablesFor(profile);
    return required.where((name) => tables[name]?.exists != true).toList();
  }

  /// The allocator's exact KEY_NAME for each ADR table is not confirmed.
  /// New rows must remain disabled.
  List<String> get unresolvedKeyAllocators => tables.values
      .where(
        (table) =>
            table.primaryKeyColumns.isNotEmpty &&
            table.hasNonIdentityPrimaryKey,
      )
      .map((table) => table.name)
      .toList(growable: false);

  List<String> get enabledTriggers => [
    for (final table in tables.values)
      for (final trigger in table.triggers)
        if (!trigger.isDisabled) '${table.name}.${trigger.name}',
  ];

  bool get hasPrimaryKeyStructure =>
      missingTables.isEmpty &&
      tables.values.every((table) => table.primaryKeyColumns.isNotEmpty);

  /// No write path is enabled by this read-only inventory.
  bool get canUpdateMatchedRows => false;

  bool get canInsertNewRows => false;

  bool get canDeleteRows => false;

  List<String> get safetyNotes => [
    if (idAllocator.hasObservedIdValuesLockingContract)
      'В базе обнаружена штатная процедура dbo.up_get_id и её контракт '
          'блокировки ID_VALUES (UPDLOCK/ROWLOCK). Это ещё не подтверждает '
          'KEY_NAME для каждой ADR-таблицы и не разрешает вставки.',
    if (!idAllocator.hasObservedIdValuesLockingContract &&
        unresolvedKeyAllocators.isNotEmpty)
      'Не подтверждён способ выдачи внутренних PK для новых строк: '
          '${unresolvedKeyAllocators.join(', ')}.',
    if (idAllocator.valuesTableExists && !idAllocator.keyValuesReadable)
      'Не удалось прочитать текущие значения ID_VALUES для ключей ADR_*.',
    if (externalReferences.isNotEmpty)
      'Обнаружены внешние ссылки на ADR_* (${externalReferences.length}); '
          'физическое удаление адресных строк запрещено.',
    if (enabledTriggers.isNotEmpty)
      'На ADR_* включены триггеры (${enabledTriggers.length}); '
          'их нельзя отключать в обход логики Medialog.',
    if (tables.values.any((table) => table.nullAoguidRows > 0))
      'Есть строки без AOGUID. Для них нельзя применять сопоставление по GUID.',
    if (tables.values.any(
      (table) =>
          table.duplicateAoguidGroups > 0 || table.duplicateObjectIdGroups > 0,
    ))
      'В ADR_* обнаружены повторяющиеся внешние идентификаторы. '
          'Автоматическое сопоставление по одному ключу недопустимо.',
    'AOGUID/OBJECTID и правила классификации уровней ещё требуют '
        'проверки на данных конкретной базы.',
    'Этот отчёт только читает схему, метаданные и количество строк. Он не изменяет SQL.',
  ];
}

/// Collects database metadata and row counts using SELECT-only statements.
class AdrApplyPreflightService {
  AdrApplyPreflightService(this.database);

  final MssqlDatabase database;

  static const addressTables = <String>{
    'ADR_OBLAST',
    'ADR_REGION',
    'ADR_GOROD',
    'ADR_PLAN_ELEMENT',
    'ADR_STREET',
  };

  static const requiredTables = <String>[
    'ADR_OBLAST',
    'ADR_REGION',
    'ADR_GOROD',
    'ADR_STREET',
  ];

  static List<String> requiredTablesFor(MedialogSchemaProfile profile) => [
    ...requiredTables.take(3),
    if (profile == MedialogSchemaProfile.current) 'ADR_PLAN_ELEMENT',
    'ADR_STREET',
  ];

  Future<AdrApplyPreflightReport> inspect() async {
    final connection = database.connection;
    final databaseRows = await connection.queryRows(
      'SELECT DB_NAME() AS database_name',
    );
    if (databaseRows.length != 1) {
      throw StateError('Не удалось определить текущую базу SQL Server.');
    }
    final tableRows = await connection.queryRows('''
      SELECT t.name AS table_name
      FROM sys.tables AS t
      WHERE t.schema_id = SCHEMA_ID('dbo')
    ''');
    final tableNames = tableRows
        .map((row) => row['table_name']?.toString().toUpperCase())
        .whereType<String>()
        .toSet();
    final profile = tableNames.contains('ADR_PLAN_ELEMENT')
        ? MedialogSchemaProfile.current
        : MedialogSchemaProfile.legacy;
    final selectedTables = requiredTablesFor(profile);

    final columnRows = await connection.queryRows('''
      SELECT
        t.name AS table_name,
        c.name AS column_name,
        ty.name AS type_name,
        c.max_length,
        c.is_nullable,
        c.is_identity,
        c.is_computed,
        CASE WHEN dc.object_id IS NULL THEN 0 ELSE 1 END AS has_default,
        CASE WHEN pk.column_id IS NULL THEN 0 ELSE 1 END AS is_primary_key
      FROM sys.tables AS t
      INNER JOIN sys.columns AS c ON c.object_id = t.object_id
      INNER JOIN sys.types AS ty ON ty.user_type_id = c.user_type_id
      LEFT JOIN sys.default_constraints AS dc
        ON dc.parent_object_id = c.object_id
        AND dc.parent_column_id = c.column_id
      LEFT JOIN (
        SELECT ic.object_id, ic.column_id
        FROM sys.indexes AS i
        INNER JOIN sys.index_columns AS ic
          ON ic.object_id = i.object_id AND ic.index_id = i.index_id
        WHERE i.is_primary_key = 1
      ) AS pk ON pk.object_id = c.object_id AND pk.column_id = c.column_id
      WHERE t.schema_id = SCHEMA_ID('dbo')
        AND t.name IN (${selectedTables.map((name) => "'$name'").join(', ')})
      ORDER BY t.name, c.column_id
    ''');

    final columnsByTable = <String, Map<String, AdrApplyColumnSnapshot>>{};
    final primaryKeysByTable = <String, List<String>>{};
    for (final row in columnRows) {
      final table = row['table_name'].toString().toUpperCase();
      final name = row['column_name'].toString().toUpperCase();
      columnsByTable.putIfAbsent(
        table,
        () => <String, AdrApplyColumnSnapshot>{},
      )[name] = AdrApplyColumnSnapshot(
        name: name,
        typeName: row['type_name'].toString(),
        maxLength: (row['max_length'] as num).toInt(),
        isNullable: _asBool(row['is_nullable']),
        isIdentity: _asBool(row['is_identity']),
        isComputed: _asBool(row['is_computed']),
        hasDefault: _asBool(row['has_default']),
      );
      if (_asBool(row['is_primary_key'])) {
        primaryKeysByTable.putIfAbsent(table, () => <String>[]).add(name);
      }
    }

    final triggerRows = await connection.queryRows('''
      SELECT t.name AS table_name, tr.name AS trigger_name,
        tr.is_disabled, tr.is_instead_of_trigger
      FROM sys.triggers AS tr
      INNER JOIN sys.tables AS t ON t.object_id = tr.parent_id
      WHERE t.schema_id = SCHEMA_ID('dbo')
        AND t.name IN (${selectedTables.map((name) => "'$name'").join(', ')})
      ORDER BY t.name, tr.name
    ''');
    final triggersByTable = <String, List<AdrApplyTriggerSnapshot>>{};
    for (final row in triggerRows) {
      final table = row['table_name'].toString().toUpperCase();
      triggersByTable
          .putIfAbsent(table, () => <AdrApplyTriggerSnapshot>[])
          .add(
            AdrApplyTriggerSnapshot(
              name: row['trigger_name'].toString(),
              isDisabled: _asBool(row['is_disabled']),
              isInsteadOf: _asBool(row['is_instead_of_trigger']),
            ),
          );
    }

    final foreignKeyRows = await connection.queryRows('''
      SELECT
        fk.name AS foreign_key_name,
        child_table.name AS child_table,
        parent_table.name AS parent_table,
        child_column.name AS child_column,
        parent_column.name AS parent_column
      FROM sys.foreign_keys AS fk
      INNER JOIN sys.foreign_key_columns AS fkc
        ON fkc.constraint_object_id = fk.object_id
      INNER JOIN sys.tables AS child_table
        ON child_table.object_id = fkc.parent_object_id
      INNER JOIN sys.tables AS parent_table
        ON parent_table.object_id = fkc.referenced_object_id
      INNER JOIN sys.columns AS child_column
        ON child_column.object_id = fkc.parent_object_id
        AND child_column.column_id = fkc.parent_column_id
      INNER JOIN sys.columns AS parent_column
        ON parent_column.object_id = fkc.referenced_object_id
        AND parent_column.column_id = fkc.referenced_column_id
      WHERE child_table.schema_id = SCHEMA_ID('dbo')
        AND parent_table.schema_id = SCHEMA_ID('dbo')
        AND (
          child_table.name IN (${selectedTables.map((name) => "'$name'").join(', ')})
          OR parent_table.name IN (${selectedTables.map((name) => "'$name'").join(', ')})
        )
      ORDER BY parent_table.name, child_table.name, fk.name
    ''');
    final foreignKeys = foreignKeyRows
        .map(
          (row) => AdrApplyForeignKeySnapshot(
            name: row['foreign_key_name'].toString(),
            childTable: row['child_table'].toString().toUpperCase(),
            parentTable: row['parent_table'].toString().toUpperCase(),
            childColumn: row['child_column'].toString().toUpperCase(),
            parentColumn: row['parent_column'].toString().toUpperCase(),
          ),
        )
        .toList(growable: false);

    // Inspect the native Medialog ID allocator without invoking it. Calling
    // dbo.up_get_id would consume identifiers, so this preflight only reads
    // catalog metadata and existing ID_VALUES rows.
    final allocatorMetadata = await connection.queryRows('''
      SELECT
        CASE WHEN OBJECT_ID('dbo.up_get_id', 'P') IS NULL THEN 0 ELSE 1 END
          AS procedure_exists,
        CASE WHEN OBJECT_ID('dbo.ID_VALUES', 'U') IS NULL THEN 0 ELSE 1 END
          AS values_table_exists,
        CASE WHEN OBJECT_ID('dbo.ids_get_method', 'FN') IS NULL THEN 0 ELSE 1 END
          AS method_function_exists,
        OBJECT_DEFINITION(OBJECT_ID('dbo.up_get_id', 'P'))
          AS procedure_definition
    ''');
    final allocatorRow = allocatorMetadata.single;
    final procedureExists = _asBool(allocatorRow['procedure_exists']);
    final valuesTableExists = _asBool(allocatorRow['values_table_exists']);
    final methodFunctionExists = _asBool(
      allocatorRow['method_function_exists'],
    );
    final definition = allocatorRow['procedure_definition']?.toString();
    int? allocatorMethod;
    if (methodFunctionExists) {
      try {
        allocatorMethod = await connection.queryScalar<int>(
          'SELECT dbo.ids_get_method()',
        );
      } catch (_) {
        allocatorMethod = null;
      }
    }
    var keyValuesReadable = false;
    final keyValues = <String, int>{};
    if (valuesTableExists) {
      try {
        final keyRows = await connection.queryRows('''
          SELECT KEY_NAME, LAST_VALUE
          FROM dbo.ID_VALUES
          WHERE KEY_NAME IN (
            'ADR_OBLAST', 'ADR_REGION', 'ADR_GOROD',
            'ADR_PLAN_ELEMENT', 'ADR_STREET',
            'ADR_OBLAST_ID', 'ADR_REGION_ID', 'ADR_GOROD_ID',
            'ADR_PLAN_ELEMENT_ID', 'ADR_STREET_ID'
          )
        ''');
        for (final row in keyRows) {
          final key = row['KEY_NAME']?.toString().trim();
          final value = row['LAST_VALUE'];
          if (key != null && key.isNotEmpty && value is num) {
            keyValues[key.toUpperCase()] = value.toInt();
          }
        }
        keyValuesReadable = true;
      } catch (_) {
        keyValuesReadable = false;
      }
    }
    final idAllocator = AdrIdAllocatorSnapshot(
      procedureExists: procedureExists,
      valuesTableExists: valuesTableExists,
      methodFunctionExists: methodFunctionExists,
      allocatorMethod: allocatorMethod,
      procedureDefinitionAvailable: definition != null && definition.isNotEmpty,
      usesUpdateLock: definition?.toUpperCase().contains('UPDLOCK') ?? false,
      usesRowLock: definition?.toUpperCase().contains('ROWLOCK') ?? false,
      keyValuesReadable: keyValuesReadable,
      keyValues: Map.unmodifiable(keyValues),
    );

    final tables = <String, AdrApplyTableSnapshot>{};
    for (final name in selectedTables) {
      final exists = tableNames.contains(name);
      final count = exists
          ? await connection.queryScalar<int>(
                  'SELECT COUNT_BIG(*) FROM dbo.[$name]',
                ) ??
                0
          : 0;
      final columns = columnsByTable[name] ?? const {};
      final nullAoguidRows = exists && columns.containsKey('AOGUID')
          ? await connection.queryScalar<int>(
                  'SELECT COUNT_BIG(*) FROM dbo.[$name] WHERE AOGUID IS NULL',
                ) ??
                0
          : 0;
      final duplicateAoguidGroups = exists && columns.containsKey('AOGUID')
          ? await connection.queryScalar<int>('''
                SELECT COUNT(*) FROM (
                  SELECT AOGUID FROM dbo.[$name]
                  WHERE AOGUID IS NOT NULL
                  GROUP BY AOGUID HAVING COUNT_BIG(*) > 1
                ) AS duplicates
              ''') ??
                0
          : 0;
      final duplicateObjectIdGroups = exists && columns.containsKey('OBJECTID')
          ? await connection.queryScalar<int>('''
                SELECT COUNT(*) FROM (
                  SELECT OBJECTID FROM dbo.[$name]
                  WHERE OBJECTID IS NOT NULL
                  GROUP BY OBJECTID HAVING COUNT_BIG(*) > 1
                ) AS duplicates
              ''') ??
                0
          : 0;
      tables[name] = AdrApplyTableSnapshot(
        name: name,
        exists: exists,
        rowCount: count,
        nullAoguidRows: nullAoguidRows,
        duplicateAoguidGroups: duplicateAoguidGroups,
        duplicateObjectIdGroups: duplicateObjectIdGroups,
        primaryKeyColumns: primaryKeysByTable[name] ?? const [],
        columns: columnsByTable[name] ?? const {},
        triggers: triggersByTable[name] ?? const [],
      );
    }

    return AdrApplyPreflightReport(
      databaseName: databaseRows.single['database_name'].toString(),
      profile: profile,
      tables: tables,
      foreignKeys: foreignKeys,
      idAllocator: idAllocator,
    );
  }

  static bool _asBool(Object? value) =>
      value == true || value == 1 || value?.toString() == '1';
}
