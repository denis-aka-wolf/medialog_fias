import 'dart:collection';

import 'package:path/path.dart' as p;

import '../domain/fias_release.dart';

enum GarXmlFamily {
  addressObjects,
  administrativeHierarchy,
  municipalHierarchy,
  addressObjectParameters,
  objectLevels,
  addressObjectTypes,
  operationTypes,
  parameterTypes,
  houseTypes,
  additionalHouseTypes,
  houses,
  houseParameters,
  steadTypes,
  steads,
  steadParameters,
  apartmentTypes,
  apartments,
  apartmentParameters,
  roomTypes,
  rooms,
  roomParameters,
  carPlaces,
  estateTypes,
  addressObjectDivisions,
  changeHistory,
  normativeDocuments,
  normativeDocumentTypes,
  normativeDocumentKinds,
  reestrObjects,
  carPlaceParameters,
  deletedRecords,
  unknown,
}

/// Инвентаризация XML-файлов архива и базовые проверки комплектности.
class GarPackageManifest {
  GarPackageManifest._({
    required this.isDelta,
    required Map<GarXmlFamily, List<String>> filesByFamily,
    required List<String> unknownFiles,
    required List<String> errors,
    required List<String> warnings,
    required this.xmlFileCount,
    required List<String> regionCodes,
  }) : filesByFamily = UnmodifiableMapView({
         for (final entry in filesByFamily.entries)
           entry.key: List<String>.unmodifiable(entry.value),
       }),
       unknownFiles = List.unmodifiable(unknownFiles),
       errors = List.unmodifiable(errors),
       warnings = List.unmodifiable(warnings),
       regionCodes = List.unmodifiable(regionCodes);

