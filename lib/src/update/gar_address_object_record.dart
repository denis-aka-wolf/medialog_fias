/// Нормализованная запись объекта адреса из GAR/AS_ADDR_OBJ.XML.
///
/// Значения идентификаторов остаются строками исходного XML до отдельной
/// проверки диапазонов и соответствия типам целевых столбцов.
class GarAddressObjectRecord {
  GarAddressObjectRecord._(this.attributes);

  static final _unsignedIntegerPattern = RegExp(r'^[0-9]+$');
  static final _objectGuidPattern = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
    r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );
  static final _datePattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

  final Map<String, String> attributes;

  String get recordId => attributes['ID']!;
  String get objectId => attributes['OBJECTID']!;
  String get objectGuid => attributes['OBJECTGUID']!;
  String get name => attributes['NAME']!;
  String get typeName => attributes['TYPENAME']!;
  String get level => attributes['LEVEL']!;
  String get operationTypeId => attributes['OPERTYPEID']!;
  String get changeId => attributes['CHANGEID']!;
  String get updateDate => attributes['UPDATEDATE']!;
  String get startDate => attributes['STARTDATE']!;
  String get endDate => attributes['ENDDATE']!;
  String get isActual => attributes['ISACTUAL']!;
  String get isActive => attributes['ISACTIVE']!;

  String? get previousObjectId => _optional('PREVID');
  String? get nextObjectId => _optional('NEXTID');

  String? _optional(String key) {
    final value = attributes[key]?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  /// Создаёт запись из атрибутов элемента OBJECT.
  ///
  /// Обязательные поля и ограничения сверены с
  /// AS_ADDR_OBJ_2_251_01_04_01_01.xsd.
  factory GarAddressObjectRecord.parse(Map<String, String> source) {
    final attributes = <String, String>{
      for (final entry in source.entries) entry.key.toUpperCase(): entry.value,
    };

    String requiredValue(String name) {
      final value = attributes[name]?.trim();
      if (value == null || value.isEmpty) {
        throw FormatException(
          'В GAR/AS_ADDR_OBJ отсутствует обязательный атрибут $name.',
        );
      }
      return value;
    }

    final recordId = requiredValue('ID');
    final objectId = requiredValue('OBJECTID');
    final objectGuid = requiredValue('OBJECTGUID');
    final changeId = requiredValue('CHANGEID');
    final name = requiredValue('NAME');
    final typeName = requiredValue('TYPENAME');
    final level = requiredValue('LEVEL');
    final operationTypeId = requiredValue('OPERTYPEID');
    final updateDate = requiredValue('UPDATEDATE');
    final startDate = requiredValue('STARTDATE');
    final endDate = requiredValue('ENDDATE');
    final isActual = requiredValue('ISACTUAL');
    final isActive = requiredValue('ISACTIVE');

    for (final entry in {
      'ID': recordId,
      'OBJECTID': objectId,
      'CHANGEID': changeId,
    }.entries) {
      if (!_unsignedIntegerPattern.hasMatch(entry.value)) {
        throw FormatException(
          'Атрибут ${entry.key} должен содержать неотрицательное целое число.',
        );
      }
    }

    if (!_objectGuidPattern.hasMatch(objectGuid)) {
      throw const FormatException('Атрибут OBJECTGUID должен содержать GUID.');
    }

    if (name.length > 250 || typeName.length > 50) {
      throw const FormatException(
        'NAME или TYPENAME превышает ограничение длины XSD.',
      );
    }
    if (level.length > 10 || !_unsignedIntegerPattern.hasMatch(level)) {
      throw const FormatException(
        'Атрибут LEVEL должен содержать от 1 до 10 цифр.',
      );
    }
    if (!_unsignedIntegerPattern.hasMatch(operationTypeId)) {
      throw const FormatException(
        'Атрибут OPERTYPEID должен содержать целое число.',
      );
    }

    for (final field in ['PREVID', 'NEXTID']) {
      final value = attributes[field]?.trim();
      if (value != null &&
          value.isNotEmpty &&
          !_unsignedIntegerPattern.hasMatch(value)) {
        throw FormatException(
          'Атрибут $field должен содержать неотрицательное целое число.',
        );
      }
    }

    for (final entry in {'ISACTUAL': isActual, 'ISACTIVE': isActive}.entries) {
      if (entry.value != '0' && entry.value != '1') {
        throw FormatException(
          'Атрибут ${entry.key} должен быть равен 0 или 1.',
        );
      }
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

    return GarAddressObjectRecord._(
      Map<String, String>.unmodifiable(attributes),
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
