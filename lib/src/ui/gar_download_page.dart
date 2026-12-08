import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:medialog_fias/medialog_fias.dart';

/// Ручная загрузка полной выгрузки ГАР без подключения к SQL Server.
class GarDownloadPage extends StatefulWidget {
  const GarDownloadPage({super.key});

  @override
  State<GarDownloadPage> createState() => _GarDownloadPageState();
}

class _GarDownloadPageState extends State<GarDownloadPage> {
  final _settings = AppSettingsService();
  FiasRelease? _release;
  DownloadedPackage? _package;
  PreparedImport? _prepared;
  ImportValidation? _validation;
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
      setState(
        () => _error = 'Не удалось подготовить каталог загрузок: $error',
      );
    }
  }

  Future<void> _checkCatalog() async {
    setState(() {
      _checking = true;
      _error = null;
      _message = null;
      _package = null;
      _prepared = null;
      _validation = null;
    });
    try {
      final release = await FiasReleaseCatalogClient().findLatestRelease();
      if (!mounted) return;
      setState(() {
        _release = release;
        _message = release == null
            ? 'Каталог ФНС доступен, но выпуск не найден.'
            : 'Последний выпуск получен из каталога ФНС.';
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _downloadAndInspect() async {
    final release = _release;
    final directoryPath = _downloadDirectory;
    if (release == null || directoryPath == null) return;

    late final FiasRelease fullRelease;
    try {
      fullRelease = release.forFullDownload();
    } catch (error) {
      setState(() => _error = error.toString());
      return;
    }

    setState(() {
      _downloading = true;
      _processing = false;
      _error = null;
      _message = 'Загрузка полной выгрузки...';
      _received = 0;
      _total = null;
      _package = null;
      _prepared = null;
      _validation = null;
    });

    try {
      final downloads = Directory(directoryPath);
      final downloader = FiasArchiveDownloader(
        catalog: FiasReleaseCatalogClient(),
        storageDirectory: downloads,
        progress: (received, total) {
          if (!mounted) return;
          setState(() {
            _received = received;
            _total = total;
          });
        },
      );
      final package = await downloader.download(fullRelease);
      if (!mounted) return;
      setState(() {
        _package = package;
        _downloading = false;
        _processing = true;
        _message = 'Архив скачан. Распаковка и проверка XML...';
      });

      final staging = Directory(
        '${downloads.parent.path}${Platform.pathSeparator}staging',
      );
      final processor = FiasZipPackageProcessor(stagingDirectory: staging);
      final prepared = await processor.prepare(fullRelease, package);
      final validation = await processor.validate(prepared);
      if (!mounted) return;
      setState(() {
        _prepared = prepared;
        _validation = validation;
        _message = validation.isValid
            ? 'Архив распакован. Структурная проверка завершена.'
            : 'Архив обработан, но проверка выявила ошибки.';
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

  @override
  Widget build(BuildContext context) {
    final release = _release;
    final package = _package;
    final prepared = _prepared;
    final validation = _validation;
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
                'Загрузка выполняется независимо от SQL Server. Архивы и '
                'подготовленные XML/JSONL сохраняются локально. Таблицы '
                'Medialog не читаются и не изменяются.',
              ),
            ),
          ),
          const SizedBox(height: 12),
          _section(
            'Каталог ФНС',
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (release == null)
                  const Text('Последний выпуск ещё не запрашивался.')
                else ...[
                  Text('Версия: ${release.version}'),
                  Text('VersionId: ${release.id}'),
                  Text('Дата: ${release.publishedAt.toLocal()}'),
                  Text(
                    'Полная выгрузка: ${release.fullDownloadUri == null ? "не опубликована" : "доступна"}',
                  ),
                  Text(
                    'Дельта: ${release.deltaDownloadUri == null ? "не опубликована" : "доступна"}',
                  ),
                ],
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _busy ? null : _checkCatalog,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Проверить каталог ФНС'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _section(
            'Локальное хранилище',
            SelectableText(_downloadDirectory ?? 'Определение каталога...'),
          ),
          const SizedBox(height: 12),
          _section(
            'Загрузка и обработка',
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
                        : 'Выполняется распаковка и проверка XML...',
                  ),
                ],
                if (_message != null) Text(_message!),
                if (package != null) ...[
                  const SizedBox(height: 8),
                  Text('ZIP: ${package.filePath}'),
                  Text('Размер: ${_formatBytes(package.byteLength)}'),
                  SelectableText('SHA-256: ${package.sha256}'),
                ],
                if (prepared != null) ...[
                  const Divider(),
                  Text('Каталог staging: ${prepared.directoryPath}'),
                  Text('XML-файлов: ${prepared.rowCounts.length}'),
                  Text(
                    'Записей верхнего уровня: ${prepared.rowCounts.values.fold<int>(0, (a, b) => a + b)}',
                  ),
                  for (final entry in prepared.rowCounts.entries)
                    Text('${entry.key}: ${entry.value}'),
                ],
                if (validation != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    validation.isValid
                        ? 'Проверка пройдена'
                        : 'Ошибки проверки',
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
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  SelectableText(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed:
                      _busy || release == null || _downloadDirectory == null
                      ? null
                      : _downloadAndInspect,
                  icon: const Icon(Icons.download),
                  label: const Text('Скачать полную выгрузку и проверить'),
                ),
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
