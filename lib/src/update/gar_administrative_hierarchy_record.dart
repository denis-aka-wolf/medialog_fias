/// Запись административной иерархии из GAR/AS_ADM_HIERARCHY.XML.
///
/// OBJECTID и PARENTOBJID остаются строками до проверки диапазона SQL int.
class GarAdministrativeHierarchyRecord {
  const GarAdministrativeHierarchyRecord({
    required this.objectId,
    required this.parentObjectId,
    this.changeId,
    this.isActive,
    this.updateDate,
    this.startDate,
    this.endDate,
    required this.attributes,
  });

  final String objectId;
  final String parentObjectId;
  final String? changeId;
  final String? isActive;
  final String? updateDate;
  final String? startDate;
  final String? endDate;
  final Map<String, String> attributes;

  factory GarAdministrativeHierarchyRecord.parse(
    Map<String, String> source,
  ) {
    final attributes = <String, String>{
      for (final entry in source.entries)
        entry.key.toUpperCase(): entry.value,
    };

    String requiredValue(String name) {
      final value = attributes[name]?.trim();
      if (value == null || value.isEmpty) {
        throw FormatException(
          'В GAR/AS_ADM_HIERARCHY отсутствует обязательный атрибут $name.',
        );
      }
      return value;
    }

    String? optionalValue(String name) {
      final value = attributes[name]?.trim();
      return value == null || value.isEmpty ? null : value;
    }

    final objectId = requiredValue('OBJECTID');
    final parentObjectId = requiredValue('PARENTOBJID');
    for (final entry in {
      'OBJECTID': objectId,
      'PARENTOBJID': parentObjectId,
    }.entries) {
      if (!RegExp(r'^[0-9]+$').hasMatch(entry.value)) {
        throw FormatException(
          'Атрибут \${entry.key} должен содержать неотрицательное целое число.',
        );
      }
    }

    final changeId = optionalValue('CHANGEID');
    final isActive = optionalValue('ISACTIVE');
    if (changeId != null && !RegExp(r'^[0-9]+$').hasMatch(changeId)) {
      throw const FormatException(
        'Атрибут CHANGEID должен содержать неотрицательное целое число.',
      );
    }
    if (isActive != null && !RegExp(r'^[0-9]+$').hasMatch(isActive)) {
      throw const FormatException(
        'Атрибут ISACTIVE должен содержать неотрицательное целое число.',
      );
    }

    for (final field in ['UPDATEDATE', 'STARTDATE', 'ENDDATE']) {
      final value = optionalValue(field);
      if (value != null && !_isValidDate(value)) {
        throw FormatException(
          'Атрибут $field содержит некорректную дату: $value.',
        );
      }
    }

    return GarAdministrativeHierarchyRecord(
      objectId: objectId,
      parentObjectId: parentObjectId,
      changeId: changeId,
      isActive: isActive,
      updateDate: optionalValue('UPDATEDATE'),
      startDate: optionalValue('STARTDATE'),
      endDate: optionalValue('ENDDATE'),
      attributes: Map<String, String>.unmodifiable(attributes),
    );
  }

  static bool _isValidDate(String value) {
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value);
    if (match == null) return false;

    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    final day = int.parse(match.group(3)!);
    final date = DateTime.tryParse(value);
    return date != null &&
        date.year == year &&
        date.month == month &&
        date.day == day;
  }
}
