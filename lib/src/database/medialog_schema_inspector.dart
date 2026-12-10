import 'mssql_database.dart';

enum MedialogSchemaProfile { legacy, current }

class SchemaCheckResult {
  const SchemaCheckResult({
    required this.databaseName,
    required this.serverVersion,
    required this.compatibilityLevel,
    required this.profile,
    required this.presentTables,
    required this.missingTables,
    required this.missingColumns,
  });

  final String databaseName;
  final String serverVersion;
  final int compatibilityLevel;
  final MedialogSchemaProfile profile;
  final List<String> presentTables;
  final List<String> missingTables;

  /// Таблицы и столбцы, необходимые для проверяемого контура загрузчика.
  /// Это минимальный контракт схемы, а не полный снимок всех столбцов.
  final Map<String, List<String>> missingColumns;

  bool get isCompatible =>
      missingTables.isEmpty &&
      missingColumns.isEmpty &&
      compatibilityLevel <= 100;
}

class MedialogSchemaInspector {
  MedialogSchemaInspector(this.database);

  final MssqlDatabase database;

  static const requiredTables = <String>[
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
    'FM_ADR',
    'OMI_COUNTRY',
  ];

  /// Таблицы FIAC проверяются только при включённом FIAC-контуре.
  static const fiacTables = <String>{
    'FIAC_ADDROBJ',
    'FIAC_DADDROBJ',
    'FIAC_CENTERST',
    'FIAC_CURENTST',
    'FIAC_OPERSTAT',
    'FIAC_PARAMTYPES',
    'FIAC_SOCRBASE',
  };

  static List<String> tablesFor({
    required bool includeFiac,
    MedialogSchemaProfile profile = MedialogSchemaProfile.current,
  }) => requiredTables
      .where((table) => includeFiac || !fiacTables.contains(table))
      .where(
        (table) =>
            profile != MedialogSchemaProfile.legacy ||
            (table != 'ADR_PLAN_ELEMENT' && table != 'FIAC_PARAMTYPES'),
      )
      .toList(growable: false);

  /// Минимальные поля, на наличие которых опираются анализ схемы и
  /// последующий импорт. Неизвестные и пользовательские поля не проверяются.
  static const requiredColumns = <String, Set<String>>{
    'ADR_OBLAST': {
      'ADR_OBLAST_ID',
      'NAME',
      'SOCR',
      'CODE',
      'AOGUID',
      'OBJECTID',
      'ARCHIVE',
      'KRN_GUID',
    },
    'ADR_REGION': {
      'ADR_REGION_ID',
      'NAME',
      'SOCR',
      'CODE',
      'ADR_OBLAST_ID',
      'AOGUID',
      'OBJECTID',
      'ARCHIVE',
      'KRN_GUID',
    },
    'ADR_GOROD': {
      'ADR_GOROD_ID',
      'PARENT_GOROD_ID',
      'NAME',
      'SOCR',
      'ADR_OBLAST_ID',
      'ADR_REGION_ID',
      'AOGUID',
      'OBJECTID',
      'ARCHIVE',
      'KRN_GUID',
    },
    'ADR_PLAN_ELEMENT': {
      'ADR_PLAN_ELEMENT_ID',
      'NAME',
      'SOCR',
      'ADR_GOROD_ID',
      'AOGUID',
      'OBJECTID',
      'ARCHIVE',
      'KRN_GUID',
    },
    'ADR_STREET': {
      'ADR_STREET_ID',
      'NAME',
      'SOCR',
      'ADR_GOROD_ID',
      'ADR_PLAN_ELEMENT_ID',
      'AOGUID',
      'OBJECTID',
      'ARCHIVE',
      'KRN_GUID',
    },
    'FIAC_ADDROBJ': {
      'FIAC_ADDROBJ_ID',
      'AOGUID',
      'AOID',
      'AOLEVEL',
      'ACTSTATUS',
      'CURRSTATUS',
      'OPERSTATUS',
      'PARENTGUID',
      'OBJECTID',
      'PARENTOBJID',
    },
    'FIAC_DADDROBJ': {'FIAC_DADDROBJ_ID', 'AOID', 'AOGUID'},
    'FIAC_CENTERST': {'FIAC_CENTERST_ID', 'CENTERSTID'},
    'FIAC_CURENTST': {'FIAC_CURENTST_ID', 'CURENTSTID'},
    'FIAC_OPERSTAT': {'FIAC_OPERSTAT_ID', 'OPERSTATID'},
    'FIAC_PARAMTYPES': {'FIAC_PARAMTYPES_ID', 'PARAM_ID'},
    'FIAC_SOCRBASE': {'FIAC_SOCRBASE_ID', 'LEVEL_', 'SCNAME', 'SOCRNAME'},
    // FM_ADR проверяется только на наличие таблицы. Загрузчик не меняет её.
    'OMI_COUNTRY': {'OMS_COUNTRY_ID', 'CODE', 'NAME'},
  };

