import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mssql_native/mssql_native.dart' as legacy_sql;

import 'sql_server_settings.dart';

/// JSON-lines client for the bundled Microsoft.Data.SqlClient process.
class SqlServerBridgeClient {
  SqlServerBridgeClient._(this._process) {
    _process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          _handleResponse,
          onError: _failPending,
          onDone: _onStdoutClosed,
        );
    _process.stderr
        .transform(utf8.decoder)
        .listen((chunk) => _stderr.write(chunk));
    _process.exitCode.then((code) {
      if (!_closed) {
        _failPending(
          StateError(
            'SQL Server bridge завершился с кодом $code.'
            '${_stderr.isEmpty ? '' : '\n${_stderr.toString()}'}',
          ),
        );
      }
    });
  }

  final Process _process;
  final StringBuffer _stderr = StringBuffer();
  final Map<int, Completer<Object?>> _pending = {};
  Future<void> _writeQueue = Future<void>.value();
  int _nextId = 1;
  bool _closed = false;

  static Future<SqlServerBridgeClient> start() async {
    if (!Platform.isWindows) {
      throw UnsupportedError(
        'Подключение через Microsoft SQL Server bridge поддерживается в Windows.',
      );
    }

    final executable = await _findExecutable();
    if (executable == null) {
      throw StateError(
        'Не найден компонент Medialog.SqlBridge.exe. '
        'Собери его командой dotnet publish из tools/sql_server_bridge '
        'или установи полный комплект приложения.',
      );
    }

    final process = await Process.start(
      executable.path,
      const [],
      mode: ProcessStartMode.normal,
      runInShell: false,
      workingDirectory: executable.parent.path,
    );
    return SqlServerBridgeClient._(process);
  }

  static Future<File?> _findExecutable() async {
    final override = Platform.environment['MEDIALOG_SQL_BRIDGE'];
    if (override != null && override.trim().isNotEmpty) {
      final file = File(override.trim());
      if (await file.exists()) return file;
    }

    final appDirectory = File(Platform.resolvedExecutable).parent;
    final bundled = File(
      '${appDirectory.path}${Platform.pathSeparator}Medialog.SqlBridge.exe',
    );
    if (await bundled.exists()) return bundled;

    final releaseRoot = Directory(appDirectory.parent.path);
    final rootBundled = File(
      '${releaseRoot.path}${Platform.pathSeparator}Medialog.SqlBridge.exe',
    );
    if (await rootBundled.exists()) return rootBundled;

    final development = File(
      '${Directory.current.path}${Platform.pathSeparator}'
      'tools${Platform.pathSeparator}sql_server_bridge${Platform.pathSeparator}'
      'bin${Platform.pathSeparator}Release${Platform.pathSeparator}'
      'net10.0-windows${Platform.pathSeparator}win-x64${Platform.pathSeparator}'
      'publish${Platform.pathSeparator}Medialog.SqlBridge.exe',
    );
    if (await development.exists()) return development;
    return null;
  }

  Future<void> connect(SqlServerSettings settings) async {
    await _request('connect', settings.toBridgeArguments());
  }

  Future<List<Map<String, Object?>>> queryRows(
    String sql, {
    Map<String, Object?> parameters = const {},
  }) async {
    final result = await _request('query', {
      'sql': sql,
      'parameters': _encodeParameters(parameters),
    });
    if (result is! List) {
      throw const FormatException(
        'SQL bridge вернул некорректный набор строк.',
      );
    }
    return result
        .map((row) {
          if (row is! Map) {
            throw const FormatException(
              'SQL bridge вернул некорректную строку.',
            );
          }
          return row.cast<String, Object?>();
        })
        .toList(growable: false);
  }

  Future<int> execute(
    String sql, {
    Map<String, Object?> parameters = const {},
  }) async {
    final result = await _request('execute', {
      'sql': sql,
      'parameters': _encodeParameters(parameters),
    });
    if (result is Map && result['rowsAffected'] is num) {
      return (result['rowsAffected'] as num).toInt();
    }
    return 0;
  }

  Future<void> beginTransaction() async {
    await _request('beginTransaction', const {});
  }

  Future<void> commit() async {
    await _request('commit', const {});
  }

  Future<void> rollback() async {
    await _request('rollback', const {});
  }

  Future<Object?> _request(String method, Map<String, Object?> args) async {
    if (_closed) throw StateError('SQL Server bridge уже закрыт.');
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    // Process.stdin is a single stream sink. Serialize writes and flushes so
    // overlapping database requests cannot bind/write to the sink concurrently.
    final write = _writeQueue.then((_) async {
      if (_closed) throw StateError('SQL Server bridge уже закрыт.');
      _process.stdin.writeln(
        jsonEncode({'id': id.toString(), 'method': method, 'args': args}),
      );
      await _process.stdin.flush();
    });
    _writeQueue = write.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {},
    );
    try {
      await write;
    } catch (error) {
      _pending.remove(id);
      throw StateError('Не удалось отправить запрос SQL bridge: $error');
    }
    return completer.future;
  }

  void _handleResponse(String line) {
    try {
      final response = jsonDecode(line);
      if (response is! Map) return;
      final id = int.tryParse(response['id']?.toString() ?? '');
      if (id == null) return;
      final completer = _pending.remove(id);
      if (completer == null || completer.isCompleted) return;
      if (response['ok'] == true) {
        completer.complete(response['result']);
      } else {
        completer.completeError(
          StateError(
            response['error']?.toString() ?? 'Неизвестная ошибка SQL bridge.',
          ),
        );
      }
    } catch (error) {
      _failPending(StateError('Некорректный ответ SQL bridge: $error'));
    }
  }

  void _onStdoutClosed() {
    if (!_closed) {
      _failPending(
        StateError(
          'SQL Server bridge закрыл канал ответа.'
          '${_stderr.isEmpty ? '' : '\n${_stderr.toString()}'}',
        ),
      );
    }
  }

  void _failPending(Object error) {
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
    _pending.clear();
  }

  static Map<String, Object?> _encodeParameters(
    Map<String, Object?> parameters,
  ) => parameters.map((key, value) {
    if (value is SqlServerParameter) return MapEntry(key, value.toJson());
    return MapEntry(key, value);
  });

  Future<void> close() async {
    if (_closed) return;
    try {
      await _request('shutdown', const {});
    } finally {
      _closed = true;
      await _process.stdin.close();
      _process.kill();
    }
  }
}

