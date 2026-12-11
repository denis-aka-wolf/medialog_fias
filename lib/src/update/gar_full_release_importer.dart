// ignore_for_file: prefer_interpolation_to_compose_strings

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../database/gar_classifier_repository.dart';
import '../database/gar_database.dart';
import '../domain/fias_release.dart';
import 'gar_address_object_record.dart';
import 'gar_administrative_hierarchy_record.dart';
import 'gar_municipal_hierarchy_record.dart';
import 'gar_package_manifest.dart';
import 'gar_package_validator.dart';
import 'gar_staging_reader.dart';
import 'update_contracts.dart';

/// Builds a separate SQLite candidate from a validated full GAR release.
/// Delta packages are rejected until operation semantics are implemented.
class GarFullReleaseImporter {
  GarFullReleaseImporter({this.batchSize = 2000, GarStagingReader? reader})
    : _reader = reader ?? const GarStagingReader() {
    if (batchSize <= 0) throw ArgumentError.value(batchSize, 'batchSize');
  }

  final int batchSize;
  final GarStagingReader _reader;

  Future<GarFullReleaseImportSession> beginStreaming({
    required FiasRelease release,
    required String? archiveSha256,
    required Directory dataDirectory,
    FiasCancellationCheck? isCancelled,
  }) async {
    throwIfFiasOperationCancelled(isCancelled);
    if (release.isDelta) {
      throw StateError(
        'Для дельта-выпуска нужен отдельный обработчик операций.',
      );
    }

    final classifier = Directory(p.join(dataDirectory.path, 'classifier'));
    final staging = Directory(p.join(classifier.path, 'staging'));
    final backups = Directory(p.join(classifier.path, 'backups'));
    await staging.create(recursive: true);
    await backups.create(recursive: true);

    final runId = DateTime.now().toUtc().microsecondsSinceEpoch.toString();
    final safeId = release.id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final candidate = File(
      p.join(staging.path, 'gar_' + safeId + '_' + runId + '.sqlite'),
    );
    final validationSession = await GarPackageValidator(
      isCancelled: isCancelled,
    ).startStreamingValidation(release: release);
    GarDatabase? opened;
    try {
      final db = GarDatabase.open(candidate.path);
      opened = db;
      final startedAt = DateTime.now().toUtc().toIso8601String();
      db.transaction(() {
        db.database.execute(
          '''
          INSERT INTO gar_releases (
            release_id, version, published_at, is_delta, status,
            base_release_id, previous_release_id, archive_sha256, created_at
          ) VALUES (?, ?, ?, 0, 'staged', ?, NULL, ?, ?)
          ''',
          [
            release.id,
            release.version,
            release.publishedAt.toUtc().toIso8601String(),
            release.id,
            archiveSha256,
            startedAt,
          ],
        );
        db.database.execute(
          '''
          INSERT INTO gar_import_runs (
            run_id, release_id, status, started_at, counters_json
          ) VALUES (?, ?, 'reading', ?, '{}')
          ''',
          [runId, release.id, startedAt],
        );
      });
      opened = null;
      return GarFullReleaseImportSession._(
        owner: this,
        release: release,
        archiveSha256: archiveSha256,
        candidate: candidate,
        classifier: classifier,
        backups: backups,
        runId: runId,
        database: db,
        isCancelled: isCancelled,
        validationSession: validationSession,
      );
    } catch (_) {
      await validationSession.close();
      if (opened != null) {
        try {
          opened.checkpointAndClose();
        } catch (_) {
          opened.close();
        }
      }
      if (await candidate.exists()) await candidate.delete();
      await _deleteSidecars(candidate.path);
      rethrow;
    }
  }

