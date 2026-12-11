import 'dart:io';

import 'package:medialog_fias/medialog_fias.dart';
import 'package:medialog_fias/src/worker_version.dart';

Future<void> main(List<String> arguments) async {
  late final WorkerOptions options;
  try {
    options = WorkerOptions.parse(arguments);
  } on FormatException catch (error) {
    stderr.writeln('Ошибка аргументов: ${error.message}');
    stderr.writeln(WorkerOptions.usage);
    exitCode = 64;
    return;
  }

  switch (options.command) {
    case WorkerCommand.help:
      stdout.write(WorkerOptions.usageFor(options.helpFor));
      break;
    case WorkerCommand.version:
      stdout.writeln('Medialog FIAS Worker $workerVersion');
      break;
    case WorkerCommand.checkCatalog:
      await _checkCatalog();
      break;
    case WorkerCommand.runOnce:
      await _runOnce();
      break;
    case WorkerCommand.installSchedule:
      await _installSchedule();
      break;
    case WorkerCommand.removeSchedule:
      await _removeSchedule();
      break;
  }
}

Future<void> _installSchedule() async {
  if (!Platform.isWindows) {
    stderr.writeln('Планировщик Windows доступен только в Windows.');
    exitCode = 64;
    return;
  }
  try {
    final executable = Platform.resolvedExecutable;
    final releaseDirectory = Directory(File(executable).parent.path);
    final scheduler = WindowsTaskScheduler(
      commandRunner: const ProcessTaskSchedulerCommandRunner(),
    );
    await scheduler.register(
      WindowsTaskScheduleConfig(
        executablePath: executable,
        workingDirectory: releaseDirectory.path,
        arguments: const ['--scheduled'],
      ),
    );
    stdout.writeln('Задача Medialog FIAS зарегистрирована.');
    stdout.writeln('Расписание: ежедневно в 03:00.');
    stdout.writeln('Учётная запись: текущий пользователь Windows.');
    stdout.writeln(
      'Задача выполняется при активном сеансе пользователя; '
      'для работы без входа пользователя потребуется отдельная настройка.',
    );
  } catch (error) {
    stderr.writeln('Не удалось зарегистрировать задачу: $error');
    exitCode = 1;
  }
}

Future<void> _removeSchedule() async {
  if (!Platform.isWindows) {
    stderr.writeln('Планировщик Windows доступен только в Windows.');
    exitCode = 64;
    return;
  }
  try {
    final scheduler = WindowsTaskScheduler(
      commandRunner: const ProcessTaskSchedulerCommandRunner(),
    );
    await scheduler.unregister(taskName: 'Automatic Update');
    stdout.writeln('Задача Medialog FIAS удалена.');
  } catch (error) {
    stderr.writeln('Не удалось удалить задачу: $error');
    exitCode = 1;
  }
}

