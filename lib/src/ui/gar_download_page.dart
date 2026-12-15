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
  double _downloadSpeedBytesPerSecond = 0;
  DateTime? _speedWindowStartedAt;
  int _speedWindowStartedBytes = 0;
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
      if (mounted) await _checkCatalog();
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

  Future<void> _installLatestRelease() async {
    final rootPath = _rootDirectory;
    if (rootPath == null || _busy) return;
    if (_latestRelease == null && _partialFullDownloads.isNotEmpty) {
      await _checkCatalog();
    }
    final release = _latestRelease;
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
        title: const Text('Установить обновление ГАР?'),
        content: Text(
          'Будет загружен официальный архив ФНС. Приложение проверит его '
          'содержимое и соберёт новую версию локального классификатора. '
          'Предыдущая версия останется в резервной копии, поэтому её можно '
          'будет восстановить при необходимости.\n\n'
          'Новая версия: ${fullRelease.version}\n\n'
          'Обратите внимание: таблицы ADR/FIAC в SQL Server Medialog '
          'эта операция не изменяет. Убедитесь, что на диске достаточно '
          'свободного места.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Загрузить и установить'),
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
      _resetDownloadSpeed();
      _operationLog.clear();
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
      if (latest.id != fullRelease.id) {
        throw StateError(
          'Каталог ФНС уже опубликовал другой выпуск. Повторите проверку обновлений.',
        );
      }
      final latestFull = latest.forFullDownload();
      if (_currentReleaseId == latestFull.id) {
        _logOperation('Локальный классификатор уже содержит этот выпуск.');
        setState(() => _installPhase = 'Обновление не требуется');
        return;
      }
      if (_currentReleaseId != null) {
        final currentId = BigInt.tryParse(_currentReleaseId!);
        final latestId = BigInt.tryParse(latestFull.id);
        if (currentId != null && latestId != null && latestId <= currentId) {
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
            _updateDownloadSpeed(received);
          });
        },
      );
      final package = await downloader.download(latestFull);
      _downloadControl = null;
      _downloadPaused = false;
      _logOperation(
        'Архив загружен: ${_formatBytes(package.byteLength)}, SHA-256 ${package.sha256}.',
      );

      _setInstallPhase('Чтение XML из ZIP по одному');
      final processor = FiasZipPackageProcessor(
        stagingDirectory: Directory(p.join(root.path, 'staging')),
        maxFileBytes: 100 * 1024 * 1024 * 1024,
      );
      final prepared = await processor.prepare(latestFull, package);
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
          _latestRelease = latestFull;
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
    if (control == null || !(_installing || _downloading || _fullDownloading)) {
      return;
    }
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
    if (control == null || !(_installing || _downloading || _fullDownloading)) {
      return;
    }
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
    FiasDownloadControl? control,
  }) => FiasArchiveDownloader(
    catalog: _catalog,
    storageDirectory: downloads,
    maxDownloadBytes: maxBytes,
    timeout: const Duration(minutes: 30),
    control: control,
    status: (phase) {
      if (!mounted) return;
      setState(() {
        _operationStatus = phase;
        if (phase.startsWith('Проверка')) {
          // Pause/cancel applies to the network stream, not local hashing
          // or ZIP verification.
          _downloadControl = null;
          _downloadPaused = false;
        } else if (phase == 'Загрузка архива из сети') {
          _downloadControl = control;
          _downloadPaused = control?.isPaused ?? false;
        }
      });
    },
    progress: (received, total) {
      if (!mounted) return;
      setState(() {
        _received = received;
        _total = total;
        _updateDownloadSpeed(received);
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
      _resetDownloadSpeed();
      _deltaPackage = null;
      _deltaPrepared = null;
      _deltaValidation = null;
      _downloadControl = FiasDownloadControl();
      _downloadPaused = false;
    });

    final downloadControl = _downloadControl!;
    try {
      final downloads = Directory(p.join(root, 'downloads'));
      final deltaRelease = release.forDeltaDownload();
      final package = await _downloader(
        downloads: downloads,
        maxBytes: 20 * 1024 * 1024 * 1024,
        control: downloadControl,
      ).download(deltaRelease);
      _downloadControl = null;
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
    } on FiasDownloadPausedException {
      if (mounted) {
        setState(() {
          _operationStatus = 'Загрузка приостановлена';
          _error = null;
        });
      }
    } on FiasDownloadCancelledException {
      if (mounted) {
        setState(() {
          _operationStatus = 'Загрузка отменена';
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      _downloadControl = null;
      _downloadPaused = false;
      if (mounted) {
        setState(() {
          _downloading = false;
          _processing = false;
        });
        await _scanLocalDeltaArchives(Directory(root));
      }
    }
  }

  String _friendlyInstallPhase(String? phase) {
    return switch (phase) {
      'Подготовка обновления' => 'Подготавливаем обновление',
      'Повторная проверка каталога ФНС' => 'Проверяем актуальность выпуска',
      'Загрузка полного архива ФНС' => 'Загружаем данные ФНС',
      'Загрузка архива из сети' => 'Загружаем данные ФНС',
      'Проверка SHA-256 архива' => 'Проверяем целостность загруженных данных',
      'Проверка SHA-256 ранее скачанного архива' =>
        'Проверяем сохранённые данные',
      'Проверка целостности ZIP и CRC' => 'Проверяем целостность архива',
      'Чтение XML из ZIP по одному' => 'Подготавливаем данные',
      'Структурная проверка XML' => 'Проверяем структуру данных',
      'Логическая проверка идентификаторов и связей' =>
        'Проверяем адреса и связи между ними',
      'Создание новой локальной базы SQLite' =>
        'Собираем новую версию классификатора',
      'Установка завершена успешно' => 'Обновление успешно завершено',
      'Загрузка приостановлена' => 'Загрузка приостановлена',
      'Загрузка отменена' => 'Загрузка отменена',
      'Установка завершилась ошибкой' => 'Не удалось завершить обновление',
      'Обновление не требуется' => 'Установлена последняя версия',
      null => '',
      _ => phase ?? '',
    };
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

  void _resetDownloadSpeed() {
    _downloadSpeedBytesPerSecond = 0;
    _speedWindowStartedAt = null;
    _speedWindowStartedBytes = _received;
  }

  void _updateDownloadSpeed(int received) {
    final now = DateTime.now();
    if (_speedWindowStartedAt == null) {
      _speedWindowStartedAt = now;
      _speedWindowStartedBytes = received;
      return;
    }
    final elapsed = now.difference(_speedWindowStartedAt!);
    if (elapsed >= const Duration(seconds: 1)) {
      final delta = received - _speedWindowStartedBytes;
      _downloadSpeedBytesPerSecond = delta > 0
          ? delta / elapsed.inMicroseconds * Duration.microsecondsPerSecond
          : 0;
      _speedWindowStartedAt = now;
      _speedWindowStartedBytes = received;
    }
  }

  String _formatSpeed(double bytesPerSecond) =>
      '${_formatBytes(bytesPerSecond.round())}/с';

  String _formatRemainingTime() {
    if (_total == null || _downloadSpeedBytesPerSecond <= 0) {
      return 'Осталось времени: рассчитываем...';
    }
    final remaining = (_total! - _received).clamp(0, _total!).toInt();
    if (remaining == 0) return 'Осталось времени: менее секунды';
    final seconds = (remaining / _downloadSpeedBytesPerSecond).ceil();
    final duration = Duration(seconds: seconds);
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60);
    final secs = duration.inSeconds.remainder(60);
    if (hours > 0) return 'Осталось: $hours ч $minutes мин';
    if (minutes > 0) return 'Осталось: $minutes мин $secs сек';
    return 'Осталось: $secs сек';
  }

  String _formatDate(DateTime value) {
    final local = value.toLocal();
    return '${local.day.toString().padLeft(2, '0')}.${local.month.toString().padLeft(2, '0')}.${local.year} ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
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
      _resetDownloadSpeed();
      _error = null;
      _downloadControl = FiasDownloadControl();
      _downloadPaused = false;
    });
    final downloadControl = _downloadControl!;
    try {
      final package = await _downloader(
        downloads: Directory(p.join(root, 'full_downloads')),
        maxBytes: 100 * 1024 * 1024 * 1024,
        control: downloadControl,
      ).download(release.forFullDownload());
      _downloadControl = null;
      if (!mounted) return;
      setState(() {
        _fullPackages[release.id] = package;
        _operationStatus = 'Полный архив скачан и проверен по SHA-256';
      });
      await _scanLocalFullArchives(Directory(root));
      await _refreshStorage();
    } on FiasDownloadPausedException {
      if (mounted) {
        setState(() {
          _operationStatus = 'Загрузка приостановлена';
          _error = null;
        });
      }
    } on FiasDownloadCancelledException {
      if (mounted) {
        setState(() {
          _operationStatus = 'Загрузка отменена';
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _operationStatus = 'Загрузка полного архива завершилась ошибкой';
          _error = error.toString();
        });
      }
    } finally {
      _downloadControl = null;
      _downloadPaused = false;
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

  Widget _storageSummaryCard() {
    final managed = _storageAreas.where((area) => !area.isSource).toList();
    final totalBytes = managed.fold<int>(
      0,
      (sum, area) => sum + area.totalBytes,
    );
    final totalFiles = managed.fold<int>(
      0,
      (sum, area) => sum + area.files.length,
    );

    return Card(
      child: ExpansionTile(
        leading: const Icon(Icons.folder_open_outlined),
        title: const Text('Файлы и локальное хранилище'),
        subtitle: Text(
          '$totalFiles файлов · ${_formatBytes(totalBytes)} · ${managed.length} разделов',
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: SelectableText(_rootDirectory ?? 'Определение каталога...'),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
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
          for (final area in _storageAreas) _storageAreaCard(area),
          const SizedBox(height: 8),
          const Text(
            'Просмотр файлов не изменяет данные. ZIP-архивы и временные файлы '
            'можно проверить здесь, не перегружая основной экран техническими деталями.',
            style: TextStyle(fontSize: 12),
          ),
        ],
      ),
    );
  }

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
            if (!(_installPhase ?? '').startsWith('Проверка')) ...[
              const SizedBox(height: 4),
              Text(
                'Скорость: ${_formatSpeed(_downloadSpeedBytesPerSecond)} · ${_formatRemainingTime()}',
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (_downloadControl != null) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _downloadPaused ? null : _pauseInstallDownload,
                    icon: const Icon(Icons.pause),
                    label: const Text('Пауза'),
                  ),
                  TextButton.icon(
                    onPressed: _cancelInstallDownload,
                    icon: const Icon(Icons.close),
                    label: const Text('Отменить'),
                  ),
                ],
              ),
            ],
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
                  onPressed: _busy ? null : () => _downloadDelta(release),
                  icon: const Icon(Icons.download),
                  label: Text(
                    partialDelta == null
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
            if (release.fullDownloadUri != null && !fullDownloaded) ...[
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

  Widget _localClassifierCard() {
    final theme = Theme.of(context);
    final hasCurrent = _currentReleaseVersion != null;
    final checking = _checking;
    final hasUpdate = _hasNewerRelease;
    final title = _installing
        ? 'Обновляем классификатор'
        : checking
        ? 'Проверяем наличие обновлений'
        : _error != null
        ? 'Не удалось проверить обновления'
        : _latestRelease == null
        ? 'Проверка ещё не выполнена'
        : hasUpdate
        ? 'Доступно новое обновление'
        : hasCurrent
        ? 'Классификатор актуален'
        : 'Готово к первой установке';
    final subtitle = _installing
        ? 'Не закрывайте приложение до завершения операции.'
        : checking
        ? 'Получаем сведения из официального каталога ФНС.'
        : _error != null
        ? 'Проверьте подключение к интернету и попробуйте ещё раз.'
        : _latestRelease == null
        ? 'Приложение проверит официальный каталог ФНС автоматически.'
        : hasUpdate
        ? 'Доступна версия ${_latestRelease!.version}. Её можно установить сейчас.'
        : hasCurrent
        ? 'Новых выпусков не обнаружено.'
        : 'Найдена версия ${_latestRelease!.version}. Её можно установить.';
    final statusColor = _installing
        ? theme.colorScheme.primary
        : _error != null
        ? theme.colorScheme.error
        : hasUpdate || (!hasCurrent && _latestRelease != null)
        ? theme.colorScheme.tertiary
        : theme.colorScheme.primary;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(
                    _installing
                        ? Icons.sync
                        : _error != null
                        ? Icons.cloud_off_outlined
                        : hasUpdate
                        ? Icons.system_update_alt
                        : Icons.verified_outlined,
                    color: statusColor,
                    size: 26,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: theme.textTheme.titleLarge),
                      const SizedBox(height: 4),
                      Text(subtitle, style: theme.textTheme.bodyMedium),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.55,
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'УСТАНОВЛЕННАЯ ВЕРСИЯ',
                    style: theme.textTheme.labelSmall,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _currentReleaseVersion ?? 'Пока не установлена',
                    style: theme.textTheme.titleMedium,
                  ),
                  if (_latestRelease != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      'ПОСЛЕДНИЙ ВЫПУСК ФНС',
                      style: theme.textTheme.labelSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _latestRelease!.version,
                      style: theme.textTheme.titleMedium,
                    ),
                    Text(
                      'Опубликован ${_formatDate(_latestRelease!.publishedAt)}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ],
              ),
            ),
            if (_installing) ...[
              const SizedBox(height: 18),
              Text(
                _friendlyInstallPhase(_installPhase),
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  minHeight: 9,
                  value: _total != null && _total! > 0
                      ? (_received / _total!).clamp(0.0, 1.0).toDouble()
                      : null,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _total == null
                    ? 'Получено ${_formatBytes(_received)}'
                    : '${_formatBytes(_received)} из ${_formatBytes(_total!)}',
                style: theme.textTheme.bodySmall,
              ),
              Text(
                'Скорость: ${_formatSpeed(_downloadSpeedBytesPerSecond)} · ${_formatRemainingTime()}',
                style: theme.textTheme.bodySmall,
              ),
              if (_downloadControl != null) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _downloadPaused ? null : _pauseInstallDownload,
                      icon: const Icon(Icons.pause),
                      label: const Text('Пауза'),
                    ),
                    TextButton.icon(
                      onPressed: _cancelInstallDownload,
                      icon: const Icon(Icons.close),
                      label: const Text('Отменить'),
                    ),
                  ],
                ),
              ],
            ],
            if (_error != null && !_installing) ...[
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.errorContainer.withValues(
                    alpha: 0.55,
                  ),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Не удалось завершить проверку или обновление.',
                      style: TextStyle(
                        color: theme.colorScheme.onErrorContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Попробуйте ещё раз. Если ошибка повторится, откройте подробности и передайте их специалисту.',
                      style: TextStyle(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: const Text('Подробности ошибки'),
                      children: [
                        SelectableText(
                          _error!,
                          style: TextStyle(
                            color: theme.colorScheme.onErrorContainer,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
            if (!_installing) ...[
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _busy
                      ? null
                      : _error != null || _latestRelease == null
                      ? _checkCatalog
                      : hasUpdate || !hasCurrent
                      ? _installLatestRelease
                      : _checkCatalog,
                  icon: checking
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          _error != null || _latestRelease == null
                              ? Icons.cloud_sync_outlined
                              : hasUpdate || !hasCurrent
                              ? Icons.download_rounded
                              : Icons.refresh,
                        ),
                  label: Text(
                    checking
                        ? 'Проверяем...'
                        : _error != null || _latestRelease == null
                        ? 'Повторить проверку'
                        : hasUpdate || !hasCurrent
                        ? 'Установить обновление'
                        : 'Проверить ещё раз',
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Обновление устанавливается в локальный классификатор. '
                'Таблицы ADR/FIAC в SQL Server Medialog не изменяются.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (_installPhase == 'Установка завершена успешно' &&
                !_installing) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(Icons.check_circle, color: theme.colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _message ?? 'Новая версия установлена.',
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _scheduleCard() => Card(
    child: ExpansionTile(
      leading: const Icon(Icons.schedule_outlined),
      title: const Text('Автоматическое обновление'),
      subtitle: Text(
        _scheduleRegistered
            ? 'Включено в настройках: ${_scheduleHour.toString().padLeft(2, '0')}:${_scheduleMinute.toString().padLeft(2, '0')}'
            : 'Выключено. Можно настроить проверку и установку без ручного запуска.',
      ),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Windows будет запускать фоновое обновление каждый день в выбранное время. '
          'Если новой версии нет, данные не скачиваются. Для работы компьютер должен '
          'быть включён, а пользователь авторизован в Windows.',
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Включить ежедневное обновление'),
          value: _scheduleEnabled,
          onChanged: _scheduleBusy
              ? null
              : (value) => setState(() => _scheduleEnabled = value),
        ),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            const Text('Время'),
            const SizedBox(width: 12),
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
            FilledButton.tonal(
              onPressed: _scheduleBusy ? null : _saveSchedule,
              child: Text(_scheduleBusy ? 'Сохранение...' : 'Сохранить'),
            ),
          ],
        ),
        if (_scheduleMessage != null) ...[
          const SizedBox(height: 8),
          SelectableText(_scheduleMessage!),
        ],
        if (!Platform.isWindows)
          const Text('Автоматический запуск доступен только в Windows.'),
      ],
    ),
  );

  Widget _updatesTab() {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 12),
          child: Text(
            'Управление обновлением ГАР',
            style: theme.textTheme.headlineSmall,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 16),
          child: Text(
            'Здесь можно проверить актуальность адресного классификатора, '
            'установить свежую версию и настроить автоматическое обновление.',
            style: theme.textTheme.bodyMedium,
          ),
        ),
        _localClassifierCard(),
        const SizedBox(height: 12),
        _scheduleCard(),
        const SizedBox(height: 12),
        Card(
          child: ExpansionTile(
            leading: const Icon(Icons.tune_outlined),
            title: const Text('Дополнительные инструменты'),
            subtitle: const Text(
              'История выпусков, файлы и техническая информация',
            ),
            childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            children: [
              _storageSummaryCard(),
              const SizedBox(height: 8),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'История выпусков ФНС',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Этот раздел нужен для просмотра доступных архивов и диагностики. '
                        'Для обычного обновления возвращаться сюда не требуется.',
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _checkCatalog,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Обновить историю'),
                      ),
                      if (_message != null && _activeReleaseId == null) ...[
                        const SizedBox(height: 8),
                        Text(_message!),
                      ],
                      if (_deltaReleases.isNotEmpty) ...[
                        const Divider(height: 24),
                        Text('${_deltaReleases.length} выпусков в каталоге'),
                        const SizedBox(height: 6),
                        for (final release in _deltaReleases)
                          _deltaReleaseTile(release),
                      ],
                      if (_localArchivesOutsideCatalog.isNotEmpty) ...[
                        const Divider(height: 24),
                        Text(
                          'Архивы, которых нет в текущем каталоге',
                          style: theme.textTheme.titleSmall,
                        ),
                        for (final archive in _localArchivesOutsideCatalog)
                          ListTile(
                            dense: true,
                            leading: const Icon(Icons.archive_outlined),
                            title: Text('Локальный архив ${archive.releaseId}'),
                            subtitle: Text(
                              '${p.basename(archive.file.path)} · ${_formatBytes(archive.bytes)}',
                            ),
                            trailing: IconButton(
                              tooltip: 'Удалить архив',
                              onPressed: _busy
                                  ? null
                                  : () => _deleteDeltaArchive(archive),
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ),
                      ],
                      if (_error != null && _activeReleaseId == null) ...[
                        const Divider(height: 20),
                        SelectableText(
                          _error!,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (_operationLog.isNotEmpty)
                Card(
                  child: ExpansionTile(
                    leading: const Icon(Icons.receipt_long_outlined),
                    title: const Text('Журнал последней операции'),
                    subtitle: Text('${_operationLog.length} записей'),
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 220),
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: _operationLog.length,
                          itemBuilder: (context, index) => ListTile(
                            dense: true,
                            title: SelectableText(
                              _operationLog[index],
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => _updatesTab();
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