  Future<GarFullReleaseImportResult> import({
    required PreparedImport prepared,
    required ImportValidation structuralValidation,
    required GarPackageValidationReport validation,
    required Directory dataDirectory,
    FiasCancellationCheck? isCancelled,
  }) async {
    throwIfFiasOperationCancelled(isCancelled);
    if (prepared.release.isDelta) {
      throw StateError(
        'Для дельта-выпуска нужен отдельный обработчик операций.',
      );
    }
    if (!structuralValidation.isValid) {
      throw StateError(
        'Структурная проверка staging не пройдена: ' +
            structuralValidation.errors.join('; '),
      );
    }
    if (!validation.isValid) {
      throw StateError(
        'Логическая проверка ГАР не пройдена: ' + validation.errors.join('; '),
      );
    }
    final manifest = prepared.manifest;
    if (manifest == null || !manifest.isValid) {
      throw StateError('Полный выпуск не имеет корректного манифеста.');
    }

    final classifier = Directory(p.join(dataDirectory.path, 'classifier'));
    final staging = Directory(p.join(classifier.path, 'staging'));
    final backups = Directory(p.join(classifier.path, 'backups'));
    await staging.create(recursive: true);
    await backups.create(recursive: true);

    final runId = DateTime.now().toUtc().microsecondsSinceEpoch.toString();
    final safeId = prepared.release.id.replaceAll(
      RegExp(r'[^A-Za-z0-9._-]'),
      '_',
    );
    final candidate = File(
      p.join(staging.path, 'gar_' + safeId + '_' + runId + '.sqlite'),
    );
    GarDatabase? opened;

    try {
      final db = GarDatabase.open(candidate.path);
      opened = db;
      final repository = GarClassifierRepository(db);
      final startedAt = DateTime.now().toUtc().toIso8601String();
      db.transaction(() {
        db.database.execute(
          '''
          INSERT INTO gar_releases (
            release_id, version, published_at, is_delta, status,
            base_release_id, previous_release_id, archive_sha256, created_at
          ) VALUES (?, ?, ?, 0, 'staged', ?, NULL, ?, ?)
          ''',
          [
            prepared.release.id,
            prepared.release.version,
            prepared.release.publishedAt.toUtc().toIso8601String(),
            prepared.release.id,
            prepared.archiveSha256,
            startedAt,
          ],
        );
        db.database.execute(
          '''
          INSERT INTO gar_import_runs (
            run_id, release_id, status, started_at, counters_json
          ) VALUES (?, ?, 'reading', ?, '{}')
          ''',
          [runId, prepared.release.id, startedAt],
        );
      });

      throwIfFiasOperationCancelled(isCancelled);
      final addressCount = await _importTyped<GarAddressObjectRecord>(
        db,
        _reader.readAddressObjects(prepared),
        repository.upsertAddressObject,
        isCancelled: isCancelled,
      );
      final administrativeCount =
          await _importTyped<GarAdministrativeHierarchyRecord>(
            db,
            _reader.readAdministrativeHierarchy(prepared),
            repository.upsertAdministrativeHierarchy,
            isCancelled: isCancelled,
          );
      final municipalCount = await _importTyped<GarMunicipalHierarchyRecord>(
        db,
        _reader.readMunicipalHierarchy(prepared),
        repository.upsertMunicipalHierarchy,
        isCancelled: isCancelled,
      );

      final expectedAddress = _countFamily(
        prepared,
        GarXmlFamily.addressObjects,
      );
      final expectedAdministrative = _countFamily(
        prepared,
        GarXmlFamily.administrativeHierarchy,
      );
      final expectedMunicipal = _countFamily(
        prepared,
        GarXmlFamily.municipalHierarchy,
      );
      if (validation.addressObjectCount != expectedAddress ||
          validation.administrativeHierarchyCount != expectedAdministrative ||
          validation.municipalHierarchyCount != expectedMunicipal) {
        throw StateError(
          'Отчёт логической проверки относится к другому составу данных.',
        );
      }
      if (addressCount != expectedAddress ||
          administrativeCount != expectedAdministrative ||
          municipalCount != expectedMunicipal) {
        throw StateError(
          'Количество импортированных записей не совпало с манифестом: '
                  'AS_ADDR_OBJ ' +
              addressCount.toString() +
              '/' +
              expectedAddress.toString() +
              '; AS_ADM.HIERARCHY ' +
              administrativeCount.toString() +
              '/' +
              expectedAdministrative.toString() +
              '; AS_MUN.HIERARCHY ' +
              municipalCount.toString() +
              '/' +
              expectedMunicipal.toString(),
        );
      }

      var otherFamilyCount = 0;
      for (final xmlPath in prepared.recordFiles.keys.toList()..sort()) {
        throwIfFiasOperationCancelled(isCancelled);
        final family = GarPackageManifest.classifyFileName(p.basename(xmlPath));
        if (_isCore(family)) continue;
        otherFamilyCount += await _importRawFile(
          db: db,
          prepared: prepared,
          xmlPath: xmlPath,
          family: family.name,
          isCancelled: isCancelled,
        );
      }
      throwIfFiasOperationCancelled(isCancelled);
      await _recordSourceFiles(db, prepared, runId, isCancelled: isCancelled);
      _recordWarnings(db, prepared, structuralValidation, validation, runId);

      throwIfFiasOperationCancelled(isCancelled);
      final integrity = db.verifyIntegrity();
      if (!integrity.isValid) {
        throw StateError(
          'SQLite-кандидат не прошёл проверку целостности: ' +
              integrity.integrityMessages.join('; ') +
              '; FK violations=' +
              integrity.foreignKeyViolations.length.toString(),
        );
      }

      final counters = <String, Object?>{
        'addressObjects': addressCount,
        'administrativeHierarchy': administrativeCount,
        'municipalHierarchy': municipalCount,
        'otherFamilyRecords': otherFamilyCount,
      };
      db.transaction(() {
        db.database.execute(
          '''
          UPDATE gar_import_runs
          SET status = 'committed', finished_at = ?, counters_json = ?
          WHERE run_id = ?
          ''',
          [
            DateTime.now().toUtc().toIso8601String(),
            jsonEncode(counters),
            runId,
          ],
        );
        db.database.execute(
          "UPDATE gar_releases SET status = 'applied', applied_at = ? WHERE release_id = ?",
          [DateTime.now().toUtc().toIso8601String(), prepared.release.id],
        );
        db.setMetadata('current_release_id', prepared.release.id);
        db.setMetadata('current_release_version', prepared.release.version);
        db.setMetadata(
          'current_release_published_at',
          prepared.release.publishedAt.toUtc().toIso8601String(),
        );
        final archiveVersion = prepared.archiveVersion;
        if (archiveVersion != null) {
          db.setMetadata('archive_version_label', archiveVersion.label);
          db.setMetadata(
            'archive_version_as_of_date',
            archiveVersion.asOfDate.toUtc().toIso8601String(),
          );
        }
      });

      throwIfFiasOperationCancelled(isCancelled);
      db.checkpointAndClose();
      opened = null;
      throwIfFiasOperationCancelled(isCancelled);
      final backupPath = await _publish(candidate, classifier, backups, runId);

      return GarFullReleaseImportResult(
        releaseId: prepared.release.id,
        releaseVersion: prepared.release.version,
        runId: runId,
        addressObjectCount: addressCount,
        administrativeHierarchyCount: administrativeCount,
        municipalHierarchyCount: municipalCount,
        otherFamilyRecordCount: otherFamilyCount,
        backupPath: backupPath,
        warnings: [
          ...manifest.warnings,
          ...structuralValidation.warnings,
          ...validation.warnings,
          'Дополнительные семейства сохранены без семантической обработки.',
        ],
      );
    } catch (_) {
      if (opened != null) {
        try {
          opened.checkpointAndClose();
        } catch (_) {
          opened.close();
        }
      }
      if (await candidate.exists()) await candidate.delete();
      await _deleteSidecars(candidate.path);
      rethrow;
    }
  }

