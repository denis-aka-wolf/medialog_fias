import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'gar_address_object_record.dart';
import 'gar_administrative_hierarchy_record.dart';
import 'gar_municipal_hierarchy_record.dart';
import 'update_contracts.dart';

/// Потоковое чтение и типизация JSONL-записей подготовленного выпуска ГАР.
///
/// Файлы одного набора могут быть разделены на несколько XML. Читатель
/// обрабатывает каждый найденный файл последовательно, не объединяя их в RAM.
class GarStagingReader {
  const GarStagingReader();

  Stream<GarAddressObjectRecord> readAddressObjects(
    PreparedImport prepared,
  ) async* {
    final xmlPaths = _findXmlPaths(prepared, _isAddressObjectFile);
    for (final xmlPath in xmlPaths) {
      _validateXmlShape(
        prepared,
        xmlPath,
        expectedRoot: 'ADDRESSOBJECTS',
        expectedRecord: 'OBJECT',
      );
      await for (final row in _readRows(prepared, xmlPath)) {
        try {
          yield GarAddressObjectRecord.parse(row.attributes);
        } on FormatException catch (error) {
          throw FormatException(
            '${p.basename(xmlPath)}, строка ${row.lineNumber}: '
            '${error.message}',
          );
        }
      }
    }
  }

  Stream<GarAdministrativeHierarchyRecord> readAdministrativeHierarchy(
    PreparedImport prepared,
  ) async* {
    final xmlPaths = _findXmlPaths(
      prepared,
      _isAdministrativeHierarchyFile,
      required: false,
    );
    for (final xmlPath in xmlPaths) {
      _validateXmlShape(
        prepared,
        xmlPath,
        expectedRoot: 'ITEMS',
        expectedRecord: 'ITEM',
      );
      await for (final row in _readRows(prepared, xmlPath)) {
        try {
          yield GarAdministrativeHierarchyRecord.parse(row.attributes);
        } on FormatException catch (error) {
          throw FormatException(
            '${p.basename(xmlPath)}, строка ${row.lineNumber}: '
            '${error.message}',
          );
        }
      }
    }
  }

  Stream<GarMunicipalHierarchyRecord> readMunicipalHierarchy(
    PreparedImport prepared,
  ) async* {
    final xmlPaths = _findXmlPaths(
      prepared,
      _isMunicipalHierarchyFile,
      required: false,
    );
    for (final xmlPath in xmlPaths) {
      _validateXmlShape(
        prepared,
        xmlPath,
        expectedRoot: 'ITEMS',
        expectedRecord: 'ITEM',
      );
      await for (final row in _readRows(prepared, xmlPath)) {
        try {
          yield GarMunicipalHierarchyRecord.parse(row.attributes);
        } on FormatException catch (error) {
          throw FormatException(
            '${p.basename(xmlPath)}, строка ${row.lineNumber}: '
            '${error.message}',
          );
        }
      }
    }
  }

