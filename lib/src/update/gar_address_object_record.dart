/// Нормализованная запись объекта адреса из GAR/AS_ADDR_OBJ.XML.
///
/// Значения идентификаторов остаются строками исходного XML до отдельной
/// проверки диапазонов и соответствия типам столбцов SQL Server.
class GarAddressObjectRecord {
  GarAddressObjectRecord._(this.attributes);

  final Map<String, String> attributes;

  String get recordId => attributes['ID']!;
  String get objectId => attributes['OBJECTID']!;
  String get objectGuid => attributes['OBJECTGUID']!;
  String get name => attributes['NAME']!;
  String get typeName => attributes['TYPENAME']!;
  String get level => attributes['LEVEL']!;
  String get operationTypeId => attributes['OPERTYPEID']!;

  String? get changeId => _optional('CHANGEID');
  String? get previousObjectId => _optional('PREVID');
  String? get nextObjectId => _optional('NEXTID');
  String? get updateDate => _optional('UPDATEDATE');
  String? get startDate => _optional('STARTDATE');
  String? get endDate => _optional('ENDDATE');
  String? get isActual => _optional('ISACTUAL');
  String? get isActive => _optional('ISACTIVE');

  String? _optional(String key) {
    final value = attributes[key]?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  /// Создаёт запись из атрибутов элемента OBJECT.
  ///
  /// Бросает [FormatException], если отсутствуют обязательные поля или
  /// нарушен формат идентификаторов/классификационных кодов.
  factory GarAddressObjectRecord.parse(Map<String, String> source) {
    final attributes = <String, String>{
      for (final entry in source.entries)
        entry.key.toUpperCase(): entry.value,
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
    if (!RegExp(r'^[0-9]+

    final objectGuid = requiredValue('OBJECTGUID');
    if (!RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
      r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    ).hasMatch(objectGuid)) {
      throw const FormatException(
        'Атрибут OBJECTGUID должен содержать GUID.',
      );
    }

    requiredValue('NAME');
    requiredValue('TYPENAME');

    for (final field in ['LEVEL', 'OPERTYPEID']) {
      final value = requiredValue(field);
      if (!RegExp(r'^[0-9]+$').hasMatch(value)) {
        throw FormatException(
          'Атрибут $field должен содержать неотрицательное целое число.',
        );
      }
    }

    for (final field in ['CHANGEID', 'PREVID', 'NEXTID', 'ISACTUAL', 'ISACTIVE']) {
      final value = attributes[field]?.trim();
      if (value != null &&
          value.isNotEmpty &&
          !RegExp(r'^[0-9]+$').hasMatch(value)) {
        throw FormatException(
          'Атрибут $field должен содержать неотрицательное целое число.',
        );
      }
    }

    for (final field in ['UPDATEDATE', 'STARTDATE', 'ENDDATE']) {
      final value = attributes[field]?.trim();
      if (value != null &&
          value.isNotEmpty &&
          DateTime.tryParse(value) == null) {
        throw FormatException(
          'Атрибут $field содержит некорректную дату: $value.',
        );
      }
    }

    return GarAddressObjectRecord._(
      Map<String, String>.unmodifiable(attributes),
    );
  }
}
).hasMatch(recordId)) {
      throw const FormatException(
        'Атрибут ID должен содержать целочисленный идентификатор записи.',
      );
    }

    final objectId = requiredValue('OBJECTID');
    if (!RegExp(r'^[0-9]+

    final objectGuid = requiredValue('OBJECTGUID');
    if (!RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
      r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    ).hasMatch(objectGuid)) {
      throw const FormatException(
        'Атрибут OBJECTGUID должен содержать GUID.',
      );
    }

    requiredValue('NAME');
    requiredValue('TYPENAME');

    for (final field in ['LEVEL', 'OPERTYPEID']) {
      final value = requiredValue(field);
      if (!RegExp(r'^[0-9]+$').hasMatch(value)) {
        throw FormatException(
          'Атрибут $field должен содержать неотрицательное целое число.',
        );
      }
    }

    for (final field in ['CHANGEID', 'PREVID', 'NEXTID', 'ISACTUAL', 'ISACTIVE']) {
      final value = attributes[field]?.trim();
      if (value != null &&
          value.isNotEmpty &&
          !RegExp(r'^[0-9]+$').hasMatch(value)) {
        throw FormatException(
          'Атрибут $field должен содержать неотрицательное целое число.',
        );
      }
    }

    for (final field in ['UPDATEDATE', 'STARTDATE', 'ENDDATE']) {
      final value = attributes[field]?.trim();
      if (value != null &&
          value.isNotEmpty &&
          DateTime.tryParse(value) == null) {
        throw FormatException(
          'Атрибут $field содержит некорректную дату: $value.',
        );
      }
    }

    return GarAddressObjectRecord._(
      Map<String, String>.unmodifiable(attributes),
    );
  }
}
).hasMatch(objectId)) {
      throw const FormatException(
        'Атрибут OBJECTID должен содержать целочисленный идентификатор объекта.',
      );
    }

    final objectGuid = requiredValue('OBJECTGUID');
    if (!RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
      r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    ).hasMatch(objectGuid)) {
      throw const FormatException(
        'Атрибут OBJECTGUID должен содержать GUID.',
      );
    }

    requiredValue('NAME');
    requiredValue('TYPENAME');

    for (final field in ['LEVEL', 'OPERTYPEID']) {
      final value = requiredValue(field);
      if (!RegExp(r'^[0-9]+$').hasMatch(value)) {
        throw FormatException(
          'Атрибут $field должен содержать неотрицательное целое число.',
        );
      }
    }

    for (final field in ['CHANGEID', 'PREVID', 'NEXTID', 'ISACTUAL', 'ISACTIVE']) {
      final value = attributes[field]?.trim();
      if (value != null &&
          value.isNotEmpty &&
          !RegExp(r'^[0-9]+$').hasMatch(value)) {
        throw FormatException(
          'Атрибут $field должен содержать неотрицательное целое число.',
        );
      }
    }

    for (final field in ['UPDATEDATE', 'STARTDATE', 'ENDDATE']) {
      final value = attributes[field]?.trim();
      if (value != null &&
          value.isNotEmpty &&
          DateTime.tryParse(value) == null) {
        throw FormatException(
          'Атрибут $field содержит некорректную дату: $value.',
        );
      }
    }

    return GarAddressObjectRecord._(
      Map<String, String>.unmodifiable(attributes),
    );
  }
}