  Future<int> _importTyped<T>(
    GarDatabase db,
    Stream<T> records,
    void Function(T) write, {
    Future<void> Function(T record)? validateRecord,
    FiasCancellationCheck? isCancelled,
  }) async {
    final batch = <T>[];
    var count = 0;
    await for (final record in records) {
      throwIfFiasOperationCancelled(isCancelled);
      await validateRecord?.call(record);
      batch.add(record);
      if (batch.length >= batchSize) {
        db.transaction(() {
          for (final item in batch) {
            write(item);
          }
        });
        count += batch.length;
        batch.clear();
      }
    }
    throwIfFiasOperationCancelled(isCancelled);
    if (batch.isNotEmpty) {
      db.transaction(() {
        for (final item in batch) {
          write(item);
        }
      });
      count += batch.length;
    }
    return count;
  }

  Future<int> _importRawFile({
    required GarDatabase db,
    required PreparedImport prepared,
    required String xmlPath,
    required String family,
    FiasCancellationCheck? isCancelled,
  }) async {
    final root = p.normalize(p.absolute(prepared.directoryPath));
    final relative = prepared.recordFiles[xmlPath];
    if (relative == null || relative.isEmpty) {
      throw FormatException('Для ' + xmlPath + ' отсутствует JSONL.');
    }
    final recordPath = p.normalize(p.absolute(p.join(root, relative)));
    if (!p.isWithin(root, recordPath) ||
        await FileSystemEntity.type(recordPath, followLinks: false) !=
            FileSystemEntityType.file) {
      throw FormatException(
        'JSONL отсутствует или выходит за staging: ' + xmlPath,
      );
    }

    final recordFile = File(recordPath);
    final expectedHash = prepared.recordFileSha256[xmlPath];
    if (expectedHash == null || expectedHash.isEmpty) {
      throw FormatException('Для ' + xmlPath + ' отсутствует SHA-256.');
    }
    final actualHash =
        (await sha256
                .bind(
                  recordFile.openRead().map((chunk) {
                    throwIfFiasOperationCancelled(isCancelled);
                    return chunk;
                  }),
                )
                .first)
            .toString();
    if (actualHash != expectedHash) {
      throw FormatException('SHA-256 JSONL не совпадает: ' + xmlPath);
    }
    final expectedRows = prepared.rowCounts[xmlPath];
    if (expectedRows == null) {
      throw FormatException(
        'Для ' + xmlPath + ' не задано количество записей.',
      );
    }

    final batch = <_RawRecord>[];
    var rowNumber = 0;
    Future<void> flush() async {
      if (batch.isEmpty) return;
      throwIfFiasOperationCancelled(isCancelled);
      db.transaction(() {
        for (final row in batch) {
          db.database.execute(
            '''
            INSERT INTO gar_family_records (
              release_id, family, source_path, row_number,
              record_id, object_id, parent_object_id, attributes_json
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ''',
            [
              prepared.release.id,
              family,
              xmlPath,
              row.rowNumber,
              row.attributes['ID'],
              row.attributes['OBJECTID'],
              row.attributes['PARENTOBJID'],
              jsonEncode(row.attributes),
            ],
          );
        }
      });
      batch.clear();
    }

    await for (final line
        in recordFile
            .openRead()
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      throwIfFiasOperationCancelled(isCancelled);
      rowNumber++;
      if (line.trim().isEmpty) {
        throw FormatException(
          'Пустая строка JSONL: ' + xmlPath + ':' + rowNumber.toString(),
        );
      }
      final decoded = jsonDecode(line);
      if (decoded is! Map<String, dynamic>) {
        throw FormatException(
          'Ожидался JSON-объект: ' + xmlPath + ':' + rowNumber.toString(),
        );
      }
      final attributes = <String, String>{};
      for (final entry in decoded.entries) {
        if (entry.value is! String) {
          throw FormatException(
            'Атрибут ' + entry.key + ' должен быть строкой.',
          );
        }
        attributes[entry.key.toUpperCase()] = entry.value as String;
      }
      batch.add(_RawRecord(rowNumber, attributes));
      if (batch.length >= batchSize) await flush();
    }
    await flush();
    if (rowNumber != expectedRows) {
      throw FormatException(
        'Количество записей ' +
            xmlPath +
            ' изменилось: ожидалось ' +
            expectedRows.toString() +
            ', прочитано ' +
            rowNumber.toString(),
      );
    }

    return rowNumber;
  }