Future<void> _runOnce() async {
  final settingsService = AppSettingsService();
  GarDatabase? currentDatabase;
  _WorkerLogger? logger;
  RandomAccessFile? lockHandle;
  var lockAcquired = false;
  String? preparedDirectoryPath;
  GarFullReleaseImportSession? importSession;
  var archiveWasModified = false;
  try {
    final settings = await settingsService.load();
    final dataDirectory = await settingsService.dataDirectory;
    await dataDirectory.create(recursive: true);
    final activeLogger = await _WorkerLogger.open(
      dataDirectory,
      level: settings.loggingLevel,
    );
    logger = activeLogger;
    final lockFile = File(
      '${dataDirectory.path}${Platform.pathSeparator}worker.lock',
    );
    lockHandle = await lockFile.open(mode: FileMode.append);
    await lockHandle.lock(FileLock.exclusive);
    lockAcquired = true;

    final activeDatabaseFile = File(
      '${dataDirectory.path}${Platform.pathSeparator}classifier'
      '${Platform.pathSeparator}gar.sqlite',
    );
    final backupDirectory = Directory(
      '${dataDirectory.path}${Platform.pathSeparator}classifier'
      '${Platform.pathSeparator}backups',
    );
    final hasBackup =
        await backupDirectory.exists() &&
        backupDirectory.listSync().whereType<File>().any(
          (file) => file.path.toLowerCase().endsWith('.sqlite'),
        );
    String? currentReleaseId;
    if (await activeDatabaseFile.exists() || hasBackup) {
      currentDatabase = GarDatabase.openInDataDirectory(dataDirectory);
      final integrity = currentDatabase.verifyIntegrity();
      if (!integrity.isValid) {
        throw StateError(
          'Активная локальная SQLite не прошла проверку целостности: '
          '${integrity.integrityMessages.join('; ')}; '
          'нарушения внешних ключей: '
          '${integrity.foreignKeyViolations.length}.',
        );
      }
      currentReleaseId = currentDatabase.getMetadata('current_release_id');
      currentDatabase.checkpointAndClose();
      currentDatabase = null;
    }

    final catalog = FiasReleaseCatalogClient();
    var lastReportedPercent = -5;
    final downloader = FiasArchiveDownloader(
      catalog: catalog,
      storageDirectory: Directory(
        '${dataDirectory.path}${Platform.pathSeparator}full_downloads',
      ),
      timeout: const Duration(hours: 8),
      maxDownloadBytes: 100 * 1024 * 1024 * 1024,
      verifyArchiveSha256: settings.verifyArchiveSha256,
      progress: (received, total) {
        if (total != null && total > 0) {
          final wholePercent = (received * 100 / total).floor();
          if (wholePercent >= lastReportedPercent + 5 || received >= total) {
            lastReportedPercent = wholePercent;
            activeLogger.info(
              'Загрузка ГАР: $wholePercent% ($received/$total байт)',
            );
          }
        }
      },
    );

    activeLogger.info('Проверка каталога выпусков ФНС...');
    final latestRelease = await downloader.findLatestRelease();
    if (latestRelease == null) {
      activeLogger.info('Каталог доступен, выпуск не найден.');
      return;
    }
    activeLogger.info(
      'Последний выпуск: ${latestRelease.version} '
      '(VersionId ${latestRelease.id}).',
    );

    if (currentReleaseId == latestRelease.id) {
      activeLogger.info('Локальный классификатор уже актуален.');
      return;
    }
    if (currentReleaseId != null) {
      final currentNumericId = BigInt.tryParse(currentReleaseId);
      final latestNumericId = BigInt.tryParse(latestRelease.id);
      if (currentNumericId != null &&
          latestNumericId != null &&
          latestNumericId <= currentNumericId) {
        activeLogger.info(
          'Каталог не содержит более нового выпуска относительно локальной '
          'версии $currentReleaseId. Обновление не требуется.',
        );
        return;
      }
    }

    // До готовности проверенной цепочки дельт выбираем только полный архив.
    // Дельта не применяется как самостоятельная база.
    final release = latestRelease.forFullDownload();
    activeLogger.info('Загрузка полного выпуска...');
    final package = await downloader.download(release);
    if (package.sha256 == null) {
      activeLogger.warning(
        'Проверка SHA-256 архива отключена; проверка ZIP/CRC остаётся включена.',
      );
    }

    final processor = FiasZipPackageProcessor(
      stagingDirectory: Directory(
        '${dataDirectory.path}${Platform.pathSeparator}staging',
      ),
      maxFileBytes: 100 * 1024 * 1024 * 1024,
      verifyArchiveSha256: settings.verifyArchiveSha256,
      archiveProcessingMode: settings.archiveProcessingMode,
      deleteUnusedArchiveFilesAfterSha:
          settings.deleteUnusedArchiveFilesAfterSha,
      downloadAllRegions: settings.downloadAllRegions,
      selectedRegionCodes: settings.selectedRegionCodes.toSet(),
      onProgress: (progress) {
        final archiveChanged =
            progress.stage == 'Неиспользуемые файлы удалены из ZIP' ||
            progress.stage == 'Обработанный XML удалён из ZIP';
        if (archiveChanged) {
          archiveWasModified = true;
          activeLogger.info(progress.message ?? progress.stage);
        }
      },
    );
    final importer = GarFullReleaseImporter();
    importSession = await importer.beginStreaming(
      release: release,
      archiveSha256: package.sha256,
      dataDirectory: dataDirectory,
    );
    activeLogger.info('Последовательная обработка XML из ZIP...');
    final prepared = await processor.prepareStreaming(
      release,
      package,
      onXmlStarted: importSession.startXml,
      onXmlRecord: importSession.importXmlRecord,
      onXmlCompleted: importSession.completeXml,
    );
    preparedDirectoryPath = prepared.directoryPath;

    activeLogger.info('Проверка структуры подготовленных файлов...');
    final structuralValidation = await processor.validate(prepared);
    if (!structuralValidation.isValid) {
      throw StateError(
        'Структурная проверка не пройдена: '
        '${structuralValidation.errors.join('; ')}',
      );
    }

    activeLogger.info('Проверка идентификаторов и связей ГАР...');
    final report = await importSession.validatePackage(prepared);
    if (!report.isValid) {
      throw StateError(
        'Логическая проверка ГАР завершилась ошибками: '
        '${report.errors.join('; ')}',
      );
    }

    activeLogger.info('Проверка локальной SQLite-кандидатной базы...');
    final result = await importSession.finish(
      prepared: prepared,
      structuralValidation: structuralValidation,
      validation: report,
    );

    final preparedDirectory = Directory(prepared.directoryPath);
    if (await preparedDirectory.exists()) {
      try {
        await preparedDirectory.delete(recursive: true);
        activeLogger.info('Временные данные импорта удалены.');
      } catch (cleanupError) {
        activeLogger.warning('Не удалось удалить staging: $cleanupError');
      }
    }
    final archiveFile = File(package.filePath);
    if (await archiveFile.exists()) {
      try {
        await FiasArchiveDownloader.deleteVerificationMetadata(archiveFile);
        await archiveFile.delete();
        activeLogger.info(
          'ZIP-архив удалён после успешной обработки всех XML.',
        );
      } catch (cleanupError) {
        activeLogger.warning('Не удалось удалить ZIP: $cleanupError');
      }
    }
    activeLogger.info('Локальный классификатор обновлён.');
    activeLogger.info('Версия: ${result.releaseVersion}');
    activeLogger.info('Адресных объектов: ${result.addressObjectCount}');
    activeLogger.info(
      'Административная иерархия: '
      '${result.administrativeHierarchyCount}',
    );
    activeLogger.info(
      'Муниципальная иерархия: ${result.municipalHierarchyCount}',
    );
    activeLogger.info(
      'Записей прочих семейств: ${result.otherFamilyRecordCount}',
    );
    if (result.backupPath != null) {
      activeLogger.info('Предыдущая версия сохранена: ${result.backupPath}');
    }
    for (final warning in result.warnings) {
      activeLogger.warning('Предупреждение: $warning');
    }
    activeLogger.info(
      'Внимание: синхронизация таблиц ADR/FIAC в SQL Server Medialog '
      'этим циклом пока не выполняется.',
    );
  } catch (error, stackTrace) {
    if (archiveWasModified) {
      logger?.warning(
        'ZIP уже изменён во время обработки; при повторном запуске архив может потребоваться скачать заново.',
      );
    }
    if (logger != null) {
      logger.error('Ошибка цикла обновления ГАР: $error');
      logger.error(stackTrace.toString());
    } else {
      stderr.writeln('Ошибка цикла обновления ГАР: $error');
      stderr.writeln(stackTrace);
    }
    exitCode = 1;
  } finally {
    final session = importSession;
    if (session != null) {
      try {
        await session.abort();
      } catch (cleanupError) {
        logger?.warning('Не удалось очистить SQLite-кандидат: $cleanupError');
      }
    }
    final preparedPath = preparedDirectoryPath;
    if (preparedPath != null) {
      final preparedDirectory = Directory(preparedPath);
      if (await preparedDirectory.exists()) {
        try {
          await preparedDirectory.delete(recursive: true);
        } catch (cleanupError) {
          logger?.warning(
            'Не удалось очистить временные данные: $cleanupError',
          );
        }
      }
    }
    currentDatabase?.close();
    await logger?.close();
    final handle = lockHandle;
    if (handle != null) {
      try {
        if (lockAcquired) await handle.unlock();
      } finally {
        await handle.close();
      }
    }
  }
}

