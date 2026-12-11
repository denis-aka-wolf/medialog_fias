import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../domain/fias_release.dart';
import 'gar_address_object_record.dart';
import 'gar_administrative_hierarchy_record.dart';
import 'gar_municipal_hierarchy_record.dart';
import 'gar_staging_reader.dart';
import 'update_contracts.dart';

/// Результат предварительной проверки числовых идентификаторов ГАР.
class GarPackageValidationReport {
  const GarPackageValidationReport({
    required this.isValid,
    required this.addressObjectCount,
    required this.administrativeHierarchyCount,
    required this.errors,
    required this.warnings,
    this.duplicateAddressObjectIds = 0,
    this.duplicateAddressRecordIds = 0,
    this.duplicateHierarchyObjectIds = 0,
    this.duplicateAdministrativeHierarchyRecordIds = 0,
    this.unresolvedParentReferenceCount = 0,
    this.parentReferenceCheckPerformed = false,
    this.municipalHierarchyCount = 0,
    this.duplicateMunicipalHierarchyObjectIds = 0,
    this.duplicateMunicipalHierarchyRecordIds = 0,
    this.unresolvedMunicipalParentReferenceCount = 0,
  });

  final bool isValid;
  final int addressObjectCount;
  final int administrativeHierarchyCount;
  final int municipalHierarchyCount;
  final List<String> errors;
  final List<String> warnings;

  /// Число повторных вхождений OBJECTID в AS_ADDR_OBJ.
  ///
  /// Пока является диагностикой, а не причиной отказа: историческая
  /// семантика повторов должна быть подтверждена на реальных выпусках.
  final int duplicateAddressObjectIds;

  /// Повторные ключи ID записей AS_ADDR_OBJ. Это блокирующая ошибка.
  final int duplicateAddressRecordIds;

  /// Число повторных вхождений OBJECTID в AS_ADM_HIERARCHY.
  ///
  /// Пока является диагностикой, а не причиной отказа.
  final int duplicateHierarchyObjectIds;

  /// Повторные ключи ID записей административной иерархии.
  final int duplicateAdministrativeHierarchyRecordIds;

  /// Число ссылок PARENTOBJID, для которых не найден OBJECTID.
  /// Проверяется только для полных выпусков; для дельт результат не вычисляется.
  final int unresolvedParentReferenceCount;

  /// Отличает нулевое число ошибок от пропущенной проверки (например, для дельты).
  final bool parentReferenceCheckPerformed;

  /// Повторные OBJECTID в AS_MUN_HIERARCHY.
  final int duplicateMunicipalHierarchyObjectIds;

  /// Повторные ключи ID записей муниципальной иерархии.
  final int duplicateMunicipalHierarchyRecordIds;

  /// Ссылки PARENTOBJID муниципальной иерархии без адресного OBJECTID.
  final int unresolvedMunicipalParentReferenceCount;
}

/// Проверяет диапазон SQL Server int, уникальность ID и диагностирует повторы OBJECTID.
///
/// Проверка потоковая. Для поиска повторов используется внешняя сортировка:
/// в оперативной памяти находится только ограниченный блок идентификаторов,
/// а промежуточные отсортированные серии записываются во временный каталог.
/// Полный набор ГАР не загружается в память.
class GarPackageValidator {
  const GarPackageValidator({
    this.maximumErrorSamples = 20,
    this.duplicateSortChunkSize = 100000,
    this.isCancelled,
  }) : assert(maximumErrorSamples > 0),
       assert(duplicateSortChunkSize > 0);

  static final BigInt _sqlIntMaximum = BigInt.from(2147483647);
  final int maximumErrorSamples;
  final int duplicateSortChunkSize;
  final FiasCancellationCheck? isCancelled;

