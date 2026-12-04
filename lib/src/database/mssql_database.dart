import 'package:mssql_native/mssql_native.dart';

import 'sql_server_settings.dart';

/// Owns one SQL Server connection for the lifetime of the application service.
class MssqlDatabase {
  MssqlDatabase(this.settings);

  final SqlServerSettings settings;
  MssqlConnection? _connection;

  bool get isConnected => _connection != null;

  Future<void> connect() async {
    if (_connection != null) return;

    await MssqlRuntime.instance.initialize(
      allowLegacyTlsLogin: settings.allowLegacyTlsLogin,
    );
    _connection = await MssqlConnection.connectString(
      settings.connectionString,
    );
  }

  MssqlConnection get connection {
    final value = _connection;
    if (value == null) {
      throw StateError('SQL Server connection is not open.');
    }
    return value;
  }

  Future<void> close() async {
    final value = _connection;
    _connection = null;
    if (value != null) {
      await value.close();
    }
    await MssqlRuntime.instance.shutdown();
  }

  Future<bool> testConnection() async {
    final rows = await connection.queryRows(
      'SELECT DB_NAME() AS database_name, '
      'CAST(SERVERPROPERTY(\'ProductVersion\') AS varchar(50)) AS product_version, '
      'CAST(SERVERPROPERTY(\'ProductLevel\') AS varchar(50)) AS product_level',
    );
    return rows.length == 1;
  }
}