  Stream<_StagedRecord> _readRows(
    PreparedImport prepared,
    String xmlPath,
  ) async* {
    final fileName = p.basename(xmlPath);
    final recordRelativePath = prepared.recordFiles[xmlPath];
    if (recordRelativePath == null || recordRelativePath.isEmpty) {
      throw FormatException('Для $fileName не создан JSONL-файл в staging.');
    }

    final root = p.normalize(p.absolute(prepared.directoryPath));
    final recordPath = p.normalize(
      p.absolute(p.join(prepared.directoryPath, recordRelativePath)),
    );
    if (!p.isWithin(root, recordPath)) {
      throw const FormatException(
        'Путь JSONL-файла выходит за пределы staging-каталога.',
      );
    }

    if (await FileSystemEntity.type(recordPath, followLinks: false) !=
        FileSystemEntityType.file) {
      throw FormatException(
        'JSONL-файл для $fileName отсутствует или небезопасен.',
      );
    }

    final expectedHash = prepared.recordFileSha256[xmlPath];
    if (expectedHash == null || expectedHash.isEmpty) {
      throw FormatException('Для JSONL-файла $fileName отсутствует SHA-256.');
    }
    final actualHash = (await sha256.bind(File(recordPath).openRead()).first)
        .toString();
    if (actualHash != expectedHash) {
      throw FormatException(
        'Контрольная сумма JSONL-файла $fileName не совпадает.',
      );
    }

    final expectedRows = prepared.rowCounts[xmlPath];
    if (expectedRows == null) {
      throw FormatException(
        'Для $fileName отсутствует ожидаемое количество записей.',
      );
    }

    var lineNumber = 0;
    await for (final line in File(
      recordPath,
    ).openRead().transform(utf8.decoder).transform(const LineSplitter())) {
      lineNumber++;
      if (line.trim().isEmpty) {
        throw FormatException(
          'Пустая строка в JSONL-файле $fileName, строка $lineNumber.',
        );
      }

      final Object? decoded;
      try {
        decoded = jsonDecode(line);
      } on FormatException catch (error) {
        throw FormatException(
          'Повреждён JSONL-файл $fileName, строка $lineNumber: '
          '${error.message}',
        );
      }

      if (decoded is! Map<String, dynamic>) {
        throw FormatException(
          'Строка $lineNumber файла $fileName должна содержать JSON-объект.',
        );
      }

      final attributes = <String, String>{};
      for (final entry in decoded.entries) {
        if (entry.value is! String) {
          throw FormatException(
            'Атрибут ${entry.key} в $fileName, строка $lineNumber, '
            'должен быть строкой.',
          );
        }
        attributes[entry.key] = entry.value as String;
      }

      yield _StagedRecord(lineNumber, attributes);
    }

    if (lineNumber != expectedRows) {
      throw FormatException(
        'Количество записей в $fileName изменилось: ожидалось '
        '$expectedRows, прочитано $lineNumber.',
      );
    }
  }

  void _validateXmlShape(
    PreparedImport prepared,
    String xmlPath, {
    required String expectedRoot,
    required String expectedRecord,
  }) {
    final actualRoot = prepared.rootElementNames[xmlPath]?.toUpperCase();
    final expectedRows = prepared.rowCounts[xmlPath] ?? 0;
    final actualRecord = prepared.recordElementNames[xmlPath]?.toUpperCase();

    if (actualRoot != expectedRoot) {
      throw FormatException(
        'Ожидался корневой элемент $expectedRoot в ${p.basename(xmlPath)}, '
        'получен: ${actualRoot ?? 'неизвестно'}.',
      );
    }
    if (expectedRows > 0 && actualRecord != expectedRecord) {
      throw FormatException(
        'Ожидался элемент записи $expectedRecord в '
        '${p.basename(xmlPath)}, получен: ${actualRecord ?? 'неизвестно'}.',
      );
    }
  }

  List<String> _findXmlPaths(
    PreparedImport prepared,
    bool Function(String baseName) matches, {
    bool required = true,
  }) {
    final matchesFound =
        prepared.recordFiles.keys
            .where((path) => matches(p.basename(path).toUpperCase()))
            .toList(growable: false)
          ..sort();
    if (required && matchesFound.isEmpty) {
      throw const FormatException(
        'В подготовленном выпуске не найден обязательный XML-набор ГАР.',
      );
    }
    return matchesFound;
  }

  bool _isAddressObjectFile(String name) =>
      name == 'AS_ADDR_OBJ.XML' ||
      RegExp(r'^AS_ADDR_OBJ_[0-9]{8}_').hasMatch(name);

  bool _isAdministrativeHierarchyFile(String name) =>
      name == 'AS_ADM_HIERARCHY.XML' ||
      RegExp(r'^AS_ADM[.]HIERARCHY_[0-9]{8}_').hasMatch(name) ||
      RegExp(r'^AS_ADM_HIERARCHY_[0-9]{8}_').hasMatch(name);

  bool _isMunicipalHierarchyFile(String name) =>
      name == 'AS_MUN_HIERARCHY.XML' ||
      RegExp(r'^AS_MUN[.]HIERARCHY_[0-9]{8}_').hasMatch(name) ||
      RegExp(r'^AS_MUN_HIERARCHY_[0-9]{8}_').hasMatch(name);
}

class _StagedRecord {
  const _StagedRecord(this.lineNumber, this.attributes);

  final int lineNumber;
  final Map<String, String> attributes;
}
