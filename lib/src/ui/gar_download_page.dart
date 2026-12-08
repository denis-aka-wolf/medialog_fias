import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:medialog_fias/medialog_fias.dart';

/// Загрузка XSD-схем и отдельных дельта-выпусков ГАР без SQL Server.
class GarDownloadPage extends StatefulWidget {
  const GarDownloadPage({super.key});

  @override
  State<GarDownloadPage> createState() => _GarDownloadPageState();
}

class _GarDownloadPageState extends State<GarDownloadPage> {
  static final Uri _schemaArchiveUri = Uri.https(
    'fias.nalog.ru',
    '/docs/gar_schemas.zip',
  );

  final _settings = AppSettingsService();
  final _catalog = FiasReleaseCatalogClient();

  List<FiasRelease> _deltaReleases = const [];
  String? _selectedDeltaId;
  GarSchemaArchiveResult? _schemas;
  DownloadedPackage? _schemaPackage;
  DownloadedPackage? _deltaPackage;
  PreparedImport? _deltaPrepared;
  ImportValidation? _deltaValidation;
  String? _error;
  String? _message;
  String? _downloadDirectory;
  int _received = 0;
  int? _total;
  bool _checking = false;
  bool _downloading = false;
  bool _processing = false;

  bool get _busy => _checking || _downloading || _processing;

  @override
  void initState() {
    super.initState();
    _loadDirectory();
  }

  Future<void> _loadDirectory() async {
    try {
      final root = await _settings.directory;
      final downloads = Directory(
        '${root.path}${Platform.pathSeparator}downloads',
      );
      await downloads.create(recursive: true);
      if (!mounted) return;
      setState(() => _downloadDirectory = downloads.path);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Не удалось подготовить каталог загрузок: $error');
    }
  }