  Future<GarPackageValidationReport> validate(PreparedImport prepared) async {
    throwIfFiasOperationCancelled(isCancelled);
    const reader = GarStagingReader();
    final errors = <String>[];
    final warnings = <String>[];
    var addressObjectCount = 0;
    var hierarchyCount = 0;
    var municipalHierarchyCount = 0;
    var outOfRangeCount = 0;
    var duplicateAddressObjectIds = 0;
    var duplicateAddressRecordIds = 0;
    var duplicateHierarchyObjectIds = 0;
    var duplicateAdministrativeHierarchyRecordIds = 0;
    var duplicateMunicipalHierarchyObjectIds = 0;
    var duplicateMunicipalHierarchyRecordIds = 0;
    var unresolvedParentReferenceCount = 0;
    var unresolvedMunicipalParentReferenceCount = 0;

    final analysisDirectory = await Directory.systemTemp.createTemp(
      'gar_package_validation_',
    );
    try {
      final addressSortedFile = File(
        '${analysisDirectory.path}/address_sorted.txt',
      );
      final parentSortedFile = File(
        '${analysisDirectory.path}/parents_sorted.txt',
      );
      final addressAnalyzer = _ExternalDuplicateIdAnalyzer(
        directory: Directory('${analysisDirectory.path}/address'),
        chunkSize: duplicateSortChunkSize,
        isCancelled: isCancelled,
      );
      final addressRecordIdAnalyzer = _ExternalDuplicateIdAnalyzer(
        directory: Directory('${analysisDirectory.path}/address_record_ids'),
        chunkSize: duplicateSortChunkSize,
        isCancelled: isCancelled,
      );
      await for (final record in reader.readAddressObjects(prepared)) {
        throwIfFiasOperationCancelled(isCancelled);
        addressObjectCount++;
        if (!_fitsSqlInt(record.objectId)) {
          outOfRangeCount++;
          if (errors.length < maximumErrorSamples) {
            errors.add(
              'AS_ADDR_OBJ.XML: OBJECTID вне диапазона SQL int '
              'в записи $addressObjectCount: ${record.objectId}.',
            );
          }
        }
        await addressAnalyzer.add(record.objectId);
        await addressRecordIdAnalyzer.add(record.recordId);
      }
      duplicateAddressObjectIds = await addressAnalyzer.finish(
        sortedOutput: addressSortedFile,
      );
      duplicateAddressRecordIds = await addressRecordIdAnalyzer.finish();

      final parentAnalyzer = _ExternalDuplicateIdAnalyzer(
        directory: Directory('${analysisDirectory.path}/parents'),
        chunkSize: duplicateSortChunkSize,
        isCancelled: isCancelled,
      );
      final hierarchyAnalyzer = _ExternalDuplicateIdAnalyzer(
        directory: Directory('${analysisDirectory.path}/hierarchy'),
        chunkSize: duplicateSortChunkSize,
        isCancelled: isCancelled,
      );
      final administrativeRecordIdAnalyzer = _ExternalDuplicateIdAnalyzer(
        directory: Directory(
          '${analysisDirectory.path}/administrative_record_ids',
        ),
        chunkSize: duplicateSortChunkSize,
        isCancelled: isCancelled,
      );
      await for (final record in reader.readAdministrativeHierarchy(prepared)) {
        throwIfFiasOperationCancelled(isCancelled);
        hierarchyCount++;
        if (!_fitsSqlInt(record.objectId)) {
          outOfRangeCount++;
          if (errors.length < maximumErrorSamples) {
            errors.add(
              'AS_ADM_HIERARCHY.XML: OBJECTID вне диапазона SQL int '
              'в записи $hierarchyCount: ${record.objectId}.',
            );
          }
        }
        final parentObjectId = record.parentObjectId;
        if (parentObjectId != null && !_fitsSqlInt(parentObjectId)) {
          outOfRangeCount++;
          if (errors.length < maximumErrorSamples) {
            errors.add(
              'AS_ADM_HIERARCHY.XML: PARENTOBJID вне диапазона SQL int '
              'в записи $hierarchyCount: $parentObjectId.',
            );
          }
        }
        await hierarchyAnalyzer.add(record.objectId);
        await administrativeRecordIdAnalyzer.add(record.id);
        if (!prepared.release.isDelta &&
            parentObjectId != null &&
            BigInt.parse(parentObjectId) != BigInt.zero) {
          await parentAnalyzer.add(parentObjectId);
        }
      }
      duplicateHierarchyObjectIds = await hierarchyAnalyzer.finish();
      duplicateAdministrativeHierarchyRecordIds =
          await administrativeRecordIdAnalyzer.finish();
      if (!prepared.release.isDelta) {
        await parentAnalyzer.finish(sortedOutput: parentSortedFile);
        unresolvedParentReferenceCount = await _countMissingReferences(
          parentSortedFile,
          addressSortedFile,
          isCancelled: isCancelled,
        );
      }

      final municipalParentFile = File(
        '${analysisDirectory.path}/municipal_parents_sorted.txt',
      );
      final municipalParentAnalyzer = _ExternalDuplicateIdAnalyzer(
        directory: Directory('${analysisDirectory.path}/municipal_parents'),
        chunkSize: duplicateSortChunkSize,
        isCancelled: isCancelled,
      );
      final municipalHierarchyAnalyzer = _ExternalDuplicateIdAnalyzer(
        directory: Directory('${analysisDirectory.path}/municipal_hierarchy'),
        chunkSize: duplicateSortChunkSize,
        isCancelled: isCancelled,
      );
      final municipalRecordIdAnalyzer = _ExternalDuplicateIdAnalyzer(
        directory: Directory('${analysisDirectory.path}/municipal_record_ids'),
        chunkSize: duplicateSortChunkSize,
        isCancelled: isCancelled,
      );
      await for (final record in reader.readMunicipalHierarchy(prepared)) {
        throwIfFiasOperationCancelled(isCancelled);
        municipalHierarchyCount++;
        if (!_fitsSqlInt(record.objectId)) {
          outOfRangeCount++;
          if (errors.length < maximumErrorSamples) {
            errors.add(
              'AS_MUN_HIERARCHY.XML: OBJECTID вне диапазона SQL int '
              'в записи $municipalHierarchyCount: ${record.objectId}.',
            );
          }
        }
        final parentObjectId = record.parentObjectId;
        if (parentObjectId != null && !_fitsSqlInt(parentObjectId)) {
          outOfRangeCount++;
          if (errors.length < maximumErrorSamples) {
            errors.add(
              'AS_MUN_HIERARCHY.XML: PARENTOBJID вне диапазона SQL int '
              'в записи $municipalHierarchyCount: $parentObjectId.',
            );
          }
        }
        await municipalHierarchyAnalyzer.add(record.objectId);
        await municipalRecordIdAnalyzer.add(record.id);
        if (!prepared.release.isDelta &&
            parentObjectId != null &&
            BigInt.parse(parentObjectId) != BigInt.zero) {
          await municipalParentAnalyzer.add(parentObjectId);
        }
      }
      duplicateMunicipalHierarchyObjectIds = await municipalHierarchyAnalyzer
          .finish();
      duplicateMunicipalHierarchyRecordIds = await municipalRecordIdAnalyzer
          .finish();
      if (!prepared.release.isDelta && municipalHierarchyCount > 0) {
        await municipalParentAnalyzer.finish(sortedOutput: municipalParentFile);
        unresolvedMunicipalParentReferenceCount = await _countMissingReferences(
          municipalParentFile,
          addressSortedFile,
          isCancelled: isCancelled,
        );
      }
    } finally {
      if (await analysisDirectory.exists()) {
        await analysisDirectory.delete(recursive: true);
      }
    }

    if (outOfRangeCount > errors.length) {
      errors.add(
        'И ещё ${outOfRangeCount - errors.length} идентификаторов '
        'не помещаются в SQL int.',
      );
    }

    if (duplicateAddressRecordIds > 0) {
      errors.add(
        'AS_ADDR_OBJ.XML: обнаружено $duplicateAddressRecordIds повторных '
        'ключей ID. Импорт такого набора запрещён, поскольку ID является '
        'ключом конкретной записи ГАР.',
      );
    }
    if (duplicateAdministrativeHierarchyRecordIds > 0) {
      errors.add(
        'AS_ADM.HIERARCHY: обнаружено '
        '$duplicateAdministrativeHierarchyRecordIds повторных ключей ID.',
      );
    }
    if (duplicateMunicipalHierarchyRecordIds > 0) {
      errors.add(
        'AS_MUN.HIERARCHY: обнаружено '
        '$duplicateMunicipalHierarchyRecordIds повторных ключей ID.',
      );
    }

    if (prepared.release.isDelta) {
      warnings.add(
        'Связность PARENTOBJID не проверялась: дельта-выпуск не содержит '
        'обязательного полного набора адресных объектов.',
      );
    } else if (unresolvedParentReferenceCount > 0 ||
        unresolvedMunicipalParentReferenceCount > 0) {
      if (unresolvedParentReferenceCount > 0) {
        warnings.add(
          'AS_ADM_HIERARCHY.XML: не найден OBJECTID для '
          '$unresolvedParentReferenceCount ссылок PARENTOBJID. '
          'Это диагностическое предупреждение, а не автоматический запрет '
          'импорта.',
        );
      }
      if (unresolvedMunicipalParentReferenceCount > 0) {
        warnings.add(
          'AS_MUN_HIERARCHY.XML: не найден OBJECTID для '
          '$unresolvedMunicipalParentReferenceCount ссылок PARENTOBJID. '
          'Это диагностическое предупреждение, а не автоматический запрет '
          'импорта.',
        );
      }
    }

    if (duplicateAddressObjectIds > 0) {
      warnings.add(
        'AS_ADDR_OBJ.XML: обнаружено $duplicateAddressObjectIds '
        'повторных вхождений OBJECTID. Это диагностическое предупреждение, '
        'а не автоматический запрет импорта.',
      );
    }
    if (duplicateHierarchyObjectIds > 0) {
      warnings.add(
        'AS_ADM_HIERARCHY.XML: обнаружено $duplicateHierarchyObjectIds '
        'повторных вхождений OBJECTID. Это диагностическое предупреждение, '
        'а не автоматический запрет импорта.',
      );
    }
    if (duplicateMunicipalHierarchyObjectIds > 0) {
      warnings.add(
        'AS_MUN_HIERARCHY.XML: обнаружено '
        '$duplicateMunicipalHierarchyObjectIds повторных вхождений OBJECTID. '
        'Это диагностическое предупреждение, а не автоматический запрет импорта.',
      );
    }

    warnings.add(
      'Проверены диапазоны SQL int для OBJECTID и PARENTOBJID. '
      'Связность PARENTOBJID проверяется диагностически только для полного '
      'выпуска.',
    );
    warnings.add(
      'Проверка не подтверждает полноту выпуска и не разрешает запись '
      'в таблицы Medialog.',
    );

    return GarPackageValidationReport(
      isValid:
          outOfRangeCount == 0 &&
          duplicateAddressRecordIds == 0 &&
          duplicateAdministrativeHierarchyRecordIds == 0 &&
          duplicateMunicipalHierarchyRecordIds == 0,
      addressObjectCount: addressObjectCount,
      administrativeHierarchyCount: hierarchyCount,
      municipalHierarchyCount: municipalHierarchyCount,
      duplicateAddressObjectIds: duplicateAddressObjectIds,
      duplicateAddressRecordIds: duplicateAddressRecordIds,
      duplicateHierarchyObjectIds: duplicateHierarchyObjectIds,
      duplicateAdministrativeHierarchyRecordIds:
          duplicateAdministrativeHierarchyRecordIds,
      unresolvedParentReferenceCount: unresolvedParentReferenceCount,
      parentReferenceCheckPerformed: !prepared.release.isDelta,
      duplicateMunicipalHierarchyObjectIds:
          duplicateMunicipalHierarchyObjectIds,
      duplicateMunicipalHierarchyRecordIds:
          duplicateMunicipalHierarchyRecordIds,
      unresolvedMunicipalParentReferenceCount:
          unresolvedMunicipalParentReferenceCount,
      errors: List<String>.unmodifiable(errors),
      warnings: List<String>.unmodifiable(warnings),
    );
  }

