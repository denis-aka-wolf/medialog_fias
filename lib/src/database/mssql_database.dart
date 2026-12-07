import 'dart:io';

import 'package:mssql_native/mssql_native.dart';

import 'sql_server_settings.dart';

/// Управляет одним подключением к Microsoft SQL Server.
class MssqlDatabase {
  MssqlDatabase(this.settings);

  final SqlServerSettings settings;
  MssqlConnection? _connection;

  static Future<void>? _runtimeInitialization;
  static bool _legacyTlsLoginEnabled = false;
  static int _activeConnections = 0;

  bool get isConnected => _connection != null;

  /// Whether this process had to use the old-server login compatibility mode.
  bool get usedLegacyTlsLogin => _legacyTlsLoginEnabled;

  /// Признак ошибки старого TLS Login Handshake, которую сам драйвер
  /// диагностирует отдельным текстом. Не реагируем на общий code=20002:
  /// он также возникает при неверном адресе, порте и других сбоях.
  static bool isLegacyTlsLoginFailure(Object error) {
    final message = error.toString().toLowerCase();
    return message.contains('tls 1.0') &&
        (message.contains('login handshake') ||
            message.contains('login packet')) &&
        (message.contains('sql server 2014') ||
            message.contains('without the tls 1.2 update') ||
            message.contains('tls 1.2 update'));
  }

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
          'Совместимость старого TLS Login Handshake: ${_legacyTlsLoginEnabled ? 'автоматически включена' : 'не потребовалась'}',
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

    await _ensureRuntime();
    try {
      await _openConnection();
    } on Object catch (error) {
      if (_legacyTlsLoginEnabled || !isLegacyTlsLoginFailure(error)) {
        rethrow;
      }

      // Legacy TLS разрешается только после точного распознавания причины.
      // Нельзя переключать процессный runtime, пока существуют другие сессии.
      if (_activeConnections > 0) {
        throw StateError(
          'SQL Server требует устаревший TLS Login Handshake, но в приложении '
          'уже открыто другое подключение. Закрой остальные подключения и '
          'повтори операцию.',
        );
      }

      await _enableLegacyTlsLogin();
      await _openConnection();
    }
  }

  Future<void> _openConnection() async {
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

  Future<void> _ensureRuntime() async {
    final initialization = _runtimeInitialization;
    if (initialization != null) {
      await initialization;
      return;
    }

    final nextInitialization = MssqlRuntime.instance.initialize();
    _runtimeInitialization = nextInitialization;
    try {
      await nextInitialization;
    } catch (_) {
      _runtimeInitialization = null;
      rethrow;
    }
  }

  Future<void> _enableLegacyTlsLogin() async {
    if (_activeConnections > 0) {
      throw StateError(
        'Нельзя изменить режим TLS при открытых подключениях.',
      );
    }
    final initialization = _runtimeInitialization;
    if (initialization != null) {
      await initialization;
      await MssqlRuntime.instance.shutdown();
    }
    _runtimeInitialization = null;
    _legacyTlsLoginEnabled = false;

    final nextInitialization = MssqlRuntime.instance.initialize(
      allowLegacyTlsLogin: true,
    );
    _runtimeInitialization = nextInitialization;
    try {
      await nextInitialization;
      _legacyTlsLoginEnabled = true;
    } catch (_) {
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
    if (value != null) {
      try {
        await value.close();
      } finally {
        _activeConnections--;
      }
    }

    // The compatibility mode is process-wide. Restore the normal defaults
    // as soon as the last legacy connection has been closed.
    if (_activeConnections == 0 && _legacyTlsLoginEnabled) {
      await _restoreDefaultRuntime();
    }
  }

  Future<void> _restoreDefaultRuntime() async {
    final initialization = _runtimeInitialization;
    if (initialization != null) {
      await initialization;
      await MssqlRuntime.instance.shutdown();
    }
    _runtimeInitialization = null;
    _legacyTlsLoginEnabled = false;
    await _ensureRuntime();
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
    _legacyTlsLoginEnabled = false;
  }
}