  Future<void> _recordSourceFiles(
    GarDatabase db,
    PreparedImport prepared,
    String runId, {
    FiasCancellationCheck? isCancelled,
  }) async {
    for (final xmlPath in prepared.recordFiles.keys.toList()..sort()) {
      throwIfFiasOperationCancelled(isCancelled);
      // The ZIP processor records source metadata while the one XML member is
      // extracted. The temporary XML is then deleted immediately.
      var byteSize = prepared.sourceFileByteSizes[xmlPath];
      var digest = prepared.sourceFileSha256[xmlPath];

      // Compatibility for hand-built PreparedImport fixtures and older callers.
      if (byteSize == null || digest == null) {
        final root = p.normalize(p.absolute(prepared.directoryPath));
        final absolute = p.normalize(p.absolute(p.join(root, xmlPath)));
        if (!p.isWithin(root, absolute)) {
          throw FormatException('Путь XML выходит за staging: ' + xmlPath);
        }
        final file = File(absolute);
        if (await FileSystemEntity.type(absolute, followLinks: false) !=
            FileSystemEntityType.file) {
          throw FormatException(
            'Нет метаданных исходного XML и сам файл отсутствует: ' + xmlPath,
          );
        }
        byteSize = await file.length();
        digest = (await sha256.bind(file.openRead()).first).toString();
      }

      final family = GarPackageManifest.classifyFileName(p.basename(xmlPath));
      db.transaction(() {
        db.database.execute(
          '''
          INSERT INTO gar_source_files (
            run_id, relative_path, family, byte_size, sha256,
            record_count, validation_status
          ) VALUES (?, ?, ?, ?, ?, ?, 'valid')
          ''',
          [
            runId,
            xmlPath,
            family.name,
            byteSize,
            digest,
            prepared.rowCounts[xmlPath] ?? 0,
          ],
        );
      });
    }
  }