  bool _fitsSqlInt(String value) {
    final parsed = BigInt.tryParse(value);
    return parsed != null && parsed >= BigInt.zero && parsed <= _sqlIntMaximum;
  }

  Future<GarPackageValidationSession> startStreamingValidation({
    required FiasRelease release,
  }) async => GarPackageValidationSession.create(
    release: release,
    maximumErrorSamples: maximumErrorSamples,
    duplicateSortChunkSize: duplicateSortChunkSize,
    isCancelled: isCancelled,
  );
}

/// Accumulates package-level checks while each XML is imported, without
/// retaining all extracted JSONL files.
class GarPackageValidationSession {
  GarPackageValidationSession._({
    required this.release,
    required this.maximumErrorSamples,
    required this.isCancelled,
    required this.analysisDirectory,
    required this.duplicateSortChunkSize,
  }) : _addressAnalyzer = _ExternalDuplicateIdAnalyzer(
         directory: Directory('${analysisDirectory.path}/address'),
         chunkSize: duplicateSortChunkSize,
         isCancelled: isCancelled,
       ),
       _addressRecordIdAnalyzer = _ExternalDuplicateIdAnalyzer(
         directory: Directory('${analysisDirectory.path}/address_record_ids'),
         chunkSize: duplicateSortChunkSize,
         isCancelled: isCancelled,
       ),
       _parentAnalyzer = _ExternalDuplicateIdAnalyzer(
         directory: Directory('${analysisDirectory.path}/parents'),
         chunkSize: duplicateSortChunkSize,
         isCancelled: isCancelled,
       ),
       _hierarchyAnalyzer = _ExternalDuplicateIdAnalyzer(
         directory: Directory('${analysisDirectory.path}/hierarchy'),
         chunkSize: duplicateSortChunkSize,
         isCancelled: isCancelled,
       ),
       _administrativeRecordIdAnalyzer = _ExternalDuplicateIdAnalyzer(
         directory: Directory(
           '${analysisDirectory.path}/administrative_record_ids',
         ),
         chunkSize: duplicateSortChunkSize,
         isCancelled: isCancelled,
       ),
       _municipalParentAnalyzer = _ExternalDuplicateIdAnalyzer(
         directory: Directory('${analysisDirectory.path}/municipal_parents'),
         chunkSize: duplicateSortChunkSize,
         isCancelled: isCancelled,
       ),
       _municipalHierarchyAnalyzer = _ExternalDuplicateIdAnalyzer(
         directory: Directory('${analysisDirectory.path}/municipal_hierarchy'),
         chunkSize: duplicateSortChunkSize,
         isCancelled: isCancelled,
       ),
       _municipalRecordIdAnalyzer = _ExternalDuplicateIdAnalyzer(
         directory: Directory('${analysisDirectory.path}/municipal_record_ids'),
         chunkSize: duplicateSortChunkSize,
         isCancelled: isCancelled,
       );