  factory GarPackageManifest.inspect({
    required FiasRelease release,
    required Map<String, int> rowCounts,
    required Map<String, String> rootElementNames,
    required Map<String, String> recordElementNames,
  }) {
    final files = <GarXmlFamily, List<String>>{};
    final unknown = <String>[];
    final errors = <String>[];
    final warnings = <String>[];
    final regions = <String>{};

    for (final path in rowCounts.keys.toList()..sort()) {
      final segments = p.posix.split(path);
      if (segments.length > 1 && RegExp(r'^[0-9]{2}
      if (family == GarXmlFamily.unknown) {
        unknown.add(path);
      } else {
        files.putIfAbsent(family, () => <String>[]).add(path);
      }
    }

    final addressFiles = files[GarXmlFamily.addressObjects] ?? const <String>[];
    final hierarchyFiles =
        files[GarXmlFamily.administrativeHierarchy] ?? const <String>[];

    if (!release.isDelta) {
      if (addressFiles.isEmpty) {
        errors.add(
          'Полный выпуск не содержит XML-набор адресных объектов AS_ADDR_OBJ.',
        );
      }
      if (hierarchyFiles.isEmpty) {
        errors.add(
          'Полный выпуск не содержит административную иерархию '
          'AS_ADM.HIERARCHY.',
        );
      }
      if (addressFiles.isNotEmpty && _totalRows(addressFiles, rowCounts) == 0) {
        errors.add('В полном выпуске набор AS_ADDR_OBJ не содержит записей.');
      }
      if (hierarchyFiles.isNotEmpty &&
          _totalRows(hierarchyFiles, rowCounts) == 0) {
        errors.add('В полном выпуске набор AS_ADM.HIERARCHY не содержит записей.');
      }
    }

    _validateCoreShape(
      family: GarXmlFamily.addressObjects,
      paths: addressFiles,
      rowCounts: rowCounts,
      rootNames: rootElementNames,
      recordNames: recordElementNames,
      expectedRoot: 'ADDRESSOBJECTS',
      expectedRecord: 'OBJECT',
      errors: errors,
    );
    _validateCoreShape(
      family: GarXmlFamily.administrativeHierarchy,
      paths: hierarchyFiles,
      rowCounts: rowCounts,
      rootNames: rootElementNames,
      recordNames: recordElementNames,
      expectedRoot: 'ITEMS',
      expectedRecord: 'ITEM',
      errors: errors,
    );

    if (unknown.isNotEmpty) {
      warnings.add(
        'Не распознано семейств XML: ${unknown.length}. '
        'Файлы сохранены в staging, но не участвуют в текущем импорте.',
      );
    }

    final optionalFamilies = files.keys
        .where(
          (family) =>
              family != GarXmlFamily.addressObjects &&
              family != GarXmlFamily.administrativeHierarchy,
        )
        .length;
    if (optionalFamilies > 0) {
      warnings.add(
        'Обнаружено дополнительных семейств XML: $optionalFamilies. '
        'Они проинвентаризированы, но пока не сопоставляются с Medialog.',
      );
    }

    return GarPackageManifest._(
      isDelta: release.isDelta,
      filesByFamily: files,
      unknownFiles: unknown,
      errors: errors,
      warnings: warnings,
      xmlFileCount: rowCounts.length,
      regionCodes: regions.toList()..sort(),
    );
  }

  final bool isDelta;
  final Map<GarXmlFamily, List<String>> filesByFamily;
  final List<String> unknownFiles;
  final List<String> errors;
  final List<String> warnings;
  final int xmlFileCount;
  final List<String> regionCodes;

  bool get isValid => errors.isEmpty;

  int fileCount(GarXmlFamily family) => filesByFamily[family]?.length ?? 0;

  int rowCount(GarXmlFamily family, Map<String, int> rowCounts) =>
      _totalRows(filesByFamily[family] ?? const [], rowCounts);

  static GarXmlFamily classifyFileName(String fileName) {
    final name = p.basename(fileName).toUpperCase();
    if (_matches(name, ['AS_DEL_'])) return GarXmlFamily.deletedRecords;
    if (_matches(name, ['AS_ADDR_OBJ_DIVISION'])) {
      return GarXmlFamily.addressObjectDivisions;
    }
    if (_matches(name, ['AS_CHANGE_HISTORY'])) return GarXmlFamily.changeHistory;
    if (_matches(name, ['AS_NORMATIVE_DOCS_TYPES'])) {
      return GarXmlFamily.normativeDocumentTypes;
    }
    if (_matches(name, ['AS_NORMATIVE_DOCS_KINDS'])) {
      return GarXmlFamily.normativeDocumentKinds;
    }
    if (_matches(name, ['AS_NORMATIVE_DOCS'])) {
      return GarXmlFamily.normativeDocuments;
    }
    if (_matches(name, ['AS_REESTR_OBJECTS'])) return GarXmlFamily.reestrObjects;
    if (_matches(name, ['AS_CARPLACES_PARAMS'])) {
      return GarXmlFamily.carPlaceParameters;
    }
    if (_matches(name, ['AS_ADDR_OBJ_PARAMS', 'AS_ADDR.OBJ.PARAMS'])) {
      return GarXmlFamily.addressObjectParameters;
    }
    if (_matches(name, ['AS_ADDR_OBJ_TYPES', 'AS_ADDR.OBJ.TYPES'])) {
      return GarXmlFamily.addressObjectTypes;
    }
    if (_matches(name, ['AS_ADM.HIERARCHY', 'AS_ADM_HIERARCHY'])) {
      return GarXmlFamily.administrativeHierarchy;
    }
    if (_matches(name, ['AS_MUN.HIERARCHY', 'AS_MUN_HIERARCHY'])) {
      return GarXmlFamily.municipalHierarchy;
    }
    if (_matches(name, ['AS_OBJECT_LEVELS', 'AS_OBJECT.LEVELS'])) {
      return GarXmlFamily.objectLevels;
    }
    if (_matches(name, ['AS_OPERATION_TYPES', 'AS_OPERATION.TYPES'])) {
      return GarXmlFamily.operationTypes;
    }
    if (_matches(name, ['AS_PARAM_TYPES', 'AS_PARAM.TYPES'])) {
      return GarXmlFamily.parameterTypes;
    }
    if (_matches(name, ['AS_ADDHOUSE_TYPES', 'AS_ADDHOUSE.TYPES'])) {
      return GarXmlFamily.additionalHouseTypes;
    }
    if (_matches(name, ['AS_HOUSE_TYPES', 'AS_HOUSE.TYPES'])) {
      return GarXmlFamily.houseTypes;
    }
    if (_matches(name, ['AS_HOUSES_PARAMS', 'AS_HOUSES.PARAMS'])) {
      return GarXmlFamily.houseParameters;
    }
    if (_matches(name, ['AS_STEADS_PARAMS', 'AS_STEADS.PARAMS'])) {
      return GarXmlFamily.steadParameters;
    }
    if (_matches(name, ['AS_APARTMENTS_PARAMS', 'AS_APARTMENTS.PARAMS'])) {
      return GarXmlFamily.apartmentParameters;
    }
    if (_matches(name, ['AS_ROOMS_PARAMS', 'AS_ROOMS.PARAMS'])) {
      return GarXmlFamily.roomParameters;
    }
    if (_matches(name, ['AS_APARTMENT_TYPES', 'AS_APARTMENT.TYPES'])) {
      return GarXmlFamily.apartmentTypes;
    }
    if (_matches(name, ['AS_ROOM_TYPES', 'AS_ROOM.TYPES'])) {
      return GarXmlFamily.roomTypes;
    }
    if (_matches(name, ['AS_ESTATE_TYPES', 'AS_ESTATE.TYPES'])) {
      return GarXmlFamily.estateTypes;
    }
    if (_matches(name, ['AS_CARPLACES'])) return GarXmlFamily.carPlaces;
    if (_matches(name, ['AS_HOUSES'])) return GarXmlFamily.houses;
    if (_matches(name, ['AS_STEADS'])) return GarXmlFamily.steads;
    if (_matches(name, ['AS_APARTMENTS'])) return GarXmlFamily.apartments;
    if (_matches(name, ['AS_ROOMS'])) return GarXmlFamily.rooms;
    if (_matches(name, ['AS_ADDR_OBJ', 'AS_ADDR.OBJ'])) {
      return GarXmlFamily.addressObjects;
    }
    return GarXmlFamily.unknown;
  }

  static bool _matches(String name, List<String> prefixes) => prefixes.any(
    (prefix) => name == '$prefix.XML' || name.startsWith('${prefix}_'),
  );

  static int _totalRows(List<String> paths, Map<String, int> rowCounts) =>
      paths.fold(0, (total, path) => total + (rowCounts[path] ?? 0));

  static void _validateCoreShape({
    required GarXmlFamily family,
    required List<String> paths,
    required Map<String, int> rowCounts,
    required Map<String, String> rootNames,
    required Map<String, String> recordNames,
    required String expectedRoot,
    required String expectedRecord,
    required List<String> errors,
  }) {
    for (final path in paths) {
      final root = rootNames[path]?.toUpperCase();
      if (root != expectedRoot) {
        errors.add(
          'Неверный корневой элемент набора $family в ${p.basename(path)}: '
          'ожидался $expectedRoot, получен ${root ?? 'неизвестно'}.',
        );
        continue;
      }
      if ((rowCounts[path] ?? 0) > 0) {
        final record = recordNames[path]?.toUpperCase();
        if (record != expectedRecord) {
          errors.add(
            'Неверный элемент записи набора $family в ${p.basename(path)}: '
            'ожидался $expectedRecord, получен ${record ?? 'неизвестно'}.',
          );
        }
      }
    }
  }
}
).hasMatch(segments.first)) {
        regions.add(segments.first);
      }
      final family = classifyFileName(p.basename(path));
      if (family == GarXmlFamily.unknown) {
        unknown.add(path);
      } else {
        files.putIfAbsent(family, () => <String>[]).add(path);
      }
    }

    final addressFiles = files[GarXmlFamily.addressObjects] ?? const <String>[];
    final hierarchyFiles =
        files[GarXmlFamily.administrativeHierarchy] ?? const <String>[];

    if (!release.isDelta) {
      if (addressFiles.isEmpty) {
        errors.add(
          'Полный выпуск не содержит XML-набор адресных объектов AS_ADDR_OBJ.',
        );
      }
      if (hierarchyFiles.isEmpty) {
        errors.add(
          'Полный выпуск не содержит административную иерархию '
          'AS_ADM.HIERARCHY.',
        );
      }
      if (addressFiles.isNotEmpty && _totalRows(addressFiles, rowCounts) == 0) {
        errors.add('В полном выпуске набор AS_ADDR_OBJ не содержит записей.');
      }
      if (hierarchyFiles.isNotEmpty &&
          _totalRows(hierarchyFiles, rowCounts) == 0) {
        errors.add('В полном выпуске набор AS_ADM.HIERARCHY не содержит записей.');
      }
    }

    _validateCoreShape(
      family: GarXmlFamily.addressObjects,
      paths: addressFiles,
      rowCounts: rowCounts,
      rootNames: rootElementNames,
      recordNames: recordElementNames,
      expectedRoot: 'ADDRESSOBJECTS',
      expectedRecord: 'OBJECT',
      errors: errors,
    );
    _validateCoreShape(
      family: GarXmlFamily.administrativeHierarchy,
      paths: hierarchyFiles,
      rowCounts: rowCounts,
      rootNames: rootElementNames,
      recordNames: recordElementNames,
      expectedRoot: 'ITEMS',
      expectedRecord: 'ITEM',
      errors: errors,
    );

    if (unknown.isNotEmpty) {
      warnings.add(
        'Не распознано семейств XML: ${unknown.length}. '
        'Файлы сохранены в staging, но не участвуют в текущем импорте.',
      );
    }

    final optionalFamilies = files.keys
        .where(
          (family) =>
              family != GarXmlFamily.addressObjects &&
              family != GarXmlFamily.administrativeHierarchy,
        )
        .length;
    if (optionalFamilies > 0) {
      warnings.add(
        'Обнаружено дополнительных семейств XML: $optionalFamilies. '
        'Они проинвентаризированы, но пока не сопоставляются с Medialog.',
      );
    }

    return GarPackageManifest._(
      isDelta: release.isDelta,
      filesByFamily: files,
      unknownFiles: unknown,
      errors: errors,
      warnings: warnings,
      xmlFileCount: rowCounts.length,
    );
  }

  final bool isDelta;
  final Map<GarXmlFamily, List<String>> filesByFamily;
  final List<String> unknownFiles;
  final List<String> errors;
  final List<String> warnings;
  final int xmlFileCount;

  bool get isValid => errors.isEmpty;

  int fileCount(GarXmlFamily family) => filesByFamily[family]?.length ?? 0;

  int rowCount(GarXmlFamily family, Map<String, int> rowCounts) =>
      _totalRows(filesByFamily[family] ?? const [], rowCounts);

  static GarXmlFamily classifyFileName(String fileName) {
    final name = p.basename(fileName).toUpperCase();
    if (_matches(name, ['AS_ADDR_OBJ_PARAMS', 'AS_ADDR.OBJ.PARAMS'])) {
      return GarXmlFamily.addressObjectParameters;
    }
    if (_matches(name, ['AS_ADDR_OBJ_TYPES', 'AS_ADDR.OBJ.TYPES'])) {
      return GarXmlFamily.addressObjectTypes;
    }
    if (_matches(name, ['AS_ADM.HIERARCHY', 'AS_ADM_HIERARCHY'])) {
      return GarXmlFamily.administrativeHierarchy;
    }
    if (_matches(name, ['AS_MUN.HIERARCHY', 'AS_MUN_HIERARCHY'])) {
      return GarXmlFamily.municipalHierarchy;
    }
    if (_matches(name, ['AS_OBJECT_LEVELS', 'AS_OBJECT.LEVELS'])) {
      return GarXmlFamily.objectLevels;
    }
    if (_matches(name, ['AS_OPERATION_TYPES', 'AS_OPERATION.TYPES'])) {
      return GarXmlFamily.operationTypes;
    }
    if (_matches(name, ['AS_PARAM_TYPES', 'AS_PARAM.TYPES'])) {
      return GarXmlFamily.parameterTypes;
    }
    if (_matches(name, ['AS_ADDHOUSE_TYPES', 'AS_ADDHOUSE.TYPES'])) {
      return GarXmlFamily.additionalHouseTypes;
    }
    if (_matches(name, ['AS_HOUSE_TYPES', 'AS_HOUSE.TYPES'])) {
      return GarXmlFamily.houseTypes;
    }
    if (_matches(name, ['AS_HOUSES_PARAMS', 'AS_HOUSES.PARAMS'])) {
      return GarXmlFamily.houseParameters;
    }
    if (_matches(name, ['AS_STEADS_PARAMS', 'AS_STEADS.PARAMS'])) {
      return GarXmlFamily.steadParameters;
    }
    if (_matches(name, ['AS_APARTMENTS_PARAMS', 'AS_APARTMENTS.PARAMS'])) {
      return GarXmlFamily.apartmentParameters;
    }
    if (_matches(name, ['AS_ROOMS_PARAMS', 'AS_ROOMS.PARAMS'])) {
      return GarXmlFamily.roomParameters;
    }
    if (_matches(name, ['AS_APARTMENT_TYPES', 'AS_APARTMENT.TYPES'])) {
      return GarXmlFamily.apartmentTypes;
    }
    if (_matches(name, ['AS_ROOM_TYPES', 'AS_ROOM.TYPES'])) {
      return GarXmlFamily.roomTypes;
    }
    if (_matches(name, ['AS_ESTATE_TYPES', 'AS_ESTATE.TYPES'])) {
      return GarXmlFamily.estateTypes;
    }
    if (_matches(name, ['AS_CARPLACES'])) return GarXmlFamily.carPlaces;
    if (_matches(name, ['AS_HOUSES'])) return GarXmlFamily.houses;
    if (_matches(name, ['AS_STEADS'])) return GarXmlFamily.steads;
    if (_matches(name, ['AS_APARTMENTS'])) return GarXmlFamily.apartments;
    if (_matches(name, ['AS_ROOMS'])) return GarXmlFamily.rooms;
    if (_matches(name, ['AS_ADDR_OBJ', 'AS_ADDR.OBJ'])) {
      return GarXmlFamily.addressObjects;
    }
    return GarXmlFamily.unknown;
  }

  static bool _matches(String name, List<String> prefixes) => prefixes.any(
    (prefix) => name == '$prefix.XML' || name.startsWith('${prefix}_'),
  );

  static int _totalRows(List<String> paths, Map<String, int> rowCounts) =>
      paths.fold(0, (total, path) => total + (rowCounts[path] ?? 0));

  static void _validateCoreShape({
    required GarXmlFamily family,
    required List<String> paths,
    required Map<String, int> rowCounts,
    required Map<String, String> rootNames,
    required Map<String, String> recordNames,
    required String expectedRoot,
    required String expectedRecord,
    required List<String> errors,
  }) {
    for (final path in paths) {
      final root = rootNames[path]?.toUpperCase();
      if (root != expectedRoot) {
        errors.add(
          'Неверный корневой элемент набора $family в ${p.basename(path)}: '
          'ожидался $expectedRoot, получен ${root ?? 'неизвестно'}.',
        );
        continue;
      }
      if ((rowCounts[path] ?? 0) > 0) {
        final record = recordNames[path]?.toUpperCase();
        if (record != expectedRecord) {
          errors.add(
            'Неверный элемент записи набора $family в ${p.basename(path)}: '
            'ожидался $expectedRecord, получен ${record ?? 'неизвестно'}.',
          );
        }
      }
    }
  }
}
