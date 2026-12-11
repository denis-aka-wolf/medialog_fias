import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart' show XmlException;
import 'package:xml/xml_events.dart';

import '../config/app_settings.dart';
import '../domain/fias_release.dart';
import 'gar_archive_version.dart';
import 'gar_package_manifest.dart';
import 'update_contracts.dart';

/// Подробное состояние подготовки ZIP/XML для отображения в интерфейсе.
class FiasPackageProgress {
  const FiasPackageProgress({
    required this.stage,
    this.filePath,
    this.fileIndex,
    this.fileCount,
    this.bytesProcessed,
    this.bytesTotal,
    this.recordsProcessed,
    this.message,
  });

  final String stage;
  final String? filePath;
  final int? fileIndex;
  final int? fileCount;
  final int? bytesProcessed;
  final int? bytesTotal;
  final int? recordsProcessed;
  final String? message;
}

class _StagedXmlInspection {
  const _StagedXmlInspection({
    required this.rowCounts,
    required this.recordFiles,
    required this.recordFileSha256,
    required this.rootElementNames,
    required this.recordElementNames,
    required this.sourceFileByteSizes,
    required this.sourceFileSha256,
  });

  final Map<String, int> rowCounts;
  final Map<String, String> recordFiles;
  final Map<String, String> recordFileSha256;
  final Map<String, String> rootElementNames;
  final Map<String, String> recordElementNames;
  final Map<String, int> sourceFileByteSizes;
  final Map<String, String> sourceFileSha256;
}

/// Ошибка распаковки или подготовки архива ФИАС/ГАР.
class FiasPackageProcessingException implements Exception {
  const FiasPackageProcessingException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Обрабатывает один XML-элемент ZIP за раз.
///
/// Потоковый вызов передаёт записи импортёру немедленно; обычный `prepare`
/// сохраняет JSONL для существующих сценариев подготовки без базы данных.
/// Сам процессор не открывает SQLite.
class FiasZipPackageProcessor implements FiasStreamingPackageProcessor {
  FiasZipPackageProcessor({
    required this.stagingDirectory,
    this.maxEntries = 100000,
    this.maxFileBytes = 4 * 1024 * 1024 * 1024,
    this.onProgress,
    this.isCancelled,
    this.verifyArchiveSha256 = true,
    this.archiveProcessingMode =
        GarArchiveProcessingMode.deleteArchiveAfterAllImports,
    this.deleteUnusedArchiveFilesAfterSha = false,
    this.downloadAllRegions = true,
    this.selectedRegionCodes = const {},
  }) {
    if (maxEntries <= 0 || maxFileBytes <= 0) {
      throw ArgumentError('Лимиты архива должны быть больше нуля.');
    }
  }

  final Directory stagingDirectory;
  final int maxEntries;
  final int maxFileBytes;
  final void Function(FiasPackageProgress progress)? onProgress;
  final FiasCancellationCheck? isCancelled;
  final bool verifyArchiveSha256;
  final GarArchiveProcessingMode archiveProcessingMode;
  final bool deleteUnusedArchiveFilesAfterSha;
  final bool downloadAllRegions;
  final Set<String> selectedRegionCodes;

  void _report(FiasPackageProgress progress) => onProgress?.call(progress);
  void _throwIfCancelled() => throwIfFiasOperationCancelled(isCancelled);

  @override
  Future<PreparedImport> prepare(
    FiasRelease release,
    DownloadedPackage package,
  ) => _prepare(release, package);

  @override
  Future<PreparedImport> prepareStreaming(
    FiasRelease release,
    DownloadedPackage package, {
    required FiasXmlStartedCallback onXmlStarted,
    required FiasXmlRecordCallback onXmlRecord,
    required FiasXmlCompletedCallback onXmlCompleted,
  }) => _prepare(
    release,
    package,
    onXmlStarted: onXmlStarted,
    onXmlRecord: onXmlRecord,
    onXmlCompleted: onXmlCompleted,
  );

