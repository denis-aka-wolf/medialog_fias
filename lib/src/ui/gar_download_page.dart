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

class _GarDownloadPageState extends State<GarDownloadPage> {
  final _settings = AppSettingsService();
  final _catalog = FiasReleaseCatalogClient();

  List<_StorageArea> _storageAreas = const [];
  List<FiasRelease> _deltaReleases = const [];
  Map<String, _LocalDeltaArchive> _localDeltaArchives = const {};
  Map<String, _LocalDeltaArchive> _localFullArchives = const {};
  Map<String, FiasPartialDownload> _partialDeltaDownloads = const {};
  Map<String, FiasPartialDownload> _partialFullDownloads = const {};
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
  FiasRelease? _latestRelease;
  String? _currentReleaseId;
  String? _currentReleaseVersion;
  String? _currentReleasePublishedAt;
  bool _installing = false;
  FiasDownloadControl? _downloadControl;
  bool _downloadPaused = false;
  String? _installPhase;
  FiasPackageProgress? _processingProgress;
  final List<String> _operationLog = [];
  Future<void> _logWriteQueue = Future<void>.value();
  bool _scheduleBusy = false;
  bool _scheduleEnabled = false;
  bool _scheduleRegistered = false;
  int _scheduleHour = 3;
  int _scheduleMinute = 0;
  String? _scheduleMessage;
  int _received = 0;
  int? _total;
  bool _checking = false;
  bool _downloading = false;
  bool _fullDownloading = false;
  bool _processing = false;
  bool _scanning = false;

  bool get _busy =>
      _checking ||
      _downloading ||
      _fullDownloading ||
      _processing ||
      _installing ||
      _scheduleBusy;

  String? get _newestLocalFullReleaseId {
    if (_localFullArchives.isEmpty) return null;
    final ids = _localFullArchives.keys
        .map(BigInt.tryParse)
        .whereType<BigInt>()
        .toList();
    if (ids.isEmpty) return null;
    ids.sort();
    return ids.last.toString();
  }

  String? get _pendingLocalFullReleaseId {
    final installed = BigInt.tryParse(_currentReleaseId ?? '');
    final pending = _localFullArchives.keys
        .map((id) => (id: id, numeric: BigInt.tryParse(id)))
        .where(
          (entry) =>
              entry.numeric != null &&
              (installed == null || entry.numeric! > installed),
        )
        .toList();
    if (pending.isEmpty) return null;
    pending.sort((a, b) => a.numeric!.compareTo(b.numeric!));
    return pending.last.id;
  }

  String? get _nextDeltaReleaseId {
    final installed = BigInt.tryParse(_currentReleaseId ?? '');
    if (installed == null) return null;
    final candidates =
        _deltaReleases.where((release) {
            final id = BigInt.tryParse(release.id);
            return id != null && id > installed;
          }).toList()
          ..sort((a, b) => BigInt.parse(a.id).compareTo(BigInt.parse(b.id)));
    if (candidates.isEmpty || candidates.first.deltaDownloadUri == null) {
      return null;
    }
    return candidates.first.id;
  }

  bool get _hasNewerRelease {
    final latest = _latestRelease;
    if (latest == null) return false;
    if (latest.isDelta && latest.fullDownloadUri == null) return false;
    final current = _currentReleaseId;
    if (current == null) return true;
    final latestId = BigInt.tryParse(latest.id);
    final currentId = BigInt.tryParse(current);
    return latestId != null && currentId != null
        ? latestId > currentId
        : latest.id != current;
  }

  @override
  void initState() {
    super.initState();
    _initializeStorage();
    _loadScheduleSettings();
  }

  @override
  void dispose() {
    super.dispose();
  }

