import 'mssql_database.dart';

class SchemaCheckResult {
  const SchemaCheckResult({
    required this.databaseName,
    required this.serverVersion,
    required this.compatibilityLevel,
    required this.presentTables,
    required this.missingTables,
  });

  final String databaseName;
  final String serverVersion;
  final int compatibilityLevel;
  final List<String> presentTables;
  final List<String> missingTables;

  bool get isCompatible =>
      missingTables.isEmpty && compatibilityLevel <= 100;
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

  Future<SchemaCheckResult> inspect() async {
    final rows = await database.connection.queryRows('''
      SELECT
        DB_NAME() AS database_name,
        CAST(SERVERPROPERTY('ProductVersion') AS varchar(50)) AS server_version,
        d.compatibility_level
      FROM sys.databases AS d
      WHERE d.name = DB_NAME()
    ''');

    if (rows.length != 1) {
      throw StateError('Could not read SQL Server database metadata.');
    }

    final tableRows = await database.connection.queryRows('''
      SELECT name
      FROM sys.tables
      WHERE schema_id = SCHEMA_ID('dbo')
    ''');

    final actual = tableRows
        .map((row) => row['name']?.toString())
        .whereType<String>()
        .toSet();

    final present = requiredTables.where(actual.contains).toList()..sort();
    final missing = requiredTables.where((name) => !actual.contains(name)).toList()
      ..sort();

    final row = rows.single;
    return SchemaCheckResult(
      databaseName: row['database_name']?.toString() ?? '',
      serverVersion: row['server_version']?.toString() ?? '',
      compatibilityLevel: (row['compatibility_level'] as num).toInt(),
      presentTables: present,
      missingTables: missing,
    );
  }
}