  Future<PreparedImport> _prepare(
    FiasRelease release,
    DownloadedPackage package, {
    FiasXmlStartedCallback? onXmlStarted,
    FiasXmlRecordCallback? onXmlRecord,
    FiasXmlCompletedCallback? onXmlCompleted,
  }) async {
    final streamingImport =
        onXmlStarted != null && onXmlRecord != null && onXmlCompleted != null;
    if (!streamingImport &&
        (onXmlStarted != null ||
            onXmlRecord != null ||
            onXmlCompleted != null)) {
      throw ArgumentError('Для потокового импорта нужны все три обработчика.');
    }
    _throwIfCancelled();
    var archiveFile = File(package.filePath);
    if (!await archiveFile.exists()) {
      throw const FiasPackageProcessingException(
        'Файл загруженного архива не найден.',
      );
    }
    final actualLength = await archiveFile.length();
    if (actualLength != package.byteLength || actualLength == 0) {
      throw const FiasPackageProcessingException(
        'Размер загруженного архива не совпадает с данными загрузки.',
      );
    }

    final expectedSha256 = package.sha256?.trim().toLowerCase();
    if (verifyArchiveSha256 &&
        (expectedSha256 == null ||
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(expectedSha256))) {
      throw const FiasPackageProcessingException(
        'Для архива не задана корректная контрольная сумма SHA-256.',
      );
    }
    final currentModifiedAt = (await archiveFile.stat()).modified;
    if (verifyArchiveSha256 &&
        package.verifiedModifiedAt != currentModifiedAt) {
      _report(
        const FiasPackageProgress(
          stage: 'Проверка контрольной суммы ZIP',
          message: 'Чтение архива и вычисление SHA-256.',
          bytesProcessed: 0,
        ),
      );
      var hashedBytes = 0;
      var lastHashReport = DateTime.fromMillisecondsSinceEpoch(0);
      final actualSha256 =
          (await sha256
                  .bind(
                    archiveFile.openRead().map((chunk) {
                      _throwIfCancelled();
                      hashedBytes += chunk.length;
                      final now = DateTime.now();
                      if (now.difference(lastHashReport).inMilliseconds >=
                              500 ||
                          hashedBytes >= actualLength) {
                        lastHashReport = now;
                        _report(
                          FiasPackageProgress(
                            stage: 'Проверка контрольной суммы ZIP',
                            bytesProcessed: hashedBytes,
                            bytesTotal: actualLength,
                            message:
                                'Проверено $hashedBytes из $actualLength байт.',
                          ),
                        );
                      }
                      return chunk;
                    }),
                  )
                  .first)
              .toString();
      if (actualSha256 != expectedSha256) {
        throw const FiasPackageProcessingException(
          'Контрольная сумма ZIP-архива изменилась после загрузки.',
        );
      }
    }

    if (!downloadAllRegions && selectedRegionCodes.isEmpty) {
      throw const FiasPackageProcessingException(
        'Для обработки по регионам нужно выбрать хотя бы один регион.',
      );
    }
    var archiveWasRewritten = false;
    if (deleteUnusedArchiveFilesAfterSha) {
      _report(
        const FiasPackageProgress(
          stage: 'Удаление неиспользуемых файлов из ZIP',
          message: 'Определяется состав ZIP для выбранных регионов.',
        ),
      );
      final entriesToRemove = await _findUnusedArchiveEntries(archiveFile);
      if (entriesToRemove.isNotEmpty) {
        await _deleteVerificationMetadata(archiveFile);
        _report(
          FiasPackageProgress(
            stage: 'Удаление неиспользуемых файлов из ZIP',
            fileCount: entriesToRemove.length,
            message: 'Удаляется элементов: ${entriesToRemove.length}.',
          ),
        );
        await _rewriteArchiveWithoutEntries(archiveFile, entriesToRemove);
        archiveWasRewritten = true;
        _report(
          FiasPackageProgress(
            stage: 'Неиспользуемые файлы удалены из ZIP',
            fileCount: entriesToRemove.length,
            message:
                'Удалено элементов: ${entriesToRemove.length}. Обработка XML начнётся далее.',
          ),
        );
        _throwIfCancelled();
      } else {
        _report(
          const FiasPackageProgress(
            stage: 'Неиспользуемые файлы в ZIP не найдены',
            message: 'Состав архива уже соответствует выбранным данным.',
          ),
        );
      }
    }

    await stagingDirectory.create(recursive: true);
    final safeId = release.id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final workDirectory = await stagingDirectory.createTemp(
      'release_${safeId}_',
    );
    InputFileStream? input;
    String? processedArchivePath;

    try {
      input = InputFileStream(archiveFile.path);
      _report(
        const FiasPackageProgress(
          stage: 'Чтение каталога ZIP',
          message: 'Проверка структуры архива и построение списка элементов.',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      // decodeStream uses file-backed input. Entry contents are read on demand;
      // only the current XML is written to disk and processed.
      var archive = ZipDecoder().decodeStream(input, verify: true);
      _report(
        FiasPackageProgress(
          stage: 'Каталог ZIP прочитан',
          fileCount: archive.length,
          message: 'В архиве обнаружено ${archive.length} элементов.',
        ),
      );
      if (archive.isEmpty) {
        throw const FiasPackageProcessingException(
          'ZIP-архив не содержит файлов.',
        );
      }
      if (archive.length > maxEntries) {
        throw FiasPackageProcessingException(
          'Количество элементов архива превышает лимит $maxEntries.',
        );
      }

      final root = p.normalize(p.absolute(workDirectory.path));
      final preflightPaths = <String>{};
      for (final entry in archive) {
        final relativePath = _validateEntryPath(entry.name);
        final normalizedPath = p.normalize(p.join(root, relativePath));
        if (!p.isWithin(root, normalizedPath)) {
          throw FiasPackageProcessingException(
            'Элемент архива выходит за пределы staging-каталога: ${entry.name}',
          );
        }
        if (!preflightPaths.add(normalizedPath.toLowerCase())) {
          throw FiasPackageProcessingException(
            'В архиве обнаружены повторяющиеся пути: ${entry.name}',
          );
        }
        if (entry.isSymbolicLink) {
          throw FiasPackageProcessingException(
            'Символические ссылки в архиве запрещены: ${entry.name}',
          );
        }
        if (entry.isFile && (entry.size < 0 || entry.size > maxFileBytes)) {
          throw FiasPackageProcessingException(
            'Недопустимый размер файла в архиве: ${entry.name}',
          );
        }
      }
      final seenPaths = <String>{};
      final rowCounts = <String, int>{};
      final recordFiles = <String, String>{};
      final recordHashes = <String, String>{};
      final rootNames = <String, String>{};
      final recordNames = <String, String>{};
      final sourceSizes = <String, int>{};
      final sourceHashes = <String, String>{};
      GarArchiveVersion? archiveVersion;
      var xmlFiles = 0;
      final archiveEntryNames = archive.map((entry) => entry.name).toList();
      final xmlEntryCount = archive
          .where(
            (entry) =>
                entry.isFile &&
                p.extension(entry.name.replaceAll('\\', '/')).toLowerCase() ==
                    '.xml' &&
                !_isUnselectedRegionEntry(entry.name),
          )
          .length;

      for (final entryName in archiveEntryNames) {
        _throwIfCancelled();
        final entry = archive.findFile(entryName);
        if (entry == null) continue;
        final relativePath = _validateEntryPath(entry.name);
        final normalizedPath = p.normalize(p.join(root, relativePath));
        if (!p.isWithin(root, normalizedPath)) {
          throw FiasPackageProcessingException(
            'Элемент архива выходит за пределы staging-каталога: ${entry.name}',
          );
        }
        if (!seenPaths.add(normalizedPath.toLowerCase())) {
          throw FiasPackageProcessingException(
            'В архиве обнаружены повторяющиеся пути: ${entry.name}',
          );
        }
        if (entry.isSymbolicLink) {
          throw FiasPackageProcessingException(
            'Символические ссылки в архиве запрещены: ${entry.name}',
          );
        }
        if (!entry.isFile) continue;
        if (entry.size < 0 || entry.size > maxFileBytes) {
          throw FiasPackageProcessingException(
            'Недопустимый размер файла в архиве: ${entry.name}',
          );
        }

        final isXml = p.extension(relativePath).toLowerCase() == '.xml';
        final isRootVersion = relativePath.toLowerCase() == 'version.txt';
        if (isXml && _isUnselectedRegionEntry(relativePath)) {
          continue;
        }
        if (!isXml && !isRootVersion) {
          // Other archive members are deliberately not extracted.
          continue;
        }

        final temporaryPath = normalizedPath;
        final temporaryFile = File(temporaryPath);
        final currentXmlIndex = isXml ? xmlFiles + 1 : null;
        _report(
          FiasPackageProgress(
            stage: isRootVersion
                ? 'Извлечение version.txt'
                : 'Извлечение XML из ZIP',
            filePath: relativePath,
            fileIndex: currentXmlIndex,
            fileCount: xmlEntryCount,
            bytesProcessed: 0,
            bytesTotal: entry.size,
            message: 'Извлекается ${entry.name} (${entry.size} байт).',
          ),
        );
        await Future<void>.delayed(Duration.zero);
        await temporaryFile.parent.create(recursive: true);
        final output = OutputFileStream(temporaryFile.path);
        try {
          _throwIfCancelled();
          entry.writeContent(output);
        } finally {
          output.closeSync();
        }
        if (await temporaryFile.length() != entry.size) {
          throw FiasPackageProcessingException(
            'Фактический размер временного файла не совпадает с ZIP: ${entry.name}',
          );
        }

        _report(
          FiasPackageProgress(
            stage: isRootVersion
                ? 'version.txt извлечён'
                : 'XML извлечён из ZIP',
            filePath: relativePath,
            fileIndex: currentXmlIndex,
            fileCount: xmlEntryCount,
            bytesProcessed: entry.size,
            bytesTotal: entry.size,
            message: 'Временный файл записан: ${entry.size} байт.',
          ),
        );

        if (isRootVersion) {
          if (entry.size == 0 || entry.size > 4096) {
            throw const FiasPackageProcessingException(
              'Размер version.txt должен быть от 1 до 4096 байт.',
            );
          }
          try {
            archiveVersion = GarArchiveVersion.parse(
              utf8.decode(await temporaryFile.readAsBytes()),
            );
          } on FormatException catch (error) {
            throw FiasPackageProcessingException(
              'Не удалось прочитать версию архива из version.txt: $error',
            );
          } finally {
            if (await temporaryFile.exists()) await temporaryFile.delete();
          }
          continue;
        }

        xmlFiles++;
        final portablePath = relativePath.replaceAll('\\', '/');
        _report(
          FiasPackageProgress(
            stage: 'Контрольная сумма извлечённого XML',
            filePath: portablePath,
            fileIndex: xmlFiles,
            fileCount: xmlEntryCount,
            bytesProcessed: 0,
            bytesTotal: entry.size,
            message: 'Вычисление SHA-256 исходного XML.',
          ),
        );
        var xmlHashBytes = 0;
        var lastXmlHashReport = DateTime.fromMillisecondsSinceEpoch(0);
        final sourceHash =
            (await sha256
                    .bind(
                      temporaryFile.openRead().map((chunk) {
                        xmlHashBytes += chunk.length;
                        final now = DateTime.now();
                        if (now.difference(lastXmlHashReport).inMilliseconds >=
                                500 ||
                            xmlHashBytes >= entry.size) {
                          lastXmlHashReport = now;
                          _report(
                            FiasPackageProgress(
                              stage: 'Контрольная сумма извлечённого XML',
                              filePath: portablePath,
                              fileIndex: xmlFiles,
                              fileCount: xmlEntryCount,
                              bytesProcessed: xmlHashBytes,
                              bytesTotal: entry.size,
                              message:
                                  'Хешировано $xmlHashBytes из ${entry.size} байт.',
                            ),
                          );
                        }
                        return chunk;
                      }),
                    )
                    .first)
                .toString();
        await onXmlStarted?.call(portablePath);
        final inspection = await _stageXmlFile(
          temporaryFile,
          workDirectory,
          portablePath,
          fileIndex: xmlFiles,
          fileCount: xmlEntryCount,
          onRecord: onXmlRecord == null
              ? null
              : (rowNumber, attributes) =>
                    onXmlRecord(portablePath, rowNumber, attributes),
        );
        sourceSizes[portablePath] = entry.size;
        sourceHashes[portablePath] = sourceHash;
        rowCounts[portablePath] = inspection.rowCount;
        recordFiles[portablePath] = inspection.recordRelativePath;
        recordHashes[portablePath] = inspection.recordSha256;
        rootNames[portablePath] = inspection.rootName;
        recordNames[portablePath] = inspection.recordName;

        final xmlPrepared = PreparedImport(
          directoryPath: workDirectory.path,
          release: release,
          rowCounts: {portablePath: inspection.rowCount},
          recordFiles: {portablePath: inspection.recordRelativePath},
          recordFileSha256: {portablePath: inspection.recordSha256},
          rootElementNames: {portablePath: inspection.rootName},
          recordElementNames: {portablePath: inspection.recordName},
          sourceFileByteSizes: {portablePath: entry.size},
          sourceFileSha256: {portablePath: sourceHash},
          archiveSha256: package.sha256,
        );
        if (streamingImport) {
          _report(
            FiasPackageProgress(
              stage: 'Завершение загрузки XML в локальную базу',
              filePath: portablePath,
              fileIndex: xmlFiles,
              fileCount: xmlEntryCount,
              recordsProcessed: inspection.rowCount,
              message: 'Файл записывается в кандидатную SQLite-базу.',
            ),
          );
          await onXmlCompleted(xmlPrepared);
          _report(
            FiasPackageProgress(
              stage: 'XML загружен; временный файл удалён',
              filePath: portablePath,
              fileIndex: xmlFiles,
              fileCount: xmlEntryCount,
              recordsProcessed: inspection.rowCount,
              message: 'Записей в кандидате: ${inspection.rowCount}.',
            ),
          );
        }

        // The extracted XML is no longer needed after it has been parsed.
        if (await temporaryFile.exists()) await temporaryFile.delete();
        if (streamingImport &&
            archiveProcessingMode ==
                GarArchiveProcessingMode.deleteXmlAfterEachImport) {
          _report(
            FiasPackageProgress(
              stage: 'Удаление обработанного XML из ZIP',
              filePath: portablePath,
              fileIndex: xmlFiles,
              fileCount: xmlEntryCount,
              message:
                  'ZIP переписывается без обработанного XML: $portablePath.',
            ),
          );
          input?.closeSync();
          input = null;
          await _deleteVerificationMetadata(archiveFile);
          await _rewriteArchiveWithoutEntries(archiveFile, {entryName});
          archiveWasRewritten = true;
          processedArchivePath = archiveFile.path;
          _report(
            FiasPackageProgress(
              stage: 'Обработанный XML удалён из ZIP',
              filePath: portablePath,
              fileIndex: xmlFiles,
              fileCount: xmlEntryCount,
              message: 'Элемент удалён после записи в SQLite-кандидат.',
            ),
          );
          _throwIfCancelled();
          input = InputFileStream(archiveFile.path);
          archive = ZipDecoder().decodeStream(input, verify: true);
        }
        _report(
          FiasPackageProgress(
            stage: 'XML обработан',
            filePath: portablePath,
            fileIndex: xmlFiles,
            fileCount: xmlEntryCount,
            bytesProcessed: entry.size,
            bytesTotal: entry.size,
            recordsProcessed: inspection.rowCount,
            message: 'Записей: ${inspection.rowCount}. Временный XML удалён.',
          ),
        );
      }

      if (xmlFiles == 0) {
        throw const FiasPackageProcessingException(
          'В ZIP-архиве не найдены XML-файлы ГАР.',
        );
      }

      if (archiveWasRewritten) processedArchivePath = archiveFile.path;

      final inspection = _StagedXmlInspection(
        rowCounts: rowCounts,
        recordFiles: recordFiles,
        recordFileSha256: recordHashes,
        rootElementNames: rootNames,
        recordElementNames: recordNames,
        sourceFileByteSizes: sourceSizes,
        sourceFileSha256: sourceHashes,
      );
      return PreparedImport(
        directoryPath: workDirectory.path,
        release: release,
        rowCounts: inspection.rowCounts,
        recordFiles: inspection.recordFiles,
        recordFileSha256: inspection.recordFileSha256,
        rootElementNames: inspection.rootElementNames,
        recordElementNames: inspection.recordElementNames,
        sourceFileByteSizes: inspection.sourceFileByteSizes,
        sourceFileSha256: inspection.sourceFileSha256,
        processedArchivePath: processedArchivePath,
        recordsImportedIncrementally: streamingImport,
        archiveVersion: archiveVersion,
        archiveSha256: package.sha256,
        manifest: GarPackageManifest.inspect(
          release: release,
          rowCounts: inspection.rowCounts,
          rootElementNames: inspection.rootElementNames,
          recordElementNames: inspection.recordElementNames,
        ),
      );
    } on FiasPackageProcessingException {
      await workDirectory.delete(recursive: true);
      rethrow;
    } on ArchiveException catch (error) {
      await workDirectory.delete(recursive: true);
      throw FiasPackageProcessingException(
        'Не удалось проверить или прочитать ZIP-архив: $error',
      );
    } on XmlException catch (error) {
      await workDirectory.delete(recursive: true);
      throw FiasPackageProcessingException(
        'XML-файл ГАР не прошёл структурную проверку: $error',
      );
    } on FormatException catch (error) {
      await workDirectory.delete(recursive: true);
      throw FiasPackageProcessingException(
        'Не удалось декодировать XML-файл ГАР как UTF-8: $error',
      );
    } catch (_) {
      await workDirectory.delete(recursive: true);
      rethrow;
    } finally {
      input?.closeSync();
    }
  }

  Future<Set<String>> _findUnusedArchiveEntries(File archiveFile) async {
    final input = InputFileStream(archiveFile.path);
    try {
      final archive = ZipDecoder().decodeStream(input, verify: true);
      if (archive.length > maxEntries) {
        throw FiasPackageProcessingException(
          'Количество элементов архива превышает лимит $maxEntries.',
        );
      }
      final unusedEntries = <String>{};
      var selectedXmlCount = 0;
      for (final entry in archive) {
        if (!entry.isFile) continue;
        final normalizedName = entry.name.replaceAll('\\', '/');
        if (p.extension(normalizedName).toLowerCase() == '.xml') {
          if (_isUnselectedRegionEntry(normalizedName)) {
            unusedEntries.add(entry.name);
          } else {
            selectedXmlCount++;
          }
        } else if (normalizedName.toLowerCase() != 'version.txt') {
          unusedEntries.add(entry.name);
        }
      }
      if (selectedXmlCount == 0) {
        throw const FiasPackageProcessingException(
          'В ZIP нет XML-файлов для обработки с текущими настройками регионов.',
        );
      }
      return unusedEntries;
    } finally {
      input.closeSync();
    }
  }

  bool _isUnselectedRegionEntry(String rawPath) {
    if (downloadAllRegions) return false;
    final pathSegments = p.posix.split(rawPath.replaceAll('\\', '/'));
    if (pathSegments.length < 2 ||
        !RegExp(r'^[0-9]{2}$').hasMatch(pathSegments.first)) {
      return false;
    }
    return !selectedRegionCodes.contains(pathSegments.first);
  }

  Future<void> _rewriteArchiveWithoutEntries(
    File archiveFile,
    Set<String> entriesToRemove,
  ) async {
    if (entriesToRemove.isEmpty) return;
    _throwIfCancelled();
    await Isolate.run(
      () => _rewriteZipWithoutEntriesSync(
        archiveFile.path,
        entriesToRemove.toList(growable: false),
      ),
    );
  }

  Future<void> _deleteVerificationMetadata(File archiveFile) async {
    for (final suffix in ['.verified.json', '.sha-skipped.json']) {
      final metadataFile = File('${archiveFile.path}$suffix');
      if (await metadataFile.exists()) await metadataFile.delete();
    }
  }

  Future<_SingleXmlInspection> _stageXmlFile(
    File xmlFile,
    Directory workDirectory,
    String relativePath, {
    required int fileIndex,
    required int fileCount,
    Future<void> Function(int rowNumber, Map<String, String> attributes)?
    onRecord,
  }) async {
    final recordRelativePath = onRecord == null
        ? '$relativePath.records.jsonl'
        : '';
    final recordFile = onRecord == null
        ? File(p.join(workDirectory.path, recordRelativePath))
        : null;
    if (recordFile != null) {
      if (await recordFile.exists()) {
        throw FiasPackageProcessingException(
          'Путь для служебного JSONL-файла уже занят: $recordRelativePath',
        );
      }
      await recordFile.parent.create(recursive: true);
    }

    var depth = 0;
    var rootName = '';
    var recordName = '';
    var recordCount = 0;
    IOSink? sink;
    var parsedBytes = 0;
    var lastProgressReport = DateTime.fromMillisecondsSinceEpoch(0);
    final totalBytes = await xmlFile.length();
    _report(
      FiasPackageProgress(
        stage: onRecord == null
            ? 'Разбор XML и формирование JSONL'
            : 'Разбор XML и загрузка в SQLite',
        filePath: relativePath,
        fileIndex: fileIndex,
        fileCount: fileCount,
        bytesProcessed: 0,
        bytesTotal: totalBytes,
        recordsProcessed: 0,
        message: 'Чтение XML, проверка структуры и запись атрибутов.',
      ),
    );
    try {
      sink = recordFile?.openWrite();
      await for (final batch
          in xmlFile
              .openRead()
              .map((chunk) {
                _throwIfCancelled();
                parsedBytes += chunk.length;
                final now = DateTime.now();
                if (now.difference(lastProgressReport).inMilliseconds >= 500 ||
                    parsedBytes >= totalBytes) {
                  lastProgressReport = now;
                  _report(
                    FiasPackageProgress(
                      stage: onRecord == null
                          ? 'Разбор XML и формирование JSONL'
                          : 'Разбор XML и загрузка в SQLite',
                      filePath: relativePath,
                      fileIndex: fileIndex,
                      fileCount: fileCount,
                      bytesProcessed: parsedBytes,
                      bytesTotal: totalBytes,
                      recordsProcessed: recordCount,
                      message:
                          'Прочитано $parsedBytes из $totalBytes байт; записей: $recordCount.',
                    ),
                  );
                }
                return chunk;
              })
              .transform(utf8.decoder)
              .toXmlEvents(validateDocument: true, validateNesting: true)) {
        for (final event in batch) {
          _throwIfCancelled();
          if (event is XmlStartElementEvent) {
            if (depth == 0) {
              rootName = event.localName;
            } else if (depth == 1) {
              if (recordName.isEmpty) {
                recordName = event.localName;
              } else if (recordName != event.localName) {
                throw FiasPackageProcessingException(
                  'XML-файл содержит разные типы записей верхнего уровня: '
                  '$relativePath ($recordName, ${event.localName}).',
                );
              }
              final attributes = <String, String>{
                for (final attribute in event.attributes)
                  attribute.localName: attribute.value,
              };
              recordCount++;
              sink?.writeln(jsonEncode(attributes));
              await onRecord?.call(recordCount, attributes);
              if (recordCount % 10000 == 0) {
                _report(
                  FiasPackageProgress(
                    stage: onRecord == null
                        ? 'Разбор XML и формирование JSONL'
                        : 'Разбор XML и загрузка в SQLite',
                    filePath: relativePath,
                    fileIndex: fileIndex,
                    fileCount: fileCount,
                    bytesProcessed: parsedBytes,
                    bytesTotal: totalBytes,
                    recordsProcessed: recordCount,
                    message: 'Обработано записей: $recordCount.',
                  ),
                );
              }
            }
            if (!event.isSelfClosing) depth++;
          } else if (event is XmlEndElementEvent) {
            depth--;
          }
        }
      }
      await sink?.flush();
      await sink?.close();
      sink = null;
    } finally {
      await sink?.close();
    }

    if (rootName.isEmpty) {
      throw FiasPackageProcessingException(
        'XML-файл не содержит корневого элемента: $relativePath',
      );
    }
    return _SingleXmlInspection(
      rowCount: recordCount,
      recordRelativePath: recordRelativePath,
      recordSha256: recordFile == null
          ? ''
          : (await sha256.bind(recordFile.openRead()).first).toString(),
      rootName: rootName,
      recordName: recordName,
    );
  }

  @override
  Future<ImportValidation> validate(PreparedImport prepared) async {
    _throwIfCancelled();
    final directory = Directory(prepared.directoryPath);
    if (!await directory.exists()) {
      return const ImportValidation(
        isValid: false,
        errors: ['Каталог подготовленных данных не найден.'],
      );
    }

    final inspectedXmlFiles = prepared.rowCounts.keys.toSet();
    if (inspectedXmlFiles.isEmpty ||
        prepared.recordFiles.length != inspectedXmlFiles.length ||
        !prepared.recordFiles.keys.toSet().containsAll(inspectedXmlFiles) ||
        prepared.recordFileSha256.length != inspectedXmlFiles.length ||
        !prepared.recordFileSha256.keys.toSet().containsAll(
          inspectedXmlFiles,
        ) ||
        prepared.sourceFileByteSizes.length != inspectedXmlFiles.length ||
        !prepared.sourceFileByteSizes.keys.toSet().containsAll(
          inspectedXmlFiles,
        ) ||
        prepared.sourceFileSha256.length != inspectedXmlFiles.length ||
        !prepared.sourceFileSha256.keys.toSet().containsAll(
          inspectedXmlFiles,
        )) {
      return const ImportValidation(
        isValid: false,
        errors: [
          'Набор метаданных подготовленных XML-файлов неполон или изменён.',
        ],
      );
    }

    if (prepared.recordsImportedIncrementally) {
      final manifest = prepared.manifest;
      if (manifest == null) {
        return const ImportValidation(
          isValid: false,
          errors: ['Для подготовленного архива отсутствует манифест ГАР.'],
        );
      }
      if (!manifest.isValid) {
        return ImportValidation(
          isValid: false,
          errors: manifest.errors,
          warnings: manifest.warnings,
        );
      }
      await for (final entity in directory.list(
        recursive: true,
        followLinks: false,
      )) {
        _throwIfCancelled();
        if (entity is Link) {
          return const ImportValidation(
            isValid: false,
            errors: ['В staging-каталоге обнаружена символическая ссылка.'],
          );
        }
        if (entity is File) {
          return const ImportValidation(
            isValid: false,
            errors: [
              'В staging остался временный файл после потокового импорта.',
            ],
          );
        }
      }
      return ImportValidation(
        isValid: true,
        errors: const [],
        warnings: [
          if (prepared.archiveVersion == null) 'В корне архива отсутствует version.txt; версия пакета не подтверждена.',
          if (prepared.archiveVersion != null &&
              !prepared.archiveVersion!.hasSameDateAs(
                prepared.release.publishedAt,
              ))
            'Дата version.txt (${prepared.archiveVersion!.asOfDate.toIso8601String().substring(0, 10)}) '
                'не совпадает с датой каталога ФНС '
                '(${prepared.release.publishedAt.toIso8601String().substring(0, 10)}).',
          'XML проверялись и загружались по одному файлу в кандидатную SQLite.',
        ],
      );
    }

    final root = p.normalize(p.absolute(directory.path));
    final expectedRecordPaths = <String>{};
    for (final entry in prepared.recordFiles.entries) {
      _throwIfCancelled();
      final recordPath = p.normalize(
        p.absolute(p.join(directory.path, entry.value)),
      );
      if (!p.isWithin(root, recordPath)) {
        return const ImportValidation(
          isValid: false,
          errors: ['Путь файла подготовленных записей выходит за staging.'],
        );
      }
      if (!expectedRecordPaths.add(recordPath.toLowerCase()) ||
          await FileSystemEntity.type(recordPath, followLinks: false) !=
              FileSystemEntityType.file) {
        return const ImportValidation(
          isValid: false,
          errors: ['Файл подготовленных записей отсутствует или небезопасен.'],
        );
      }
      final actualHash = (await sha256.bind(File(recordPath).openRead()).first)
          .toString();
      if (actualHash != prepared.recordFileSha256[entry.key]) {
        return const ImportValidation(
          isValid: false,
          errors: ['Файл подготовленных записей изменился после подготовки.'],
        );
      }
    }

    final actualFiles = <String>{};
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      _throwIfCancelled();
      if (entity is Link) {
        return const ImportValidation(
          isValid: false,
          errors: ['В staging-каталоге обнаружена символическая ссылка.'],
        );
      }
      if (entity is File) {
        final absolute = p.normalize(p.absolute(entity.path)).toLowerCase();
        if (!expectedRecordPaths.contains(absolute)) {
          return const ImportValidation(
            isValid: false,
            errors: [
              'В staging обнаружен посторонний файл или не удалённый XML.',
            ],
          );
        }
        actualFiles.add(absolute);
      }
    }
    if (actualFiles.length != expectedRecordPaths.length) {
      return const ImportValidation(
        isValid: false,
        errors: ['Состав JSONL staging изменился после подготовки.'],
      );
    }

    final manifest = prepared.manifest;
    if (manifest == null) {
      return const ImportValidation(
        isValid: false,
        errors: ['Для подготовленного архива отсутствует манифест ГАР.'],
      );
    }
    if (!manifest.isValid) {
      return ImportValidation(
        isValid: false,
        errors: manifest.errors,
        warnings: manifest.warnings,
      );
    }

    return ImportValidation(
      isValid: true,
      errors: const [],
      warnings: [
        if (prepared.archiveVersion == null) 'В корне архива отсутствует version.txt; версия пакета не подтверждена.',
        if (prepared.archiveVersion != null &&
            !prepared.archiveVersion!.hasSameDateAs(
              prepared.release.publishedAt,
            ))
          'Дата version.txt (${prepared.archiveVersion!.asOfDate.toIso8601String().substring(0, 10)}) '
              'не совпадает с датой каталога ФНС '
              '(${prepared.release.publishedAt.toIso8601String().substring(0, 10)}).',
        if (prepared.archiveVersion != null)
          'Версия архива: ${prepared.archiveVersion!.label}, дата данных: '
              '${prepared.archiveVersion!.asOfDate.toIso8601String().substring(0, 10)}.',
        'XML извлекаются по одному; после разбора временный XML удаляется. '
            'Атрибуты записей сохраняются в JSONL staging.',
        ...manifest.warnings,
      ],
    );
  }

  static String _validateEntryPath(String rawPath) {
    if (rawPath.isEmpty ||
        rawPath.contains('\u0000') ||
        rawPath.startsWith('/') ||
        rawPath.startsWith(r'\\') ||
        RegExp(r'^[A-Za-z]:').hasMatch(rawPath)) {
      throw FiasPackageProcessingException(
        'Недопустимый путь элемента ZIP: $rawPath',
      );
    }

    final normalizedSeparators = rawPath.replaceAll('\\', '/');
    final segments = normalizedSeparators.split('/');
    final hasWindowsUnsafeSegment = segments.any((segment) {
      final trimmedName = segment.toUpperCase().replaceFirst(
        RegExp(r'[. ]+$'),
        '',
      );
      final deviceName = trimmedName.split('.').first;

      return segment.contains(':') ||
          segment.endsWith('.') ||
          segment.endsWith(' ') ||
          RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$').hasMatch(deviceName);
    });

    if (hasWindowsUnsafeSegment ||
        segments.any((segment) => segment == '..' || segment == '.')) {
      throw FiasPackageProcessingException(
        'Путь элемента ZIP содержит запрещённый сегмент: $rawPath',
      );
    }

    final normalized = p.normalize(normalizedSeparators);
    if (normalized == '.' || p.isAbsolute(normalized)) {
      throw FiasPackageProcessingException(
        'Недопустимый путь элемента ZIP: $rawPath',
      );
    }
    return normalized;
  }
}

class _SingleXmlInspection {
  const _SingleXmlInspection({
    required this.rowCount,
    required this.recordRelativePath,
    required this.recordSha256,
    required this.rootName,
    required this.recordName,
  });
  final int rowCount;
  final String recordRelativePath;
  final String recordSha256;
  final String rootName;
  final String recordName;
}

void _rewriteZipWithoutEntriesSync(String archivePath, List<String> names) {
  final archiveFile = File(archivePath);
  final temporaryFile = File('$archivePath.rewrite.tmp');
  final backupFile = File('$archivePath.rewrite.bak');
  if (!archiveFile.existsSync() && backupFile.existsSync()) {
    backupFile.renameSync(archivePath);
  } else if (archiveFile.existsSync() && backupFile.existsSync()) {
    backupFile.deleteSync();
  }
  if (temporaryFile.existsSync()) temporaryFile.deleteSync();

  final input = InputFileStream(archivePath);
  OutputFileStream? output;
  var inputClosed = false;
  try {
    final archive = ZipDecoder().decodeStream(input, verify: true);
    final namesToRemove = names.toSet();
    for (final entry in archive.toList(growable: false)) {
      if (namesToRemove.contains(entry.name)) {
        archive.removeFile(entry);
      }
    }

    output = OutputFileStream(temporaryFile.path);
    ZipEncoder(streamed: true).encodeStream(archive, output);
    output.closeSync();
    output = null;
    input.closeSync();
    inputClosed = true;

    archiveFile.renameSync(backupFile.path);
    try {
      temporaryFile.renameSync(archivePath);
    } catch (_) {
      if (!archiveFile.existsSync() && backupFile.existsSync()) {
        backupFile.renameSync(archivePath);
      }
      rethrow;
    }
    backupFile.deleteSync();
  } catch (_) {
    output?.closeSync();
    if (!inputClosed) input.closeSync();
    if (temporaryFile.existsSync()) temporaryFile.deleteSync();
    rethrow;
  }
}