  Future<void> _initializeStorage() async {
    try {
      final root = await _settings.dataDirectory;
      await root.create(recursive: true);
      if (!mounted) return;
      setState(() => _rootDirectory = root.path);
      await _loadOperationLog(root);
      await _loadCurrentVersion(root);
      await _refreshStorage();
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Не удалось определить хранилище: $error');
      }
    }
  }

  Future<void> _loadCurrentVersion(Directory root) async {
    final activeFile = File(p.join(root.path, 'classifier', 'gar.sqlite'));
    final backupDirectory = Directory(
      p.join(root.path, 'classifier', 'backups'),
    );
    final hasBackup =
        await backupDirectory.exists() &&
        backupDirectory.listSync().whereType<File>().any(
          (file) => p.extension(file.path).toLowerCase() == '.sqlite',
        );
    if (!await activeFile.exists() && !hasBackup) {
      if (mounted) {
        setState(() {
          _currentReleaseId = null;
          _currentReleaseVersion = null;
          _currentReleasePublishedAt = null;
        });
      }
      return;
    }

    final database = GarDatabase.openInDataDirectory(root);
    try {
      final integrity = database.verifyIntegrity();
      if (!integrity.isValid) {
        throw StateError(
          'Локальная SQLite не прошла проверку целостности: '
          '${integrity.integrityMessages.join('; ')}',
        );
      }
      if (!mounted) return;
      setState(() {
        _currentReleaseId = database.getMetadata('current_release_id');
        _currentReleaseVersion = database.getMetadata(
          'current_release_version',
        );
        _currentReleasePublishedAt = database.getMetadata(
          'current_release_published_at',
        );
      });
    } finally {
      database.close();
    }
  }

  Future<void> _loadScheduleSettings() async {
    try {
      final settings = await _settings.load();
      final schedule = settings.schedule;
      final enabled = schedule['enabled'] as bool? ?? false;
      final hour = schedule['hour'] as int? ?? 3;
      final minute = schedule['minute'] as int? ?? 0;
      final registered = enabled;
      if (!mounted) return;
      setState(() {
        _scheduleEnabled = enabled;
        _scheduleHour = hour.clamp(0, 23).toInt();
        _scheduleMinute = const [0, 15, 30, 45].contains(minute) ? minute : 0;
        _scheduleRegistered = registered;
      });
    } catch (error) {
      if (mounted) setState(() => _scheduleMessage = error.toString());
    }
  }

  void _logOperation(String message) {
    if (!mounted) return;
    final now = DateTime.now();
    final timestamp =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    final line = '$timestamp  $message';
    setState(() {
      _operationLog.insert(0, line);
      if (_operationLog.length > 100) {
        _operationLog.removeRange(100, _operationLog.length);
      }
    });
    final root = _rootDirectory;
    if (root != null) {
      _logWriteQueue = _logWriteQueue.then(
        (_) => _appendOperationLog(Directory(root), line),
      );
    }
  }

  Future<void> _loadOperationLog(Directory root) async {
    final file = File(p.join(root.path, 'logs', 'client-update.log'));
    if (!await file.exists()) return;
    final lines = await file.readAsLines();
    if (!mounted) return;
    setState(() {
      _operationLog
        ..clear()
        ..addAll(lines.reversed.take(100));
    });
  }

  Future<void> _appendOperationLog(Directory root, String line) async {
    try {
      final directory = Directory(p.join(root.path, 'logs'));
      await directory.create(recursive: true);
      final file = File(p.join(directory.path, 'client-update.log'));
      if (await file.exists() && await file.length() > 10 * 1024 * 1024) {
        final previous = File('${file.path}.1');
        if (await previous.exists()) await previous.delete();
        await file.rename(previous.path);
      }
      await file.writeAsString('$line\n', mode: FileMode.append, flush: true);
    } catch (_) {
      // A logging failure must not interrupt a classifier update.
    }
  }

  Future<void> _installLatestRelease({FiasRelease? requestedRelease}) async {
    final rootPath = _rootDirectory;
    if (rootPath == null || _busy) return;
    if (_latestRelease == null && _deltaReleases.isEmpty) {
      await _checkCatalog();
    }
    final release = requestedRelease ?? _latestRelease;
    if (release == null || !mounted) return;

    FiasRelease fullRelease;
    try {
      fullRelease = release.forFullDownload();
    } catch (error) {
      setState(() => _error = error.toString());
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Установить полный выпуск ГАР?'),
        content: Text(
          'Будет использован уже скачанный архив выбранного выпуска, если он найден. '
          'Иначе архив будет загружен из ФНС. Затем проверяются XML и связи, '
          'создаётся новая локальная SQLite-база, а предыдущая версия '
          'сохраняется в резервной копии. Таблицы ADR/FIAC в SQL Server '
          'Medialog эта операция не изменяет.\n\n'
          'Выпуск: ${fullRelease.version}\n'
          'VersionId: ${fullRelease.id}\n\n'
          'Проверьте свободное место на диске.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Установить выпуск'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    RandomAccessFile? lockHandle;
    var lockAcquired = false;
    String? preparedDirectoryPath;
    var importCompleted = false;
    setState(() {
      _installing = true;
      _error = null;
      _installPhase = 'Подготовка обновления';
      _received = 0;
      _total = null;
      _operationLog.clear();
      _processingProgress = null;
    });
    _logOperation('Запущена установка выпуска ${fullRelease.version}.');

    try {
      final root = Directory(rootPath);
      await root.create(recursive: true);
      final lockFile = File(p.join(root.path, 'worker.lock'));
      lockHandle = await lockFile.open(mode: FileMode.append);
      _logOperation('Ожидание блокировки хранилища.');
      await lockHandle.lock(FileLock.exclusive);
      lockAcquired = true;
      _logOperation('Блокировка получена.');
      await _loadCurrentVersion(root);

      final catalog = FiasReleaseCatalogClient();
      _setInstallPhase('Повторная проверка каталога ФНС');
      final latest = await catalog.findLatestRelease();
      if (latest == null) {
        throw StateError('Каталог ФНС не вернул опубликованный выпуск.');
      }
      final history = await catalog.findReleaseHistory();
      if (!history.any((item) => item.id == fullRelease.id)) {
        throw StateError(
          'Выбранный выпуск ${fullRelease.id} больше не присутствует в истории ФНС. Обновите каталог.',
        );
      }
      if (fullRelease.fullDownloadUri == null) {
        throw StateError('Для выбранного выпуска отсутствует полная выгрузка.');
      }
      if (_currentReleaseId == fullRelease.id) {
        _logOperation('Локальный классификатор уже содержит этот выпуск.');
        setState(() => _installPhase = 'Обновление не требуется');
        return;
      }
      if (_currentReleaseId != null) {
        final currentId = BigInt.tryParse(_currentReleaseId!);
        final selectedId = BigInt.tryParse(fullRelease.id);
        if (currentId != null &&
            selectedId != null &&
            selectedId <= currentId) {
          throw StateError(
            'Каталог не содержит выпуск новее установленного '
            'VersionId $_currentReleaseId.',
          );
        }
      }

      final downloadControl = FiasDownloadControl();
      _downloadControl = downloadControl;
      _downloadPaused = false;
      _setInstallPhase('Загрузка полного архива ФНС');
      final downloader = FiasArchiveDownloader(
        catalog: catalog,
        storageDirectory: Directory(p.join(root.path, 'full_downloads')),
        timeout: const Duration(hours: 8),
        maxDownloadBytes: 100 * 1024 * 1024 * 1024,
        control: downloadControl,
        status: (phase) {
          if (!mounted) return;
          if (phase.startsWith('Проверка')) {
            _downloadControl = null;
            _downloadPaused = false;
          } else if (phase == 'Загрузка архива из сети') {
            _downloadControl = downloadControl;
            _downloadPaused = false;
          }
          _setInstallPhase(phase);
        },
        progress: (received, total) {
          if (!mounted) return;
          setState(() {
            _received = received;
            _total = total;
          });
        },
      );
      final package = await downloader.download(fullRelease);
      _downloadControl = null;
      _downloadPaused = false;
      _logOperation(
        'Архив загружен: ${_formatBytes(package.byteLength)}, SHA-256 ${package.sha256}.',
      );

      _setInstallPhase('Чтение XML из ZIP по одному');
      final processor = FiasZipPackageProcessor(
        stagingDirectory: Directory(p.join(root.path, 'staging')),
        maxFileBytes: 100 * 1024 * 1024 * 1024,
        onProgress: (progress) {
          if (!mounted) return;
          final previous = _processingProgress;
          if (previous?.stage != progress.stage ||
              previous?.filePath != progress.filePath) {
            _logOperation(
              '${progress.stage}${progress.filePath == null ? '' : ': ${progress.filePath}'}'
              '${progress.fileIndex == null || progress.fileCount == null ? '' : ' (${progress.fileIndex}/${progress.fileCount})'}.',
            );
          }
          setState(() {
            _processingProgress = progress;
            _installPhase = progress.stage;
          });
        },
      );
      final prepared = await processor.prepare(fullRelease, package);
      preparedDirectoryPath = prepared.directoryPath;

      _setInstallPhase('Структурная проверка XML');
      final structuralValidation = await processor.validate(prepared);
      if (!structuralValidation.isValid) {
        throw StateError(
          'Структурная проверка не пройдена: '
          '${structuralValidation.errors.join('; ')}',
        );
      }
      _logOperation('Структурная проверка завершена.');

      _setInstallPhase('Логическая проверка идентификаторов и связей');
      final validation = await const GarPackageValidator().validate(prepared);
      if (!validation.isValid) {
        throw StateError(
          'Логическая проверка не пройдена: '
          '${validation.errors.join('; ')}',
        );
      }
      _logOperation(
        'Проверка завершена: AS_ADDR_OBJ ${validation.addressObjectCount}, '
        'AS_ADM.HIERARCHY ${validation.administrativeHierarchyCount}, '
        'AS_MUN.HIERARCHY ${validation.municipalHierarchyCount}.',
      );

      _setInstallPhase('Создание новой локальной базы SQLite');
      final result = await GarFullReleaseImporter().import(
        prepared: prepared,
        structuralValidation: structuralValidation,
        validation: validation,
        dataDirectory: root,
      );
      importCompleted = true;
      final preparedDirectory = Directory(prepared.directoryPath);
      if (await preparedDirectory.exists()) {
        try {
          await preparedDirectory.delete(recursive: true);
          _logOperation('Временные данные импорта удалены.');
        } catch (cleanupError) {
          _logOperation(
            'Предупреждение: не удалось удалить staging: $cleanupError',
          );
        }
      }
      try {
        final savedSettings = await _settings.load();
        if (savedSettings.deleteArchivesAfterImport) {
          final archive = File(package.filePath);
          if (await archive.exists()) {
            await archive.delete();
            _logOperation('ZIP-архив удалён согласно настройке хранения.');
          }
        } else {
          _logOperation('ZIP-архив сохранён согласно настройке хранения.');
        }
      } catch (cleanupError) {
        _logOperation(
          'Предупреждение: не удалось применить очистку ZIP: $cleanupError',
        );
      }
      _logOperation('Новый классификатор установлен.');
      _logOperation('Версия: ${result.releaseVersion}.');
      _logOperation('Адресных объектов: ${result.addressObjectCount}.');
      _logOperation(
        'Административная иерархия: ${result.administrativeHierarchyCount}.',
      );
      _logOperation(
        'Муниципальная иерархия: ${result.municipalHierarchyCount}.',
      );
      if (result.backupPath != null) {
        _logOperation('Предыдущая версия сохранена: ${result.backupPath}.');
      }
      for (final warning in result.warnings) {
        _logOperation('Предупреждение: $warning');
      }
      await _loadCurrentVersion(root);
      await _refreshStorage();
      if (mounted) {
        setState(() {
          _installPhase = 'Установка завершена успешно';
          _latestRelease = latest;
          _message =
              'Классификатор ${result.releaseVersion} установлен локально.';
        });
      }
    } on FiasDownloadPausedException {
      _logOperation('Загрузка приостановлена. Частичный архив сохранён.');
      if (mounted) {
        setState(() {
          _installPhase = 'Загрузка приостановлена';
          _error = null;
        });
      }
    } on FiasDownloadCancelledException {
      _logOperation('Загрузка отменена. Частичный архив удалён.');
      if (mounted) {
        setState(() {
          _installPhase = 'Загрузка отменена';
          _error = null;
        });
      }
    } catch (error) {
      _logOperation('Ошибка: $error');
      if (mounted) {
        setState(() {
          _installPhase = 'Установка завершилась ошибкой';
          _error = error.toString();
        });
      }
    } finally {
      // If preparation succeeded but a later validation/import step failed,
      // discard derived staging data. The original ZIP remains available for retry.
      if (!importCompleted && preparedDirectoryPath != null) {
        final preparedDirectory = Directory(preparedDirectoryPath);
        if (await preparedDirectory.exists()) {
          try {
            await preparedDirectory.delete(recursive: true);
          } catch (cleanupError) {
            _logOperation(
              'Не удалось очистить временные данные: $cleanupError',
            );
          }
        }
      }
      _downloadControl = null;
      _downloadPaused = false;
      final handle = lockHandle;
      if (handle != null) {
        try {
          if (lockAcquired) await handle.unlock();
        } finally {
          await handle.close();
        }
      }
      if (mounted) {
        setState(() => _installing = false);
        await _scanLocalFullArchives(Directory(rootPath));
      }
    }
  }

  void _pauseInstallDownload() {
    final control = _downloadControl;
    if (control == null || !_installing) return;
    control.pause();
    if (mounted) {
      setState(() {
        _downloadPaused = true;
        _installPhase = 'Приостанавливаем загрузку...';
      });
    }
  }

  void _cancelInstallDownload() {
    final control = _downloadControl;
    if (control == null || !_installing) return;
    control.cancel();
    if (mounted) {
      setState(() => _installPhase = 'Отменяем загрузку...');
    }
  }

  void _setInstallPhase(String phase) {
    if (!mounted) return;
    setState(() => _installPhase = phase);
    _logOperation(phase);
  }

  Future<void> _saveSchedule() async {
    if (!Platform.isWindows || _scheduleBusy) return;
    setState(() {
      _scheduleBusy = true;
      _scheduleMessage = null;
    });
    try {
      final executableDirectory = p.dirname(Platform.resolvedExecutable);
      final worker = File(
        p.join(executableDirectory, 'medialog_fias_worker.exe'),
      );
      final scheduler = WindowsTaskScheduler(
        commandRunner: const ProcessTaskSchedulerCommandRunner(),
      );
      if (_scheduleEnabled) {
        if (!await worker.exists()) {
          throw StateError(
            'Не найден medialog_fias_worker.exe рядом с приложением. '
            'Сначала соберите релиз через deploy.ps1.',
          );
        }
        await scheduler.register(
          WindowsTaskScheduleConfig(
            executablePath: worker.path,
            workingDirectory: executableDirectory,
            arguments: const ['--scheduled'],
            hour: _scheduleHour,
            minute: _scheduleMinute,
          ),
        );
      } else {
        await scheduler.unregister(taskName: 'Automatic Update');
      }
      final current = await _settings.load();
      await _settings.save(
        current.copyWith(
          schedule: <String, Object?>{
            'enabled': _scheduleEnabled,
            'hour': _scheduleHour,
            'minute': _scheduleMinute,
          },
        ),
      );
      if (mounted) {
        setState(() {
          _scheduleRegistered = _scheduleEnabled;
          _scheduleMessage = _scheduleEnabled
              ? 'Автоматическая проверка настроена на ${_scheduleHour.toString().padLeft(2, '0')}:${_scheduleMinute.toString().padLeft(2, '0')} ежедневно.'
              : 'Автоматическое обновление отключено.';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _scheduleMessage = error.toString());
    } finally {
      if (mounted) setState(() => _scheduleBusy = false);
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
          title: 'Промежуточные записи JSONL staging',
          directory: Directory(p.join(root.path, 'staging')),
          source: false,
        ),
        (
          title: 'Дельты и промежуточные данные',
          directory: Directory(p.join(root.path, 'delta_staging')),
          source: false,
        ),
        (
          title: 'Локальный классификатор, staging и резервные копии',
          directory: Directory(p.join(root.path, 'classifier')),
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
    final partialDownloads = await FiasArchiveDownloader.findPartialDownloads(
      downloads,
    );
    final catalogIds = _deltaReleases.map((release) => release.id).toSet();
    for (final archive in byRelease.values) {
      if (!catalogIds.contains(archive.releaseId)) {
        outsideCatalog.add(archive);
      }
    }
    if (!mounted) return;
    setState(() {
      _localDeltaArchives = byRelease;
      _partialDeltaDownloads = partialDownloads;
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
        final fileName = p.basename(entity.path);
        final separator = fileName.indexOf('_');
        if (separator <= 0 || !fileName.endsWith('.zip')) continue;
        final releaseId = fileName.substring(0, separator);
        final digest = fileName.substring(separator + 1, fileName.length - 4);
        if (!RegExp(r'^[a-fA-F0-9]{16}$').hasMatch(digest)) continue;
        try {
          final stat = await entity.stat();
          archives.putIfAbsent(
            releaseId,
            () => _LocalDeltaArchive(
              releaseId: releaseId,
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
    final partialDownloads = await FiasArchiveDownloader.findPartialDownloads(
      directory,
    );
    if (!mounted) return;
    setState(() {
      _localFullArchives = archives;
      _partialFullDownloads = partialDownloads;
    });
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
        if (!uri.isAbsolute ||
            uri.scheme != 'https' ||
            !(host == 'nalog.ru' || host.endsWith('.nalog.ru')) ||
            uri.userInfo.isNotEmpty) {
          return null;
        }
        final request = await client
            .headUrl(uri)
            .timeout(const Duration(seconds: 20));
        request.followRedirects = false;
        request.headers.set(
          HttpHeaders.userAgentHeader,
          'Medialog-FIAS-Loader/0.1',
        );
        final response = await request.close().timeout(
          const Duration(seconds: 20),
        );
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
        return response.statusCode == HttpStatus.ok && length >= 0
            ? length
            : null;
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
      _activeReleaseId = null;
      _operationStatus = null;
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
          history
              .where(
                (release) =>
                    release.deltaDownloadUri != null ||
                    release.fullDownloadUri != null,
              )
              .toList()
            ..sort((a, b) => b.publishedAt.compareTo(a.publishedAt));
      if (!mounted) return;
      await _loadCurrentVersion(Directory(_rootDirectory!));
      if (!mounted) return;
      setState(() {
        _latestRelease = latest;
        _deltaReleases = deltas;
        _message = latest == null
            ? 'Последний выпуск в каталоге не найден.'
            : 'Последний выпуск: ${latest.version} (VersionId ${latest.id}). В каталоге найдено выпусков: ${deltas.length}.';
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
    final installedId = BigInt.tryParse(_currentReleaseId ?? '');
    if (installedId == null) {
      setState(() => _error = 'Сначала установите полную выгрузку ГАР.');
      return;
    }
    final history = await _catalog.findReleaseHistory();
    final nextRelease = history.cast<FiasRelease?>().firstWhere((item) {
      final id = BigInt.tryParse(item!.id);
      return id != null && id > installedId;
    }, orElse: () => null);
    if (nextRelease == null) {
      setState(
        () =>
            _error = 'После установленного выпуска новых дельт в каталоге нет.',
      );
      return;
    }
    if (nextRelease.deltaDownloadUri == null) {
      setState(
        () => _error =
            'Следующий выпуск ${nextRelease.version} не содержит дельты. Для перехода требуется полная выгрузка.',
      );
      return;
    }
    if (nextRelease.id != release.id) {
      setState(
        () => _error =
            'Нарушена последовательность: сначала необходимо обработать выпуск ${nextRelease.version} (VersionId ${nextRelease.id}).',
      );
      return;
    }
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
        _received = 0;
        _total = null;
        _operationStatus =
            'Дельта скачана. Распаковка XML-файлов и подготовка записей';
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
        await _scanLocalDeltaArchives(Directory(root));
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

  Future<void> _downloadFull(FiasRelease release) async {
    final root = _rootDirectory;
    if (root == null || release.fullDownloadUri == null) return;
    final installed = BigInt.tryParse(_currentReleaseId ?? '');
    final requested = BigInt.tryParse(release.id);
    final newestLocal = BigInt.tryParse(_newestLocalFullReleaseId ?? '');
    if ((installed != null && requested != null && requested <= installed) ||
        (_pendingLocalFullReleaseId != null &&
            !_localFullArchives.containsKey(release.id)) ||
        (newestLocal != null && requested != null && requested < newestLocal)) {
      setState(
        () => _error = 'Нельзя скачивать полный выпуск старее уже установленного или сохранённого локального выпуска.',
      );
      return;
    }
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
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Скачать'),
          ),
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
      if (mounted) {
        setState(() {
          _operationStatus = 'Загрузка полного архива завершилась ошибкой';
          _error = error.toString();
        });
      }
    } finally {
      if (mounted) {
        setState(() => _fullDownloading = false);
        await _scanLocalFullArchives(Directory(root));
      }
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
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Удалить'),
          ),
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
        await _scanLocalFullArchives(Directory(_rootDirectory!));
        await _refreshStorage();
      }
    } catch (error) {
      if (mounted) setState(() => _error = 'Не удалось удалить архив: $error');
    }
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
    final newestLocalFullId = _newestLocalFullReleaseId;
    final currentId = BigInt.tryParse(_currentReleaseId ?? '');
    final releaseId = BigInt.tryParse(release.id);
    final installedAtOrAfter =
        currentId != null && releaseId != null && releaseId <= currentId;
    final newerFullAlreadyPresent =
        newestLocalFullId != null &&
        releaseId != null &&
        BigInt.parse(newestLocalFullId) > releaseId;
    final anotherFullAlreadyPresent =
        _pendingLocalFullReleaseId != null && fullLocal == null;
    final newerThanInstalled =
        currentId == null || releaseId == null || releaseId > currentId;
    final partialDelta = _partialDeltaDownloads[release.id];
    final partialFull = _partialFullDownloads[release.id];
    final downloaded = local != null && local.bytes > 0;
    final fullDownloaded = fullLocal != null && fullLocal.bytes > 0;
    final active = _activeReleaseId == release.id && _busy;
    final package = _deltaPackage?.filePath == local?.file.path
        ? _deltaPackage
        : null;
    final fullPackage = _fullPackages[release.id];
    final deltaSize = _remoteDeltaSizes[release.id];
    final fullSize = _remoteFullSizes[release.id];
    final date = _formatDate(release.publishedAt);
    final prepared = _deltaPrepared;
    final validation = _deltaValidation;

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
          'VersionId ${release.id} · $date\n'
          '${downloaded ? 'Дельта скачана: ${_formatBytes(local.bytes)}' : 'Дельта ещё не скачана'}'
          '${fullDownloaded ? ' · Полный архив: ${_formatBytes(fullLocal.bytes)}' : ''}',
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(),
          Text('Дельта', style: Theme.of(context).textTheme.titleSmall),
          Text(
            'Размер на сервере: ${release.deltaDownloadUri == null
                ? 'дельта не опубликована'
                : deltaSize == null
                ? 'не определён'
                : _formatBytes(deltaSize)}',
          ),
          if (local != null) ...[
            Text('Архив: ${p.basename(local.file.path)}'),
            Text('Размер на диске: ${_formatBytes(local.bytes)}'),
            SelectableText('Местоположение: ${local.file.path}'),
            if (package != null) SelectableText('SHA-256: ${package.sha256}'),
          ],
          if (partialDelta != null && !downloaded) ...[
            const SizedBox(height: 6),
            Text(
              'Частичная загрузка сохранена: ${_formatBytes(partialDelta.receivedBytes)}'
              '${partialDelta.totalBytes == null ? '' : ' из ${_formatBytes(partialDelta.totalBytes!)}'}.'
              '${partialDelta.canResume ? (partialDelta.remainingBytes == null ? ' Повторный запуск продолжит загрузку при поддержке HTTP Range.' : ' Осталось ${_formatBytes(partialDelta.remainingBytes!)}. Повторный запуск продолжит загрузку.') : ' Сервер не предоставил ETag/Last-Modified. Повторный запуск начнёт загрузку заново.'}',
            ),
          ],
          if (_activeReleaseId == release.id && _operationStatus != null) ...[
            const SizedBox(height: 8),
            Text(_operationStatus!),
          ],
          if (active) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: _total != null && _total! > 0
                  ? (_received / _total!).clamp(0.0, 1.0).toDouble()
                  : null,
            ),
            const SizedBox(height: 4),
            Text(
              '${(_installPhase ?? '').startsWith('Проверка') ? 'Проверено' : 'Скачано'}: ${_formatBytes(_received)}'
              '${_total == null ? '' : ' из ${_formatBytes(_total!)}'}'
              '${_total == null ? '' : ' · осталось ${_formatBytes((_total! - _received).clamp(0, _total!).toInt())}'}',
            ),
          ],
          if (prepared != null &&
              prepared.release.id == release.id &&
              validation != null) ...[
            const Divider(),
            SelectableText('Staging: ${prepared.directoryPath}'),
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
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (release.deltaDownloadUri != null &&
                  (local == null || local.bytes == 0))
                FilledButton.tonalIcon(
                  onPressed:
                      _busy ||
                          _currentReleaseId == null ||
                          release.id != _nextDeltaReleaseId
                      ? null
                      : () => _downloadDelta(release),
                  icon: const Icon(Icons.download),
                  label: Text(
                    release.id != _nextDeltaReleaseId
                        ? 'Сначала предыдущую дельту'
                        : partialDelta == null
                        ? 'Скачать дельту'
                        : partialDelta.canResume
                        ? 'Продолжить загрузку'
                        : 'Начать загрузку заново',
                  ),
                ),
              if (local != null && local.bytes > 0)
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _deleteDeltaArchive(local),
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Удалить ZIP'),
                ),
            ],
          ),
          if (_currentReleaseId == null &&
              release.deltaDownloadUri != null) ...[
            const SizedBox(height: 4),
            Text(
              'Дельту можно будет скачать после установки полной выгрузки.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (release.fullDownloadUri != null) ...[
            const Divider(),
            Text(
              'Полная выгрузка',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text(
              'Размер на сервере: ${fullSize == null ? 'не определён' : _formatBytes(fullSize)}',
            ),
            if (partialFull != null && !fullDownloaded) ...[
              const SizedBox(height: 6),
              Text(
                partialFull.totalBytes != null &&
                        partialFull.receivedBytes >= partialFull.totalBytes!
                    ? 'Получен полный объём архива: ${_formatBytes(partialFull.receivedBytes)}. Файл ещё не прошёл проверку ZIP и SHA-256. При установке сначала проверим его локально, без повторного скачивания.'
                    : 'Сохранённый файл: ${_formatBytes(partialFull.receivedBytes)}. Общий размер может быть неизвестен. Перед сетевой загрузкой приложение проверит, не является ли файл уже готовым ZIP.'
                          '${partialFull.totalBytes == null ? '' : ' из ${_formatBytes(partialFull.totalBytes!)}'}.'
                          '${partialFull.canResume ? (partialFull.remainingBytes == null ? ' Повторный запуск продолжит загрузку при поддержке HTTP Range.' : ' Осталось ${_formatBytes(partialFull.remainingBytes!)}. Повторный запуск продолжит загрузку.') : ' Сервер не предоставил ETag/Last-Modified. Повторный запуск начнёт загрузку заново, если файл окажется неполным.'}',
              ),
            ],
            if (fullLocal != null) ...[
              Text('Архив: ${p.basename(fullLocal.file.path)}'),
              Text('Размер на диске: ${_formatBytes(fullLocal.bytes)}'),
              SelectableText('Местоположение: ${fullLocal.file.path}'),
            ],
            if (fullPackage != null)
              SelectableText('SHA-256: ${fullPackage.sha256}'),
            if (fullLocal != null && fullDownloaded)
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _deleteDeltaArchive(fullLocal),
                icon: const Icon(Icons.delete_outline),
                label: const Text('Удалить полный ZIP'),
              ),
            if (newerFullAlreadyPresent) ...[
              const SizedBox(height: 8),
              Text(
                'Существует скачанный полный архив более нового выпуска (VersionId $newestLocalFullId). Этот выпуск устанавливать не нужно.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (fullDownloaded &&
                newerThanInstalled &&
                !installedAtOrAfter &&
                !newerFullAlreadyPresent) ...[
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: _busy
                    ? null
                    : () => _installLatestRelease(requestedRelease: release),
                icon: const Icon(Icons.install_desktop),
                label: const Text('Установить этот полный выпуск'),
              ),
            ],
            if (anotherFullAlreadyPresent) ...[
              const SizedBox(height: 8),
              Text(
                'Уже скачан полный архив другого выпуска (VersionId $newestLocalFullId). Сначала установите его. Повторно скачивать полный комплект не нужно.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (release.fullDownloadUri != null &&
                !fullDownloaded &&
                newerThanInstalled &&
                !newerFullAlreadyPresent &&
                !anotherFullAlreadyPresent) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _downloadFull(release),
                icon: const Icon(Icons.download_for_offline_outlined),
                label: Text(
                  partialFull == null
                      ? 'Скачать полный архив'
                      : partialFull.canResume
                      ? 'Продолжить полный архив'
                      : 'Начать полный архив заново',
                ),
              ),
            ],
          ],
          if (_error != null && _activeReleaseId == release.id) ...[
            const SizedBox(height: 8),
            SelectableText(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
    );
  }

  Widget _localClassifierCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Локальный классификатор',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 10),
          Text(
            'Установленная версия: ${_currentReleaseVersion ?? 'не установлена'}',
          ),
          if (_currentReleaseId != null) Text('VersionId: $_currentReleaseId'),
          if (_currentReleasePublishedAt != null)
            Text(
              'Дата выпуска: ${_formatDate(DateTime.parse(_currentReleasePublishedAt!))}',
            ),
          if (_currentReleaseId == null) ...[
            const SizedBox(height: 8),
            Text(
              'Полная выгрузка не установлена. Для первоначальной установки необходимо скачать и установить один полный выпуск. До этого дельта-обновления недоступны.',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const Divider(height: 24),
          Text(
            _latestRelease == null
                ? 'Последний выпуск ФНС ещё не проверен.'
                : 'Доступен выпуск: ${_latestRelease!.version} · VersionId ${_latestRelease!.id}',
          ),
          if (_partialFullDownloads.isNotEmpty) ...[
            const SizedBox(height: 8),
            const Divider(),
            Text(
              'Сохранённые загрузки и архивы, ожидающие проверки',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            for (final partial in _partialFullDownloads.values) ...[
              const SizedBox(height: 4),
              Text('VersionId ${partial.releaseId}'),
              Text(
                partial.totalBytes != null &&
                        partial.receivedBytes >= partial.totalBytes!
                    ? 'Получено полностью: ${_formatBytes(partial.receivedBytes)}'
                    : partial.totalBytes == null
                    ? 'Сохранено: ${_formatBytes(partial.receivedBytes)} · общий размер неизвестен'
                    : 'Получено: ${_formatBytes(partial.receivedBytes)} из ${_formatBytes(partial.totalBytes!)}'
                          ' · осталось ${_formatBytes(partial.remainingBytes ?? 0)}',
              ),
              Text(
                partial.totalBytes != null &&
                        partial.receivedBytes >= partial.totalBytes!
                    ? 'Полный объём получен. ZIP и SHA-256 будут проверены локально перед установкой.'
                    : 'Перед сетевой загрузкой приложение проверит, не является ли сохранённый файл уже готовым ZIP. Если он полный, будет использован без скачивания.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
          if (_installPhase != null) ...[
            const SizedBox(height: 8),
            Text(_installPhase!, style: Theme.of(context).textTheme.bodyMedium),
          ],
          if (_installing && _processingProgress != null) ...[
            const SizedBox(height: 8),
            _processingProgressCard(_processingProgress!),
          ],
          if (_installing) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: _total != null && _total! > 0
                  ? (_received / _total!).clamp(0.0, 1.0).toDouble()
                  : null,
            ),
            const SizedBox(height: 4),
            Text(
              '${(_installPhase ?? '').startsWith('Проверка') ? 'Проверено' : 'Скачано'}: ${_formatBytes(_received)}'
              '${_total == null ? '' : ' из ${_formatBytes(_total!)}'}'
              '${_total == null || (_installPhase ?? '').startsWith('Проверка') ? '' : ' · осталось ${_formatBytes((_total! - _received).clamp(0, _total!).toInt())}'}',
            ),
          ],
          if (_installing && _downloadControl != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: _downloadPaused ? null : _pauseInstallDownload,
                  icon: const Icon(Icons.pause),
                  label: const Text('Пауза'),
                ),
                OutlinedButton.icon(
                  onPressed: _cancelInstallDownload,
                  icon: const Icon(Icons.cancel_outlined),
                  label: const Text('Отменить загрузку'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _busy ? null : _checkCatalog,
                icon: const Icon(Icons.refresh),
                label: const Text('Проверить обновления'),
              ),
              FilledButton.tonalIcon(
                onPressed:
                    _busy ||
                        _pendingLocalFullReleaseId != null ||
                        (!_hasNewerRelease && _partialFullDownloads.isEmpty)
                    ? null
                    : _installLatestRelease,
                icon: const Icon(Icons.download_done),
                label: Text(
                  _pendingLocalFullReleaseId != null
                      ? 'Сначала установите скачанный полный выпуск'
                      : 'Загрузить и установить',
                ),
              ),
            ],
          ),
          if (_operationLog.isNotEmpty) ...[
            const Divider(height: 24),
            Text(
              'Журнал операции',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 6),
            Container(
              constraints: const BoxConstraints(maxHeight: 180),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _operationLog.length,
                itemBuilder: (context, index) => Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  child: SelectableText(
                    _operationLog[index],
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    ),
  );

  Widget _processingProgressCard(FiasPackageProgress progress) {
    final hasByteProgress =
        progress.bytesProcessed != null &&
        progress.bytesTotal != null &&
        progress.bytesTotal! > 0;
    final fraction = hasByteProgress
        ? (progress.bytesProcessed! / progress.bytesTotal!)
              .clamp(0.0, 1.0)
              .toDouble()
        : null;
    return Card(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(progress.stage, style: Theme.of(context).textTheme.titleSmall),
            if (progress.filePath != null) ...[
              const SizedBox(height: 4),
              SelectableText(
                progress.filePath!,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (progress.fileIndex != null && progress.fileCount != null) ...[
              const SizedBox(height: 4),
              Text('XML-файл ${progress.fileIndex} из ${progress.fileCount}'),
            ],
            if (hasByteProgress) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(value: fraction),
              const SizedBox(height: 4),
              Text(
                '${_formatBytes(progress.bytesProcessed!)} из ${_formatBytes(progress.bytesTotal!)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (progress.recordsProcessed != null) ...[
              const SizedBox(height: 4),
              Text('Записей обработано: ${progress.recordsProcessed}'),
            ],
            if (progress.message != null) ...[
              const SizedBox(height: 4),
              Text(
                progress.message!,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _scheduleCard() => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Автоматическое обновление',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            'Планировщик Windows запускает фоновый worker по расписанию. '
            'Приложение должно быть установлено через deploy.ps1, а пользователь '
            'должен быть авторизован в Windows.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Включить ежедневное обновление'),
            subtitle: Text(
              _scheduleRegistered
                  ? 'Задача зарегистрирована в Планировщике Windows.'
                  : 'Задача пока не зарегистрирована.',
            ),
            value: _scheduleEnabled,
            onChanged: _scheduleBusy
                ? null
                : (value) => setState(() => _scheduleEnabled = value),
          ),
          Row(
            children: [
              const Text('Время запуска'),
              const SizedBox(width: 16),
              DropdownButton<int>(
                value: _scheduleHour,
                items: [
                  for (var hour = 0; hour < 24; hour++)
                    DropdownMenuItem(
                      value: hour,
                      child: Text(hour.toString().padLeft(2, '0')),
                    ),
                ],
                onChanged: _scheduleBusy || !_scheduleEnabled
                    ? null
                    : (value) => setState(() => _scheduleHour = value ?? 3),
              ),
              const Text(':'),
              DropdownButton<int>(
                value: _scheduleMinute,
                items: const [0, 15, 30, 45]
                    .map(
                      (minute) => DropdownMenuItem(
                        value: minute,
                        child: Text(minute.toString().padLeft(2, '0')),
                      ),
                    )
                    .toList(),
                onChanged: _scheduleBusy || !_scheduleEnabled
                    ? null
                    : (value) => setState(() => _scheduleMinute = value ?? 0),
              ),
              const Spacer(),
              FilledButton.tonal(
                onPressed: _scheduleBusy ? null : _saveSchedule,
                child: Text(_scheduleBusy ? 'Сохранение...' : 'Применить'),
              ),
            ],
          ),
          if (_scheduleMessage != null) ...[
            const SizedBox(height: 8),
            SelectableText(_scheduleMessage!),
          ],
          if (!Platform.isWindows)
            const Text('Планировщик доступен только в Windows.'),
        ],
      ),
    ),
  );


  Widget _installPipelineCard() {
    final phase = _installPhase ?? '';
    final success = phase == 'Установка завершена успешно';
    final failure = phase == 'Установка завершилась ошибкой';
    final paused = phase == 'Загрузка приостановлена';
    const stages = <String>[
      'Подготовка хранилища и блокировка',
      'Повторная проверка каталога ФНС',
      'Загрузка полного архива и SHA-256',
      'Распаковка XML-файлов',
      'Структурная проверка XML',
      'Проверка идентификаторов и связей',
      'Создание SQLite и резервной копии',
      'Завершение установки',
    ];
    var active = 0;
    if (phase.contains('Повторная проверка')) active = 1;
    if (phase.contains('Загрузка')) active = 2;
    if (phase.contains('Чтение XML')) active = 3;
    if (phase.contains('Структурная проверка')) active = 4;
    if (phase.contains('Логическая проверка')) active = 5;
    if (phase.contains('Создание новой локальной базы')) active = 6;
    if (success) active = 7;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text('Этапы обновления', style: Theme.of(context).textTheme.titleMedium)),
                if (_installing) const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                if (success) const Chip(avatar: Icon(Icons.check_circle, size: 16), label: Text('Успешно')),
                if (failure) const Chip(avatar: Icon(Icons.error_outline, size: 16), label: Text('Ошибка')),
                if (paused) const Chip(avatar: Icon(Icons.pause, size: 16), label: Text('Пауза')),
              ],
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < stages.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    SizedBox(
                      width: 26,
                      child: Icon(
                        success || i < active ? Icons.check_circle
                            : failure && i == active ? Icons.error
                            : _installing && i == active ? Icons.sync
                            : Icons.radio_button_unchecked,
                        size: 18,
                      ),
                    ),
                    Expanded(child: Text(stages[i], style: TextStyle(fontWeight: _installing && i == active ? FontWeight.w600 : FontWeight.normal))),
                    if (success || i < active) const Text('Готово', style: TextStyle(fontSize: 11)),
                    if (_installing && i == active) const Text('Сейчас', style: TextStyle(fontSize: 11)),
                  ],
                ),
              ),
            if (_installing) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: _total != null && _total! > 0 ? (_received / _total!).clamp(0.0, 1.0).toDouble() : null,
              ),
              const SizedBox(height: 5),
              Text(
                (_installPhase ?? 'Выполняется') + ' · ' + _formatBytes(_received) +
                (_total == null ? '' : ' из ' + _formatBytes(_total!)),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (_processingProgress != null) _processingProgressCard(_processingProgress!),
              if (_downloadControl != null)
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton.icon(onPressed: _downloadPaused ? null : _pauseInstallDownload, icon: const Icon(Icons.pause), label: const Text('Пауза')),
                    TextButton.icon(onPressed: _cancelInstallDownload, icon: const Icon(Icons.cancel_outlined), label: const Text('Отменить')),
                  ],
                ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              SelectableText(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            if (_operationLog.isEmpty && !_installing)
              const Text('Здесь будет показана последовательность действий при установке выпуска.'),
          ],
        ),
      ),
    );
  }

  Widget _storageSummaryCard() {
    final managed = _storageAreas.where((area) => !area.isSource).toList();
    final bytes = managed.fold<int>(0, (sum, area) => sum + area.totalBytes);
    final files = managed.fold<int>(0, (sum, area) => sum + area.files.length);
    return Card(
      child: ExpansionTile(
        leading: const Icon(Icons.folder_open_outlined),
        title: const Text('Локальное хранилище'),
        subtitle: Text(_formatBytes(bytes) + ' · ' + files.toString() + ' файлов'),
        trailing: IconButton(
          tooltip: 'Обновить сведения',
          onPressed: _scanning ? null : _refreshStorage,
          icon: const Icon(Icons.refresh),
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(children: [
              if (_rootDirectory != null) SelectableText(_rootDirectory!),
              for (final area in _storageAreas) _storageAreaCard(area),
            ]),
          ),
        ],
      ),
    );
  }

  Widget _operationLogCard() => Card(
    child: ExpansionTile(
      initiallyExpanded: _installing || _operationLog.isNotEmpty,
      leading: const Icon(Icons.receipt_long_outlined),
      title: const Text('Подробный журнал'),
      subtitle: Text(_operationLog.isEmpty ? 'Операции ещё не выполнялись' : _operationLog.length.toString() + ' записей'),
      children: [
        if (_operationLog.isEmpty)
          const Padding(padding: EdgeInsets.all(16), child: Text('Журнал будет заполняться по мере выполнения этапов.'))
        else
          Container(
            width: double.infinity,
            constraints: const BoxConstraints(maxHeight: 260),
            padding: const EdgeInsets.all(12),
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: _operationLog.length,
              itemBuilder: (context, index) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: SelectableText(_operationLog[index], style: Theme.of(context).textTheme.bodySmall),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _updatesTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
      children: [
        _localClassifierCard(),
        _installPipelineCard(),
        _scheduleCard(),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(child: Text('История выпусков ФНС', style: Theme.of(context).textTheme.titleMedium)),
                    if (_checking) const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                    if (!_checking && _deltaReleases.isNotEmpty) Text(_deltaReleases.length.toString() + ' версий'),
                  ],
                ),
                const SizedBox(height: 6),
                const Text('Напротив каждой версии видны состояния полного архива и дельты. Скачивание, установка и проверка отображаются отдельно.'),
                const SizedBox(height: 12),
                if (_deltaReleases.isEmpty && !_checking)
                  const Text('Пока нет списка выпусков. Нажмите «Проверить обновления».')
                else
                  for (final release in _deltaReleases) _deltaReleaseTile(release),
                if (_localArchivesOutsideCatalog.isNotEmpty) ...[
                  const Divider(height: 24),
                  Text('Локальные дельта-архивы вне каталога', style: Theme.of(context).textTheme.titleSmall),
                  for (final archive in _localArchivesOutsideCatalog)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.inventory_2_outlined),
                      title: Text('VersionId ' + archive.releaseId),
                      subtitle: Text(p.basename(archive.file.path) + ' · ' + _formatBytes(archive.bytes)),
                      trailing: IconButton(
                        tooltip: 'Удалить архив',
                        onPressed: _busy ? null : () => _deleteDeltaArchive(archive),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        _operationLogCard(),
        _storageSummaryCard(),
        const Card(
          child: Padding(
            padding: EdgeInsets.all(14),
            child: Text('Полный выпуск устанавливается в локальную SQLite с сохранением предыдущей версии в резервной копии. Таблицы ADR/FIAC SQL Server не изменяются. Дельты можно скачать и проверить, но применение дельта-обновлений к SQLite пока не реализовано.'),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('ГАР · Центр обновления'),
      actions: [
        IconButton(
          tooltip: 'Проверить каталог ФНС',
          onPressed: _busy ? null : _checkCatalog,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: _rootDirectory == null
        ? const Center(child: CircularProgressIndicator())
        : _updatesTab(),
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