  static final BigInt _sqlIntMaximum = BigInt.from(2147483647);

  static Future<GarPackageValidationSession> create({
    required FiasRelease release,
    required int maximumErrorSamples,
    required int duplicateSortChunkSize,
    FiasCancellationCheck? isCancelled,
  }) async {
    final directory = await Directory.systemTemp.createTemp(
      'gar_streaming_validation_',
    );
    return GarPackageValidationSession._(
      release: release,
      maximumErrorSamples: maximumErrorSamples,
      duplicateSortChunkSize: duplicateSortChunkSize,
      isCancelled: isCancelled,
      analysisDirectory: directory,
    );
  }

  final FiasRelease release;
  final int maximumErrorSamples;
  final int duplicateSortChunkSize;
  final FiasCancellationCheck? isCancelled;
  final Directory analysisDirectory;
  final _ExternalDuplicateIdAnalyzer _addressAnalyzer;
  final _ExternalDuplicateIdAnalyzer _addressRecordIdAnalyzer;
  final _ExternalDuplicateIdAnalyzer _parentAnalyzer;
  final _ExternalDuplicateIdAnalyzer _hierarchyAnalyzer;
  final _ExternalDuplicateIdAnalyzer _administrativeRecordIdAnalyzer;
  final _ExternalDuplicateIdAnalyzer _municipalParentAnalyzer;
  final _ExternalDuplicateIdAnalyzer _municipalHierarchyAnalyzer;
  final _ExternalDuplicateIdAnalyzer _municipalRecordIdAnalyzer;
  final List<String> _errors = [];
  var addressObjectCount = 0;
  var administrativeHierarchyCount = 0;
  var municipalHierarchyCount = 0;
  var _outOfRangeCount = 0;
  var _finished = false;