  void _recordWarnings(
    GarDatabase db,
    PreparedImport prepared,
    ImportValidation structuralValidation,
    GarPackageValidationReport validation,
    String runId,
  ) {
    final warnings = [
      ...prepared.manifest!.warnings,
      ...structuralValidation.warnings,
      ...validation.warnings,
    ];
    if (warnings.isEmpty) return;
    db.transaction(() {
      for (final warning in warnings) {
        db.database.execute(
          '''
          INSERT INTO gar_validation_results (
            run_id, severity, code, message, source_path, row_number, created_at
          ) VALUES (?, 'warning', 'package_warning', ?, NULL, NULL, ?)
          ''',
          [runId, warning, DateTime.now().toUtc().toIso8601String()],
        );
      }
    });
  }

  static int _countFamily(PreparedImport prepared, GarXmlFamily family) {
    var count = 0;
    for (final entry in prepared.rowCounts.entries) {
      if (GarPackageManifest.classifyFileName(p.basename(entry.key)) ==
          family) {
        count += entry.value;
      }
    }
    return count;
  }

  static bool _isCore(GarXmlFamily family) =>
      family == GarXmlFamily.addressObjects ||
      family == GarXmlFamily.administrativeHierarchy ||
      family == GarXmlFamily.municipalHierarchy;

  static Future<String?> _publish(
    File candidate,
    Directory classifier,
    Directory backups,
    String runId,
  ) async {
    final active = File(p.join(classifier.path, 'gar.sqlite'));
    for (final suffix in ['-wal', '-shm']) {
      if (await File(active.path + suffix).exists()) {
        throw StateError(
          'Активная SQLite ещё используется. Закройте приложение, '
          'которое работает с классификатором, и повторите публикацию.',
        );
      }
    }
    String? backupPath;
    if (await active.exists()) {
      final backup = File(p.join(backups.path, 'gar_' + runId + '.sqlite'));
      await active.rename(backup.path);
      backupPath = backup.path;
      try {
        await candidate.rename(active.path);
      } catch (_) {
        if (!await active.exists() && await backup.exists()) {
          await backup.rename(active.path);
        }
        rethrow;
      }
    } else {
      await candidate.rename(active.path);
    }
    return backupPath;
  }

  static Future<void> _deleteSidecars(String path) async {
    for (final suffix in ['-wal', '-shm']) {
      final file = File(path + suffix);
      if (await file.exists()) await file.delete();
    }
  }
}

class _RawRecord {
  const _RawRecord(this.rowNumber, this.attributes);
  final int rowNumber;
  final Map<String, String> attributes;
}

class GarFullReleaseImportResult {
  const GarFullReleaseImportResult({
    required this.releaseId,
    required this.releaseVersion,
    required this.runId,
    required this.addressObjectCount,
    required this.administrativeHierarchyCount,
    required this.municipalHierarchyCount,
    required this.otherFamilyRecordCount,
    required this.backupPath,
    required this.warnings,
  });

  final String releaseId;
  final String releaseVersion;
  final String runId;
  final int addressObjectCount;
  final int administrativeHierarchyCount;
  final int municipalHierarchyCount;
  final int otherFamilyRecordCount;
  final String? backupPath;
  final List<String> warnings;
}

class GarFullReleaseImportSession {
  GarFullReleaseImportSession._({
    required this._owner,
    required this.release,
    required this.archiveSha256,
    required this.candidate,
    required this.classifier,
    required this.backups,
    required this.runId,
    required this.database,
    required this.isCancelled,
    required this.validationSession,
  }) : _repository = GarClassifierRepository(database);

