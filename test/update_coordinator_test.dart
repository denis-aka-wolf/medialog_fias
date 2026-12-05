import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  final release = FiasRelease(
    id: 'release-2026-12-04',
    version: '2026-12-04',
    publishedAt: DateTime.utc(2026, 12, 4),
    downloadUri: Uri.https('example.invalid', '/gar_delta_xml.zip'),
    isDelta: true,
    fullDownloadUri: Uri.https('example.invalid', '/gar_xml.zip'),
    deltaDownloadUri: Uri.https('example.invalid', '/gar_delta_xml.zip'),
  );

  test('does not apply when backup fails', () async {
    final database = _FakeDatabase(failBackup: true);
    final source = _FakeSource(release);
    final coordinator = UpdateCoordinator(
      source: source,
      processor: _FakeProcessor(),
      database: database,
      journal: _FakeJournal(),
    );

    await expectLater(coordinator.runOnce(), throwsStateError);
    expect(database.applyCalled, isFalse);
    expect(source.downloadedRelease?.isDelta, isFalse);
    expect(source.downloadedRelease?.downloadUri.path, '/gar_xml.zip');
  });

  test('does not download delta when full archive is unavailable', () async {
    final deltaOnlyRelease = FiasRelease(
      id: 'release-delta-only',
      version: release.version,
      publishedAt: release.publishedAt,
      downloadUri: release.downloadUri,
      isDelta: true,
      deltaDownloadUri: release.deltaDownloadUri,
    );
    final source = _FakeSource(deltaOnlyRelease);
    final database = _FakeDatabase();
    final coordinator = UpdateCoordinator(
      source: source,
      processor: _FakeProcessor(),
      database: database,
      journal: _FakeJournal(),
    );

    await expectLater(coordinator.runOnce(), throwsStateError);
    expect(source.downloadedRelease, isNull);
    expect(database.backupCalled, isFalse);
    expect(database.applyCalled, isFalse);
  });

  test('does not back up or apply when package validation fails', () async {
    final database = _FakeDatabase();
    final coordinator = UpdateCoordinator(
      source: _FakeSource(release),
      processor: _FakeProcessor(
        validation: const ImportValidation(
          isValid: false,
          errors: ['Полный пакет не содержит AS_ADM.HIERARCHY.'],
        ),
      ),
      database: database,
      journal: _FakeJournal(),
    );

    await expectLater(coordinator.runOnce(), throwsStateError);
    expect(database.backupCalled, isFalse);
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
    final source = _FakeSource(release);
    final coordinator = UpdateCoordinator(
      source: source,
      processor: _FakeProcessor(),
      database: database,
      journal: _FakeJournal(),
    );

    expect(await coordinator.runOnce(), UpdateOutcome.upToDate);
    expect(database.backupCalled, isFalse);
    expect(database.applyCalled, isFalse);
    expect(source.downloadedRelease, isNull);
  });

  test(
    'backs up before applying and downloads full release, not delta',
    () async {
      final database = _FakeDatabase();
      final source = _FakeSource(release);
      final coordinator = UpdateCoordinator(
        source: source,
        processor: _FakeProcessor(),
        database: database,
        journal: _FakeJournal(),
      );

      expect(await coordinator.runOnce(), UpdateOutcome.applied);
      expect(database.events, ['backup', 'apply', 'verify']);
      expect(source.downloadedRelease?.isDelta, isFalse);
      expect(source.downloadedRelease?.downloadUri.path, '/gar_xml.zip');
      expect(database.appliedBaseReleaseId, release.id);
    },
  );
}

class _FakeSource implements FiasReleaseSource {
  _FakeSource(this.release);
  final FiasRelease release;
  FiasRelease? downloadedRelease;

  @override
  Future<FiasRelease?> findLatestRelease() async => release;

  @override
  Future<DownloadedPackage> download(FiasRelease release) async {
    downloadedRelease = release;
    return const DownloadedPackage(
      filePath: '/tmp/gar_xml.zip',
      byteLength: 1024,
      sha256: 'test-hash',
    );
  }
}

class _FakeProcessor implements FiasPackageProcessor {
  _FakeProcessor({
    this.validation = const ImportValidation(isValid: true, errors: []),
  });

  final ImportValidation validation;
  @override
  Future<PreparedImport> prepare(
    FiasRelease release,
    DownloadedPackage package,
  ) async => PreparedImport(
    directoryPath: '/tmp/staging',
    release: release,
    rowCounts: const {'ADR_GOROD': 10},
  );

  @override
  Future<ImportValidation> validate(PreparedImport prepared) async =>
      validation;
}

class _FakeDatabase implements FiasDatabaseGateway {
  _FakeDatabase({this.current, this.failBackup = false});

  final AppliedFiasVersion? current;
  final bool failBackup;
  final events = <String>[];
  bool backupCalled = false;
  bool applyCalled = false;
  String? appliedBaseReleaseId;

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
  Future<ApplyResult> apply(
    PreparedImport prepared, {
    required String baseReleaseId,
  }) async {
    appliedBaseReleaseId = baseReleaseId;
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
  Future<void> fail(String runId, Object error, StackTrace stackTrace) async {}
}