Future<void> _checkCatalog() async {
  try {
    stdout.writeln('Проверка каталога выпусков ФНС...');
    final catalog = FiasReleaseCatalogClient();
    final release = await catalog.findLatestRelease();
    if (release == null) {
      stdout.writeln('Каталог доступен, опубликованный выпуск не найден.');
      return;
    }

    stdout.writeln('Каталог доступен.');
    stdout.writeln('Последний выпуск: ${release.version}');
    stdout.writeln('VersionId: ${release.id}');
    stdout.writeln('Дата публикации: ${release.publishedAt.toIso8601String()}');
    stdout.writeln(
      'Полная выгрузка: ${release.fullDownloadUri == null ? "нет" : "доступна"}',
    );
    stdout.writeln(
      'Дельта: ${release.deltaDownloadUri == null ? "нет" : "доступна"}',
    );
  } on FiasReleaseCatalogException catch (error) {
    stderr.writeln('Не удалось проверить каталог ФНС: $error');
    if (error.message.contains('подключиться') ||
        error.message.contains('время ожидания')) {
      stderr.writeln(
        'Проверьте интернет-соединение, доступ к fias.nalog.ru по HTTPS '
        '(TCP 443), настройки VPN, прокси и межсетевого экрана. '
        'Ошибка подключения не означает, что новых выпусков нет.',
      );
    }
    exitCode = 1;
  } catch (error) {
    stderr.writeln('Не удалось проверить каталог ФНС: $error');
    exitCode = 1;
  }
}