  final GarFullReleaseImporter _owner;
  final FiasRelease release;
  final String? archiveSha256;
  final File candidate;
  final Directory classifier;
  final Directory backups;
  final String runId;
  final GarDatabase database;
  final FiasCancellationCheck? isCancelled;
  final GarPackageValidationSession validationSession;
  final GarClassifierRepository _repository;
  final Set<String> _importedPaths = {};
  final List<Object> _currentBatch = [];
  String? _currentXmlPath;
  GarXmlFamily? _currentXmlFamily;
  var _currentXmlRowCount = 0;
  var _currentAddressCount = 0;
  var _currentAdministrativeCount = 0;
  var _currentMunicipalCount = 0;
  var _currentOtherCount = 0;
  var addressObjectCount = 0;
  var administrativeHierarchyCount = 0;
  var municipalHierarchyCount = 0;
  var otherFamilyRecordCount = 0;
  var _closed = false;
  var _published = false;
  GarPackageValidationReport? _validationReport;

  Future<void> startXml(String relativePath) async {
    _ensureOpen();
    throwIfFiasOperationCancelled(isCancelled);
    if (_currentXmlPath != null) {
      throw StateError('Предыдущий XML ещё не завершён: $_currentXmlPath');
    }
    if (_importedPaths.contains(relativePath)) {
      throw StateError('XML уже загружен в кандидатную базу: $relativePath');
    }
    _currentXmlPath = relativePath;
    _currentXmlFamily = GarPackageManifest.classifyFileName(
      p.basename(relativePath),
    );
    _currentXmlRowCount = 0;
    _currentAddressCount = 0;
    _currentAdministrativeCount = 0;
    _currentMunicipalCount = 0;
    _currentOtherCount = 0;
  }

  Future<void> importXmlRecord(
    String relativePath,
    int rowNumber,
    Map<String, String> attributes,
  ) async {
    _ensureOpen();
    throwIfFiasOperationCancelled(isCancelled);
    if (_currentXmlPath != relativePath ||
        rowNumber != _currentXmlRowCount + 1) {
      throw StateError(
        'Нарушена последовательность записей XML: $relativePath',
      );
    }
    _currentXmlRowCount = rowNumber;
    final family = _currentXmlFamily!;
    switch (family) {
      case GarXmlFamily.addressObjects:
        final record = GarAddressObjectRecord.parse(attributes);
        await validationSession.addAddressObject(record);
        _currentBatch.add(record);
        _currentAddressCount++;
      case GarXmlFamily.administrativeHierarchy:
        final record = GarAdministrativeHierarchyRecord.parse(attributes);
        await validationSession.addAdministrativeHierarchy(record);
        _currentBatch.add(record);
        _currentAdministrativeCount++;
      case GarXmlFamily.municipalHierarchy:
        final record = GarMunicipalHierarchyRecord.parse(attributes);
        await validationSession.addMunicipalHierarchy(record);
        _currentBatch.add(record);
        _currentMunicipalCount++;
      case GarXmlFamily.unknown:
      case GarXmlFamily.addressObjectParameters:
      case GarXmlFamily.objectLevels:
      case GarXmlFamily.addressObjectTypes:
      case GarXmlFamily.operationTypes:
      case GarXmlFamily.parameterTypes:
      case GarXmlFamily.houseTypes:
      case GarXmlFamily.additionalHouseTypes:
      case GarXmlFamily.houses:
      case GarXmlFamily.houseParameters:
      case GarXmlFamily.steadTypes:
      case GarXmlFamily.steads:
      case GarXmlFamily.steadParameters:
      case GarXmlFamily.apartmentTypes:
      case GarXmlFamily.apartments:
      case GarXmlFamily.apartmentParameters:
      case GarXmlFamily.roomTypes:
      case GarXmlFamily.rooms:
      case GarXmlFamily.roomParameters:
      case GarXmlFamily.carPlaces:
      case GarXmlFamily.estateTypes:
      case GarXmlFamily.addressObjectDivisions:
      case GarXmlFamily.changeHistory:
      case GarXmlFamily.normativeDocuments:
      case GarXmlFamily.normativeDocumentTypes:
      case GarXmlFamily.normativeDocumentKinds:
      case GarXmlFamily.reestrObjects:
      case GarXmlFamily.carPlaceParameters:
      case GarXmlFamily.deletedRecords:
    }
    if (family != GarXmlFamily.addressObjects &&
        family != GarXmlFamily.administrativeHierarchy &&
        family != GarXmlFamily.municipalHierarchy) {
      _currentBatch.add(
        _RawRecord(rowNumber, {
          for (final entry in attributes.entries)
            entry.key.toUpperCase(): entry.value,
        }),
      );
      _currentOtherCount++;
    }
    if (_currentBatch.length >= _owner.batchSize) {
      await _flushCurrentXml();
    }
  }

