import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:medialog_fias/medialog_fias.dart';
import 'package:path/path.dart' as p;

/// Экран локального хранилища и загрузки дельта-выпусков ГАР.
class GarDownloadPage extends StatefulWidget {
  const GarDownloadPage({super.key, this.settingsService});

  final AppSettingsService? settingsService;

  @override
  State<GarDownloadPage> createState() => _GarDownloadPageState();
}

class _GarDownloadPageState extends State<GarDownloadPage> {
  late final AppSettingsService _settings;
  final _catalog = FiasReleaseCatalogClient();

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
  String? _selectedReleaseId;
  DateTime? _lastCheckedAt;
  bool _installing = false;
  FiasDownloadControl? _downloadControl;
  bool _downloadPaused = false;
  String? _installPhase;
  FiasPackageProgress? _processingProgress;
  final List<String> _operationLog = [];
  Future<void> _logWriteQueue = Future<void>.value();
  int _received = 0;
  int? _total;
  bool _checking = false;
  bool _downloading = false;
  bool _fullDownloading = false;
  bool _processing = false;
  bool _scanning = false;
  bool _storageInitializing = true;

  bool get _busy =>
      _storageInitializing ||
      _checking ||
      _downloading ||
      _fullDownloading ||
      _processing ||
      _installing ||
      false;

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
    _settings = widget.settingsService ?? AppSettingsService();
    _initializeStorage();
  }

  @override
  void dispose() {
    super.dispose();
  }

  Future<void> _initializeStorage() async {
    try {
      final root = await _settings.dataDirectory;
      if (!mounted) return;
      setState(() => _rootDirectory = root.path);
      await root.create(recursive: true);
      if (!mounted) return;
      await _loadOperationLog(root);
      await _loadCurrentVersion(root);
      await _refreshStorage();
    } catch (error) {
      if (mounted) {
        setState(() {
          _rootDirectory = null;
          _error = 'Не удалось определить хранилище: $error';
        });
      }
    } finally {
      if (mounted) setState(() => _storageInitializing = false);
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

  Future<void> _refreshStorage() async {
    if (_scanning) return;
    setState(() => _scanning = true);
    try {
      final root = Directory(
        _rootDirectory ?? (await _settings.directory).path,
      );
      await _scanLocalDeltaArchives(root);
      await _scanLocalFullArchives(root);
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Не удалось обновить сведения об архивах: $error');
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
        _selectedReleaseId = deltas.any((item) => item.id == _selectedReleaseId)
            ? _selectedReleaseId
            : latest?.id ?? (deltas.isEmpty ? null : deltas.first.id);
        _lastCheckedAt = DateTime.now();
        _message = latest == null
            ? 'Последний выпуск в каталоге не найден.'
            : 'Последний выпуск: ${latest.version} (VersionId ${latest.id}). В каталоге найдено выпусков: ${deltas.length}.';
      });
      for (final release in deltas) {
        unawaited(_loadRemoteSizes(release));
      }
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

  Widget _releaseRow(FiasRelease release) {
    final fullLocal = _localFullArchives[release.id];
    final deltaLocal = _localDeltaArchives[release.id];
    final partialFull = _partialFullDownloads[release.id];
    final partialDelta = _partialDeltaDownloads[release.id];
    final currentId = BigInt.tryParse(_currentReleaseId ?? '');
    final releaseId = BigInt.tryParse(release.id);
    final installed = currentId != null && releaseId != null && releaseId <= currentId;
    final fullStatus = installed ? 'В базе' : fullLocal != null ? 'Скачан' : partialFull != null ? 'Частично' : release.fullDownloadUri == null ? 'Нет' : 'Не скачан';
    final deltaStatus = installed ? 'В базе' : deltaLocal != null ? 'Скачана' : partialDelta != null ? 'Частично' : release.deltaDownloadUri == null ? 'Нет' : _currentReleaseId == null ? 'Нужна полная' : release.id != _nextDeltaReleaseId ? 'Ожидает' : 'Не скачана';
    final selected = _selectedReleaseId == release.id;
    return Material(
      color: selected ? Theme.of(context).colorScheme.secondaryContainer : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => setState(() => _selectedReleaseId = release.id),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
          child: Row(children: [
            SizedBox(width: 112, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(release.version, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(_formatDate(release.publishedAt), style: Theme.of(context).textTheme.bodySmall),
            ])),
            Expanded(child: _statusLabel('Полный', fullStatus)),
            Expanded(child: _statusLabel('Дельта', deltaStatus)),
            SizedBox(width: 104, child: Text(
              installed ? 'Установлен' : release.id == _latestRelease?.id ? 'Последний' : 'Доступен',
              textAlign: TextAlign.end,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600, color: installed ? Theme.of(context).colorScheme.primary : null),
            )),
          ]),
        ),
      ),
    );
  }

  Widget _statusLabel(String title, String value) => Padding(
    padding: const EdgeInsets.only(right: 6),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      const SizedBox(height: 2),
      Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
    ]),
  );

  Widget _releaseDetails() {
    final matching = _deltaReleases.where((item) => item.id == _selectedReleaseId);
    final release = matching.isEmpty ? null : matching.first;
    if (release == null) {
      return Card(child: Padding(
        padding: const EdgeInsets.all(20),
        child: Text(_deltaReleases.isEmpty
            ? 'Сначала проверьте каталог ФНС. Здесь появятся сведения о выпусках.'
            : 'Выберите выпуск в списке, чтобы посмотреть архивы и доступные действия.'),
      ));
    }
    final fullLocal = _localFullArchives[release.id];
    final deltaLocal = _localDeltaArchives[release.id];
    final partialFull = _partialFullDownloads[release.id];
    final partialDelta = _partialDeltaDownloads[release.id];
    final fullPackage = _fullPackages[release.id];
    final deltaPackage = _deltaPackage?.filePath == deltaLocal?.file.path ? _deltaPackage : null;
    final currentId = BigInt.tryParse(_currentReleaseId ?? '');
    final releaseId = BigInt.tryParse(release.id);
    final installed = currentId != null && releaseId != null && releaseId <= currentId;
    final canInstall = fullLocal != null && !installed &&
        (_pendingLocalFullReleaseId == null || _pendingLocalFullReleaseId == release.id);
    return Card(child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('Выпуск \${release.version}', style: Theme.of(context).textTheme.titleLarge)),
          if (installed) const Chip(avatar: Icon(Icons.check_circle, size: 16), label: Text('Установлен')),
        ]),
        Text('VersionId \${release.id} · \${_formatDate(release.publishedAt)}', style: Theme.of(context).textTheme.bodySmall),
        const Divider(height: 24),
        _archiveDetails(title: 'Полный архив', available: release.fullDownloadUri != null, local: fullLocal, partial: partialFull, remoteSize: _remoteFullSizes[release.id], package: fullPackage, unavailableText: 'ФНС не опубликовала полный архив этого выпуска.'),
        const Divider(height: 24),
        _archiveDetails(title: 'Дельта', available: release.deltaDownloadUri != null, local: deltaLocal, partial: partialDelta, remoteSize: _remoteDeltaSizes[release.id], package: deltaPackage, unavailableText: 'Для этого выпуска дельта не опубликована.'),
        if (deltaLocal != null) ...[
          const SizedBox(height: 8),
          const Text('Дельта скачана и прошла структурную проверку. Её применение к SQLite пока не реализовано.', style: TextStyle(fontSize: 12)),
        ],
        if (_deltaPrepared?.release.id == release.id && _deltaValidation != null) ...[
          const SizedBox(height: 8),
          Text('Результат проверки: \${_deltaValidation!.isValid ? 'успешно' : 'обнаружены ошибки'}', style: TextStyle(
            color: _deltaValidation!.isValid ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.error,
            fontWeight: FontWeight.w600,
          )),
          for (final error in _deltaValidation!.errors) Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          for (final warning in _deltaValidation!.warnings) Text('Предупреждение: $warning'),
        ],
        if (_error != null && _activeReleaseId == release.id) ...[
          const SizedBox(height: 8),
          SelectableText(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ],
        const Divider(height: 24),
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (release.fullDownloadUri != null && fullLocal == null && !installed &&
              (_pendingLocalFullReleaseId == null || _pendingLocalFullReleaseId == release.id))
            FilledButton.tonalIcon(
              onPressed: _busy ? null : () => _downloadFull(release),
              icon: const Icon(Icons.download),
              label: Text(partialFull == null ? 'Скачать полный архив' : partialFull.canResume ? 'Продолжить загрузку' : 'Скачать заново'),
            ),
          if (canInstall) FilledButton.icon(
            onPressed: _busy ? null : () => _installLatestRelease(requestedRelease: release),
            icon: const Icon(Icons.install_desktop), label: const Text('Установить выпуск'),
          ),
          if (release.deltaDownloadUri != null && deltaLocal == null && _currentReleaseId != null && release.id == _nextDeltaReleaseId)
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _downloadDelta(release),
              icon: const Icon(Icons.download_outlined),
              label: Text(partialDelta == null ? 'Скачать дельту' : partialDelta.canResume ? 'Продолжить загрузку дельты' : 'Скачать дельту заново'),
            ),
          if (fullLocal != null && !installed) TextButton.icon(
            onPressed: _busy ? null : () => _deleteDeltaArchive(fullLocal),
            icon: const Icon(Icons.delete_outline), label: const Text('Удалить полный архив'),
          ),
          if (deltaLocal != null) TextButton.icon(
            onPressed: _busy ? null : () => _deleteDeltaArchive(deltaLocal),
            icon: const Icon(Icons.delete_outline), label: const Text('Удалить дельту'),
          ),
        ]),
        if (release.deltaDownloadUri != null && _currentReleaseId != null && release.id != _nextDeltaReleaseId && !installed)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(
            'Дельты необходимо получать последовательно. Сначала обработайте предыдущий выпуск.',
            style: Theme.of(context).textTheme.bodySmall,
          )),
      ]),
    ));
  }

  Widget _archiveDetails({
    required String title,
    required bool available,
    required _LocalDeltaArchive? local,
    required FiasPartialDownload? partial,
    required int? remoteSize,
    required DownloadedPackage? package,
    required String unavailableText,
  }) {
    final status = !available ? 'Не опубликован' : local != null ? 'Скачан' : partial != null ? 'Загрузка не завершена' : 'Не скачан';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
        Text(status, style: TextStyle(fontWeight: FontWeight.w600, color: local != null ? Theme.of(context).colorScheme.primary : null)),
      ]),
      if (!available)
        Padding(padding: const EdgeInsets.only(top: 5), child: Text(unavailableText, style: Theme.of(context).textTheme.bodySmall))
      else ...[
        const SizedBox(height: 5),
        Text('Размер на сервере: \${remoteSize == null ? 'не определён' : _formatBytes(remoteSize)}', style: Theme.of(context).textTheme.bodySmall),
        if (local != null) ...[
          Text('\${p.basename(local.file.path)} · \${_formatBytes(local.bytes)}', style: Theme.of(context).textTheme.bodySmall),
          if (package != null) SelectableText('SHA-256: \${package.sha256}', style: Theme.of(context).textTheme.bodySmall),
        ],
        if (partial != null && local == null)
          Text('\${_formatBytes(partial.receivedBytes)} получено\${partial.totalBytes == null ? '' : ' из \${_formatBytes(partial.totalBytes!)}'}', style: Theme.of(context).textTheme.bodySmall),
      ],
    ]);
  }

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

  Widget _operationPanel() {
    final active = _busy;
    final phase = _installPhase ?? _operationStatus ?? 'Операция не выполняется';
    final success = _installPhase == 'Установка завершена успешно';
    final paused = _installPhase == 'Загрузка приостановлена';
    const stages = <String>[
      'Подготовка и блокировка хранилища',
      'Проверка каталога ФНС',
      'Загрузка полного архива и SHA-256',
      'Распаковка XML-файлов',
      'Структурная проверка XML',
      'Проверка идентификаторов и связей',
      'Создание SQLite и резервной копии',
      'Завершение установки',
    ];
    var activeStage = 0;
    if (phase.contains('Повторная проверка')) activeStage = 1;
    if (phase.contains('Загрузка')) activeStage = 2;
    if (phase.contains('Чтение XML')) activeStage = 3;
    if (phase.contains('Структурная проверка')) activeStage = 4;
    if (phase.contains('Логическая проверка')) activeStage = 5;
    if (phase.contains('Создание новой локальной базы')) activeStage = 6;
    if (success) activeStage = stages.length - 1;
    final hasProgress = active || _operationStatus != null || _installPhase != null || _error != null;
    if (!hasProgress) return const SizedBox.shrink();
    return Card(child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('Текущая операция', style: Theme.of(context).textTheme.titleMedium)),
          if (active) const Chip(avatar: SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2)), label: Text('Выполняется'))
          else if (success) const Chip(avatar: Icon(Icons.check_circle, size: 16), label: Text('Успешно'))
          else if (paused) const Chip(avatar: Icon(Icons.pause, size: 16), label: Text('Пауза'))
          else if (_error != null) const Chip(avatar: Icon(Icons.error_outline, size: 16), label: Text('Ошибка')),
        ]),
        const SizedBox(height: 6),
        Text(phase, style: const TextStyle(fontWeight: FontWeight.w600)),
        if (_total != null && _total! > 0) ...[
          const SizedBox(height: 10),
          LinearProgressIndicator(value: (_received / _total!).clamp(0.0, 1.0).toDouble()),
          const SizedBox(height: 4),
          Text('\${_formatBytes(_received)} из \${_formatBytes(_total!)}', style: Theme.of(context).textTheme.bodySmall),
        ] else if (active)
          const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
        if (_installing) ...[
          const Divider(height: 24),
          for (var i = 0; i < stages.length; i++)
            Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Row(children: [
              Icon(success || i < activeStage ? Icons.check_circle : i == activeStage ? Icons.sync : Icons.radio_button_unchecked, size: 17,
                color: success || i < activeStage ? Theme.of(context).colorScheme.primary : null),
              const SizedBox(width: 8),
              Expanded(child: Text(stages[i], style: TextStyle(fontWeight: i == activeStage ? FontWeight.w600 : FontWeight.normal))),
              if (success || i < activeStage) const Text('Готово'),
              if (active && i == activeStage) const Text('Сейчас'),
            ])),
        ],
        if (_processingProgress != null) ...[
          const Divider(height: 20),
          _processingProgressCard(_processingProgress!),
        ],
        if (_downloadControl != null) Wrap(spacing: 8, children: [
          OutlinedButton.icon(onPressed: _downloadPaused ? null : _pauseInstallDownload, icon: const Icon(Icons.pause), label: const Text('Пауза')),
          TextButton.icon(onPressed: _cancelInstallDownload, icon: const Icon(Icons.cancel_outlined), label: const Text('Отменить')),
        ]),
        if (_error != null) ...[
          const SizedBox(height: 8),
          SelectableText(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ],
      ]),
    ));
  }

  Widget _operationLogCard() => Card(
    child: ExpansionTile(
      initiallyExpanded: _installing || _operationLog.isNotEmpty,
      leading: const Icon(Icons.receipt_long_outlined),
      title: const Text('Подробный журнал'),
      subtitle: Text(
        _operationLog.isEmpty
            ? 'Операции ещё не выполнялись'
            : '${_operationLog.length} записей',
      ),
      children: [
        if (_operationLog.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Журнал будет заполняться по мере выполнения этапов.'),
          )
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
                child: SelectableText(
                  _operationLog[index],
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _classifierSummary() {
    final currentVersion = _currentReleaseVersion ?? 'Не установлен';
    final latestVersion = _latestRelease?.version ?? 'Не проверено';
    final upToDate = !_hasNewerRelease && _currentReleaseId != null;
    return Card(child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('Состояние классификатора', style: Theme.of(context).textTheme.titleMedium)),
          if (_currentReleaseId != null)
            Chip(avatar: Icon(upToDate ? Icons.check_circle : Icons.system_update, size: 16), label: Text(upToDate ? 'Актуален' : 'Есть обновление'))
          else const Chip(label: Text('Не установлен')),
        ]),
        const SizedBox(height: 10),
        LayoutBuilder(builder: (context, constraints) {
          final compact = constraints.maxWidth < 480;
          final details = [
            _summaryValue('Установленная версия', currentVersion),
            _summaryValue('Последний выпуск ФНС', latestVersion),
            _summaryValue('Последняя проверка', _lastCheckedAt == null ? 'Ещё не выполнялась' : _formatDate(_lastCheckedAt!)),
          ];
          return compact
              ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: details)
              : Row(crossAxisAlignment: CrossAxisAlignment.start, children: details.map((item) => Expanded(child: item)).toList());
        }),
        if (_currentReleaseId == null) ...[
          const SizedBox(height: 8),
          const Text('Для начала работы необходимо скачать и установить полный выпуск ГАР.'),
        ],
        if (_message != null || _error != null) ...[
          const SizedBox(height: 8),
          Text(_error ?? _message!, style: TextStyle(color: _error != null ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.onSurfaceVariant)),
        ],
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.icon(
            onPressed: _busy || _rootDirectory == null ? null : _checkCatalog,
            icon: _checking ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.cloud_sync_outlined),
            label: const Text('Проверить обновления'),
          ),
          if (_latestRelease != null && _hasNewerRelease)
            FilledButton.tonalIcon(onPressed: _busy ? null : () => _installLatestRelease(), icon: const Icon(Icons.system_update_alt), label: const Text('Скачать и установить')),
        ]),
      ]),
    ));
  }

  Widget _summaryValue(String label, String value) => Padding(
    padding: const EdgeInsets.only(right: 12, bottom: 6),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: Theme.of(context).textTheme.labelSmall),
      const SizedBox(height: 3),
      Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
    ]),
  );

  Widget _releaseListPanel() {
    return Card(child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('Выпуски ФНС', style: Theme.of(context).textTheme.titleMedium)),
          if (_deltaReleases.isNotEmpty) Text('\${_deltaReleases.length}', style: Theme.of(context).textTheme.bodySmall),
          IconButton(tooltip: 'Обновить список выпусков', onPressed: _busy ? null : _checkCatalog, icon: const Icon(Icons.refresh)),
        ]),
        const Divider(height: 12),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6), child: Row(children: [
          const SizedBox(width: 112, child: Text('Выпуск', style: TextStyle(fontWeight: FontWeight.w600))),
          const Expanded(child: Text('Полный архив', style: TextStyle(fontWeight: FontWeight.w600))),
          const Expanded(child: Text('Дельта', style: TextStyle(fontWeight: FontWeight.w600))),
          const SizedBox(width: 104, child: Text('Состояние', textAlign: TextAlign.end, style: TextStyle(fontWeight: FontWeight.w600))),
        ])),
        if (_checking && _deltaReleases.isEmpty)
          const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator()))
        else if (_deltaReleases.isEmpty)
          const Padding(padding: EdgeInsets.all(16), child: Text('Выпуски пока не загружены. Нажмите «Проверить обновления».'))
        else
          for (final release in _deltaReleases) _releaseRow(release),
        if (_localArchivesOutsideCatalog.isNotEmpty) ...[
          const Divider(height: 20),
          Text('Архивы, отсутствующие в каталоге ФНС: \${_localArchivesOutsideCatalog.length}', style: Theme.of(context).textTheme.bodySmall),
        ],
      ]),
    ));
  }

  Widget _updatesDashboard() {
    return LayoutBuilder(builder: (context, constraints) {
      final wide = constraints.maxWidth >= 1050;
      final releaseArea = wide
          ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(flex: 6, child: _releaseListPanel()),
              const SizedBox(width: 14),
              Expanded(flex: 5, child: _releaseDetails()),
            ])
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _releaseListPanel(),
              const SizedBox(height: 12),
              _releaseDetails(),
            ]);
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_storageInitializing || _scanning) const LinearProgressIndicator(),
          _classifierSummary(),
          const SizedBox(height: 12),
          releaseArea,
          const SizedBox(height: 12),
          _operationPanel(),
          _operationLogCard(),
          const Padding(padding: EdgeInsets.only(top: 8), child: Text(
            'Полный выпуск устанавливается в локальную SQLite с резервной копией предыдущей версии. Таблицы ADR/FIAC SQL Server не изменяются. Дельты можно скачать и проверить, но их применение к SQLite пока не реализовано.',
            style: TextStyle(fontSize: 12),
          )),
        ]),
      );
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('ГАР · Управление обновлениями')),
    body: _updatesDashboard(),
  );
}

class _LocalDeltaArchive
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

