import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() => runApp(const MedialogFiasApp());

class MedialogFiasApp extends StatelessWidget {
  const MedialogFiasApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Medialog ФИАС',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1769AA)),
      useMaterial3: true,
    ),
    home: const AddressDiagnosticsPage(),
  );
}

class AddressDiagnosticsPage extends StatefulWidget {
  const AddressDiagnosticsPage({super.key});

  @override
  State<AddressDiagnosticsPage> createState() => _AddressDiagnosticsPageState();
}

class _AddressDiagnosticsPageState extends State<AddressDiagnosticsPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  MssqlDatabase? _database;
  MssqlAddressDataDiagnostics? _diagnostics;
  List<AddressTableDiagnosticSummary> _summary = [];
  List<AddressDuplicateRecord> _duplicates = [];
  List<AddressUnmatchedRecord> _unmatched = [];
  bool _busy = false;
  String? _error;
  String _table = 'Все таблицы';
  String _kind = 'Все идентификаторы';
  String _query = '';
  int _duplicateOffset = 0;
  int _unmatchedOffset = 0;
  static const _pageSize = 200;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabs.dispose();
    final db = _database;
    if (db != null) {
      db.close().whenComplete(MssqlDatabase.shutdownRuntime);
    }
    super.dispose();
  }

  Future<void> _connectDialog() async {
    // Показываем диалог немедленно: платформенные хранилища могут быть
    // недоступны или медленно отвечать, но это не должно блокировать UI.
    const initial = _SavedConnection(
      server: 'localhost',
      port: '',
      database: 'Medialog',
      integrated: true,
      username: '',
      rememberPassword: false,
    );
    final result = await showDialog<_ConnectionFormResult>(
      context: context,
      builder: (ctx) =>
          _ConnectionDialog(initial: initial, initialPassword: ''),
    );
    if (result != null) await _connect(result);
  }

  Future<void> _connect(_ConnectionFormResult result) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final db = MssqlDatabase(
      SqlServerSettings(connectionString: result.connectionString),
    );
    try {
      await db.connect();
      await db.testConnection();
      final schema = await MedialogSchemaInspector(db).inspect();
      if (schema.missingTables.isNotEmpty || schema.missingColumns.isNotEmpty) {
        final missing = <String>[
          ...schema.missingTables.map((v) => 'Таблица: ' + v),
          ...schema.missingColumns.entries.map(
            (v) => v.key + ': ' + v.value.join(', '),
          ),
        ];
        throw StateError('Схема базы не подходит:\n' + missing.join('\n'));
      }
      final service = MssqlAddressDataDiagnostics(db);
      final summary = await service.loadSummary();
      final saveWarning = await _saveConnection(result);
      final old = _database;
      _database = db;
      _diagnostics = service;
      _summary = summary;
      _duplicates = [];
      _unmatched = [];
      _duplicateOffset = 0;
      _unmatchedOffset = 0;
      if (old != null) await old.close();
      if (mounted)
        setState(() {
          _busy = false;
          _error = saveWarning;
        });
      await _loadDuplicates(reset: true);
      await _loadUnmatched(reset: true);
    } catch (e) {
      await db.close();
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadDuplicates({bool reset = false}) async {
    final service = _diagnostics;
    if (service == null || _busy) return;
    setState(() => _busy = true);
    try {
      final offset = reset ? 0 : _duplicateOffset;
      final rows = await service.loadDuplicates(
        offset: offset,
        limit: _pageSize,
      );
      if (!mounted) return;
      setState(() {
        _duplicates = reset ? rows : [..._duplicates, ...rows];
        _duplicateOffset = offset + rows.length;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _loadUnmatched({bool reset = false}) async {
    final service = _diagnostics;
    if (service == null || _busy) return;
    setState(() => _busy = true);
    try {
      final offset = reset ? 0 : _unmatchedOffset;
      final rows = await service.loadUnmatched(
        offset: offset,
        limit: _pageSize,
      );
      if (!mounted) return;
      setState(() {
        _unmatched = reset ? rows : [..._unmatched, ...rows];
        _unmatchedOffset = offset + _pageSize;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<AddressDuplicateRecord> get _filteredDuplicates => _duplicates.where((
    r,
  ) {
    final tableOk = _table == 'Все таблицы' || r.tableName == _table;
    final kindOk =
        _kind == 'Все идентификаторы' ||
        (_kind == 'AOGUID' && r.duplicateKind == AddressDuplicateKind.aoguid) ||
        (_kind == 'OBJECTID' &&
            r.duplicateKind == AddressDuplicateKind.objectId);
    final q = _query.toLowerCase();
    final textOk =
        q.isEmpty ||
        (r.name ?? '').toLowerCase().contains(q) ||
        r.duplicateValue.toLowerCase().contains(q) ||
        r.recordId.toString().contains(q);
    return tableOk && kindOk && textOk;
  }).toList();

  List<AddressUnmatchedRecord> get _filteredUnmatched => _unmatched.where((r) {
    final tableOk = _table == 'Все таблицы' || r.tableName == _table;
    final q = _query.toLowerCase();
    final textOk =
        q.isEmpty ||
        (r.name ?? '').toLowerCase().contains(q) ||
        (r.candidateName ?? '').toLowerCase().contains(q) ||
        r.recordId.toString().contains(q);
    return tableOk && textOk;
  }).toList();

  @override
  Widget build(BuildContext context) {
    final connected = _database?.isConnected == true;
    final total = _summary.fold<int>(0, (s, r) => s + r.totalRows);
    final dupes = _summary.fold<int>(
      0,
      (s, r) =>
          s + r.duplicateAoguidOccurrences + r.duplicateObjectIdOccurrences,
    );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Medialog ФИАС · Диагностика базы'),
        actions: [
          if (connected) const Chip(label: Text('База подключена')),
          TextButton.icon(
            onPressed: _busy ? null : _connectDialog,
            icon: const Icon(Icons.storage),
            label: Text(connected ? 'Сменить базу' : 'Подключить базу'),
          ),
          const SizedBox(width: 12),
        ],
        bottom: TabBar(
          controller: _tabs,
          tabs: const [
            Tab(icon: Icon(Icons.copy_all), text: 'Дубли'),
            Tab(icon: Icon(Icons.link_off), text: 'Отсутствующие связи'),
          ],
        ),
      ),
      body: Column(
        children: [
          if (_busy) const LinearProgressIndicator(),
          if (_error != null)
            MaterialBanner(
              content: Text(_error!),
              actions: [
                TextButton.icon(
                  onPressed: () => Clipboard.setData(
                    ClipboardData(text: _error!),
                  ),
                  icon: const Icon(Icons.copy),
                  label: const Text('Копировать ошибку'),
                ),
                TextButton(
                  onPressed: () => setState(() => _error = null),
                  child: const Text('Закрыть'),
                ),
              ],
            ),
          if (_summary.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 10,
                children: [
                  _metric('Всего записей', total.toString()),
                  _metric('Повторные идентификаторы', dupes.toString()),
                  for (final s in _summary)
                    _metric(s.tableName, s.totalRows.toString()),
                ],
              ),
            ),
          Expanded(
            child: connected
                ? TabBarView(
                    controller: _tabs,
                    children: [_duplicatesTab(), _unmatchedTab()],
                  )
                : _welcome(),
          ),
        ],
      ),
    );
  }

  Widget _metric(String label, String value) => SizedBox(
    width: 190,
    child: Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: Theme.of(context).textTheme.labelMedium),
            Text(value, style: Theme.of(context).textTheme.titleLarge),
          ],
        ),
      ),
    ),
  );

  Widget _filters(bool duplicates) => Padding(
    padding: const EdgeInsets.all(12),
    child: Wrap(
      spacing: 10,
      runSpacing: 8,
      children: [
        SizedBox(
          width: 220,
          child: DropdownButtonFormField<String>(
            initialValue: _table,
            decoration: const InputDecoration(
              labelText: 'Таблица',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              'Все таблицы',
              ...addressClassifierTables.map((t) => t.name),
            ].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
            onChanged: (v) => setState(() => _table = v ?? 'Все таблицы'),
          ),
        ),
        if (duplicates)
          SizedBox(
            width: 200,
            child: DropdownButtonFormField<String>(
              initialValue: _kind,
              decoration: const InputDecoration(
                labelText: 'Идентификатор',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: const [
                DropdownMenuItem(
                  value: 'Все идентификаторы',
                  child: Text('Все'),
                ),
                DropdownMenuItem(value: 'AOGUID', child: Text('AOGUID')),
                DropdownMenuItem(value: 'OBJECTID', child: Text('OBJECTID')),
              ],
              onChanged: (v) =>
                  setState(() => _kind = v ?? 'Все идентификаторы'),
            ),
          ),
        SizedBox(
          width: 270,
          child: TextField(
            decoration: const InputDecoration(
              labelText: 'Поиск по названию или ID',
              prefixIcon: Icon(Icons.search),
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (v) => setState(() => _query = v),
          ),
        ),
        OutlinedButton.icon(
          onPressed: _busy
              ? null
              : () => duplicates
                    ? _loadDuplicates(reset: true)
                    : _loadUnmatched(reset: true),
          icon: const Icon(Icons.refresh),
          label: const Text('Обновить'),
        ),
      ],
    ),
  );

  Widget _duplicatesTab() {
    final rows = _filteredDuplicates;
    return Column(
      children: [
        _filters(true),
        Expanded(
          child: rows.isEmpty
              ? _empty('Дубли не найдены в загруженной выборке')
              : ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (ctx, i) {
                    final r = rows[i];
                    final kind = r.duplicateKind == AddressDuplicateKind.aoguid
                        ? 'AOGUID'
                        : 'OBJECTID';
                    return Card(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      child: ListTile(
                        leading: const Icon(Icons.copy_all),
                        title: Text(r.name ?? 'Без названия'),
                        subtitle: Text(
                          r.tableName +
                              ' · ID ' +
                              r.recordId.toString() +
                              '\n' +
                              kind +
                              ': ' +
                              r.duplicateValue +
                              ' · в группе: ' +
                              r.groupSize.toString(),
                        ),
                        isThreeLine: true,
                      ),
                    );
                  },
                ),
        ),
        _more(_duplicates.length, () => _loadDuplicates()),
      ],
    );
  }

  Widget _unmatchedTab() {
    final rows = _filteredUnmatched;
    return Column(
      children: [
        _filters(false),
        Expanded(
          child: rows.isEmpty
              ? _empty(
                  'Несопоставленные записи не найдены в загруженной выборке',
                )
              : ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (ctx, i) {
                    final r = rows[i];
                    return Card(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    r.name ?? 'Без названия',
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium,
                                  ),
                                ),
                                Chip(
                                  label: Text(
                                    r.hasCandidate
                                        ? 'Есть кандидат'
                                        : 'Совпадений нет',
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              r.tableName +
                                  ' · внутренний ID ' +
                                  r.recordId.toString(),
                            ),
                            if (r.contextName != null)
                              Text(
                                'Родитель: ' +
                                    r.contextName! +
                                    ' · OBJECTID ' +
                                    (r.contextObjectId?.toString() ?? '—'),
                              ),
                            const Divider(),
                            if (r.hasCandidate) ...[
                              const Text('Возможное соответствие в ФИАС'),
                              Text(
                                (r.candidateName ?? 'Без названия') +
                                    ' ' +
                                    (r.candidateShortName ?? ''),
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              Text(
                                'OBJECTID ' +
                                    (r.candidateObjectId?.toString() ?? '—') +
                                    ' · AOGUID ' +
                                    (r.candidateAoguid ?? '—'),
                              ),
                              Text(
                                'PARENTOBJID ' +
                                    (r.candidateParentObjectId?.toString() ??
                                        '—'),
                              ),
                              Text(
                                'Оценка ' +
                                    (r.matchScore?.toString() ?? '—') +
                                    ' · ' +
                                    (r.matchReason ?? ''),
                              ),
                            ] else
                              const Text(
                                'Кандидат не найден. Это не означает, что запись '
                                'нужно удалять или изменять.',
                              ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        _more(_unmatched.length, () => _loadUnmatched()),
      ],
    );
  }

  Widget _more(int loaded, VoidCallback action) => Padding(
    padding: const EdgeInsets.all(10),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text('Загружено: ' + loaded.toString()),
        const SizedBox(width: 12),
        OutlinedButton(
          onPressed: _busy ? null : action,
          child: Text(_busy ? 'Загрузка...' : 'Загрузить ещё'),
        ),
      ],
    ),
  );

  Widget _empty(String text) => Center(child: Text(text));

  Widget _welcome() => Center(
    child: SizedBox(
      width: 540,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.location_searching, size: 60),
            const SizedBox(height: 16),
            Text(
              'Диагностика адресной базы',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            const Text(
              'Подключись к базе Medialog, чтобы проверить повторы '
              'идентификаторов и найти записи без точной связи с ФИАС. '
              'Диагностика работает только на чтение и не исправляет данные.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _busy ? null : _connectDialog,
              icon: const Icon(Icons.storage),
              label: const Text('Подключить SQL Server'),
            ),
          ],
        ),
      ),
    ),
  );
}

