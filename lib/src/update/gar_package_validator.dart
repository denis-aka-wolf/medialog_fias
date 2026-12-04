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
  });

  final bool isValid;
  final int addressObjectCount;
  final int administrativeHierarchyCount;
  final List<String> errors;
  final List<String> warnings;
}

/// Проверяет, помещаются ли идентификаторы-кандидаты в SQL Server int.
///
/// Проверка потоковая и не накапливает адресные объекты в памяти. Она не
/// проверяет уникальность OBJECTID и связность PARENTOBJID: историческая
/// семантика повторных записей и правила корневых объектов должны быть
/// подтверждены на реальных выпусках ГАР до введения таких ограничений.
class GarPackageValidator {
  const GarPackageValidator({
    this.maximumErrorSamples = 20,
  }) : assert(maximumErrorSamples > 0);

  static final BigInt _sqlIntMaximum = BigInt.from(2147483647);
  final int maximumErrorSamples;

  Future<GarPackageValidationReport> validate(PreparedImport prepared) async {
    const reader = GarStagingReader();
    final errors = <String>[];
    var addressObjectCount = 0;
    var hierarchyCount = 0;
    var outOfRangeCount = 0;

    await for (final record in reader.readAddressObjects(prepared)) {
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
    }

    await for (final record
        in reader.readAdministrativeHierarchy(prepared)) {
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
      if (!_fitsSqlInt(record.parentObjectId)) {
        outOfRangeCount++;
        if (errors.length < maximumErrorSamples) {
          errors.add(
            'AS_ADM_HIERARCHY.XML: PARENTOBJID вне диапазона SQL int '
            'в записи $hierarchyCount: ${record.parentObjectId}.',
          );
        }
      }
    }

    if (outOfRangeCount > errors.length) {
      errors.add(
        'И ещё ${outOfRangeCount - errors.length} идентификаторов '
        'не помещаются в SQL int.',
      );
    }

    return GarPackageValidationReport(
      isValid: outOfRangeCount == 0,
      addressObjectCount: addressObjectCount,
      administrativeHierarchyCount: hierarchyCount,
      errors: List<String>.unmodifiable(errors),
      warnings: const [
        'Проверены диапазоны SQL int для OBJECTID и PARENTOBJID. '
            'Уникальность идентификаторов и межфайловые ссылки пока '
            'не проверялись.',
        'Проверка не подтверждает полноту выпуска и не разрешает запись '
            'в таблицы Medialog.',
      ],
    );
  }

  bool _fitsSqlInt(String value) {
    final parsed = BigInt.tryParse(value);
    return parsed != null &&
        parsed >= BigInt.zero &&
        parsed <= _sqlIntMaximum;
  }
}
