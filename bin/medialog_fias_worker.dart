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
    final releaseDirectory = Directory(
      File(executable).parent.parent.path,
    );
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
  RandomAccessFile? lockHandle;
  var lockAcquired = false;
  try {
    await settingsService.load();
    final dataDirectory = await settingsService.dataDirectory;
    await dataDirectory.create(recursive: true);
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
    String? currentReleaseId;
    if (await activeDatabaseFile.exists()) {
      currentDatabase = GarDatabase.open(activeDatabaseFile.path);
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
      maxDownloadBytes: 100 * 1024 * 1024 * 1024,
      progress: (received, total) {
        if (total != null && total > 0) {
          final wholePercent = (received * 100 / total).floor();
          if (wholePercent >= lastReportedPercent + 5 || received >= total) {
            lastReportedPercent = wholePercent;
            stdout.writeln(
              'Загрузка ГАР: $wholePercent% ($received/$total байт)',
            );
          }
        }
      },
    );

    stdout.writeln('Проверка каталога выпусков ФНС...');
    final latestRelease = await downloader.findLatestRelease();
    if (latestRelease == null) {
      stdout.writeln('Каталог доступен, выпуск не найден.');
      return;
    }
    stdout.writeln(
      'Последний выпуск: ${latestRelease.version} '
      '(VersionId ${latestRelease.id}).',
    );

    if (currentReleaseId == latestRelease.id) {
      stdout.writeln('Локальный классификатор уже актуален.');
      return;
    }
    if (currentReleaseId != null) {
      final currentNumericId = BigInt.tryParse(currentReleaseId);
      final latestNumericId = BigInt.tryParse(latestRelease.id);
      if (currentNumericId != null &&
          latestNumericId != null &&
          latestNumericId <= currentNumericId) {
        stdout.writeln(
          'Каталог не содержит более нового выпуска относительно локальной '
          'версии $currentReleaseId. Обновление не требуется.',
        );
        return;
      }
    }

    // До готовности проверенной цепочки дельт выбираем только полный архив.
    // Дельта не применяется как самостоятельная база.
    final release = latestRelease.forFullDownload();
    stdout.writeln('Загрузка полного выпуска...');
    final package = await downloader.download(release);

    final processor = FiasZipPackageProcessor(
      stagingDirectory: Directory(
        '${dataDirectory.path}${Platform.pathSeparator}staging',
      ),
      maxFileBytes: 100 * 1024 * 1024 * 1024,
      maxExtractedBytes: 1024 * 1024 * 1024 * 1024,
    );
    stdout.writeln('Распаковка и подготовка XML...');
    final prepared = await processor.prepare(release, package);

    stdout.writeln('Проверка структуры подготовленных файлов...');
    final structuralValidation = await processor.validate(prepared);
    if (!structuralValidation.isValid) {
      throw StateError(
        'Структурная проверка не пройдена: '
        '${structuralValidation.errors.join('; ')}',
      );
    }

    stdout.writeln('Проверка идентификаторов и связей ГАР...');
    final report = await const GarPackageValidator().validate(prepared);
    if (!report.isValid) {
      throw StateError(
        'Логическая проверка ГАР завершилась ошибками: '
        '${report.errors.join('; ')}',
      );
    }

    stdout.writeln('Импорт в отдельную локальную SQLite...');
    final result = await GarFullReleaseImporter().import(
      prepared: prepared,
      structuralValidation: structuralValidation,
      validation: report,
      dataDirectory: dataDirectory,
    );

    stdout.writeln('Локальный классификатор обновлён.');
    stdout.writeln('Версия: ${result.releaseVersion}');
    stdout.writeln('Адресных объектов: ${result.addressObjectCount}');
    stdout.writeln(
      'Административная иерархия: '
      '${result.administrativeHierarchyCount}',
    );
    stdout.writeln(
      'Муниципальная иерархия: ${result.municipalHierarchyCount}',
    );
    stdout.writeln(
      'Записей прочих семейств: ${result.otherFamilyRecordCount}',
    );
    if (result.backupPath != null) {
      stdout.writeln('Предыдущая версия сохранена: ${result.backupPath}');
    }
    for (final warning in result.warnings) {
      stderr.writeln('Предупреждение: $warning');
    }
    stdout.writeln(
      'Внимание: синхронизация таблиц ADR/FIAC в SQL Server Medialog '
      'этим циклом пока не выполняется.',
    );
  } catch (error, stackTrace) {
    stderr.writeln('Ошибка цикла обновления ГАР: $error');
    stderr.writeln(stackTrace);
    exitCode = 1;
  } finally {
    currentDatabase?.close();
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