  Future<void> _checkCatalog() async {
    setState(() {
      _checking = true;
      _error = null;
      _message = 'Получение списка выпусков ФНС...';
      _deltaPackage = null;
      _deltaPrepared = null;
      _deltaValidation = null;
    });
    try {
      final latest = await _catalog.findLatestRelease();
      final history = await _catalog.findReleaseHistory();
      final deltas = history
          .where((release) => release.deltaDownloadUri != null)
          .toList()
        ..sort((a, b) => b.publishedAt.compareTo(a.publishedAt));
      final recentDeltas = deltas.take(20).toList();
      if (!mounted) return;
      setState(() {
        _deltaReleases = recentDeltas;
        _selectedDeltaId = recentDeltas.any((item) => item.id == _selectedDeltaId)
            ? _selectedDeltaId
            : (deltas.isEmpty ? null : deltas.first.id);
        _message = latest == null
            ? 'Каталог ФНС доступен, но последний выпуск не найден.'
            : 'Последний выпуск: ${latest.version} (VersionId ${latest.id}). '
                'В истории найдено дельт: ${deltas.length}. '
                'Показаны последние ${recentDeltas.length}.';
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  FiasArchiveDownloader _downloader({
    required Directory downloads,
    required int maxBytes,
    Duration timeout = const Duration(minutes: 30),
  }) => FiasArchiveDownloader(
    catalog: _catalog,
    storageDirectory: downloads,
    maxDownloadBytes: maxBytes,
    timeout: timeout,
    progress: (received, total) {
      if (!mounted) return;
      setState(() {
        _received = received;
        _total = total;
      });
    },
  );

  Future<void> _downloadSchemas() async {
    final path = _downloadDirectory;
    if (path == null) return;

    setState(() {
      _downloading = true;
      _processing = false;
      _error = null;
      _message = 'Загрузка официального архива XSD-схем ГАР...';
      _received = 0;
      _total = null;
      _schemas = null;
    });

    try {
      final downloads = Directory(path);
      final schemaRelease = FiasRelease(
        id: 'gar-schemas',
        version: 'XSD-схемы ГАР',
        publishedAt: DateTime.utc(2020, 1, 1),
        downloadUri: _schemaArchiveUri,
        isDelta: false,
      );
      final package = await _downloader(
        downloads: downloads,
        maxBytes: 512 * 1024 * 1024,
        timeout: const Duration(minutes: 10),
      ).download(schemaRelease);

      if (!mounted) return;
      setState(() {
        _schemaPackage = package;
        _downloading = false;
        _processing = true;
        _message = 'Архив схем скачан. Проверка и распаковка XSD...';
      });

      final root = Directory(
        '${downloads.parent.path}${Platform.pathSeparator}schemas',
      );
      final result = await GarSchemaArchiveProcessor().extract(
        package,
        destination: root,
      );
      if (!mounted) return;
      setState(() {
        _schemas = result;
        _message = 'Схемы распакованы. Найдено XSD-файлов: ${result.xsdFileCount}.';
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) {
        setState(() {
          _downloading = false;
          _processing = false;
        });
      }
    }
  }

  Future<void> _downloadDelta() async {
    final path = _downloadDirectory;
    final id = _selectedDeltaId;
    if (path == null || id == null) return;

    final matches = _deltaReleases.where((item) => item.id == id);
    final release = matches.isEmpty ? null : matches.first;
    if (release == null || release.deltaDownloadUri == null) {
      setState(() => _error = 'Для выбранного выпуска ФНС не опубликовала дельту.');
      return;
    }

    setState(() {
      _downloading = true;
      _processing = false;
      _error = null;
      _message = 'Загрузка дельты ${release.version}...';
      _received = 0;
      _total = null;
      _deltaPackage = null;
      _deltaPrepared = null;
      _deltaValidation = null;
    });

    try {
      final downloads = Directory(path);
      final deltaRelease = release.forDeltaDownload();
      final package = await _downloader(
        downloads: downloads,
        maxBytes: 20 * 1024 * 1024 * 1024,
      ).download(deltaRelease);

      if (!mounted) return;
      setState(() {
        _deltaPackage = package;
        _downloading = false;
        _processing = true;
        _message = 'Дельта скачана. Распаковка и проверка XML...';
      });

      final staging = Directory(
        '${downloads.parent.path}${Platform.pathSeparator}delta_staging',
      );
      final processor = FiasZipPackageProcessor(stagingDirectory: staging);
      final prepared = await processor.prepare(deltaRelease, package);
      final validation = await processor.validate(prepared);
      if (!mounted) return;
      setState(() {
        _deltaPrepared = prepared;
        _deltaValidation = validation;
        _message = validation.isValid
            ? 'Дельта распакована. Структурная проверка завершена.'
            : 'Дельта обработана, но проверка выявила ошибки.';
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) {
        setState(() {
          _downloading = false;
          _processing = false;
        });
      }
    }
  }

  String _formatBytes(int bytes) {
    const units = ['Б', 'КБ', 'МБ', 'ГБ', 'ТБ'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(unit == 0 ? 0 : 2)} ${units[unit]}';
  }

  Widget _packageInfo(DownloadedPackage package) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SelectableText(package.filePath),
      Text('Размер: ${_formatBytes(package.byteLength)}'),
      SelectableText('SHA-256: ${package.sha256}'),
    ],
  );

  Widget _validationInfo(PreparedImport prepared, ImportValidation validation) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Каталог staging: ${prepared.directoryPath}'),
          Text('XML-файлов: ${prepared.rowCounts.length}'),
          Text(
            'Записей верхнего уровня: ${prepared.rowCounts.values.fold<int>(0, (a, b) => a + b)}',
          ),
          for (final entry in prepared.rowCounts.entries)
            Text('${entry.key}: ${entry.value}'),
          const SizedBox(height: 8),
          Text(
            validation.isValid ? 'Проверка пройдена' : 'Ошибки проверки',
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: validation.isValid
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.error,
            ),
          ),
          for (final error in validation.errors) Text('Ошибка: $error'),
          for (final warning in validation.warnings)
            Text('Предупреждение: $warning'),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final progress = _total != null && _total! > 0
        ? (_received / _total!).clamp(0.0, 1.0)
        : null;

    return Scaffold(
      appBar: AppBar(title: const Text('Загрузка ГАР')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Здесь загружаются XSD-схемы и отдельные дельта-выпуски ГАР. '
                'Полная выгрузка не скачивается. SQL Server не используется, '
                'таблицы Medialog не читаются и не изменяются. Дельта только '
                'распаковывается и проверяется, но не применяется к базе.',
              ),
            ),
          ),
          const SizedBox(height: 12),
          _section(
            'Каталог выпусков ФНС',
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_message != null) Text(_message!),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _busy ? null : _checkCatalog,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Получить список дельт ФНС'),
                ),
                if (_deltaReleases.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text('Выбери выпуск для загрузки дельты:'),
                  DropdownButton<String>(
                    isExpanded: true,
                    value: _selectedDeltaId,
                    items: [
                      for (final release in _deltaReleases.take(20))
                        DropdownMenuItem(
                          value: release.id,
                          child: Text(
                            '${release.version}  •  VersionId ${release.id}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: _busy
                        ? null
                        : (value) => setState(() {
                            _selectedDeltaId = value;
                            _deltaPackage = null;
                            _deltaPrepared = null;
                            _deltaValidation = null;
                          }),
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: _busy || _selectedDeltaId == null
                        ? null
                        : _downloadDelta,
                    icon: const Icon(Icons.download),
                    label: const Text('Скачать выбранную дельту и проверить'),
                  ),
                ] else if (!_checking) ...[
                  const Text('Список дельт ещё не загружен или дельты не найдены.'),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          _section(
            'XSD-схемы ГАР',
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Схемы загружаются отдельным архивом с официального сайта ФНС. '
                  'После проверки ZIP файлы XSD распаковываются в каталог schemas.',
                ),
                const SizedBox(height: 8),
                SelectableText(_schemaArchiveUri.toString()),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _busy || _downloadDirectory == null
                      ? null
                      : _downloadSchemas,
                  icon: const Icon(Icons.description),
                  label: const Text('Скачать и распаковать XSD-схемы'),
                ),
                if (_schemaPackage != null) ...[
                  const Divider(),
                  _packageInfo(_schemaPackage!),
                ],
                if (_schemas != null) ...[
                  const SizedBox(height: 8),
                  Text('Распаковано XSD-файлов: ${_schemas!.xsdFileCount}'),
                  SelectableText(_schemas!.directoryPath),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          _section(
            'Ход операции',
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_busy) ...[
                  LinearProgressIndicator(value: progress),
                  const SizedBox(height: 8),
                  Text(
                    _downloading
                        ? 'Получено: ${_formatBytes(_received)}'
                              '${_total == null ? "" : " из ${_formatBytes(_total!)}"}'
                        : 'Выполняется распаковка и проверка...',
                  ),
                ],
                if (_deltaPackage != null) ...[
                  _packageInfo(_deltaPackage!),
                  const Divider(),
                ],
                if (_deltaPrepared != null && _deltaValidation != null)
                  _validationInfo(_deltaPrepared!, _deltaValidation!),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  SelectableText(
                    _error!,
                    style: TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                ],
                if (_downloadDirectory != null) ...[
                  const SizedBox(height: 8),
                  const Text('Каталог загрузок:'),
                  SelectableText(_downloadDirectory!),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _section(String title, Widget child) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          child,
        ],
      ),
    ),
  );
}