  Future<void> addAddressObject(GarAddressObjectRecord record) async {
    _ensureOpen();
    throwIfFiasOperationCancelled(isCancelled);
    addressObjectCount++;
    if (!_fitsSqlInt(record.objectId)) {
      _addRangeError(
        'AS_ADDR_OBJ.XML: OBJECTID вне диапазона SQL int '
        'в записи $addressObjectCount: ${record.objectId}.',
      );
    }
    await _addressAnalyzer.add(record.objectId);
    await _addressRecordIdAnalyzer.add(record.recordId);
  }

  Future<void> addAdministrativeHierarchy(
    GarAdministrativeHierarchyRecord record,
  ) async {
    _ensureOpen();
    throwIfFiasOperationCancelled(isCancelled);
    administrativeHierarchyCount++;
    if (!_fitsSqlInt(record.objectId)) {
      _addRangeError(
        'AS_ADM_HIERARCHY.XML: OBJECTID вне диапазона SQL int '
        'в записи $administrativeHierarchyCount: ${record.objectId}.',
      );
    }
    final parentObjectId = record.parentObjectId;
    if (parentObjectId != null && !_fitsSqlInt(parentObjectId)) {
      _addRangeError(
        'AS_ADM_HIERARCHY.XML: PARENTOBJID вне диапазона SQL int '
        'в записи $administrativeHierarchyCount: $parentObjectId.',
      );
    }
    await _hierarchyAnalyzer.add(record.objectId);
    await _administrativeRecordIdAnalyzer.add(record.id);
    if (!release.isDelta &&
        parentObjectId != null &&
        BigInt.parse(parentObjectId) != BigInt.zero) {
      await _parentAnalyzer.add(parentObjectId);
    }
  }

  Future<void> addMunicipalHierarchy(GarMunicipalHierarchyRecord record) async {
    _ensureOpen();
    throwIfFiasOperationCancelled(isCancelled);
    municipalHierarchyCount++;
    if (!_fitsSqlInt(record.objectId)) {
      _addRangeError(
        'AS_MUN_HIERARCHY.XML: OBJECTID вне диапазона SQL int '
        'в записи $municipalHierarchyCount: ${record.objectId}.',
      );
    }
    final parentObjectId = record.parentObjectId;
    if (parentObjectId != null && !_fitsSqlInt(parentObjectId)) {
      _addRangeError(
        'AS_MUN_HIERARCHY.XML: PARENTOBJID вне диапазона SQL int '
        'в записи $municipalHierarchyCount: $parentObjectId.',
      );
    }
    await _municipalHierarchyAnalyzer.add(record.objectId);
    await _municipalRecordIdAnalyzer.add(record.id);
    if (!release.isDelta &&
        parentObjectId != null &&
        BigInt.parse(parentObjectId) != BigInt.zero) {
      await _municipalParentAnalyzer.add(parentObjectId);
    }
  }

