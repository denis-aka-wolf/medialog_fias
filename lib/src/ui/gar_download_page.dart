import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:medialog_fias/medialog_fias.dart';
import 'package:path/path.dart' as p;

/// Экран локального хранилища и загрузки дельта-выпусков ГАР.
class GarDownloadPage extends StatefulWidget {
  const GarDownloadPage({
    super.key,
    this.settingsService,
    this.operationController,
  });

  final AppSettingsService? settingsService;
  final GarDownloadOperationController? operationController;

  @override
  State<GarDownloadPage> createState() => _GarDownloadPageState();
}

class GarDownloadOperationController extends ChangeNotifier {
  bool _isActive = false;
  bool _isBackground = false;
  VoidCallback? _cancel;
  Completer<void>? _completion;

  bool get isActive => _isActive;
  bool get isBackground => _isBackground;

  void begin(VoidCallback cancel) {
    if (_isActive) {
      throw StateError('Операция ГАР уже выполняется.');
    }
    _isActive = true;
    _isBackground = false;
    _cancel = cancel;
    _completion = Completer<void>();
    notifyListeners();
  }

  void continueInBackground() {
    if (!_isActive || _isBackground) return;
    _isBackground = true;
    notifyListeners();
  }

  void cancel() {
    if (!_isActive) return;
    _cancel?.call();
  }

  Future<void> get completed => _completion?.future ?? Future<void>.value();

  void finish() {
    if (!_isActive) return;
    _isActive = false;
    _isBackground = false;
    _cancel = null;
    final completion = _completion;
    _completion = null;
    if (completion != null && !completion.isCompleted) {
      completion.complete();
    }
    notifyListeners();
  }
}