/// Explicit SQL type metadata for parameters whose type must not be inferred.
class SqlServerParameter {
  const SqlServerParameter(this.type, this.value, {this.size});

  final String type;
  final Object? value;
  final int? size;

  Map<String, Object?> toJson() => {
    r'$sqlType': type,
    'value': value,
    if (size != null) 'size': size,
  };
}

/// Routes database operations through SqlClient or the narrowly scoped
/// FreeTDS fallback for legacy TLS login handshakes.
class MssqlSession {
  MssqlSession.fromBridge(SqlServerBridgeClient bridge)
    : _bridge = bridge,
      _legacySession = null,
      _legacyConnection = null;

  MssqlSession.fromLegacyConnection(legacy_sql.MssqlConnection connection)
    : _bridge = null,
      _legacySession = connection,
      _legacyConnection = connection;

  MssqlSession._fromLegacyTransaction(legacy_sql.MssqlTransaction transaction)
    : _bridge = null,
      _legacySession = transaction,
      _legacyConnection = null;

  final SqlServerBridgeClient? _bridge;
  final legacy_sql.MssqlSession? _legacySession;
  final legacy_sql.MssqlConnection? _legacyConnection;

  Future<List<Map<String, Object?>>> queryRows(
    String sql, {
    Map<String, Object?> parameters = const {},
  }) {
    final legacySession = _legacySession;
    if (legacySession != null) {
      return legacySession.queryRows(
        sql,
        parameters: _legacyParameters(parameters),
      );
    }
    return _bridge!.queryRows(sql, parameters: parameters);
  }