  Future<GarPackageValidationReport> finish() async {
    _ensureOpen();
    try {
      throwIfFiasOperationCancelled(isCancelled);
      final addressSortedFile = File(
        '${analysisDirectory.path}/address_sorted.txt',
      );
      final parentSortedFile = File(
        '${analysisDirectory.path}/parents_sorted.txt',
      );
      final municipalParentFile = File(
        '${analysisDirectory.path}/municipal_parents_sorted.txt',
      );
      final duplicateAddressObjectIds = await _addressAnalyzer.finish(
        sortedOutput: addressSortedFile,
      );
      final duplicateAddressRecordIds = await _addressRecordIdAnalyzer.finish();
      final duplicateHierarchyObjectIds = await _hierarchyAnalyzer.finish();
      final duplicateAdministrativeHierarchyRecordIds =
          await _administrativeRecordIdAnalyzer.finish();
      final duplicateMunicipalHierarchyObjectIds =
          await _municipalHierarchyAnalyzer.finish();
      final duplicateMunicipalHierarchyRecordIds =
          await _municipalRecordIdAnalyzer.finish();

      var unresolvedParentReferenceCount = 0;
      var unresolvedMunicipalParentReferenceCount = 0;
      if (!release.isDelta) {
        await _parentAnalyzer.finish(sortedOutput: parentSortedFile);
        unresolvedParentReferenceCount = await _countMissingReferences(
          parentSortedFile,
          addressSortedFile,
          isCancelled: isCancelled,
        );
        if (municipalHierarchyCount > 0) {
          await _municipalParentAnalyzer.finish(
            sortedOutput: municipalParentFile,
          );
          unresolvedMunicipalParentReferenceCount =
              await _countMissingReferences(
                municipalParentFile,
                addressSortedFile,
                isCancelled: isCancelled,
              );
        }
      }

      if (_outOfRangeCount > _errors.length) {
        _errors.add(
          'И ещё ${_outOfRangeCount - _errors.length} идентификаторов '
          'не помещаются в SQL int.',
        );
      }
      if (duplicateAddressRecordIds > 0) {
        _errors.add(
          'AS_ADDR_OBJ.XML: обнаружено $duplicateAddressRecordIds повторных '
          'ключей ID. Импорт такого набора запрещён, поскольку ID является '
          'ключом конкретной записи ГАР.',
        );
      }
      if (duplicateAdministrativeHierarchyRecordIds > 0) {
        _errors.add(
          'AS_ADM.HIERARCHY: обнаружено '
          '$duplicateAdministrativeHierarchyRecordIds повторных ключей ID.',
        );
      }
      if (duplicateMunicipalHierarchyRecordIds > 0) {
        _errors.add(
          'AS_MUN.HIERARCHY: обнаружено '
          '$duplicateMunicipalHierarchyRecordIds повторных ключей ID.',
        );
      }

      final warnings = <String>[];
      if (release.isDelta) {
        warnings.add(
          'Связность PARENTOBJID не проверялась: дельта-выпуск не содержит '
          'обязательного полного набора адресных объектов.',
        );
      } else {
        if (unresolvedParentReferenceCount > 0) {
          warnings.add(
            'AS_ADM_HIERARCHY.XML: не найден OBJECTID для '
            '$unresolvedParentReferenceCount ссылок PARENTOBJID. '
            'Это диагностическое предупреждение, а не автоматический запрет импорта.',
          );
        }
        if (unresolvedMunicipalParentReferenceCount > 0) {
          warnings.add(
            'AS_MUN_HIERARCHY.XML: не найден OBJECTID для '
            '$unresolvedMunicipalParentReferenceCount ссылок PARENTOBJID. '
            'Это диагностическое предупреждение, а не автоматический запрет импорта.',
          );
        }
      }
      if (duplicateAddressObjectIds > 0) {
        warnings.add(
          'AS_ADDR_OBJ.XML: обнаружено $duplicateAddressObjectIds повторных '
          'вхождений OBJECTID.',
        );
      }
      if (duplicateHierarchyObjectIds > 0) {
        warnings.add(
          'AS_ADM_HIERARCHY.XML: обнаружено $duplicateHierarchyObjectIds '
          'повторных вхождений OBJECTID.',
        );
      }
      if (duplicateMunicipalHierarchyObjectIds > 0) {
        warnings.add(
          'AS_MUN_HIERARCHY.XML: обнаружено '
          '$duplicateMunicipalHierarchyObjectIds повторных вхождений OBJECTID.',
        );
      }
      warnings.add(
        'Проверены диапазоны SQL int для OBJECTID и PARENTOBJID. '
        'Связность PARENTOBJID проверяется диагностически только для полного '
        'выпуска.',
      );

      _finished = true;
      return GarPackageValidationReport(
        isValid:
            _outOfRangeCount == 0 &&
            duplicateAddressRecordIds == 0 &&
            duplicateAdministrativeHierarchyRecordIds == 0 &&
            duplicateMunicipalHierarchyRecordIds == 0,
        addressObjectCount: addressObjectCount,
        administrativeHierarchyCount: administrativeHierarchyCount,
        municipalHierarchyCount: municipalHierarchyCount,
        duplicateAddressObjectIds: duplicateAddressObjectIds,
        duplicateAddressRecordIds: duplicateAddressRecordIds,
        duplicateHierarchyObjectIds: duplicateHierarchyObjectIds,
        duplicateAdministrativeHierarchyRecordIds:
            duplicateAdministrativeHierarchyRecordIds,
        unresolvedParentReferenceCount: unresolvedParentReferenceCount,
        parentReferenceCheckPerformed: !release.isDelta,
        duplicateMunicipalHierarchyObjectIds:
            duplicateMunicipalHierarchyObjectIds,
        duplicateMunicipalHierarchyRecordIds:
            duplicateMunicipalHierarchyRecordIds,
        unresolvedMunicipalParentReferenceCount:
            unresolvedMunicipalParentReferenceCount,
        errors: List<String>.unmodifiable(_errors),
        warnings: List<String>.unmodifiable(warnings),
      );
    } finally {
      await close();
    }
  }