class _GarDownloadPageState extends State<GarDownloadPage>
    with AutomaticKeepAliveClientMixin<GarDownloadPage> {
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
  String? _activeReleaseId;
  String? _operationStatus;
  String? _error;
  String? _rootDirectory;
  FiasRelease? _latestRelease;
  String? _currentReleaseId;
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
  bool _operationCancelled = false;

  bool get _busy =>
      _storageInitializing ||
      _checking ||
      _downloading ||
      _fullDownloading ||
      _processing ||
      _installing;

  @override
  bool get wantKeepAlive => true;

  void _beginOperation() {
    _operationCancelled = false;
    widget.operationController?.begin(_requestOperationCancellation);
  }

  void _finishOperation() {
    widget.operationController?.finish();
    _operationCancelled = false;
  }

  void _requestOperationCancellation() {
    _operationCancelled = true;
    _downloadControl?.cancel();
    if (mounted) {
      setState(() {
        _operationStatus = 'Отмена операции...';
        _installPhase = _installing ? 'Отмена операции...' : _installPhase;
      });
    }
  }

  void _throwIfOperationCancelled() {
    throwIfFiasOperationCancelled(() => _operationCancelled);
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

  String? get _newestCatalogFullReleaseId {
    final candidates =
        _deltaReleases
            .where((release) => release.fullDownloadUri != null)
            .toList()
          ..sort((a, b) {
            final left = BigInt.tryParse(a.id);
            final right = BigInt.tryParse(b.id);
            if (left != null && right != null) return right.compareTo(left);
            return b.publishedAt.compareTo(a.publishedAt);
          });
    return candidates.isEmpty ? null : candidates.first.id;
  }

  String? get _actionableFullReleaseId =>
      _pendingLocalFullReleaseId ??
      (_currentReleaseId == null ? _newestCatalogFullReleaseId : null);

  String? get _nextDeltaReleaseId {
    if (_currentReleaseId == null || _pendingLocalFullReleaseId != null) {
      return null;
    }
    final installed = BigInt.tryParse(_currentReleaseId!);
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

    if (_localFullArchives[fullRelease.id] == null) {
      setState(
        () => _error = 'Сначала скачайте полный архив этого выпуска. Установка без локального архива недоступна.',
      );
      return;
    }
    if (fullRelease.id != _actionableFullReleaseId) {
      setState(
        () => _error = 'Сейчас можно установить только следующий полный выпуск по последовательности обновления.',
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Установить полный выпуск ГАР?'),
        content: Text(
          'Будет использован уже скачанный и проверенный ZIP-архив выбранного выпуска. '
          'Затем проверяются XML и связи, '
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

    _beginOperation();
    RandomAccessFile? lockHandle;
    var lockAcquired = false;
    String? preparedDirectoryPath;
    var archiveWasModified = false;
    GarFullReleaseImportSession? importSession;
    late final AppSettings processingSettings;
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
      _throwIfOperationCancelled();
      final history = await catalog.findReleaseHistory();
      _throwIfOperationCancelled();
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
      processingSettings = await _settings.load();
      _setInstallPhase('Загрузка полного архива ФНС');
      final downloader = FiasArchiveDownloader(
        catalog: catalog,
        storageDirectory: Directory(p.join(root.path, 'full_downloads')),
        timeout: const Duration(hours: 8),
        maxDownloadBytes: 100 * 1024 * 1024 * 1024,
        control: downloadControl,
        verifyArchiveSha256: processingSettings.verifyArchiveSha256,
        status: (phase) {
          if (!mounted) return;
          if (phase == 'Загрузка архива из сети') _downloadPaused = false;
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
      _throwIfOperationCancelled();
      _downloadControl = null;
      _downloadPaused = false;
      _logOperation(
        'Архив загружен: ${_formatBytes(package.byteLength)}; '
        '${package.sha256 == null ? 'SHA-256 не проверялся.' : 'SHA-256 ${package.sha256}.'}',
      );

      _setInstallPhase('Чтение XML из ZIP по одному');
      final processor = FiasZipPackageProcessor(
        stagingDirectory: Directory(p.join(root.path, 'staging')),
        maxFileBytes: 100 * 1024 * 1024 * 1024,
        isCancelled: () => _operationCancelled,
        verifyArchiveSha256: processingSettings.verifyArchiveSha256,
        archiveProcessingMode: processingSettings.archiveProcessingMode,
        deleteUnusedArchiveFilesAfterSha:
            processingSettings.deleteUnusedArchiveFilesAfterSha,
        downloadAllRegions: processingSettings.downloadAllRegions,
        selectedRegionCodes: processingSettings.selectedRegionCodes.toSet(),
        onProgress: (progress) {
          if (progress.stage == 'Неиспользуемые файлы удалены из ZIP' ||
              progress.stage == 'Обработанный XML удалён из ZIP') {
            archiveWasModified = true;
          }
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
      final importer = GarFullReleaseImporter();
      _setInstallPhase('Подготовка SQLite-кандидата для потокового импорта');
      importSession = await importer.beginStreaming(
        release: fullRelease,
        archiveSha256: package.sha256,
        dataDirectory: root,
        isCancelled: () => _operationCancelled,
      );
      final prepared = await processor.prepareStreaming(
        fullRelease,
        package,
        onXmlStarted: importSession.startXml,
        onXmlRecord: importSession.importXmlRecord,
        onXmlCompleted: importSession.completeXml,
      );
      _throwIfOperationCancelled();
      preparedDirectoryPath = prepared.directoryPath;

      _setInstallPhase('Структурная проверка XML');
      final structuralValidation = await processor.validate(prepared);
      _throwIfOperationCancelled();
      if (!structuralValidation.isValid) {
        throw StateError(
          'Структурная проверка не пройдена: '
          '${structuralValidation.errors.join('; ')}',
        );
      }
      _logOperation('Структурная проверка завершена.');

      _setInstallPhase('Логическая проверка идентификаторов и связей');
      final validation = await importSession.validatePackage(prepared);
      _throwIfOperationCancelled();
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

      _setInstallPhase('Финальная проверка и публикация SQLite-кандидата');
      final result = await importSession.finish(
        prepared: prepared,
        structuralValidation: structuralValidation,
        validation: validation,
      );
      importCompleted = true;
      _setInstallPhase('Очистка после установки');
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
        final archive = File(package.filePath);
        await FiasArchiveDownloader.deleteVerificationMetadata(archive);
        if (await archive.exists()) {
          await archive.delete();
          _logOperation('ZIP-архив удалён после успешной обработки всех XML.');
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
    } on FiasOperationCancelledException {
      _logOperation('Операция отменена пользователем.');
      if (mounted) {
        setState(() {
          _installPhase = 'Операция отменена';
          _operationStatus = 'Операция отменена';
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
      if (!importCompleted && importSession != null) {
        try {
          await importSession.abort();
        } catch (cleanupError) {
          _logOperation('Не удалось очистить SQLite-кандидат: $cleanupError');
        }
      }
      if (!importCompleted && archiveWasModified) {
        final message =
            processingSettings.archiveProcessingMode ==
                GarArchiveProcessingMode.deleteXmlAfterEachImport
            ? 'ZIP уже частично обработан; для повторной установки потребуется повторно скачать исходный архив.'
            : 'Из ZIP удалены неиспользуемые файлы; архив не содержит удалённые регионы. Чтобы изменить выбор регионов, скачайте архив заново.';
        _logOperation(message);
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
      try {
        if (mounted) {
          setState(() => _installing = false);
          await _scanLocalFullArchives(Directory(rootPath));
        }
      } finally {
        _finishOperation();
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
        setState(
          () => _error = 'Не удалось обновить сведения об архивах: $error',
        );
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
        if (digest != 'unverified' &&
            !RegExp(r'^[a-fA-F0-9]{16}$').hasMatch(digest)) {
          continue;
        }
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
    var cancelled = false;
    _beginOperation();
    setState(() {
      _checking = true;
      _activeReleaseId = null;
      _operationStatus = 'Получение списка выпусков ФНС';
      _installPhase = null;
      _processingProgress = null;
      _error = null;
    });
    try {
      final latest = await _catalog.findLatestRelease();
      _throwIfOperationCancelled();
      final history = await _catalog.findReleaseHistory();
      _throwIfOperationCancelled();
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
      });
      for (final release in deltas) {
        unawaited(_loadRemoteSizes(release));
      }
      await _scanLocalDeltaArchives(Directory(_rootDirectory!));
      await _scanLocalFullArchives(Directory(_rootDirectory!));
    } on FiasOperationCancelledException {
      cancelled = true;
      if (mounted) {
        setState(() {
          _error = null;
          _operationStatus = 'Проверка каталога отменена';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() {
          _checking = false;
          _operationStatus = cancelled
              ? 'Проверка каталога отменена'
              : _error == null
              ? null
              : 'Проверка каталога завершилась ошибкой';
        });
      }
      _finishOperation();
    }
  }

  FiasArchiveDownloader _downloader({
    required Directory downloads,
    required int maxBytes,
    required FiasDownloadControl control,
    required bool verifyArchiveSha256,
  }) => FiasArchiveDownloader(
    catalog: _catalog,
    storageDirectory: downloads,
    maxDownloadBytes: maxBytes,
    timeout: const Duration(minutes: 30),
    control: control,
    verifyArchiveSha256: verifyArchiveSha256,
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
    if (_pendingLocalFullReleaseId != null) {
      setState(
        () => _error = 'Сначала установите уже скачанный полный выпуск. До этого дельты недоступны.',
      );
      return;
    }
    if (_localDeltaArchives.containsKey(release.id)) {
      setState(
        () => _error = 'Дельта этого выпуска уже скачана. Следующий выпуск нельзя загружать, пока текущая дельта не будет применена.',
      );
      return;
    }
    late final List<FiasRelease> history;
    _beginOperation();
    setState(() {
      _checking = true;
      _operationStatus = 'Проверка последовательности выпусков';
      _error = null;
    });
    try {
      history = await _catalog.findReleaseHistory();
      _throwIfOperationCancelled();
    } on FiasOperationCancelledException {
      if (mounted) {
        setState(() {
          _error = null;
          _operationStatus = 'Проверка последовательности отменена';
        });
      }
      return;
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
      return;
    } finally {
      if (mounted) setState(() => _checking = false);
      _finishOperation();
    }
    final following =
        history.where((item) {
            final id = BigInt.tryParse(item.id);
            return id != null && id > installedId;
          }).toList()
          ..sort((a, b) => BigInt.parse(a.id).compareTo(BigInt.parse(b.id)));
    final nextRelease = following.isEmpty ? null : following.first;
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

    _beginOperation();
    setState(() {
      _downloading = true;
      _processing = false;
      _error = null;
      _activeReleaseId = release.id;
      _operationStatus = 'Загрузка дельты ${release.version}';
      _received = 0;
      _total = null;
    });

    try {
      final downloads = Directory(p.join(root, 'downloads'));
      final deltaRelease = release.forDeltaDownload();
      final settings = await _settings.load();
      final downloadControl = FiasDownloadControl();
      _downloadControl = downloadControl;
      final package = await _downloader(
        downloads: downloads,
        maxBytes: 20 * 1024 * 1024 * 1024,
        control: downloadControl,
        verifyArchiveSha256: settings.verifyArchiveSha256,
      ).download(deltaRelease);
      _throwIfOperationCancelled();
      _downloadControl = null;
      await _scanLocalDeltaArchives(Directory(root));

      if (!mounted) return;
      setState(() {
        _downloading = false;
        _processing = true;
        _received = 0;
        _total = null;
        _operationStatus =
            'Дельта скачана. Распаковка XML-файлов и подготовка записей';
      });

      final staging = Directory(p.join(root, 'delta_staging'));
      final processor = FiasZipPackageProcessor(
        stagingDirectory: staging,
        isCancelled: () => _operationCancelled,
        verifyArchiveSha256: settings.verifyArchiveSha256,
        downloadAllRegions: settings.downloadAllRegions,
        selectedRegionCodes: settings.selectedRegionCodes.toSet(),
      );
      final prepared = await processor.prepare(deltaRelease, package);
      _throwIfOperationCancelled();
      final validation = await processor.validate(prepared);
      _throwIfOperationCancelled();
      if (!mounted) return;
      setState(() {
        _operationStatus = validation.isValid
            ? 'Распаковка и структурная проверка завершены'
            : 'Проверка завершена с ошибками';
      });
      await _refreshStorage();
    } on FiasDownloadCancelledException {
      if (mounted) {
        setState(() {
          _error = null;
          _operationStatus = 'Загрузка отменена';
        });
      }
    } on FiasOperationCancelledException {
      if (mounted) {
        setState(() {
          _error = null;
          _operationStatus = 'Операция отменена';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      _downloadControl = null;
      try {
        if (mounted) {
          setState(() {
            _downloading = false;
            _processing = false;
          });
          await _scanLocalDeltaArchives(Directory(root));
        }
      } finally {
        _finishOperation();
      }
    }
  }

  Future<void> _deleteDeltaArchive(_LocalDeltaArchive archive) async {
    final root = _rootDirectory;
    if (root == null || _busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Удалить архив дельты?'),
        content: Text(
          'Архив выпуска ${archive.releaseId} будет удалён с диска. '
          'Это действие нельзя отменить.',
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
    if (confirmed != true || !mounted) return;

    try {
      await FiasArchiveDownloader.deleteVerificationMetadata(archive.file);
      await archive.file.delete();
      _logOperation('Удалён архив дельты выпуска ${archive.releaseId}');
      if (!mounted) return;
      setState(() {
        _error = null;
        _operationStatus = 'Архив дельты ${archive.releaseId} удалён';
      });
      await _scanLocalDeltaArchives(Directory(root));
    } catch (error) {
      _logOperation(
        'Не удалось удалить архив дельты ${archive.releaseId}: $error',
      );
      if (mounted) {
        setState(
          () => _error =
              'Не удалось удалить архив дельты ${archive.releaseId}: $error',
        );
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
    if (_currentReleaseId != null) {
      setState(
        () => _error = 'Полная выгрузка нужна только для первичной установки. Для обновления установленного ГАР используйте последовательность дельт.',
      );
      return;
    }
    if (release.id != _actionableFullReleaseId) {
      setState(
        () => _error =
            'Скачивать можно только самый новый полный выпуск каталога ФНС.',
      );
      return;
    }
    if (_localFullArchives.containsKey(release.id)) return;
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
    _beginOperation();
    setState(() {
      _fullDownloading = true;
      _activeReleaseId = release.id;
      _operationStatus = 'Загрузка полной выгрузки ${release.version}';
      _received = 0;
      _total = size;
      _error = null;
    });
    try {
      final settings = await _settings.load();
      final downloadControl = FiasDownloadControl();
      _downloadControl = downloadControl;
      await _downloader(
        downloads: Directory(p.join(root, 'full_downloads')),
        maxBytes: 100 * 1024 * 1024 * 1024,
        control: downloadControl,
        verifyArchiveSha256: settings.verifyArchiveSha256,
      ).download(release.forFullDownload());
      _throwIfOperationCancelled();
      _downloadControl = null;
      if (!mounted) return;
      setState(() {
        _operationStatus = settings.verifyArchiveSha256
            ? 'Полный архив скачан и проверен по SHA-256'
            : 'Полный архив скачан; проверка SHA-256 пропущена';
      });
      await _scanLocalFullArchives(Directory(root));
      await _refreshStorage();
    } on FiasDownloadCancelledException {
      if (mounted) {
        setState(() {
          _operationStatus = 'Загрузка отменена';
          _error = null;
        });
      }
    } on FiasOperationCancelledException {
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
      try {
        if (mounted) {
          setState(() => _fullDownloading = false);
          await _scanLocalFullArchives(Directory(root));
        }
      } finally {
        _finishOperation();
      }
    }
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
    final phase =
        _installPhase ?? _operationStatus ?? 'Операция не выполняется';
    final success = _installPhase == 'Установка завершена успешно';
    final paused = _installPhase == 'Загрузка приостановлена';
    const stages = <String>[
      'Подготовка и блокировка хранилища',
      'Проверка каталога ФНС',
      'Загрузка полного архива',
      'Проверка SHA-256, очистка ZIP и потоковый импорт',
      'Загрузка XML по одному в SQLite-кандидат',
      'Структурная проверка XML',
      'Проверка идентификаторов и связей',
      'Создание SQLite и резервной копии',
      'Очистка после установки',
      'Завершение установки',
    ];
    var activeStage = 0;
    if (success) {
      activeStage = stages.length - 1;
    } else if (phase.contains('Очистка после установки')) {
      activeStage = 8;
    } else if (phase.contains('публикация SQLite-кандидата') ||
        phase.contains('Подготовка SQLite-кандидата')) {
      activeStage = 7;
    } else if (phase.contains('Логическая проверка') ||
        phase.contains('идентификаторов')) {
      activeStage = 6;
    } else if (phase.contains('Структурная проверка')) {
      activeStage = 5;
    } else if (phase.contains('архива ранее завершена') ||
        phase.contains('SHA-256') ||
        phase.contains('целостности ZIP') ||
        phase.contains('контрольной суммы ZIP')) {
      activeStage = 3;
    } else if (phase.contains('Чтение') ||
        phase.contains('ZIP') ||
        phase.contains('XML') ||
        phase.contains('version.txt')) {
      activeStage = 4;
    } else if (phase.contains('Загрузка')) {
      activeStage = 2;
    } else if (phase.contains('Повторная проверка')) {
      activeStage = 1;
    }
    final hasProgress =
        active ||
        _operationStatus != null ||
        _installPhase != null ||
        _error != null;
    if (!hasProgress) return const SizedBox.shrink();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Текущая операция',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (active)
                  const Chip(
                    avatar: SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    label: Text('Выполняется'),
                  )
                else if (success)
                  const Chip(
                    avatar: Icon(Icons.check_circle, size: 16),
                    label: Text('Успешно'),
                  )
                else if (paused)
                  const Chip(
                    avatar: Icon(Icons.pause, size: 16),
                    label: Text('Пауза'),
                  )
                else if (_error != null)
                  const Chip(
                    avatar: Icon(Icons.error_outline, size: 16),
                    label: Text('Ошибка'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(phase, style: const TextStyle(fontWeight: FontWeight.w600)),
            if (_total != null && _total! > 0) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: (_received / _total!).clamp(0.0, 1.0).toDouble(),
              ),
              const SizedBox(height: 4),
              Text(
                '${_formatBytes(_received)} из ${_formatBytes(_total!)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ] else if (active)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: LinearProgressIndicator(),
              ),
            if (_installing) ...[
              const Divider(height: 24),
              for (var i = 0; i < stages.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Icon(
                        success || i < activeStage
                            ? Icons.check_circle
                            : i == activeStage
                            ? Icons.sync
                            : Icons.radio_button_unchecked,
                        size: 17,
                        color: success || i < activeStage
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          stages[i],
                          style: TextStyle(
                            fontWeight: i == activeStage
                                ? FontWeight.w600
                                : FontWeight.normal,
                          ),
                        ),
                      ),
                      if (success || i < activeStage) const Text('Готово'),
                      if (active && i == activeStage) const Text('Сейчас'),
                    ],
                  ),
                ),
            ],
            if (_processingProgress != null) ...[
              const Divider(height: 20),
              _processingProgressCard(_processingProgress!),
            ],
            if (_downloadControl != null)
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
                    icon: const Icon(Icons.cancel_outlined),
                    label: const Text('Отменить'),
                  ),
                ],
              ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              SelectableText(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _operationLogCard() => Card(
    child: ExpansionTile(
      initiallyExpanded: false,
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

  Widget _archiveCell({
    required String title,
    required _LocalDeltaArchive? archive,
    required bool partial,
    required bool published,
    required int? remoteSize,
  }) {
    final status = _archiveStatus(
      archive: archive,
      partial: partial,
      published: published,
    );
    final details = <String>[];
    if (archive != null) {
      details.add('Локально: ${_formatBytes(archive.bytes)}');
      details.add('Скачан: ${_formatDate(archive.modified)}');
      details.add(p.basename(archive.file.path));
    } else if (remoteSize != null) {
      details.add('На сервере: ${_formatBytes(remoteSize)}');
    } else if (partial) {
      details.add('Есть незавершённая загрузка');
    } else if (published) {
      details.add('Размер пока неизвестен');
    }
    final colorScheme = Theme.of(context).colorScheme;
    final statusColor = archive != null
        ? colorScheme.primary
        : partial
        ? colorScheme.tertiary
        : colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: .45),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(
                archive != null
                    ? Icons.check_circle_outline
                    : partial
                    ? Icons.downloading_outlined
                    : published
                    ? Icons.cloud_download_outlined
                    : Icons.remove_circle_outline,
                size: 18,
                color: statusColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  status,
                  style: TextStyle(
                    color: statusColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          for (final detail in details)
            Text(
              detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      ),
    );
  }

  String _archiveStatus({
    required _LocalDeltaArchive? archive,
    required bool partial,
    required bool published,
  }) {
    if (archive != null) return 'Скачан';
    if (partial) return 'Частично скачан';
    if (!published) return 'Не публикуется';
    return 'Доступен для загрузки';
  }

  Widget _releaseRow(FiasRelease release) {
    final full = _localFullArchives[release.id];
    final delta = _localDeltaArchives[release.id];
    final installed = release.id == _currentReleaseId;
    final isFullActionRow = release.id == _actionableFullReleaseId;
    final canDownloadFull =
        _currentReleaseId == null &&
        isFullActionRow &&
        full == null &&
        release.fullDownloadUri != null;
    final canInstallFull = isFullActionRow && full != null;
    final canDownloadDelta =
        _currentReleaseId != null &&
        _pendingLocalFullReleaseId == null &&
        release.id == _nextDeltaReleaseId &&
        delta == null &&
        release.deltaDownloadUri != null;
    final isActive = _activeReleaseId == release.id && _busy;
    final textStyle = Theme.of(context).textTheme.bodySmall;
    final status = installed
        ? 'Установлен'
        : isFullActionRow && full != null
        ? 'Готов к установке'
        : release.id == _nextDeltaReleaseId && delta != null
        ? 'Дельта скачана'
        : release.id == _nextDeltaReleaseId
        ? 'Следующая дельта'
        : 'История';

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      release.version,
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      'Выпуск ${release.id} · ${_formatDate(release.publishedAt)}',
                      style: textStyle,
                    ),
                  ],
                ),
                Chip(
                  avatar: Icon(
                    installed ? Icons.check_circle_outline : Icons.info_outline,
                    size: 18,
                  ),
                  label: Text(status),
                ),
              ],
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, constraints) {
                final archiveWidth = constraints.maxWidth < 560
                    ? constraints.maxWidth
                    : (constraints.maxWidth - 12) / 2;
                return Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    SizedBox(
                      width: archiveWidth,
                      child: _archiveCell(
                        title: 'Полный архив',
                        archive: full,
                        partial: _partialFullDownloads.containsKey(release.id),
                        published: release.fullDownloadUri != null,
                        remoteSize: _remoteFullSizes[release.id],
                      ),
                    ),
                    SizedBox(
                      width: archiveWidth,
                      child: _archiveCell(
                        title: 'Дельта',
                        archive: delta,
                        partial: _partialDeltaDownloads.containsKey(release.id),
                        published: release.deltaDownloadUri != null,
                        remoteSize: _remoteDeltaSizes[release.id],
                      ),
                    ),
                  ],
                );
              },
            ),
            if (isActive) ...[
              const SizedBox(height: 8),
              Text(
                _installPhase ?? _operationStatus ?? 'Выполняется',
                style: textStyle,
              ),
            ],
            if (release.id == _nextDeltaReleaseId && delta != null) ...[
              const SizedBox(height: 12),
              const Text(
                'Дельта скачана и проверена. Её применение к SQLite пока не поддерживается.',
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (canDownloadFull)
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _downloadFull(release),
                    icon: const Icon(Icons.download, size: 18),
                    label: const Text('Скачать полный архив'),
                  ),
                if (canInstallFull)
                  FilledButton.tonalIcon(
                    onPressed: _busy
                        ? null
                        : () =>
                              _installLatestRelease(requestedRelease: release),
                    icon: const Icon(Icons.install_desktop, size: 18),
                    label: const Text('Установить'),
                  ),
                if (canDownloadDelta)
                  FilledButton.tonalIcon(
                    onPressed: _busy ? null : () => _downloadDelta(release),
                    icon: const Icon(Icons.download, size: 18),
                    label: const Text('Скачать следующую дельту'),
                  ),
                if (delta != null)
                  TextButton.icon(
                    onPressed: _busy ? null : () => _deleteDeltaArchive(delta),
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('Удалить дельту'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _releaseListPanel() {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Выпуски ФНС',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(
                      '${_deltaReleases.length} выпусков в каталоге',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
                FilledButton.tonalIcon(
                  onPressed: _busy || _rootDirectory == null
                      ? null
                      : _checkCatalog,
                  icon: _checking
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh, size: 18),
                  label: const Text('Проверить обновления'),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          if (_checking && _deltaReleases.isEmpty)
            const Padding(
              padding: EdgeInsets.all(28),
              child: Column(
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 12),
                  Text('Получаем список выпусков ФНС…'),
                ],
              ),
            )
          else if (_deltaReleases.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Row(
                children: [
                  Icon(Icons.cloud_sync_outlined, size: 28),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Каталог ещё не загружен. Проверьте обновления, чтобы увидеть доступные выпуски.',
                    ),
                  ),
                ],
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                children: [
                  for (var index = 0; index < _deltaReleases.length; index++)
                    Padding(
                      padding: EdgeInsets.only(
                        bottom: index == _deltaReleases.length - 1 ? 0 : 10,
                      ),
                      child: _releaseRow(_deltaReleases[index]),
                    ),
                ],
              ),
            ),
          if (_localArchivesOutsideCatalog.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                'Локальные архивы вне текущего каталога ФНС: ${_localArchivesOutsideCatalog.length}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }

  Widget _classifierSummary() {
    final currentReleaseId = _currentReleaseId;
    final latestRelease = _latestRelease;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Состояние классификатора',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                Chip(
                  label: Text(
                    currentReleaseId == null ? 'Не установлен' : 'Установлен',
                  ),
                ),
              ],
            ),
            if (currentReleaseId != null)
              Text('Установленный выпуск: VersionId $currentReleaseId'),
            if (latestRelease != null)
              Text('Последний выпуск ФНС: ${latestRelease.version}'),
            if (_operationStatus != null) ...[
              const SizedBox(height: 8),
              Text(_operationStatus!),
            ],
          ],
        ),
      ),
    );
  }

  Widget _updatesDashboard() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'ГАР · Управление обновлениями',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 12),
          if (_storageInitializing || _scanning)
            const LinearProgressIndicator(),
          _classifierSummary(),
          _operationPanel(),
          const SizedBox(height: 12),
          _releaseListPanel(),
          const SizedBox(height: 12),
          _operationLogCard(),
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Полный выпуск устанавливается в локальную SQLite с резервной копией предыдущей версии. Таблицы ADR/FIAC SQL Server не изменяются. Дельты можно скачать и проверить, но их применение к SQLite пока не реализовано.',
              style: TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(body: _updatesDashboard());
  }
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
