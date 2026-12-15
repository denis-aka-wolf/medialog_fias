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
    DateTime? speedWindowStartedAt;
    var speedWindowStartedBytes = 0;
    var lastProgressLogAt = DateTime.fromMillisecondsSinceEpoch(0);
    final downloader = FiasArchiveDownloader(
      catalog: catalog,
      storageDirectory: Directory(
        '${dataDirectory.path}${Platform.pathSeparator}full_downloads',
      ),
      timeout: const Duration(hours: 8),
      maxDownloadBytes: 100 * 1024 * 1024 * 1024,
      progress: (received, total) {
        final now = DateTime.now();
        if (speedWindowStartedAt == null) {
          speedWindowStartedAt = now;
          speedWindowStartedBytes = received;
          return;
        }
        final elapsed = now.difference(speedWindowStartedAt!);
        if (elapsed >= const Duration(seconds: 1) ||
            (total != null && received >= total)) {
          final delta = received - speedWindowStartedBytes;
          final speed = delta > 0
              ? delta / elapsed.inMicroseconds * Duration.microsecondsPerSecond
              : 0.0;
          speedWindowStartedAt = now;
          speedWindowStartedBytes = received;
          if (now.difference(lastProgressLogAt) >= const Duration(seconds: 1)) {
            lastProgressLogAt = now;
            final remaining = total == null || speed <= 0
                ? 'время неизвестно'
                : _formatRemainingDownloadTime(
                    ((total - received).clamp(0, total) / speed).ceil(),
                  );
            final percent = total == null || total <= 0
                ? 'процент неизвестен'
                : '${(received * 100 / total).clamp(0, 100).toStringAsFixed(1)}%';
            activeLogger.info(
              'Загрузка ГАР: $percent; получено ${_formatBytes(received)}'
              '${total == null ? '' : ' из ${_formatBytes(total)}'}; '
              'скорость ${_formatBytes(speed.round())}/с; $remaining.',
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
    final downloadTimer = Stopwatch()..start();
    final package = await downloader.download(release);
    downloadTimer.stop();
    activeLogger.info(
      'Время загрузки ZIP: ${_formatDuration(downloadTimer.elapsed)}.',
    );

    final processor = FiasZipPackageProcessor(
      stagingDirectory: Directory(
        '${dataDirectory.path}${Platform.pathSeparator}staging',
      ),
      maxFileBytes: 100 * 1024 * 1024 * 1024,
    );
    activeLogger.info('Чтение XML из ZIP и подготовка JSONL...');
    final prepareTimer = Stopwatch()..start();
    final prepared = await processor.prepare(release, package);
    prepareTimer.stop();
    activeLogger.info(
      'Время распаковки и разбора XML: ${_formatDuration(prepareTimer.elapsed)}.',
    );
    preparedDirectoryPath = prepared.directoryPath;

    activeLogger.info('Проверка структуры подготовленных файлов...');
    final structureTimer = Stopwatch()..start();
    final structuralValidation = await processor.validate(prepared);
    structureTimer.stop();
    activeLogger.info(
      'Время структурной проверки staging: ${_formatDuration(structureTimer.elapsed)}.',
    );
    if (!structuralValidation.isValid) {
      throw StateError(
        'Структурная проверка не пройдена: '
        '${structuralValidation.errors.join('; ')}',
      );
    }

    activeLogger.info('Проверка идентификаторов и связей ГАР...');
    final validationTimer = Stopwatch()..start();
    final report = await const GarPackageValidator().validate(prepared);
    validationTimer.stop();
    activeLogger.info(
      'Время логической проверки ГАР: ${_formatDuration(validationTimer.elapsed)}.',
    );
    if (!report.isValid) {
      throw StateError(
        'Логическая проверка ГАР завершилась ошибками: '
        '${report.errors.join('; ')}',
      );
    }

    activeLogger.info('Импорт в отдельную локальную SQLite...');
    final importTimer = Stopwatch()..start();
    final result = await GarFullReleaseImporter().import(
      prepared: prepared,
      structuralValidation: structuralValidation,
      validation: report,
      dataDirectory: dataDirectory,
    );
    importTimer.stop();
    activeLogger.info(
      'Время записи в SQLite: ${_formatDuration(importTimer.elapsed)}.',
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
    if (settings.deleteArchivesAfterImport) {
      final archiveFile = File(package.filePath);
      if (await archiveFile.exists()) {
        try {
          await archiveFile.delete();
          activeLogger.info('ZIP-архив удалён согласно настройке хранения.');
        } catch (cleanupError) {
          activeLogger.warning('Не удалось удалить ZIP: $cleanupError');
        }
      }
    } else {
      activeLogger.info('ZIP-архив сохранён согласно настройке хранения.');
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
    if (logger != null) {
      logger.error('Ошибка цикла обновления ГАР: $error');
      logger.error(stackTrace.toString());
    } else {
      stderr.writeln('Ошибка цикла обновления ГАР: $error');
      stderr.writeln(stackTrace);
    }
    exitCode = 1;
  } finally {
    // Failed imports keep the original ZIP for retry but discard derived data.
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

String _formatRemainingDownloadTime(int seconds) {
  if (seconds <= 0) return 'осталось менее секунды';
  final duration = Duration(seconds: seconds);
  if (duration.inHours > 0) {
    return 'осталось ${duration.inHours} ч ${duration.inMinutes.remainder(60)} мин';
  }
  if (duration.inMinutes > 0) {
    return 'осталось ${duration.inMinutes} мин ${duration.inSeconds.remainder(60)} сек';
  }
  return 'осталось ${duration.inSeconds} сек';
}

String _formatDuration(Duration duration) {
  final milliseconds = duration.inMilliseconds;
  if (milliseconds < 1000) return '${milliseconds} мс';
  final seconds = duration.inMicroseconds / 1000000;
  return '${seconds.toStringAsFixed(1)} с';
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