  Future<void> close() async {
    if (await analysisDirectory.exists()) {
      await analysisDirectory.delete(recursive: true);
    }
    _finished = true;
  }

  void _addRangeError(String error) {
    _outOfRangeCount++;
    if (_errors.length < maximumErrorSamples) _errors.add(error);
  }

  bool _fitsSqlInt(String value) {
    final parsed = BigInt.tryParse(value);
    return parsed != null && parsed >= BigInt.zero && parsed <= _sqlIntMaximum;
  }

  void _ensureOpen() {
    if (_finished) {
      throw StateError('Проверка потокового пакета уже завершена.');
    }
  }
}

/// Считает ссылки на родителя, отсутствующие в отсортированном наборе объектов.
/// Оба файла читаются последовательно без загрузки идентификаторов в память.
Future<int> _countMissingReferences(
  File sortedReferences,
  File sortedObjects, {
  FiasCancellationCheck? isCancelled,
}) async {
  final references = _SortedRunCursor(sortedReferences);
  final objects = _SortedRunCursor(sortedObjects);
  try {
    var hasObject = await objects.advance();
    var missing = 0;
    while (await references.advance()) {
      throwIfFiasOperationCancelled(isCancelled);
      final reference = references.value!;
      while (hasObject && objects.value! < reference) {
        throwIfFiasOperationCancelled(isCancelled);
        hasObject = await objects.advance();
      }
      if (!hasObject || objects.value != reference) {
        missing++;
      }
    }
    return missing;
  } finally {
    await references.close();
    await objects.close();
  }
}

/// Внешняя сортировка числовых идентификаторов с ограниченным потреблением RAM.
class _ExternalDuplicateIdAnalyzer {
  _ExternalDuplicateIdAnalyzer({
    required this.directory,
    required this.chunkSize,
    required this.isCancelled,
  });

  final Directory directory;
  final int chunkSize;
  final FiasCancellationCheck? isCancelled;
  final List<BigInt> _buffer = [];
  final List<File> _runs = [];

  Future<void> add(String source) async {
    throwIfFiasOperationCancelled(isCancelled);
    final value = BigInt.parse(source);
    _buffer.add(value);
    if (_buffer.length >= chunkSize) {
      await _flush();
    }
  }

  Future<int> finish({File? sortedOutput}) async {
    throwIfFiasOperationCancelled(isCancelled);
    await _flush();
    if (_runs.isEmpty) {
      if (sortedOutput != null) {
        await sortedOutput.parent.create(recursive: true);
        await sortedOutput.writeAsString('');
      }
      return 0;
    }
    await _compactRuns();

    final cursors = <_SortedRunCursor>[];
    final heap = <_SortedRunCursor>[];
    final sink = sortedOutput?.openWrite();
    try {
      for (final run in _runs) {
        final cursor = _SortedRunCursor(run);
        cursors.add(cursor);
        if (await cursor.advance()) {
          _heapPush(heap, cursor);
        }
      }

      BigInt? previous;
      var duplicates = 0;
      while (heap.isNotEmpty) {
        throwIfFiasOperationCancelled(isCancelled);
        final cursor = _heapPop(heap);
        final current = cursor.value!;
        if (previous == current) {
          duplicates++;
        } else {
          previous = current;
        }
        sink?.writeln(current.toString());
        if (await cursor.advance()) {
          _heapPush(heap, cursor);
        }
      }
      return duplicates;
    } finally {
      try {
        await sink?.close();
      } finally {
        for (final cursor in cursors) {
          await cursor.close();
        }
      }
    }
  }