const _passwordStorageKey = 'medialog_fias.sql.password';

class _SavedConnection {
  const _SavedConnection({
    required this.server,
    required this.port,
    required this.database,
    required this.integrated,
    required this.username,
    required this.rememberPassword,
  });
  final String server, port, database, username;
  final bool integrated, rememberPassword;
}

class _ConnectionFormResult {
  const _ConnectionFormResult({
    required this.server,
    required this.port,
    required this.database,
    required this.integrated,
    required this.username,
    required this.password,
    required this.rememberPassword,
  });
  final String server, port, database, username, password;
  final bool integrated, rememberPassword;

  String get connectionString {
    final endpoint = port.isEmpty ? server : server + ',' + port;
    final values = <String>[
      'Server=' + _quote(endpoint),
      'Database=' + _quote(database),
      if (integrated)
        'Integrated Security=true'
      else ...[
        'User Id=' + _quote(username),
        'Password=' + _quote(password),
      ],
    ];
    return values.join(';') + ';';
  }

  static String _quote(String value) => '"' + value.replaceAll('"', '""') + '"';
}

Future<String?> _saveConnection(_ConnectionFormResult result) async {
  try {
    final preferences = SharedPreferencesAsync();
    await preferences.setString('sql.server', result.server);
    await preferences.setString('sql.port', result.port);
    await preferences.setString('sql.database', result.database);
    await preferences.setBool('sql.integrated', result.integrated);
    await preferences.setString('sql.username', result.username);
    const secureStorage = FlutterSecureStorage();
    if (!result.integrated && result.rememberPassword) {
      await secureStorage.write(
        key: _passwordStorageKey,
        value: result.password,
      );
    } else {
      await secureStorage.delete(key: _passwordStorageKey);
    }
    return null;
  } catch (error) {
    return 'Подключение установлено, но настройки не удалось сохранить: $error';
  }
}

