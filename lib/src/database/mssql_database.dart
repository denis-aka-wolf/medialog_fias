import 'dart:io';

import 'sql_server_bridge_client.dart';
import 'sql_server_settings.dart';

/// Управляет подключением к SQL Server через поставляемый Microsoft bridge.
class MssqlDatabase {
  MssqlDatabase(this.settings);

  final SqlServerSettings settings;
  SqlServerBridgeClient? _bridge;
  MssqlSession? _connection;

  bool get isConnected => _connection != null;

  /// Kept temporarily for source compatibility with older UI code.
  /// Microsoft.Data.SqlClient does not use the removed mssql_native TLS mode.
  bool get usedLegacyTlsLogin => false;

  /// Добавляет безопасную диагностику подключения, не раскрывая пароли.
  Future<String> describeConnectionFailure(Object error) async {
    final message = StringBuffer(error.toString())
      ..writeln()
      ..writeln('Параметры подключения (без учётных данных):')
      ..writeln('Сервер: ${settings.host}')
      ..writeln('Порт: ${settings.port}')
      ..writeln('База данных: ${settings.database}')
      ..writeln(
        'Авторизация: ${!settings.integratedSecurity
            ? 'SQL Server'
            : settings.useCurrentWindowsAccount
            ? 'Windows (текущая учётная запись)'
            : 'Windows (указанная учётная запись)'}',
      );

    Socket? socket;
    try {
      socket = await Socket.connect(
        settings.host,
        settings.port,
        timeout: const Duration(seconds: 4),
      );
      message.writeln('Проверка TCP: успешно, порт принимает соединения.');
    } on Object catch (probeError) {
      message.writeln('Проверка TCP: НЕ УДАЛАСЬ: $probeError');
    } finally {
      socket?.destroy();
    }

    message
      ..writeln()
      ..writeln('Клиент SQL: Microsoft.Data.SqlClient')
      ..writeln('Транспорт: TCP')
      ..writeln(
        'Компонент: ${_bridge == null ? 'не запущен' : 'запущен'}',
      );
    return message.toString();
  }

  Future<void> connect() async {
    if (_connection != null) return;

    final bridge = await SqlServerBridgeClient.start();
    try {
      await bridge.connect(settings);
      _bridge = bridge;
      _connection = MssqlSession(bridge);
    } catch (_) {
      try {
        await bridge.close();
      } catch (_) {
        // Preserve the original connection error.
      }
      rethrow;
    }
  }

  MssqlSession get connection {
    final value = _connection;
    if (value == null) {
      throw StateError('Подключение к SQL Server не открыто.');
    }
    return value;
  }

  /// Выполняет только SELECT и чтение свойств SQL Server.
  Future<bool> testConnection() async {
    final rows = await connection.queryRows('''
      SELECT
        DB_NAME() AS database_name,
        CAST(SERVERPROPERTY('ProductVersion') AS varchar(50)) AS product_version,
        CAST(SERVERPROPERTY('ProductLevel') AS varchar(50)) AS product_level
    ''');
    return rows.length == 1;
  }

  Future<void> close() async {
    final bridge = _bridge;
    _bridge = null;
    _connection = null;
    if (bridge != null) await bridge.close();
  }

  /// Retained for existing application shutdown hooks.
  static Future<void> shutdownRuntime() async {}
}