  /// Минимальный контракт старой схемы Medialog без ADR_PLAN_ELEMENT.
  /// OBJECTID в ADR_OBLAST/REGION/GOROD отсутствует в таких базах.
  static const legacyRequiredColumns = <String, Set<String>>{
    'ADR_OBLAST': {
      'ADR_OBLAST_ID',
      'NAME',
      'SOCR',
      'CODE',
      'AOGUID',
      'ARCHIVE',
      'KRN_GUID',
    },
    'ADR_REGION': {
      'ADR_REGION_ID',
      'NAME',
      'SOCR',
      'CODE',
      'ADR_OBLAST_ID',
      'AOGUID',
      'ARCHIVE',
      'KRN_GUID',
    },
    'ADR_GOROD': {
      'ADR_GOROD_ID',
      'PARENT_GOROD_ID',
      'NAME',
      'SOCR',
      'ADR_OBLAST_ID',
      'ADR_REGION_ID',
      'AOGUID',
      'ARCHIVE',
      'KRN_GUID',
    },
    'ADR_STREET': {
      'ADR_STREET_ID',
      'NAME',
      'SOCR',
      'ADR_GOROD_ID',
      'AOGUID',
      'ARCHIVE',
      'KRN_GUID',
    },
    // Older Medialog FIAC copies predate OBJECTID/PARENTOBJID on ADDROBJ
    // and may not contain the optional parameter-types dictionary.
    'FIAC_ADDROBJ': {
      'FIAC_ADDROBJ_ID',
      'AOGUID',
      'AOID',
      'AOLEVEL',
      'ACTSTATUS',
      'CURRSTATUS',
      'OPERSTATUS',
      'PARENTGUID',
    },
  };

  /// Возвращает недостающие столбцы без обращения к SQL Server.
  ///
  /// Имена сравниваются без учёта регистра, как в обычной конфигурации
  /// SQL Server. Метод также используется модульными тестами.
  static Map<String, List<String>> findMissingColumns(
    Map<String, Set<String>> actualColumns, {
    bool includeFiac = true,
    MedialogSchemaProfile? profile,
  }) {
    final actualByTable = <String, Set<String>>{
      for (final entry in actualColumns.entries)
        entry.key.toUpperCase(): {
          for (final column in entry.value) column.toUpperCase(),
        },
    };

    final selectedProfile =
        profile ??
        (actualByTable.containsKey('ADR_PLAN_ELEMENT')
            ? MedialogSchemaProfile.current
            : MedialogSchemaProfile.legacy);
    final columns = selectedProfile == MedialogSchemaProfile.legacy
        ? <String, Set<String>>{...requiredColumns, ...legacyRequiredColumns}
        : requiredColumns;
    final missing = <String, List<String>>{};
    for (final entry in columns.entries) {
      if (!includeFiac && fiacTables.contains(entry.key)) continue;
      if (selectedProfile == MedialogSchemaProfile.legacy &&
          (entry.key == 'ADR_PLAN_ELEMENT' ||
              entry.key == 'FIAC_PARAMTYPES')) {
        continue;
      }
      final actual = actualByTable[entry.key] ?? const <String>{};
      final absent =
          entry.value.where((column) => !actual.contains(column)).toList()
            ..sort();
      if (absent.isNotEmpty) {
        missing[entry.key] = absent;
      }
    }
    return missing;
  }

  Future<SchemaCheckResult> inspect({bool includeFiac = true}) async {
    final rows = await database.connection.queryRows('''
      SELECT
        DB_NAME() AS database_name,
        CAST(SERVERPROPERTY('ProductVersion') AS varchar(50)) AS server_version,
        d.compatibility_level
      FROM sys.databases AS d
      WHERE d.name = DB_NAME()
    ''');

    if (rows.length != 1) {
      throw StateError('Не удалось прочитать параметры базы SQL Server.');
    }

    final tableRows = await database.connection.queryRows('''
      SELECT name
      FROM sys.tables
      WHERE schema_id = SCHEMA_ID('dbo')
    ''');

    final actualTables = tableRows
        .map((row) => row['name']?.toString().toUpperCase())
        .whereType<String>()
        .toSet();

    final profile = actualTables.contains('ADR_PLAN_ELEMENT')
        ? MedialogSchemaProfile.current
        : MedialogSchemaProfile.legacy;
    final required = tablesFor(includeFiac: includeFiac, profile: profile);
    final present =
        required.where((name) => actualTables.contains(name)).toList()..sort();
    final missing =
        required.where((name) => !actualTables.contains(name)).toList()..sort();

    final columnRows = await database.connection.queryRows('''
      SELECT t.name AS table_name, c.name AS column_name
      FROM sys.tables AS t
      INNER JOIN sys.columns AS c ON c.object_id = t.object_id
      WHERE t.schema_id = SCHEMA_ID('dbo')
    ''');

    final actualColumns = <String, Set<String>>{};
    for (final row in columnRows) {
      final table = row['table_name']?.toString();
      final column = row['column_name']?.toString();
      if (table == null || column == null) continue;
      actualColumns.putIfAbsent(table, () => <String>{}).add(column);
    }

    final row = rows.single;
    return SchemaCheckResult(
      databaseName: row['database_name']?.toString() ?? '',
      serverVersion: row['server_version']?.toString() ?? '',
      compatibilityLevel: (row['compatibility_level'] as num).toInt(),
      profile: profile,
      presentTables: present,
      missingTables: missing,
      missingColumns: findMissingColumns(
        actualColumns,
        includeFiac: includeFiac,
        profile: profile,
      ),
    );
  }
}