/// Диалог владеет контроллерами и освобождает их после закрывающей анимации.
class _ConnectionDialog extends StatefulWidget {
  const _ConnectionDialog({
    required this.initial,
    required this.initialPassword,
  });
  final _SavedConnection initial;
  final String initialPassword;

  @override
  State<_ConnectionDialog> createState() => _ConnectionDialogState();
}

class _ConnectionDialogState extends State<_ConnectionDialog> {
  late final TextEditingController _server,
      _port,
      _database,
      _username,
      _password;
  late bool _integrated, _rememberPassword;
  bool _testing = false, _testSucceeded = false;
  String? _testMessage;

  @override
  void initState() {
    super.initState();
    _server = TextEditingController(text: widget.initial.server);
    _port = TextEditingController(text: widget.initial.port);
    _database = TextEditingController(text: widget.initial.database);
    _username = TextEditingController(text: widget.initial.username);
    _password = TextEditingController(text: widget.initialPassword);
    _integrated = widget.initial.integrated;
    _rememberPassword = widget.initial.rememberPassword;
    // Restore settings after the dialog is already on screen.
    Future<void>.microtask(_restoreConnection);
  }

  Future<void> _restoreConnection() async {
    String? savedPassword;
    try {
      savedPassword = await const FlutterSecureStorage().read(
        key: _passwordStorageKey,
      );
    } catch (_) {
      // Secure storage may be unavailable in widget tests or unsupported hosts.
    }

    var server = widget.initial.server;
    var port = widget.initial.port;
    var database = widget.initial.database;
    var integrated = widget.initial.integrated;
    var username = widget.initial.username;
    try {
      final preferences = SharedPreferencesAsync();
      server = await preferences.getString('sql.server') ?? server;
      port = await preferences.getString('sql.port') ?? port;
      database = await preferences.getString('sql.database') ?? database;
      integrated = await preferences.getBool('sql.integrated') ?? integrated;
      username = await preferences.getString('sql.username') ?? username;
    } catch (_) {
      // Defaults keep the dialog usable when the platform store is unavailable.
    }

    if (!mounted) return;
    setState(() {
      // Do not overwrite values the user may already have started editing.
      if (_server.text == widget.initial.server) _server.text = server;
      if (_port.text == widget.initial.port) _port.text = port;
      if (_database.text == widget.initial.database) {
        _database.text = database;
      }
      if (_username.text == widget.initial.username) {
        _username.text = username;
      }
      _integrated = integrated;
      _rememberPassword = savedPassword != null;
      if (savedPassword != null && _password.text.isEmpty) {
        _password.text = savedPassword;
      }
    });
  }

