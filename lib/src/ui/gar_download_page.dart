import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:medialog_fias/medialog_fias.dart';
import 'package:path/path.dart' as p;

/// Экран локального хранилища и загрузки дельта-выпусков ГАР.
class GarDownloadPage extends StatefulWidget {
  const GarDownloadPage({super.key});

  @override
  State<GarDownloadPage> createState() => _GarDownloadPageState();
}

class _GarDownloadPageState extends State<GarDownloadPage>
    with SingleTickerProviderStateMixin {
  final _settings = AppSettingsService();
  final _catalog = FiasReleaseCatalogClient();
  late final TabController _tabs;

  List<_StorageArea> _storageAreas = const [];
  List<FiasRelease> _deltaReleases = const [];
  Map<String, _LocalDeltaArchive> _localDeltaArchives = const {};
  Map<String, _LocalDeltaArchive> _localFullArchives = const {};
  List<_LocalDeltaArchive> _localArchivesOutsideCatalog = const [];
  final Map<String, int?> _remoteDeltaSizes = {};
  final Map<String, int?> _remoteFullSizes = {};
  final Map<String, DownloadedPackage> _fullPackages = {};
  String? _activeReleaseId;
  String? _operationStatus;
  DownloadedPackage? _deltaPackage;
  PreparedImport? _deltaPrepared;
  ImportValidation? _deltaValidation;
  String? _error;
  String? _message;
  String? _rootDirectory;
  int _received = 0;
  int? _total;
  bool _checking = false;
  bool _downloading = false;
  bool _fullDownloading = false;
  bool _processing = false;
  bool _scanning = false;

  bool get _busy => _checking || _downloading || _fullDownloading || _processing;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    _initializeStorage();
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _initializeStorage() async {
    try {
      final root = await _settings.directory;
      if (!mounted) return;
      setState(() => _rootDirectory = root.path);
      await _refreshStorage();
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Не удалось определить хранилище: $error');
      }
    }
  }

  Future<void> _refreshStorage() async {
    if (_scanning) return;
    setState(() => _scanning = true);
    try {
      final root = Directory(
        _rootDirectory ?? (await _settings.directory).path,
      );
      final candidates = <({String title, Directory directory, bool source})>[
        (
          title: 'Архивы загрузок',
          directory: Directory(p.join(root.path, 'downloads')),
          source: false,
        ),
        (
          title: 'Распакованные XSD-схемы',
          directory: Directory(p.join(root.path, 'schemas')),
          source: false,
        ),
        (
          title: 'Полные архивы ГАР',
          directory: Directory(p.join(root.path, 'full_downloads')),
          source: false,
        ),
        (
          title: 'Дельты и промежуточные данные',
          directory: Directory(p.join(root.path, 'delta_staging')),
          source: false,
        ),
      ];

      // docs/schemas — исходный каталог репозитория. В установленной сборке
      // он может отсутствовать, поэтому проверяем его наличие.
      final repositorySchemas = Directory(
        p.join(Directory.current.path, 'docs', 'schemas'),
      );
      if (await repositorySchemas.exists()) {
        candidates.add((
          title: 'Исходные схемы проекта (docs/schemas)',
          directory: repositorySchemas,
          source: true,
        ));
      }

      final areas = <_StorageArea>[];
      for (final candidate in candidates) {
        final files = <_StorageFile>[];
        if (await candidate.directory.exists()) {
          await for (final entity in candidate.directory.list(
            recursive: true,
            followLinks: false,
          )) {
            if (entity is! File) continue;
            try {
              final stat = await entity.stat();
              files.add(
                _StorageFile(
                  name: p.basename(entity.path),
                  path: entity.path,
                  bytes: stat.size,
                  modified: stat.modified,
                ),
              );
            } on FileSystemException {
              // Файл мог стать недоступен во время сканирования.
            }
          }
        }
        files.sort((a, b) => b.modified.compareTo(a.modified));
        areas.add(
          _StorageArea(
            title: candidate.title,
            path: candidate.directory.path,
            files: files,
            isSource: candidate.source,
          ),
        );
      }
      if (!mounted) return;
      await _scanLocalDeltaArchives(root);
      await _scanLocalFullArchives(root);
      if (!mounted) return;
      setState(() => _storageAreas = areas);
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Не удалось просканировать хранилище: $error');
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _scanLocalDeltaArchives(Directory root) async {
    final downloads = Directory(p.join(root.path, 'downloads'));
    final byRelease = <String, _LocalDeltaArchive>{};
    final outsideCatalog = <_LocalDeltaArchive>[];
    if (await downloads.exists()) {
      final files = <_LocalDeltaArchive>[];
      await for (final entity in downloads.list(followLinks: false)) {
        if (entity is! File || !entity.path.toLowerCase().endsWith('.zip')) {
          continue;
        }
        final name = p.basename(entity.path);
        final match = RegExp(r'^(\d+)_([a-fA-F0-9]{16})\.zip$')
            .firstMatch(name);
        if (match == null) continue;
        try {
          final stat = await entity.stat();
          files.add(
            _LocalDeltaArchive(
              releaseId: match.group(1)!,
              file: entity,
              bytes: stat.size,
              modified: stat.modified,
            ),
          );
        } on FileSystemException {
          // Файл мог исчезнуть во время сканирования.
        }
      }
      files.sort((a, b) => b.modified.compareTo(a.modified));
      for (final archive in files) {
        byRelease.putIfAbsent(archive.releaseId, () => archive);
      }
    }
    final catalogIds = _deltaReleases.map((release) => release.id).toSet();
    for (final archive in byRelease.values) {
      if (!catalogIds.contains(archive.releaseId)) {
        outsideCatalog.add(archive);
      }
    }
    if (!mounted) return;
    setState(() {
      _localDeltaArchives = byRelease;
      _localArchivesOutsideCatalog = outsideCatalog;
    });
  }

  Future<void> _scanLocalFullArchives(Directory root) async {
    final directory = Directory(p.join(root.path, 'full_downloads'));
    final archives = <String, _LocalDeltaArchive>{};
    if (await directory.exists()) {
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File || !entity.path.toLowerCase().endsWith('.zip')) {
          continue;
        }
        final match = RegExp(r'^(\\d+)_([a-fA-F0-9]{16})\\.zip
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
      final deltas =
          history.where((release) => release.deltaDownloadUri != null).toList()
            ..sort((a, b) => b.publishedAt.compareTo(a.publishedAt));
      if (!mounted) return;
      setState(() {
        _deltaReleases = deltas;
        _message = latest == null
            ? 'Последний выпуск в каталоге не найден.'
            : 'Последний выпуск: ${latest.version} (VersionId ${latest.id}). В каталоге найдено дельт: ${deltas.length}.';
      });
      await _scanLocalDeltaArchives(Directory(_rootDirectory!));
      await _scanLocalFullArchives(Directory(_rootDirectory!));
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  FiasArchiveDownloader _downloader({
    required Directory downloads,
    required int maxBytes,
  }) => FiasArchiveDownloader(
    catalog: _catalog,
    storageDirectory: downloads,
    maxDownloadBytes: maxBytes,
    timeout: const Duration(minutes: 30),
    progress: (received, total) {
      if (!mounted) return;
      setState(() {
        _received = received;
        _total = total;
      });
    },
  );

  Future<void> _downloadDelta(FiasRelease release) async {
    final root = _rootDirectory;
    if (root == null) return;
    if (release.deltaDownloadUri == null) {
      setState(
        () => _error = 'Для выбранного выпуска ФНС не опубликовала дельту.',
      );
      return;
    }

    setState(() {
      _downloading = true;
      _processing = false;
      _error = null;
      _activeReleaseId = release.id;
      _operationStatus = 'Загрузка дельты ${release.version}';
      _message = 'Загрузка дельты ${release.version}...';
      _received = 0;
      _total = null;
      _deltaPackage = null;
      _deltaPrepared = null;
      _deltaValidation = null;
    });

    try {
      final downloads = Directory(p.join(root, 'downloads'));
      final deltaRelease = release.forDeltaDownload();
      final package = await _downloader(
        downloads: downloads,
        maxBytes: 20 * 1024 * 1024 * 1024,
      ).download(deltaRelease);
      await _scanLocalDeltaArchives(Directory(root));

      if (!mounted) return;
      setState(() {
        _deltaPackage = package;
        _downloading = false;
        _processing = true;
        _operationStatus = 'Дельта скачана. Распаковка XML-файлов и подготовка записей';
        _message = 'Дельта скачана. Распаковка и проверка XML...';
      });

      final staging = Directory(p.join(root, 'delta_staging'));
      final processor = FiasZipPackageProcessor(stagingDirectory: staging);
      final prepared = await processor.prepare(deltaRelease, package);
      final validation = await processor.validate(prepared);
      if (!mounted) return;
      setState(() {
        _deltaPrepared = prepared;
        _deltaValidation = validation;
        _operationStatus = validation.isValid
            ? 'Распаковка и структурная проверка завершены'
            : 'Проверка завершена с ошибками';
        _message = validation.isValid
            ? 'Дельта распакована. Структурная проверка завершена.'
            : 'Проверка дельты выявила ошибки.';
      });
      await _refreshStorage();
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

  Future<void> _downloadFull(FiasRelease release) async {
    final root = _rootDirectory;
    if (root == null || release.fullDownloadUri == null) return;
    final size = _remoteFullSizes[release.id];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Скачать полную выгрузку ГАР?'),
        content: Text(
          'Полный архив значительно больше дельты. '
          '${size == null ? 'Сервер не сообщил размер файла. ' : 'Размер: ${_formatBytes(size)}. '}'
          'Проверьте свободное место на диске. Архив будет сохранён отдельно, '
          'без распаковки и применения к базе данных.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Скачать')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _fullDownloading = true;
      _activeReleaseId = release.id;
      _operationStatus = 'Загрузка полной выгрузки ${release.version}';
      _received = 0;
      _total = size;
      _error = null;
    });
    try {
      final package = await _downloader(
        downloads: Directory(p.join(root, 'full_downloads')),
        maxBytes: 100 * 1024 * 1024 * 1024,
      ).download(release.forFullDownload());
      if (!mounted) return;
      setState(() {
        _fullPackages[release.id] = package;
        _operationStatus = 'Полный архив скачан и проверен по SHA-256';
      });
      await _scanLocalFullArchives(Directory(root));
      await _refreshStorage();
    } catch (error) {
      if (mounted) setState(() {
        _operationStatus = 'Загрузка полного архива завершилась ошибкой';
        _error = error.toString();
      });
    } finally {
      if (mounted) setState(() => _fullDownloading = false);
    }
  }

  Future<void> _deleteDeltaArchive(_LocalDeltaArchive archive) async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Удалить ZIP-архив?'),
        content: Text(
          'Будет удалён только файл ${p.basename(archive.file.path)}. '
          'Распакованные данные и результаты проверки в Staging останутся без изменений.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Удалить')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await archive.file.delete();
      if (_deltaPackage?.filePath == archive.file.path) {
        _deltaPackage = null;
      }
      if (mounted) {
        setState(() {
          _operationStatus = 'ZIP-архив удалён. Staging сохранён.';
          _message = 'Локальный ZIP-архив удалён.';
        });
        await _scanLocalDeltaArchives(Directory(_rootDirectory!));
        await _refreshStorage();
      }
    } catch (error) {
      if (mounted) setState(() => _error = 'Не удалось удалить архив: $error');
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

  String _formatDate(DateTime value) {
    final local = value.toLocal();
    return '${local.day.toString().padLeft(2, '0')}.${local.month.toString().padLeft(2, '0')}.${local.year} ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _copyPath(String path) async {
    await Clipboard.setData(ClipboardData(text: path));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Путь скопирован')));
    }
  }

  Widget _storageTab() {
    final managed = _storageAreas.where((area) => !area.isSource).toList();
    final totalBytes = managed.fold<int>(
      0,
      (sum, area) => sum + area.totalBytes,
    );
    final totalFiles = managed.fold<int>(
      0,
      (sum, area) => sum + area.files.length,
    );

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Локальное хранилище',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                SelectableText(_rootDirectory ?? 'Определение каталога...'),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: _metric('Занято', _formatBytes(totalBytes)),
                    ),
                    Expanded(child: _metric('Файлов', totalFiles.toString())),
                    Expanded(
                      child: _metric('Разделов', managed.length.toString()),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Align(
                  alignment: Alignment.centerRight,
                  child: OutlinedButton.icon(
                    onPressed: _scanning ? null : _refreshStorage,
                    icon: _scanning
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh),
                    label: const Text('Обновить сведения'),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        for (final area in _storageAreas) _storageAreaCard(area),
        const SizedBox(height: 12),
        const Card(
          child: Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Размеры вычисляются по фактическим файлам на диске. '
              'Сканирование ничего не удаляет и не изменяет. Пустые разделы '
              'тоже отображаются, чтобы было понятно, куда сохраняются данные.',
            ),
          ),
        ),
      ],
    );
  }

  Widget _metric(String label, String value) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: Theme.of(context).textTheme.labelMedium),
      const SizedBox(height: 4),
      Text(value, style: Theme.of(context).textTheme.titleLarge),
    ],
  );

  Widget _storageAreaCard(_StorageArea area) {
    final latest = area.files.isEmpty ? null : area.files.first.modified;
    return Card(
      child: ExpansionTile(
        leading: Icon(
          area.isSource ? Icons.folder_copy_outlined : Icons.folder_outlined,
        ),
        title: Text(area.title),
        subtitle: Text(
          '${area.files.length} файлов • ${_formatBytes(area.totalBytes)}${area.isSource ? '\nИсходный каталог репозитория' : '\nЛокальное хранилище приложения'}',
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: SelectableText(area.path)),
              IconButton(
                tooltip: 'Копировать путь',
                onPressed: () => _copyPath(area.path),
                icon: const Icon(Icons.copy),
              ),
            ],
          ),
          if (latest != null)
            Text('Последнее изменение: ${_formatDate(latest)}'),
          if (area.files.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Файлов пока нет'),
              ),
            )
          else ...[
            const Divider(),
            for (final file in area.files.take(30))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  file.name.toLowerCase().endsWith('.zip')
                      ? Icons.archive_outlined
                      : file.name.toLowerCase().endsWith('.xsd')
                      ? Icons.description_outlined
                      : Icons.insert_drive_file_outlined,
                ),
                title: Text(
                  file.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text('${_formatDate(file.modified)}\n${file.path}'),
                isThreeLine: true,
                trailing: Text(_formatBytes(file.bytes)),
              ),
            if (area.files.length > 30)
              Text('Показаны первые 30 из ${area.files.length} файлов.'),
          ],
        ],
      ),
    );
  }

  Widget _deltaReleaseTile(FiasRelease release) {
    final local = _localDeltaArchives[release.id];
    final fullLocal = _localFullArchives[release.id];
    final downloaded = local != null && local.bytes > 0;
    final fullDownloaded = fullLocal != null && fullLocal.bytes > 0;
    final active = _activeReleaseId == release.id && _busy;
    final package = _deltaPackage?.filePath == local?.file.path ? _deltaPackage : null;
    final fullPackage = _fullPackages[release.id];
    final deltaSize = _remoteDeltaSizes[release.id];
    final fullSize = _remoteFullSizes[release.id];
    final date = _formatDate(release.publishedAt);

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ExpansionTile(
        key: ValueKey('release-${release.id}'),
        initiallyExpanded: active,
        onExpansionChanged: (expanded) {
          if (expanded && !_remoteDeltaSizes.containsKey(release.id)) {
            _loadRemoteSizes(release);
          }
        },
        leading: Icon(
          downloaded ? Icons.check_circle : Icons.cloud_download_outlined,
          color: downloaded
              ? Theme.of(context).colorScheme.primary
              : Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        title: Text(release.version),
        subtitle: Text(
          'VersionId ${release.id} · $date\\n'
          '${downloaded ? 'Дельта скачана: ${_formatBytes(local.bytes)}' : 'Дельта ещё не скачана'}'
          '${fullDownloaded ? ' · Полный архив: ${_formatBytes(fullLocal.bytes)}' : ''}',
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(),
          Text('Дельта', style: Theme.of(context).textTheme.titleSmall),
          Text('Размер на сервере: ${deltaSize == null ? 'не определён' : _formatBytes(deltaSize)}'),
          if (local != null) ...[
            Text('Архив: ${p.basename(local.file.path)}'),
            Text('Размер на диске: ${_formatBytes(local.bytes)}'),
            SelectableText('Местоположение: ${local.file.path}'),
            if (package != null) SelectableText('SHA-256: ${package.sha256}'),
          ],
          if (active) ...[
            const SizedBox(height: 8),
            Text(_operationStatus ?? 'Выполняется операция...'),
            LinearProgressIndicator(
              value: _total != null && _total! > 0
                  ? (_received / _total!).clamp(0.0, 1.0)
                  : null,
            ),
            const SizedBox(height: 4),
            Text(
              'Получено: ${_formatBytes(_received)}'
              '${_total == null ? '' : ' из ${_formatBytes(_total!)}'}',
            ),
          ],
          if (_deltaPrepared?.release.id == release.id && _deltaValidation != null) ...[
            const Divider(),
            SelectableText('Staging: ${_deltaPrepared!.directoryPath}'),
            Text('XML-файлов: ${_deltaPrepared!.rowCounts.length}'),
            Text('Записей верхнего уровня: ${_deltaPrepared!.rowCounts.values.fold<int>(0, (a, b) => a + b)}'),
            for (final entry in _deltaPrepared!.rowCounts.entries)
              Text('${entry.key}: ${entry.value}'),
            const SizedBox(height: 8),
            Text(
              _deltaValidation!.isValid ? 'Проверка пройдена' : 'Ошибки проверки',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: _deltaValidation!.isValid
                    ? Theme.of(context).colorScheme.primary
                    : Theme.of(context).colorScheme.error,
              ),
            ),
            for (final error in _deltaValidation!.errors) Text('Ошибка: $error'),
            for (final warning in _deltaValidation!.warnings) Text('Предупреждение: $warning'),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!downloaded)
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : () => _downloadDelta(release),
                  icon: const Icon(Icons.download),
                  label: const Text('Скачать дельту'),
                )
              else
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _deleteDeltaArchive(local),
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Удалить ZIP'),
                ),
              if (release.fullDownloadUri != null && !fullDownloaded)
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _downloadFull(release),
                  icon: const Icon(Icons.download_for_offline_outlined),
                  label: const Text('Скачать полный архив'),
                ),
            ],
          ),
          if (release.fullDownloadUri != null) ...[
            const Divider(),
            Text('Полная выгрузка', style: Theme.of(context).textTheme.titleSmall),
            Text('Размер на сервере: ${fullSize == null ? 'не определён' : _formatBytes(fullSize)}'),
            if (fullLocal != null) ...[
              Text('Архив: ${p.basename(fullLocal.file.path)}'),
              Text('Размер на диске: ${_formatBytes(fullLocal.bytes)}'),
              SelectableText('Местоположение: ${fullLocal.file.path}'),
            ],
            if (fullPackage != null) SelectableText('SHA-256: ${fullPackage.sha256}'),
            if (fullDownloaded)
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _deleteDeltaArchive(fullLocal),
                icon: const Icon(Icons.delete_outline),
                label: const Text('Удалить полный ZIP'),
              ),
          ],
          if (_error != null && _activeReleaseId == release.id) ...[
            const SizedBox(height: 8),
            SelectableText(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ],
      ),
    );
  }

  Widget _updatesTab() {
    final progress = _total != null && _total! > 0
        ? (_received / _total!).clamp(0.0, 1.0)
        : null;

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Card(
          child: Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Здесь можно проверить каталог ФНС и скачать отдельную дельту. '
              'Полная выгрузка не скачивается. SQL Server не используется. '
              'Дельта распаковывается и проверяется, но пока не применяется к базе.',
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Каталог выпусков ФНС',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (_message != null) ...[
                  const SizedBox(height: 8),
                  Text(_message!),
                ],
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _busy ? null : _checkCatalog,
                  icon: const Icon(Icons.cloud_sync_outlined),
                  label: const Text('Проверить наличие обновлений'),
                ),
                if (_deltaReleases.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      const Expanded(child: Text('Дельта-выпуски')),
                      Text('${_deltaReleases.length} в каталоге'),
                    ],
                  ),
                  const SizedBox(height: 8),
                  for (final release in _deltaReleases)
                    _deltaReleaseTile(release),
                ] else if (!_checking) ...[
                  const Text(
                    'Сначала проверь каталог ФНС, чтобы получить список дельт.',
                  ),
                ],
                if (_localArchivesOutsideCatalog.isNotEmpty) ...[
                  const Divider(height: 28),
                  Text(
                    'Локальные архивы вне текущего каталога',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  for (final archive in _localArchivesOutsideCatalog)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.inventory_2_outlined),
                      title: Text('VersionId ${archive.releaseId}'),
                      subtitle: Text(
                        '${p.basename(archive.file.path)} · ${_formatBytes(archive.bytes)}',
                      ),
                      trailing: IconButton(
                        tooltip: 'Удалить ZIP',
                        onPressed: _busy ? null : () => _deleteDeltaArchive(archive),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),

      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Данные ГАР'),
      bottom: TabBar(
        controller: _tabs,
        tabs: const [
          Tab(icon: Icon(Icons.storage_outlined), text: 'Локальные данные'),
          Tab(icon: Icon(Icons.cloud_download_outlined), text: 'Обновления'),
        ],
      ),
    ),
    body: TabBarView(
      controller: _tabs,
      children: [_storageTab(), _updatesTab()],
    ),
  );
}