  Future<void> completeXml(PreparedImport preparedXml) async {
    _ensureOpen();
    final xmlPath = _currentXmlPath;
    if (xmlPath == null ||
        preparedXml.release.id != release.id ||
        preparedXml.rowCounts.length != 1 ||
        preparedXml.rowCounts[xmlPath] != _currentXmlRowCount ||
        !preparedXml.sourceFileByteSizes.containsKey(xmlPath) ||
        !preparedXml.sourceFileSha256.containsKey(xmlPath)) {
      throw StateError('Метаданные завершённого XML не совпали с импортом.');
    }
    await _flushCurrentXml();
    await _owner._recordSourceFiles(
      database,
      preparedXml,
      runId,
      isCancelled: isCancelled,
    );
    addressObjectCount += _currentAddressCount;
    administrativeHierarchyCount += _currentAdministrativeCount;
    municipalHierarchyCount += _currentMunicipalCount;
    otherFamilyRecordCount += _currentOtherCount;
    _importedPaths.add(xmlPath);
    _currentXmlPath = null;
    _currentXmlFamily = null;
  }

  Future<void> _flushCurrentXml() async {
    if (_currentBatch.isEmpty) return;
    throwIfFiasOperationCancelled(isCancelled);
    final xmlPath = _currentXmlPath!;
    database.transaction(() {
      for (final item in _currentBatch) {
        switch (item) {
          case GarAddressObjectRecord():
            _repository.upsertAddressObject(item);
          case GarAdministrativeHierarchyRecord():
            _repository.upsertAdministrativeHierarchy(item);
          case GarMunicipalHierarchyRecord():
            _repository.upsertMunicipalHierarchy(item);
          case _RawRecord():
            database.database.execute(
              '''
              INSERT INTO gar_family_records (
                release_id, family, source_path, row_number,
                record_id, object_id, parent_object_id, attributes_json
              ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
              ''',
              [
                release.id,
                _currentXmlFamily!.name,
                xmlPath,
                item.rowNumber,
                item.attributes['ID'],
                item.attributes['OBJECTID'],
                item.attributes['PARENTOBJID'],
                jsonEncode(item.attributes),
              ],
            );
        }
      }
    });
    _currentBatch.clear();
  }

  Future<GarPackageValidationReport> validatePackage(
    PreparedImport prepared,
  ) async {
    _ensureOpen();
    if (!prepared.recordsImportedIncrementally) {
      throw StateError(
        'Подготовленный выпуск не использовал потоковую загрузку XML.',
      );
    }
    if (_importedPaths.length != prepared.recordFiles.length ||
        !_importedPaths.containsAll(prepared.recordFiles.keys)) {
      throw StateError(
        'Нельзя проверить пакет до загрузки всех XML в кандидатную базу.',
      );
    }
    return _validationReport ??= await validationSession.finish();
  }

