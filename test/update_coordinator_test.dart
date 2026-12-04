import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  final release = FiasRelease(
    id: 'release-2026-12-04',
    version: '2026-12-04',
    publishedAt: DateTime.utc(2026, 12, 4),
    downloadUri: Uri.https('example.invalid', '/gar_delta_xml.zip'),
    isDelta: true,
  );

  test('does not apply when backup fails', () async {
    final database = _FakeDatabase(failBackup: true);
    final coordinator = UpdateCoordinator(
      source: _FakeSource(release),
      processor: _FakeProcessor(),
      database: database,
      journal: _FakeJournal(),
    );

    await expectLater(coordinator.runOnce(), throwsStateError);
    expect(database.applyCalled, isFalse);
  });

  test('returns upToDate when release is already applied', () async {
    final database = _FakeDatabase(
      current: AppliedFiasVersion(
        releaseId: release.id,
        version: release.version,
        appliedAt: DateTime.utc(2026, 12, 4),
      ),
    );
    final coordinator = UpdateCoordinator(
      source: _FakeSource(release),
      processor: _FakeProcessor(),
      database: database,
      journal: _FakeJournal(),
    );

    expect(await coordinator.runOnce(), UpdateOutcome.upToDate);
    expect(database.backupCalled, isFalse);
    expect(database.applyCalled, isFalse);
  });

  test('backs up before applying', () async {
    final database = _FakeDatabase();
    final coordinator = UpdateCoordinator(
      source: _FakeSource(release),
      processor: _FakeProcessor(),
      database: database,
      journal: _FakeJournal(),
    );

    expect(await coordinator.runOnce(), UpdateOutcome.applied);
    expect(database.events, ['backup', 'apply', 'verify']);
  });
}

class _FakeSource implements FiasReleaseSource {
  _FakeSource(this.release);
  final FiasRelease release;

  @override
  Future<FiasRelease?> findLatestRelease() async => release;

  @override
  Future<DownloadedPackage> download(FiasRelease release) async =>
      const DownloadedPackage(
        filePath: '/tmp/gar_delta_xml.zip',
        byteLength: 1024,
        sha256: 'test-hash',
      );
}

class _FakeProcessor implements FiasPackageProcessor {
  @override
  Future<PreparedImport> prepare(
    FiasRelease release,
    DownloadedPackage package,
  ) async =>
      PreparedImport(
        directoryPath: '/tmp/staging',
        release: release,
        rowCounts: const {'ADR_GOROD': 10},
      );

  @override
  Future<ImportValidation> validate(PreparedImport prepared) async =>
      const ImportValidation(isValid: true, errors: []);
}

class _FakeDatabase implements FiasDatabaseGateway {
  _FakeDatabase({this.current, this.failBackup = false});

  final AppliedFiasVersion? current;
  final bool failBackup;
  final events = <String>[];
  bool backupCalled = false;
  bool applyCalled = false;

  @override
  Future<AppliedFiasVersion?> readAppliedVersion() async => current;

  @override
  Future<BackupReceipt> createBackup(String runId) async {
    backupCalled = true;
    events.add('backup');
    if (failBackup) throw StateError('Backup failed');
    return BackupReceipt(
      backupId: 'backup-$runId',
      createdAt: DateTime.utc(2026, 12, 4),
      tableRowCounts: const {'ADR_GOROD': 100},
    );
  }

  @override
  Future<ApplyResult> apply(PreparedImport prepared) async {
    applyCalled = true;
    events.add('apply');
    return const ApplyResult(inserted: {}, updated: {}, archived: {});
  }

  @override
  Future<ImportValidation> verifyApplied(PreparedImport prepared) async {
    events.add('verify');
    return const ImportValidation(isValid: true, errors: []);
  }
}

class _FakeJournal implements UpdateJournal {
  @override
  Future<void> start(String runId, FiasRelease release) async {}

  @override
  Future<void> write(
    String runId, {
    required String phase,
    required String message,
    Map<String, Object?> details = const {},
  }) async {}

  @override
  Future<void> complete(
    String runId, {
    required BackupReceipt backup,
    required ApplyResult result,
  }) async {}

  @override
  Future<void> fail(
    String runId,
    Object error,
    StackTrace stackTrace,
  ) async {}
}