class _LocalDeltaArchive {
  const _LocalDeltaArchive({
    required this.releaseId,
    required this.file,
    required this.bytes,
    required this.modified,
  });

  final String releaseId;
  final File file;
  final int bytes;
  final DateTime modified;
}

class _StorageArea {
  const _StorageArea({
    required this.title,
    required this.path,
    required this.files,
    required this.isSource,
  });

  final String title;
  final String path;
  final List<_StorageFile> files;
  final bool isSource;

  int get totalBytes => files.fold<int>(0, (sum, file) => sum + file.bytes);
}

class _StorageFile {
  const _StorageFile({
    required this.name,
    required this.path,
    required this.bytes,
    required this.modified,
  });

  final String name;
  final String path;
  final int bytes;
  final DateTime modified;
}
)
            .firstMatch(p.basename(entity.path));
        if (match == null) continue;
        try {
          final stat = await entity.stat();
          archives.putIfAbsent(
            match.group(1)!,
            () => _LocalDeltaArchive(
              releaseId: match.group(1)!,
              file: entity,
              bytes: stat.size,
              modified: stat.modified,
            ),
          );
        } on FileSystemException {
          // Файл мог исчезнуть во время сканирования.
        }
      }
    }
    if (!mounted) return;
    setState(() => _localFullArchives = archives);
  }

  Future<void> _loadRemoteSizes(FiasRelease release) async {
    final deltaUri = release.deltaDownloadUri;
    final fullUri = release.fullDownloadUri;
    if (deltaUri == null && fullUri == null) return;
    try {
      final results = await Future.wait<int?>([
        deltaUri == null ? Future<int?>.value(null) : _readRemoteSize(deltaUri),
        fullUri == null ? Future<int?>.value(null) : _readRemoteSize(fullUri),
      ]);
      if (!mounted) return;
      setState(() {
        if (deltaUri != null) _remoteDeltaSizes[release.id] = results[0];
        if (fullUri != null) _remoteFullSizes[release.id] = results[1];
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        if (deltaUri != null) _remoteDeltaSizes[release.id] = null;
        if (fullUri != null) _remoteFullSizes[release.id] = null;
      });
    }
  }

  Future<int?> _readRemoteSize(Uri initialUri) async {
    final client = HttpClient();
    var uri = initialUri;
    try {
      for (var redirects = 0; redirects <= 5; redirects++) {
        final host = uri.host.toLowerCase();
        if (!uri.isAbsolute || uri.scheme != 'https' ||
            !(host == 'nalog.ru' || host.endsWith('.nalog.ru')) ||
            uri.userInfo.isNotEmpty) {
          return null;
        }
        final request = await client.headUrl(uri).timeout(const Duration(seconds: 20));
        request.followRedirects = false;
        request.headers.set(HttpHeaders.userAgentHeader, 'Medialog-FIAS-Loader/0.1');
        final response = await request.close().timeout(const Duration(seconds: 20));
        if (response.statusCode == HttpStatus.movedPermanently ||
            response.statusCode == HttpStatus.found ||
            response.statusCode == HttpStatus.seeOther ||
            response.statusCode == HttpStatus.temporaryRedirect ||
            response.statusCode == HttpStatus.permanentRedirect) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>();
          if (location == null || redirects == 5) return null;
          uri = uri.resolve(location);
          continue;
        }
        final length = response.contentLength;
        await response.drain<void>();
        return response.statusCode == HttpStatus.ok && length >= 0 ? length : null;
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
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
      final deltas =
          history.where((release) => release.deltaDownloadUri != null).toList()
            ..sort((a, b) => b.publishedAt.compareTo(a.publishedAt));
      if (!mounted) return;
      setState(() {
        _deltaReleases = deltas;
        _message = latest == null
            ? 'Последний выпуск в каталоге не найден.'
            : 'Последний выпуск: ${latest.version} (VersionId ${latest.id}). В каталоге найдено дельт: ${deltas.length}.';
      });
      await _scanLocalDeltaArchives(Directory(_rootDirectory!));
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  FiasArchiveDownloader _downloader({
    required Directory downloads,
    required int maxBytes,
  }) => FiasArchiveDownloader(
    catalog: _catalog,
    storageDirectory: downloads,
    maxDownloadBytes: maxBytes,
    timeout: const Duration(minutes: 30),
    progress: (received, total) {
      if (!mounted) return;
      setState(() {
        _received = received;
        _total = total;
      });
    },
  );

  Future<void> _downloadDelta(FiasRelease release) async {
    final root = _rootDirectory;
    if (root == null) return;
    if (release.deltaDownloadUri == null) {
      setState(
        () => _error = 'Для выбранного выпуска ФНС не опубликовала дельту.',
      );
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
      final downloads = Directory(p.join(root, 'downloads'));
      final deltaRelease = release.forDeltaDownload();
      final package = await _downloader(
        downloads: downloads,
        maxBytes: 20 * 1024 * 1024 * 1024,
      ).download(deltaRelease);
      await _scanLocalDeltaArchives(Directory(root));

      if (!mounted) return;
      setState(() {
        _deltaPackage = package;
        _downloading = false;
        _processing = true;
        _message = 'Дельта скачана. Распаковка и проверка XML...';
      });

      final staging = Directory(p.join(root, 'delta_staging'));
      final processor = FiasZipPackageProcessor(stagingDirectory: staging);
      final prepared = await processor.prepare(deltaRelease, package);
      final validation = await processor.validate(prepared);
      if (!mounted) return;
      setState(() {
        _deltaPrepared = prepared;
        _deltaValidation = validation;
        _message = validation.isValid
            ? 'Дельта распакована. Структурная проверка завершена.'
            : 'Проверка дельты выявила ошибки.';
      });
      await _refreshStorage();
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

  String _formatDate(DateTime value) {
    final local = value.toLocal();
    return '${local.day.toString().padLeft(2, '0')}.${local.month.toString().padLeft(2, '0')}.${local.year} ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _copyPath(String path) async {
    await Clipboard.setData(ClipboardData(text: path));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Путь скопирован')));
    }
  }

  Widget _storageTab() {
    final managed = _storageAreas.where((area) => !area.isSource).toList();
    final totalBytes = managed.fold<int>(
      0,
      (sum, area) => sum + area.totalBytes,
    );
    final totalFiles = managed.fold<int>(
      0,
      (sum, area) => sum + area.files.length,
    );

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Локальное хранилище',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                SelectableText(_rootDirectory ?? 'Определение каталога...'),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: _metric('Занято', _formatBytes(totalBytes)),
                    ),
                    Expanded(child: _metric('Файлов', totalFiles.toString())),
                    Expanded(
                      child: _metric('Разделов', managed.length.toString()),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Align(
                  alignment: Alignment.centerRight,
                  child: OutlinedButton.icon(
                    onPressed: _scanning ? null : _refreshStorage,
                    icon: _scanning
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh),
                    label: const Text('Обновить сведения'),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        for (final area in _storageAreas) _storageAreaCard(area),
        const SizedBox(height: 12),
        const Card(
          child: Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Размеры вычисляются по фактическим файлам на диске. '
              'Сканирование ничего не удаляет и не изменяет. Пустые разделы '
              'тоже отображаются, чтобы было понятно, куда сохраняются данные.',
            ),
          ),
        ),
      ],
    );
  }

  Widget _metric(String label, String value) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: Theme.of(context).textTheme.labelMedium),
      const SizedBox(height: 4),
      Text(value, style: Theme.of(context).textTheme.titleLarge),
    ],
  );

  Widget _storageAreaCard(_StorageArea area) {
    final latest = area.files.isEmpty ? null : area.files.first.modified;
    return Card(
      child: ExpansionTile(
        leading: Icon(
          area.isSource ? Icons.folder_copy_outlined : Icons.folder_outlined,
        ),
        title: Text(area.title),
        subtitle: Text(
          '${area.files.length} файлов • ${_formatBytes(area.totalBytes)}${area.isSource ? '\nИсходный каталог репозитория' : '\nЛокальное хранилище приложения'}',
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: SelectableText(area.path)),
              IconButton(
                tooltip: 'Копировать путь',
                onPressed: () => _copyPath(area.path),
                icon: const Icon(Icons.copy),
              ),
            ],
          ),
          if (latest != null)
            Text('Последнее изменение: ${_formatDate(latest)}'),
          if (area.files.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Файлов пока нет'),
              ),
            )
          else ...[
            const Divider(),
            for (final file in area.files.take(30))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  file.name.toLowerCase().endsWith('.zip')
                      ? Icons.archive_outlined
                      : file.name.toLowerCase().endsWith('.xsd')
                      ? Icons.description_outlined
                      : Icons.insert_drive_file_outlined,
                ),
                title: Text(
                  file.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text('${_formatDate(file.modified)}\n${file.path}'),
                isThreeLine: true,
                trailing: Text(_formatBytes(file.bytes)),
              ),
            if (area.files.length > 30)
              Text('Показаны первые 30 из ${area.files.length} файлов.'),
          ],
        ],
      ),
    );
  }

  Widget _deltaReleaseTile(FiasRelease release) {
    final local = _localDeltaArchives[release.id];
    final downloaded = local != null && local.bytes > 0;
    final localText = local == null || local.bytes == 0
        ? 'Архив ещё не скачан'
        : 'Локальный архив: ${_formatBytes(local.bytes)} · ${p.basename(local.file.path)}';
    final date = _formatDate(release.publishedAt);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        leading: Icon(
          downloaded ? Icons.check_circle : Icons.cloud_download_outlined,
          color: downloaded
              ? Theme.of(context).colorScheme.primary
              : Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        title: Text(release.version),
        subtitle: Text('VersionId ${release.id} · $date\n$localText'),
        isThreeLine: true,
        trailing: downloaded
            ? const Chip(label: Text('Скачана'))
            : FilledButton.tonalIcon(
                onPressed: _busy ? null : () => _downloadDelta(release),
                icon: const Icon(Icons.download),
                label: const Text('Скачать'),
              ),
      ),
    );
  }

  Widget _updatesTab() {
    final progress = _total != null && _total! > 0
        ? (_received / _total!).clamp(0.0, 1.0)
        : null;

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Card(
          child: Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Здесь можно проверить каталог ФНС и скачать отдельную дельту. '
              'Полная выгрузка не скачивается. SQL Server не используется. '
              'Дельта распаковывается и проверяется, но пока не применяется к базе.',
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Каталог выпусков ФНС',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (_message != null) ...[
                  const SizedBox(height: 8),
                  Text(_message!),
                ],
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _busy ? null : _checkCatalog,
                  icon: const Icon(Icons.cloud_sync_outlined),
                  label: const Text('Проверить наличие обновлений'),
                ),
                if (_deltaReleases.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      const Expanded(child: Text('Дельта-выпуски')),
                      Text('${_deltaReleases.length} в каталоге'),
                    ],
                  ),
                  const SizedBox(height: 8),
                  for (final release in _deltaReleases)
                    _deltaReleaseTile(release),
                ] else if (!_checking) ...[
                  const Text(
                    'Сначала проверь каталог ФНС, чтобы получить список дельт.',
                  ),
                ],
                if (_localArchivesOutsideCatalog.isNotEmpty) ...[
                  const Divider(height: 28),
                  Text(
                    'Локальные архивы вне текущего каталога',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  for (final archive in _localArchivesOutsideCatalog)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.inventory_2_outlined),
                      title: Text('VersionId ${archive.releaseId}'),
                      subtitle: Text(
                        '${p.basename(archive.file.path)} · ${_formatBytes(archive.bytes)}',
                      ),
                      trailing: const Chip(label: Text('Локальный файл')),
                    ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Текущая операция',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (_busy) ...[
                  const SizedBox(height: 12),
                  LinearProgressIndicator(value: progress),
                  const SizedBox(height: 8),
                  Text(
                    _downloading
                        ? 'Получено: ${_formatBytes(_received)}${_total == null ? '' : ' из ${_formatBytes(_total!)}'}'
                        : 'Распаковка и проверка...',
                  ),
                ],
                if (_deltaPackage != null) ...[
                  const Divider(),
                  Text('Архив: ${p.basename(_deltaPackage!.filePath)}'),
                  Text('Размер: ${_formatBytes(_deltaPackage!.byteLength)}'),
                  SelectableText(_deltaPackage!.filePath),
                  SelectableText('SHA-256: ${_deltaPackage!.sha256}'),
                ],
                if (_deltaPrepared != null && _deltaValidation != null) ...[
                  const Divider(),
                  SelectableText('Staging: ${_deltaPrepared!.directoryPath}'),
                  Text('XML-файлов: ${_deltaPrepared!.rowCounts.length}'),
                  Text(
                    'Записей верхнего уровня: ${_deltaPrepared!.rowCounts.values.fold<int>(0, (a, b) => a + b)}',
                  ),
                  for (final entry in _deltaPrepared!.rowCounts.entries)
                    Text('${entry.key}: ${entry.value}'),
                  const SizedBox(height: 8),
                  Text(
                    _deltaValidation!.isValid
                        ? 'Проверка пройдена'
                        : 'Ошибки проверки',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: _deltaValidation!.isValid
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.error,
                    ),
                  ),
                  for (final error in _deltaValidation!.errors)
                    Text('Ошибка: $error'),
                  for (final warning in _deltaValidation!.warnings)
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
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Данные ГАР'),
      bottom: TabBar(
        controller: _tabs,
        tabs: const [
          Tab(icon: Icon(Icons.storage_outlined), text: 'Локальные данные'),
          Tab(icon: Icon(Icons.cloud_download_outlined), text: 'Обновления'),
        ],
      ),
    ),
    body: TabBarView(
      controller: _tabs,
      children: [_storageTab(), _updatesTab()],
    ),
  );
}

class _LocalDeltaArchive {
  const _LocalDeltaArchive({
    required this.releaseId,
    required this.file,
    required this.bytes,
    required this.modified,
  });

  final String releaseId;
  final File file;
  final int bytes;
  final DateTime modified;
}

class _StorageArea {
  const _StorageArea({
    required this.title,
    required this.path,
    required this.files,
    required this.isSource,
  });

  final String title;
  final String path;
  final List<_StorageFile> files;
  final bool isSource;

  int get totalBytes => files.fold<int>(0, (sum, file) => sum + file.bytes);
}

class _StorageFile {
  const _StorageFile({
    required this.name,
    required this.path,
    required this.bytes,
    required this.modified,
  });

  final String name;
  final String path;
  final int bytes;
  final DateTime modified;
}
