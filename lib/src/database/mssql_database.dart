import 'package:mssql_native/mssql_native.dart';

import 'sql_server_settings.dart';

/// Управляет одним подключением к Microsoft SQL Server.
class MssqlDatabase {
  MssqlDatabase(this.settings);

  final SqlServerSettings settings;
  MssqlConnection? _connection;

  static Future<void>? _runtimeInitialization;

  bool get isConnected => _connection != null;

  Future<void> connect() async {
    if (_connection != null) return;

    _runtimeInitialization ??= MssqlRuntime.instance.initialize(
      allowLegacyTlsLogin: settings.allowLegacyTlsLogin,
    );
    await _runtimeInitialization;

    try {
      _connection = await MssqlConnection.connectString(
        settings.connectionString,
      );
    } catch (_) {
      // Не оставляем процесс с ложным состоянием «инициализация не выполнена».
      _runtimeInitialization = null;
      rethrow;
    }
  }

  MssqlConnection get connection {
    final value = _connection;
    if (value == null) {
      throw StateError('Подключение к SQL Server не открыто.');
    }
    return value;
  }

  /// Проверяет доступность подключения простым запросом только для чтения.
  Future<bool> testConnection() async {
    final rows = await connection.queryRows('''
      SELECT
        DB_NAME() AS database_name,
        CAST(SERVERPROPERTY('ProductVersion') AS varchar(50)) AS product_version,
        CAST(SERVERPROPERTY('ProductLevel') AS varchar(50)) AS product_level
    ''');
    return rows.length == 1;
  }

  /// Закрывает соединение. Среда драйвера остаётся инициализированной,
  /// чтобы другие сервисы приложения могли продолжать работу с SQL Server.
  Future<void> close() async {
    final value = _connection;
    _connection = null;
    await value?.close();
  }

  /// Вызывается один раз при завершении приложения после закрытия соединений.
  static Future<void> shutdownRuntime() async {
    final initialization = _runtimeInitialization;
    if (initialization == null) return;

    await initialization;
    await MssqlRuntime.instance.shutdown();
    _runtimeInitialization = null;
  }
}
