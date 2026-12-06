import 'package:flutter/material.dart';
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
    final connectionString = await showDialog<String>(
      context: context,
      builder: (ctx) => const _ConnectionDialog(),
    );
    if (connectionString != null && connectionString.trim().isNotEmpty) {
      await _connect(connectionString.trim());
    }
  }

  Future<void> _connect(String connectionString) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final db = MssqlDatabase(
      SqlServerSettings(connectionString: connectionString),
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
      final old = _database;
      _database = db;
      _diagnostics = service;
      _summary = summary;
      _duplicates = [];
      _unmatched = [];
      _duplicateOffset = 0;
      _unmatchedOffset = 0;
      if (old != null) await old.close();
      if (mounted) setState(() => _busy = false);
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


/// Диалог владеет контроллером и освобождает его только после удаления
/// самого виджета, то есть после завершения анимации закрытия.
class _ConnectionDialog extends StatefulWidget {
  const _ConnectionDialog();

  @override
  State<_ConnectionDialog> createState() => _ConnectionDialogState();
}

class _ConnectionDialogState extends State<_ConnectionDialog> {
  late final TextEditingController _input;

  @override
  void initState() {
    super.initState();
    _input = TextEditingController();
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Подключение к SQL Server'),
    content: SizedBox(
      width: 520,
      child: TextField(
        controller: _input,
        obscureText: true,
        maxLines: 1,
        decoration: const InputDecoration(
          labelText: 'Строка подключения mssql_native',
          hintText: 'Server=...;Database=medialog;User Id=...;Password=...',
          border: OutlineInputBorder(),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _input.text),
        child: const Text('Подключиться'),
      ),
    ],
  );
}