  Future<GarFullReleaseImportResult> finish({
    required PreparedImport prepared,
    required ImportValidation structuralValidation,
    required GarPackageValidationReport validation,
  }) async {
    _ensureOpen();
    try {
      throwIfFiasOperationCancelled(isCancelled);
      if (prepared.release.id != release.id) {
        throw StateError(
          'Подготовленный выпуск не совпадает с сессией импорта.',
        );
      }
      if (prepared.archiveSha256 != archiveSha256) {
        throw StateError('Контрольная сумма архива не совпадает с сессией.');
      }
      if (!prepared.recordsImportedIncrementally) {
        throw StateError('Выпуск не был загружен потоково.');
      }
      if (!structuralValidation.isValid || !validation.isValid) {
        throw StateError('Нельзя завершить импорт с ошибками проверки.');
      }
      if (!identical(_validationReport, validation)) {
        throw StateError(
          'Для завершения требуется отчёт проверки этой потоковой сессии.',
        );
      }
      final manifest = prepared.manifest;
      if (manifest == null || !manifest.isValid) {
        throw StateError('Полный выпуск не имеет корректного манифеста.');
      }
      if (_importedPaths.length != prepared.recordFiles.length ||
          !_importedPaths.containsAll(prepared.recordFiles.keys)) {
        throw StateError(
          'Не все XML-файлы из ZIP загружены в кандидатную базу.',
        );
      }

      final expectedAddress = GarFullReleaseImporter._countFamily(
        prepared,
        GarXmlFamily.addressObjects,
      );
      final expectedAdministrative = GarFullReleaseImporter._countFamily(
        prepared,
        GarXmlFamily.administrativeHierarchy,
      );
      final expectedMunicipal = GarFullReleaseImporter._countFamily(
        prepared,
        GarXmlFamily.municipalHierarchy,
      );
      var expectedOther = 0;
      for (final entry in prepared.rowCounts.entries) {
        final family = GarPackageManifest.classifyFileName(
          p.basename(entry.key),
        );
        if (!GarFullReleaseImporter._isCore(family)) {
          expectedOther += entry.value;
        }
      }
      if (validation.addressObjectCount != expectedAddress ||
          validation.administrativeHierarchyCount != expectedAdministrative ||
          validation.municipalHierarchyCount != expectedMunicipal ||
          addressObjectCount != expectedAddress ||
          administrativeHierarchyCount != expectedAdministrative ||
          municipalHierarchyCount != expectedMunicipal ||
          otherFamilyRecordCount != expectedOther) {
        throw StateError(
          'Импортированные записи не совпали с манифестом и отчётом проверки.',
        );
      }

      throwIfFiasOperationCancelled(isCancelled);
      _owner._recordWarnings(
        database,
        prepared,
        structuralValidation,
        validation,
        runId,
      );
      final integrity = database.verifyIntegrity();
      if (!integrity.isValid) {
        throw StateError(
          'SQLite-кандидат не прошёл проверку целостности: '
          '${integrity.integrityMessages.join('; ')}; '
          'FK violations=${integrity.foreignKeyViolations.length}',
        );
      }

      final counters = <String, Object?>{
        'addressObjects': addressObjectCount,
        'administrativeHierarchy': administrativeHierarchyCount,
        'municipalHierarchy': municipalHierarchyCount,
        'otherFamilyRecords': otherFamilyRecordCount,
      };
      database.transaction(() {
        database.database.execute(
          '''
          UPDATE gar_import_runs
          SET status = 'committed', finished_at = ?, counters_json = ?
          WHERE run_id = ?
          ''',
          [
            DateTime.now().toUtc().toIso8601String(),
            jsonEncode(counters),
            runId,
          ],
        );
        database.database.execute(
          "UPDATE gar_releases SET status = 'applied', applied_at = ? WHERE release_id = ?",
          [DateTime.now().toUtc().toIso8601String(), release.id],
        );
        database.setMetadata('current_release_id', release.id);
        database.setMetadata('current_release_version', release.version);
        database.setMetadata(
          'current_release_published_at',
          release.publishedAt.toUtc().toIso8601String(),
        );
        final archiveVersion = prepared.archiveVersion;
        if (archiveVersion != null) {
          database.setMetadata('archive_version_label', archiveVersion.label);
          database.setMetadata(
            'archive_version_as_of_date',
            archiveVersion.asOfDate.toUtc().toIso8601String(),
          );
        }
      });

      throwIfFiasOperationCancelled(isCancelled);
      database.checkpointAndClose();
      _closed = true;
      throwIfFiasOperationCancelled(isCancelled);
      final backupPath = await GarFullReleaseImporter._publish(
        candidate,
        classifier,
        backups,
        runId,
      );
      _published = true;
      return GarFullReleaseImportResult(
        releaseId: release.id,
        releaseVersion: release.version,
        runId: runId,
        addressObjectCount: addressObjectCount,
        administrativeHierarchyCount: administrativeHierarchyCount,
        municipalHierarchyCount: municipalHierarchyCount,
        otherFamilyRecordCount: otherFamilyRecordCount,
        backupPath: backupPath,
        warnings: [
          ...manifest.warnings,
          ...structuralValidation.warnings,
          ...validation.warnings,
          'Дополнительные семейства сохранены без семантической обработки.',
        ],
      );
    } catch (_) {
      await abort();
      rethrow;
    }
  }

  Future<void> abort() async {
    if (_published) return;
    await validationSession.close();
    if (!_closed) {
      try {
        database.checkpointAndClose();
      } catch (_) {
        database.close();
      }
      _closed = true;
    }
    if (await candidate.exists()) await candidate.delete();
    await GarFullReleaseImporter._deleteSidecars(candidate.path);
  }

  void _ensureOpen() {
    if (_closed || _published) {
      throw StateError('Потоковая сессия импорта уже закрыта.');
    }
  }
}
