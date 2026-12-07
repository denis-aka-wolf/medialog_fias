import 'dart:io';

import 'package:mssql_native/mssql_native.dart';

import 'sql_server_settings.dart';

/// Управляет одним подключением к Microsoft SQL Server.
class MssqlDatabase {
  MssqlDatabase(this.settings);

  final SqlServerSettings settings;
  MssqlConnection? _connection;

  static Future<void>? _runtimeInitialization;
  static bool? _runtimeLegacyTlsMode;
  static int _activeConnections = 0;

  bool get isConnected => _connection != null;

  /// Adds native-driver details to a connection error without exposing
  /// credentials or the connection string.
  Future<String> describeConnectionFailure(Object error) async {
    final message = StringBuffer(error.toString());
    try {
      final config = settings.integratedSecurity
          ? MssqlConnectionConfig.integratedSecurity(
              host: settings.host,
              port: settings.port,
              database: settings.database,
            )
          : MssqlConnectionConfig(
              host: settings.host,
              port: settings.port,
              database: settings.database,
              username: settings.username,
              password: settings.password,
            );
      message
        ..writeln()
        ..writeln('Параметры подключения (без учётных данных):')
        ..writeln('Адрес: ${config.host}')
        ..writeln('Порт: ${config.port}')
        ..writeln('База данных: ${config.database}')
        ..writeln(
          'Авторизация: ${config.integratedSecurity ? 'Windows' : 'SQL Server'}',
        );

      Socket? socket;
      try {
        socket = await Socket.connect(
          config.host,
          config.port,
          timeout: const Duration(seconds: 4),
        );
        message.writeln('Проверка TCP: успешно, порт принимает соединения.');
      } on Object catch (probeError) {
        message.writeln('Проверка TCP: НЕ УДАЛАСЬ: $probeError');
      } finally {
        socket?.destroy();
      }

      final diagnostics = MssqlRuntime.instance.diagnostics;
      message
        ..writeln()
        ..writeln('Диагностика нативного драйвера:')
        ..writeln('Платформа: ${diagnostics.platform}')
        ..writeln('FreeTDS: ${diagnostics.freeTdsVersion}')
        ..writeln(
          'TLS в сборке: ${diagnostics.tlsAvailable ? 'доступен' : 'недоступен'}',
        )
        ..writeln(
          'Совместимость TLS 1.0: ${MssqlRuntime.instance.allowLegacyTlsLogin ? 'включена' : 'выключена'}',
        )
        ..writeln('sybdb: ${diagnostics.sybdbPath}')
        ..writeln('handlers: ${diagnostics.handlersPath}');
    } catch (diagnosticError) {
      message
        ..writeln()
        ..writeln('Диагностика нативного драйвера недоступна: $diagnosticError');
    }
    return message.toString();
  }

  Future<void> connect() async {
    if (_connection != null) return;

    await _ensureRuntimeMode();
    final connection = settings.integratedSecurity
        ? await MssqlConnection.connectIntegrated(
            host: settings.host,
            port: settings.port,
            database: settings.database,
          )
        : await MssqlConnection.connect(
            host: settings.host,
            port: settings.port,
            database: settings.database,
            username: settings.username,
            password: settings.password,
          );
    _connection = connection;
    _activeConnections++;
  }

  Future<void> _ensureRuntimeMode() async {
    final requestedMode = settings.allowLegacyTlsLogin;
    final initialization = _runtimeInitialization;
    if (initialization != null) {
      await initialization;
      if (_runtimeLegacyTlsMode == requestedMode) return;
      if (_activeConnections > 0) {
        throw StateError(
          'Режим TLS нельзя изменить при открытых подключениях. '
          'Закрой все подключения и перезапусти приложение.',
        );
      }
      await MssqlRuntime.instance.shutdown();
      _runtimeInitialization = null;
      _runtimeLegacyTlsMode = null;
    }

    final nextInitialization = MssqlRuntime.instance.initialize(
      allowLegacyTlsLogin: requestedMode,
    );
    _runtimeInitialization = nextInitialization;
    _runtimeLegacyTlsMode = requestedMode;
    try {
      await nextInitialization;
    } catch (_) {
      _runtimeInitialization = null;
      _runtimeLegacyTlsMode = null;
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
    if (value != null) {
      await value.close();
      _activeConnections--;
    }
  }

  /// Вызывается один раз при завершении приложения после закрытия соединений.
  static Future<void> shutdownRuntime() async {
    final initialization = _runtimeInitialization;
    if (initialization == null) return;

    await initialization;
    if (_activeConnections > 0) {
      throw StateError('Нельзя завершить SQL runtime при открытых подключениях.');
    }
    await MssqlRuntime.instance.shutdown();
    _runtimeInitialization = null;
    _runtimeLegacyTlsMode = null;
  }
}
