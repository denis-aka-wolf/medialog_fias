import 'mssql_database.dart';

/// Creates only the loader's own metadata tables. It does not alter Medialog
/// address tables or application data.
class SqlSupportSchema {
  SqlSupportSchema(this.database);

  final MssqlDatabase database;

  static const statements = <String>[
    '''
    IF OBJECT_ID('dbo.FIAS_UPDATE_RUN', 'U') IS NULL
    CREATE TABLE dbo.FIAS_UPDATE_RUN (
      RUN_ID varchar(32) NOT NULL PRIMARY KEY,
      RELEASE_ID varchar(100) NULL,
      RELEASE_VERSION varchar(100) NULL,
      STATUS varchar(20) NOT NULL,
      STARTED_AT datetime NOT NULL,
      FINISHED_AT datetime NULL,
      ERROR_TEXT varchar(4000) NULL
    )
    ''',
    '''
    IF OBJECT_ID('dbo.FIAS_UPDATE_LOG', 'U') IS NULL
    CREATE TABLE dbo.FIAS_UPDATE_LOG (
      LOG_ID int IDENTITY(1,1) NOT NULL PRIMARY KEY,
      RUN_ID varchar(32) NOT NULL,
      LOGGED_AT datetime NOT NULL,
      PHASE varchar(40) NOT NULL,
      MESSAGE varchar(2000) NOT NULL,
      DETAILS varchar(max) NULL
    )
    ''',
    '''
    IF OBJECT_ID('dbo.FIAS_BACKUP_SET', 'U') IS NULL
    CREATE TABLE dbo.FIAS_BACKUP_SET (
      BACKUP_ID varchar(40) NOT NULL PRIMARY KEY,
      RUN_ID varchar(32) NOT NULL,
      CREATED_AT datetime NOT NULL,
      STATUS varchar(20) NOT NULL
    )
    ''',
    '''
    IF OBJECT_ID('dbo.FIAS_BACKUP_TABLE', 'U') IS NULL
    CREATE TABLE dbo.FIAS_BACKUP_TABLE (
      BACKUP_TABLE_ID int IDENTITY(1,1) NOT NULL PRIMARY KEY,
      BACKUP_ID varchar(40) NOT NULL,
      SOURCE_TABLE varchar(128) NOT NULL,
      BACKUP_TABLE varchar(128) NOT NULL,
      SOURCE_ROWS bigint NOT NULL,
      BACKUP_ROWS bigint NOT NULL,
      VERIFIED_AT datetime NOT NULL
    )
    ''',
    '''
    IF OBJECT_ID('dbo.FIAS_APPLIED_VERSION', 'U') IS NULL
    CREATE TABLE dbo.FIAS_APPLIED_VERSION (
      VERSION_ID int IDENTITY(1,1) NOT NULL PRIMARY KEY,
      RELEASE_ID varchar(100) NOT NULL,
      RELEASE_VERSION varchar(100) NOT NULL,
      BASE_RELEASE_ID varchar(100) NULL,
      APPLIED_AT datetime NOT NULL
    )
    ''',
    // Безопасная миграция уже существующей таблицы на SQL Server 2012.
    // Для старых записей BASE_RELEASE_ID остаётся NULL: их происхождение
    // неизвестно, поэтому дельта-обновления для них запрещены.
    '''
    IF COL_LENGTH('dbo.FIAS_APPLIED_VERSION', 'BASE_RELEASE_ID') IS NULL
    ALTER TABLE dbo.FIAS_APPLIED_VERSION
      ADD BASE_RELEASE_ID varchar(100) NULL
    ''',
  ];

  Future<void> install() async {
    for (final statement in statements) {
      await database.connection.execute(statement);
    }
  }

  Future<bool> isInstalled() async {
    final rows = await database.connection.queryRows('''
      SELECT COUNT(*) AS table_count
      FROM sys.tables
      WHERE schema_id = SCHEMA_ID('dbo')
        AND name IN (
          'FIAS_UPDATE_RUN',
          'FIAS_UPDATE_LOG',
          'FIAS_BACKUP_SET',
          'FIAS_BACKUP_TABLE',
          'FIAS_APPLIED_VERSION'
        )
    ''');
    return (rows.single['table_count'] as num).toInt() == 5;
  }
}
