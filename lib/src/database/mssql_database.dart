import 'dart:io';

import 'package:mssql_native/mssql_native.dart' as legacy_sql;

import 'sql_server_bridge_client.dart';
import 'sql_server_settings.dart';

/// Управляет подключением к SQL Server через поставляемый Microsoft bridge.
class MssqlDatabase {
  MssqlDatabase(this.settings);

  final SqlServerSettings settings;
  SqlServerBridgeClient? _bridge;
  legacy_sql.MssqlConnection? _legacyConnection;
  MssqlSession? _connection;
  bool _usedLegacyTlsLogin = false;
  bool _legacyTlsFallbackAttempted = false;

  bool get isConnected => _connection != null;
  bool get usedLegacyTlsLogin => _usedLegacyTlsLogin;

  static bool isLegacyTlsLoginFailure(Object error) {
    final message = error.toString().toLowerCase();
    return message.contains('10054') &&
        (message.contains('ssl provider') || message.contains('поставщик ssl'));
  }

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
      )
      ..writeln('Encrypt: ${settings.encrypt}')
      ..writeln('TrustServerCertificate: ${settings.trustServerCertificate}');

    Socket? socket;
    try {
      socket = await Socket.connect(
        settings.tcpHost,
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
        'SQL bridge: ${_bridge == null ? 'не запущен (закрыт после ошибки)' : 'запущен'}',
      )
      ..writeln(
        'Legacy TLS fallback: ${_legacyTlsFallbackAttempted ? 'попытка выполнена' : 'не потребовался'}',
      );
    return message.toString();
  }

  Future<void> connect() async {
    if (_connection != null) return;

    final bridge = await SqlServerBridgeClient.start();
    try {
      await bridge.connect(settings);
      _bridge = bridge;
      _connection = MssqlSession.fromBridge(bridge);
    } catch (error, stackTrace) {
      try {
        await bridge.close();
      } catch (_) {
        // Preserve the original connection error.
      }
      if (!isLegacyTlsLoginFailure(error)) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      if (!settings.allowLegacyTlsLogin) {
        throw StateError(
          'Обнаружен сброс SSL/TLS при входе. Для старого SQL Server можно '
          'включить «Совместимость с устаревшим TLS login» в настройках '
          'подключения. TLS 1.0 ослабляет защиту входа. Исходная ошибка: $error',
        );
      }
      if (settings.encrypt) {
        throw StateError(
          'Обнаружен сброс SSL/TLS при входе, но режим совместимости старого '
          'TLS login handshake не включён, потому что для подключения запрошено '
          'шифрование сеанса. Исходная ошибка: $error',
        );
      }
      if (settings.integratedSecurity && !settings.useCurrentWindowsAccount) {
        throw StateError(
          'Обнаружен сброс SSL/TLS при входе. Режим совместимости старого '
          'TLS login handshake поддерживает SQL Server Authentication и '
          'текущую учётную запись Windows, но не другую Windows-учётную запись. '
          'Исходная ошибка: $error',
        );
      }
      _legacyTlsFallbackAttempted = true;
      try {
        await _connectWithLegacyTlsLogin();
      } catch (legacyError, legacyStackTrace) {
        Error.throwWithStackTrace(
          StateError(
            'Обычное подключение через Microsoft.Data.SqlClient завершилось '
            'ошибкой SSL/TLS, а попытка режима совместимости старого SQL Server '
            'тоже не удалась: $legacyError',
          ),
          legacyStackTrace,
        );
      }
    }
  }

  Future<void> _connectWithLegacyTlsLogin() async {
    await legacy_sql.MssqlRuntime.instance.initialize(
      allowLegacyTlsLogin: true,
    );
    final connection = settings.integratedSecurity
        ? await legacy_sql.MssqlConnection.connectIntegrated(
            host: settings.tcpHost,
            port: settings.port,
            database: settings.database,
            applicationName: 'Medialog FIAS (legacy TLS login)',
          )
        : await legacy_sql.MssqlConnection.connect(
            host: settings.tcpHost,
            port: settings.port,
            database: settings.database,
            username: settings.username,
            password: settings.password,
            applicationName: 'Medialog FIAS (legacy TLS login)',
          );
    _legacyConnection = connection;
    _connection = MssqlSession.fromLegacyConnection(connection);
    _usedLegacyTlsLogin = true;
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
    final legacyConnection = _legacyConnection;
    _bridge = null;
    _legacyConnection = null;
    _connection = null;
    if (bridge != null) await bridge.close();
    if (legacyConnection != null) await legacyConnection.close();
  }

  static Future<void> shutdownRuntime() async {
    final runtime = legacy_sql.MssqlRuntime.instance;
    if (runtime.isInitialized) await runtime.shutdown();
  }
}
