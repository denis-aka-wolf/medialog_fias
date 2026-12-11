import '../domain/fias_release.dart';
import 'gar_archive_version.dart';
import 'gar_package_manifest.dart';

typedef FiasCancellationCheck = bool Function();

class FiasOperationCancelledException implements Exception {
  const FiasOperationCancelledException();

  @override
  String toString() => 'Операция отменена пользователем.';
}

void throwIfFiasOperationCancelled(FiasCancellationCheck? isCancelled) {
  if (isCancelled?.call() == true) {
    throw const FiasOperationCancelledException();
  }
}

/// Temporary downloaded package, already closed and ready for inspection.
class DownloadedPackage {
  const DownloadedPackage({
    required this.filePath,
    required this.byteLength,
    required this.sha256,
    this.verifiedModifiedAt,
  });

  final String filePath;
  final int byteLength;
  final String? sha256;

  /// Archive modification time when the downloader last verified its SHA-256.
  ///
  /// Processors can reuse that verification while the file remains unchanged.
  final DateTime? verifiedModifiedAt;
}

/// Parsed and normalized data placed in staging, not yet applied to Medialog.
class PreparedImport {
  const PreparedImport({
    required this.directoryPath,
    required this.release,
    required this.rowCounts,
    this.recordFiles = const {},
    this.recordFileSha256 = const {},
    this.rootElementNames = const {},
    this.recordElementNames = const {},
    this.sourceFileByteSizes = const {},
    this.sourceFileSha256 = const {},
    this.processedArchivePath,
    this.recordsImportedIncrementally = false,
    this.manifest,
    this.archiveVersion,
    this.archiveSha256,
  });

  final String directoryPath;
  final FiasRelease release;
  final Map<String, int> rowCounts;

  /// XML path -> relative JSONL path for non-streaming preparation.
  final Map<String, String> recordFiles;

  /// Контрольные суммы SHA-256 JSONL-файлов, ключ — путь исходного XML.
  final Map<String, String> recordFileSha256;

  /// Имена корневого элемента и записей верхнего уровня по пути XML.
  final Map<String, String> rootElementNames;
  final Map<String, String> recordElementNames;

  /// Размеры и SHA-256 исходных XML внутри ZIP, сохранённые до удаления XML.
  final Map<String, int> sourceFileByteSizes;
  final Map<String, String> sourceFileSha256;

  /// Path to a ZIP rewritten for region selection, when applicable.
  final String? processedArchivePath;

  /// XML members were imported into a candidate SQLite while the ZIP was read.
  final bool recordsImportedIncrementally;

  /// Инвентаризация состава XML-архива и проверки комплектности.
  final GarPackageManifest? manifest;

  /// Версия, прочитанная из корневого version.txt архива.
  final GarArchiveVersion? archiveVersion;

  /// SHA-256 исходного ZIP-архива, если проверка была включена.
  final String? archiveSha256;
}

class ImportValidation {
  const ImportValidation({
    required this.isValid,
    required this.errors,
    this.warnings = const [],
  });

  final bool isValid;
  final List<String> errors;
  final List<String> warnings;
}

class BackupReceipt {
  const BackupReceipt({
    required this.backupId,
    required this.createdAt,
    required this.tableRowCounts,
  });

  final String backupId;
  final DateTime createdAt;
  final Map<String, int> tableRowCounts;
}

class ApplyResult {
  const ApplyResult({
    required this.inserted,
    required this.updated,
    required this.archived,
  });

  final Map<String, int> inserted;
  final Map<String, int> updated;
  final Map<String, int> archived;
}

/// Получение метаданных последнего выпуска ФИАС/ГАР.
abstract interface class FiasReleaseCatalog {
  Future<FiasRelease?> findLatestRelease();
}

/// Получение полного списка выпусков, опубликованных каталогом ФНС.
abstract interface class FiasReleaseHistoryCatalog {
  Future<List<FiasRelease>> findReleaseHistory();
}

/// Получение выпусков ФИАС/ГАР и загрузка архивов.
abstract interface class FiasReleaseSource implements FiasReleaseCatalog {
  Future<DownloadedPackage> download(FiasRelease release);
}

/// Converts a downloaded GAR archive into validated, normalized staging data.
abstract interface class FiasPackageProcessor {
  Future<PreparedImport> prepare(
    FiasRelease release,
    DownloadedPackage package,
  );

  Future<ImportValidation> validate(PreparedImport prepared);
}

typedef FiasXmlStartedCallback = Future<void> Function(String relativePath);
typedef FiasXmlRecordCallback = Future<void> Function(
  String relativePath,
  int rowNumber,
  Map<String, String> attributes,
);
typedef FiasXmlCompletedCallback = Future<void> Function(
  PreparedImport preparedXml,
);

/// Package processor that can hand each validated XML file to the importer
/// before moving on to the next archive member.
abstract interface class FiasStreamingPackageProcessor
    implements FiasPackageProcessor {
  Future<PreparedImport> prepareStreaming(
    FiasRelease release,
    DownloadedPackage package, {
    required FiasXmlStartedCallback onXmlStarted,
    required FiasXmlRecordCallback onXmlRecord,
    required FiasXmlCompletedCallback onXmlCompleted,
  });
}

/// Database operations. Implementations must use SQL parameters for values.
abstract interface class FiasDatabaseGateway {
  Future<AppliedFiasVersion?> readAppliedVersion();

  /// Must finish and verify all backup copies before returning.
  /// If any table cannot be backed up, this method must throw.
  Future<BackupReceipt> createBackup(String runId);

  /// Применяет данные и записывает RELEASE_ID вместе с BASE_RELEASE_ID
  /// в той же транзакции. Для полной выгрузки baseReleaseId равен её ID;
  /// при дельте сохраняется ID исходной полной выгрузки.
  Future<ApplyResult> apply(
    PreparedImport prepared, {
    required String baseReleaseId,
  });

  Future<ImportValidation> verifyApplied(PreparedImport prepared);
}

/// Journal writes must be committed independently from the data-apply
/// transaction so a failed import remains visible in the log.
abstract interface class UpdateJournal {
  Future<void> start(String runId, FiasRelease release);

  Future<void> write(
    String runId, {
    required String phase,
    required String message,
    Map<String, Object?> details = const {},
  });

  Future<void> complete(
    String runId, {
    required BackupReceipt backup,
    required ApplyResult result,
  });

  Future<void> fail(String runId, Object error, StackTrace stackTrace);
}