  Future<T?> queryScalar<T>(
    String sql, {
    Map<String, Object?> parameters = const {},
  }) async {
    final rows = await queryRows(sql, parameters: parameters);
    if (rows.isEmpty || rows.first.isEmpty) return null;
    final value = rows.first.values.first;
    if (value == null) return null;
    if (T == int && value is num) return value.toInt() as T;
    if (T == double && value is num) return value.toDouble() as T;
    if (T == String) return value.toString() as T;
    if (value is T) return value as T;
    return value as T;
  }

  Future<int> execute(
    String sql, {
    Map<String, Object?> parameters = const {},
  }) {
    final legacySession = _legacySession;
    if (legacySession != null) {
      return legacySession.execute(
        sql,
        parameters: _legacyParameters(parameters),
      );
    }
    return _bridge!.execute(sql, parameters: parameters);
  }

  Future<T> transaction<T>(Future<T> Function(MssqlSession tx) action) async {
    final legacyConnection = _legacyConnection;
    if (legacyConnection != null) {
      return legacyConnection.transaction(
        (transaction) =>
            action(MssqlSession._fromLegacyTransaction(transaction)),
      );
    }
    final bridge = _bridge!;
    await bridge.beginTransaction();
    try {
      final result = await action(this);
      await bridge.commit();
      return result;
    } catch (_) {
      await bridge.rollback();
      rethrow;
    }
  }

  static Map<String, Object?> _legacyParameters(
    Map<String, Object?> parameters,
  ) => parameters.map((key, value) {
    if (value is! SqlServerParameter) return MapEntry(key, value);

    final legacyValue = switch (value.type) {
      'varchar' => legacy_sql.MssqlValue.varchar(
        _stringParameter(value),
        size: value.size ?? 0,
      ),
      'nvarchar' => legacy_sql.MssqlValue.nvarchar(
        _stringParameter(value),
        size: value.size ?? 0,
      ),
      'int' => legacy_sql.MssqlValue.int32(_intParameter(value)),
      'bigint' => legacy_sql.MssqlValue.int64(_intParameter(value)),
      'bit' => legacy_sql.MssqlValue.bit(_boolParameter(value)),
      'uniqueidentifier' => legacy_sql.MssqlValue.uniqueIdentifier(
        _stringParameter(value),
      ),
      _ => throw ArgumentError.value(
        value.type,
        'type',
        'Unsupported SQL parameter type for legacy connection.',
      ),
    };
    return MapEntry(key, legacyValue);
  });

  static String? _stringParameter(SqlServerParameter parameter) {
    final value = parameter.value;
    if (value == null || value is String) return value as String?;
    throw ArgumentError.value(value, 'value', 'Expected a string parameter.');
  }

  static int? _intParameter(SqlServerParameter parameter) {
    final value = parameter.value;
    if (value == null || value is int) return value as int?;
    throw ArgumentError.value(value, 'value', 'Expected an integer parameter.');
  }

  static bool? _boolParameter(SqlServerParameter parameter) {
    final value = parameter.value;
    if (value == null || value is bool) return value as bool?;
    throw ArgumentError.value(value, 'value', 'Expected a boolean parameter.');
  }
}

/// Retains the strongly typed parameter helper used by the import services.
class MssqlValue extends SqlServerParameter {
  const MssqlValue(super.type, super.value, {super.size});

  static MssqlValue varchar(String? value, {required int size}) =>
      MssqlValue('varchar', value, size: size);

  static MssqlValue nvarchar(String value, {required int size}) =>
      MssqlValue('nvarchar', value, size: size);

  static MssqlValue int32(int value) => MssqlValue('int', value);

  static MssqlValue int64(int value) => MssqlValue('bigint', value);

  static MssqlValue bit(bool value) => MssqlValue('bit', value);
}