class _WorkerLogger {
  _WorkerLogger(this.level, this._sink);

  final String level;
  final IOSink? _sink;

  static Future<_WorkerLogger> open(
    Directory dataDirectory, {
    required String level,
  }) async {
    if (!const {'error', 'info', 'none'}.contains(level)) {
      throw ArgumentError.value(level, 'level', 'Неизвестный уровень журнала.');
    }
    if (level == 'none') return _WorkerLogger(level, null);

    final directory = Directory(
      '${dataDirectory.path}${Platform.pathSeparator}logs',
    );
    await directory.create(recursive: true);
    final file = File('${directory.path}${Platform.pathSeparator}worker.log');
    if (await file.exists() && await file.length() > 10 * 1024 * 1024) {
      final previous = File('${file.path}.1');
      if (await previous.exists()) await previous.delete();
      await file.rename(previous.path);
    }
    return _WorkerLogger(level, file.openWrite(mode: FileMode.append));
  }

  void info(String message) {
    stdout.writeln(message);
    if (level == 'info') _write('INFO', message);
  }

  void warning(String message) {
    stderr.writeln(message);
    if (level == 'info') _write('WARN', message);
  }

  void error(String message) {
    stderr.writeln(message);
    if (level != 'none') _write('ERROR', message);
  }

  void _write(String severity, String message) {
    _sink?.writeln(
      '${DateTime.now().toUtc().toIso8601String()} [$severity] $message',
    );
  }

  Future<void> close() async {
    await _sink?.flush();
    await _sink?.close();
  }
}
