/// Запись муниципальной иерархии из GAR/AS_MUN_HIERARCHY.XML.
///
/// Идентификаторы остаются строками, чтобы не терять точность и исходное
/// представление длинных xs:long.
class GarMunicipalHierarchyRecord {
  static final _unsignedIntegerPattern = RegExp(r'^[0-9]+$');
  static final _datePattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');
  static final _oktmoPattern = RegExp(r'^[0-9]{8,11}$');

  const GarMunicipalHierarchyRecord({
    required this.id,
    required this.objectId,
    this.parentObjectId,
    required this.changeId,
    required this.isActive,
    required this.updateDate,
    required this.startDate,
    required this.endDate,
    required this.path,
    this.oktmo,
    required this.attributes,
  });

  final String id;
  final String objectId;
  final String? parentObjectId;
  final String changeId;
  final String isActive;
  final String updateDate;
  final String startDate;
  final String endDate;
  final String path;
  final String? oktmo;
  final Map<String, String> attributes;

  factory GarMunicipalHierarchyRecord.parse(Map<String, String> source) {
    final attributes = <String, String>{
      for (final entry in source.entries) entry.key.toUpperCase(): entry.value,
    };

    String requiredValue(String name) {
      final value = attributes[name]?.trim();
      if (value == null || value.isEmpty) {
        throw FormatException(
          'В GAR/AS_MUN_HIERARCHY отсутствует обязательный атрибут $name.',
        );
      }
      return value;
    }

    String? optionalValue(String name) {
      final value = attributes[name]?.trim();
      return value == null || value.isEmpty ? null : value;
    }

    final id = requiredValue('ID');
    final objectId = requiredValue('OBJECTID');
    final parentObjectId = optionalValue('PARENTOBJID');
    final changeId = requiredValue('CHANGEID');
    final isActive = requiredValue('ISACTIVE');
    final updateDate = requiredValue('UPDATEDATE');
    final startDate = requiredValue('STARTDATE');
    final endDate = requiredValue('ENDDATE');
    final path = requiredValue('PATH');
    final oktmo = optionalValue('OKTMO');

    for (final entry in {
      'ID': id,
      'OBJECTID': objectId,
      'CHANGEID': changeId,
      'PARENTOBJID': ?parentObjectId,
    }.entries) {
      if (!_unsignedIntegerPattern.hasMatch(entry.value)) {
        throw FormatException(
          'Атрибут ${entry.key} должен содержать неотрицательное целое число.',
        );
      }
    }
    if (isActive != '0' && isActive != '1') {
      throw const FormatException(
        'Атрибут ISACTIVE должен быть равен 0 или 1.',
      );
    }

    if (oktmo != null && oktmo.isNotEmpty && !_oktmoPattern.hasMatch(oktmo)) {
      throw const FormatException(
        'Атрибут OKTMO должен содержать от 8 до 11 цифр.',
      );
    }

    for (final entry in {
      'UPDATEDATE': updateDate,
      'STARTDATE': startDate,
      'ENDDATE': endDate,
    }.entries) {
      if (!_isValidDate(entry.value)) {
        throw FormatException(
          'Атрибут ${entry.key} содержит некорректную дату: ${entry.value}.',
        );
      }
    }

    return GarMunicipalHierarchyRecord(
      id: id,
      objectId: objectId,
      parentObjectId: parentObjectId,
      changeId: changeId,
      isActive: isActive,
      updateDate: updateDate,
      startDate: startDate,
      endDate: endDate,
      path: path,
      oktmo: oktmo,
      attributes: Map<String, String>.unmodifiable(attributes),
    );
  }

  static bool _isValidDate(String value) {
    final match = _datePattern.firstMatch(value);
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