  /// Ограничивает число одновременно открытых файлов при слиянии.
  ///
  /// На больших выпусках количество отсортированных блоков может быть
  /// значительным. Многоэтапное слияние не открывает все блоки сразу.
  Future<void> _compactRuns() async {
    const maximumOpenRuns = 64;
    var pass = 0;
    while (_runs.length > maximumOpenRuns) {
      throwIfFiasOperationCancelled(isCancelled);
      final currentRuns = List<File>.from(_runs);
      final nextRuns = <File>[];
      for (
        var offset = 0;
        offset < currentRuns.length;
        offset += maximumOpenRuns
      ) {
        final end = (offset + maximumOpenRuns < currentRuns.length)
            ? offset + maximumOpenRuns
            : currentRuns.length;
        final group = currentRuns.sublist(offset, end);
        if (group.length == 1) {
          nextRuns.add(group.single);
          continue;
        }
        final merged = File(
          '${directory.path}/merge_${pass}_'
          '${nextRuns.length.toString().padLeft(6, '0')}.txt',
        );
        await _mergeRuns(group, merged);
        nextRuns.add(merged);
        for (final run in group) {
          if (await run.exists()) await run.delete();
        }
      }
      _runs
        ..clear()
        ..addAll(nextRuns);
      pass++;
    }
  }

  Future<void> _mergeRuns(List<File> runs, File output) async {
    final cursors = <_SortedRunCursor>[];
    final heap = <_SortedRunCursor>[];
    final sink = output.openWrite();
    try {
      for (final run in runs) {
        final cursor = _SortedRunCursor(run);
        cursors.add(cursor);
        if (await cursor.advance()) {
          _heapPush(heap, cursor);
        }
      }
      while (heap.isNotEmpty) {
        throwIfFiasOperationCancelled(isCancelled);
        final cursor = _heapPop(heap);
        sink.writeln(cursor.value!.toString());
        if (await cursor.advance()) {
          _heapPush(heap, cursor);
        }
      }
    } finally {
      try {
        await sink.close();
      } finally {
        for (final cursor in cursors) {
          await cursor.close();
        }
      }
    }
  }

  Future<void> _flush() async {
    throwIfFiasOperationCancelled(isCancelled);
    if (_buffer.isEmpty) return;
    await directory.create(recursive: true);
    _buffer.sort();
    final file = File(
      '${directory.path}/run_${_runs.length.toString().padLeft(6, '0')}.txt',
    );
    final sink = file.openWrite();
    try {
      for (final value in _buffer) {
        throwIfFiasOperationCancelled(isCancelled);
        sink.writeln(value.toString());
      }
    } finally {
      await sink.close();
    }
    _runs.add(file);
    _buffer.clear();
  }

  void _heapPush(List<_SortedRunCursor> heap, _SortedRunCursor cursor) {
    heap.add(cursor);
    var index = heap.length - 1;
    while (index > 0) {
      final parent = (index - 1) ~/ 2;
      if (heap[parent].value! <= heap[index].value!) break;
      final temporary = heap[parent];
      heap[parent] = heap[index];
      heap[index] = temporary;
      index = parent;
    }
  }

  _SortedRunCursor _heapPop(List<_SortedRunCursor> heap) {
    final result = heap.first;
    final last = heap.removeLast();
    if (heap.isEmpty) return result;
    heap[0] = last;
    var index = 0;
    while (true) {
      final left = index * 2 + 1;
      final right = left + 1;
      var smallest = index;
      if (left < heap.length && heap[left].value! < heap[smallest].value!) {
        smallest = left;
      }
      if (right < heap.length && heap[right].value! < heap[smallest].value!) {
        smallest = right;
      }
      if (smallest == index) break;
      final temporary = heap[index];
      heap[index] = heap[smallest];
      heap[smallest] = temporary;
      index = smallest;
    }
    return result;
  }
}

class _SortedRunCursor {
  _SortedRunCursor(File file)
    : _iterator = StreamIterator<String>(
        file.openRead().transform(utf8.decoder).transform(const LineSplitter()),
      );

  final StreamIterator<String> _iterator;
  BigInt? value;

  Future<bool> advance() async {
    if (!await _iterator.moveNext()) {
      value = null;
      return false;
    }
    value = BigInt.parse(_iterator.current);
    return true;
  }

  Future<void> close() => _iterator.cancel();
}
