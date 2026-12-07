import 'update_contracts.dart';

enum UpdateOutcome { upToDate, applied }

class UpdateCoordinator {
  UpdateCoordinator({
    required FiasReleaseSource source,
    required FiasPackageProcessor processor,
    required FiasDatabaseGateway database,
    required UpdateJournal journal,
  }) : this._withDependencies(
         source: source,
         processor: processor,
         database: database,
         journal: journal,
       );

  UpdateCoordinator._withDependencies({
    required this._source,
    required this._processor,
    required this._database,
    required this._journal,
  });

  final FiasReleaseSource _source;
  final FiasPackageProcessor _processor;
  final FiasDatabaseGateway _database;
  final UpdateJournal _journal;

  bool _running = false;

  bool get isRunning => _running;

  /// Runs one complete update. The database is never modified before:
  /// download -> package preparation -> validation -> successful backup.
  Future<UpdateOutcome> runOnce() async {
    if (_running) {
      throw StateError('An FIAS update is already running.');
    }

    _running = true;
    final runId = DateTime.now().toUtc().microsecondsSinceEpoch.toString();
    var journalStarted = false;

    try {
      final latestRelease = await _source.findLatestRelease();
      if (latestRelease == null) {
        return UpdateOutcome.upToDate;
      }

      final current = await _database.readAppliedVersion();
      if (current?.releaseId == latestRelease.id) {
        return UpdateOutcome.upToDate;
      }

      // Каталог ФНС сообщает ссылки на полную и дельта-выгрузки, но текущая
      // модель не подтверждает базовую версию дельты и непрерывность цепочки.
      // До реализации контроля последовательности безопасно загружаем полный
      // архив. Дельту нельзя применять только на основании отличия VersionId.
      final release = latestRelease.forFullDownload();

      await _journal.start(runId, release);
      journalStarted = true;
      await _journal.write(
        runId,
        phase: 'downloading',
        message: 'Downloading full FIAS/GAR release ${release.version}.',
      );

      final package = await _source.download(release);
      if (package.byteLength <= 0) {
        throw StateError('The downloaded FIAS/GAR package is empty.');
      }

      await _journal.write(
        runId,
        phase: 'preparing',
        message: 'Preparing package and staging source data.',
        details: {'bytes': package.byteLength, 'sha256': package.sha256},
      );

      final prepared = await _processor.prepare(release, package);
      final validation = await _processor.validate(prepared);
      if (!validation.isValid) {
        throw StateError(
          'Staging validation failed: ${validation.errors.join('; ')}',
        );
      }

      await _journal.write(
        runId,
        phase: 'backup',
        message: 'Creating a backup of all tables that will be changed.',
        details: {'rowCounts': prepared.rowCounts},
      );

      // This is a hard safety barrier: apply() is unreachable unless the
      // complete backup operation returns successfully.
      final backup = await _database.createBackup(runId);

      await _journal.write(
        runId,
        phase: 'applying',
        message: 'Applying validated staging data in a database transaction.',
        details: {'backupId': backup.backupId},
      );

      // Сейчас координатор загружает только полные архивы. Поэтому новый
      // базовый идентификатор равен ID применяемого выпуска. При переходе на
      // дельты сюда будет передаваться сохранённый baseReleaseId.
      final result = await _database.apply(prepared, baseReleaseId: release.id);
      final postValidation = await _database.verifyApplied(prepared);
      if (!postValidation.isValid) {
        throw StateError(
          'Post-apply validation failed: '
          '${postValidation.errors.join('; ')}',
        );
      }

      await _journal.complete(runId, backup: backup, result: result);
      return UpdateOutcome.applied;
    } catch (error, stackTrace) {
      if (journalStarted) {
        try {
          await _journal.fail(runId, error, stackTrace);
        } catch (_) {
          // Preserve the original update error. A journal outage must not
          // mask the failure that caused this run to stop.
        }
      }
      rethrow;
    } finally {
      _running = false;
    }
  }
}