  @override
  void dispose() {
    _server.dispose();
    _port.dispose();
    _database.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  _ConnectionFormResult _result() => _ConnectionFormResult(
    server: _server.text.trim(),
    port: _port.text.trim(),
    database: _database.text.trim(),
    integrated: _integrated,
    username: _username.text.trim(),
    password: _password.text,
    rememberPassword: _rememberPassword,
  );

  String? _validate() {
    if (_server.text.trim().isEmpty) return 'Укажи сервер SQL Server.';
    if (_database.text.trim().isEmpty) return 'Укажи имя базы данных.';
    if (_port.text.trim().isNotEmpty) {
      final value = int.tryParse(_port.text.trim());
      if (value == null || value < 1 || value > 65535) {
        return 'Порт должен быть числом от 1 до 65535.';
      }
    }
    if (!_integrated && _username.text.trim().isEmpty)
      return 'Укажи логин SQL Server.';
    if (!_integrated && _password.text.isEmpty)
      return 'Укажи пароль SQL Server.';
    if (_server.text.contains(r'\')) {
      return r'Именованные экземпляры (например, .\SQLEXPRESS) не поддерживаются. Укажи TCP-порт сервера.';
    }
    return null;
  }

  Future<void> _testConnection() async {
    final validation = _validate();
    if (validation != null) {
      setState(() {
        _testMessage = validation;
        _testSucceeded = false;
      });
      return;
    }
    setState(() {
      _testing = true;
      _testMessage = null;
    });
    final db = MssqlDatabase(
      SqlServerSettings(connectionString: _result().connectionString),
    );
    try {
      await db.connect();
      await db.testConnection();
      if (mounted)
        setState(() {
          _testSucceeded = true;
          _testMessage = 'Подключение успешно. Сервер и база доступны.';
        });
    } catch (error) {
      if (mounted)
        setState(() {
          _testSucceeded = false;
          _testMessage = error.toString();
        });
    } finally {
      await db.close();
      if (mounted) setState(() => _testing = false);
    }
  }

  Widget _field(
    TextEditingController controller,
    String label,
    String hint,
    String helper, {
    bool obscure = false,
    TextInputType? keyboardType,
  }) => TextField(
    controller: controller,
    obscureText: obscure,
    keyboardType: keyboardType,
    maxLines: 1,
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      helperText: helper,
      border: const OutlineInputBorder(),
    ),
    onChanged: (_) {
      if (_testMessage != null)
        setState(() {
          _testMessage = null;
          _testSucceeded = false;
        });
    },
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Подключение к SQL Server'),
    content: SizedBox(
      width: 620,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: _field(
                    _server,
                    'Сервер',
                    'localhost',
                    'Имя компьютера или IP. Например: localhost или 192.168.1.10',
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _field(
                    _port,
                    'Порт',
                    '1433',
                    'Необязательно. Пример: 1433',
                    keyboardType: TextInputType.number,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _field(
              _database,
              'База данных',
              'Medialog',
              'Имя базы с адресными таблицами. Например: Medialog',
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<bool>(
              initialValue: _integrated,
              decoration: const InputDecoration(
                labelText: 'Способ авторизации',
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(
                  value: true,
                  child: Text('Windows Authentication'),
                ),
                DropdownMenuItem(
                  value: false,
                  child: Text('SQL Server Authentication'),
                ),
              ],
              onChanged: (value) => setState(() {
                _integrated = value ?? true;
                _testMessage = null;
              }),
            ),
            const SizedBox(height: 8),
            if (_integrated)
              const Text(
                'Используется текущая учётная запись Windows. Она должна иметь разрешение на вход в SQL Server и доступ к выбранной базе.',
              )
            else ...[
              _field(
                _username,
                'Логин',
                'например, sa или medialog_user',
                'Имя пользователя, созданного в SQL Server.',
              ),
              const SizedBox(height: 8),
              _field(
                _password,
                'Пароль',
                'Введите пароль',
                'Пароль пользователя SQL Server.',
                obscure: true,
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _rememberPassword,
                onChanged: (value) =>
                    setState(() => _rememberPassword = value ?? false),
                title: const Text('Сохранить пароль на этом компьютере'),
                subtitle: const Text(
                  'Пароль будет храниться в защищённом хранилище Windows.',
                ),
                controlAffinity: ListTileControlAffinity.leading,
              ),
            ],
            const SizedBox(height: 8),
            const Text(
              r'Важно: формат сервера .\SQLEXPRESS напрямую не поддерживается. Для именованного экземпляра укажи его TCP-порт. Его можно узнать в SQL Server Configuration Manager.',
              style: TextStyle(fontSize: 12),
            ),
            if (_testMessage != null) ...[
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: SelectableText(
                      _testMessage!,
                      style: TextStyle(
                        color: _testSucceeded
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Копировать сообщение',
                    onPressed: () => Clipboard.setData(
                      ClipboardData(text: _testMessage!),
                    ),
                    icon: const Icon(Icons.copy),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _testing ? null : () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      OutlinedButton.icon(
        onPressed: _testing ? null : _testConnection,
        icon: _testing
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.wifi_tethering),
        label: const Text('Проверить подключение'),
      ),
      FilledButton(
        onPressed: _testing
            ? null
            : () {
                final validation = _validate();
                if (validation != null) {
                  setState(() {
                    _testMessage = validation;
                    _testSucceeded = false;
                  });
                  return;
                }
                Navigator.pop(context, _result());
              },
        child: const Text('Подключиться'),
      ),
    ],
  );
}
