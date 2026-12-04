import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'update_contracts.dart';
import 'gar_address_object_record.dart';
import 'gar_administrative_hierarchy_record.dart';

/// Потоковое чтение и типизация JSONL-записей подготовленного выпуска ГАР.
///
/// Читатель не подключается к БД. До чтения вызывающая сторона должна
/// выполнить FiasPackageProcessor.validate для того же PreparedImport.
class GarStagingReader {
  const GarStagingReader();

  Stream<GarAddressObjectRecord> readAddressObjects(
    PreparedImport prepared,
  ) async* {
    _validateXmlShape(
      prepared,
      'AS_ADDR_OBJ.XML',
      expectedRoot: 'ADDRESSOBJECTS',
      expectedRecord: 'OBJECT',
    );
    await for (final row in _readRows(prepared, 'AS_ADDR_OBJ.XML')) {
      try {
        yield GarAddressObjectRecord.parse(row.attributes);
      } on FormatException catch (error) {
        throw FormatException(
          'AS_ADDR_OBJ.XML, строка ' +
              row.lineNumber.toString() +
              ': ' +
              error.message,
        );
      }
    }
  }

  Stream<GarAdministrativeHierarchyRecord> readAdministrativeHierarchy(
    PreparedImport prepared,
  ) async* {
    await for (final row in _readRows(prepared, 'AS_ADM_HIERARCHY.XML')) {
      try {
        yield GarAdministrativeHierarchyRecord.parse(row.attributes);
      } on FormatException catch (error) {
        throw FormatException(
          'AS_ADM_HIERARCHY.XML, строка ' +
              row.lineNumber.toString() +
              ': ' +
              error.message,
        );
      }
    }
  }

  Stream<_StagedRecord> _readRows(
    PreparedImport prepared,
    String expectedFileName,
  ) async* {
    final xmlPath = _findXmlPath(prepared, expectedFileName);
    final recordRelativePath = prepared.recordFiles[xmlPath];
    if (recordRelativePath == null || recordRelativePath.isEmpty) {
      throw FormatException(
        'Для $expectedFileName не создан JSONL-файл в staging.',
      );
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
        'JSONL-файл для $expectedFileName отсутствует или небезопасен.',
      );
    }

    final expectedHash = prepared.recordFileSha256[xmlPath];
    if (expectedHash == null || expectedHash.isEmpty) {
      throw FormatException(
        'Для JSONL-файла $expectedFileName отсутствует SHA-256.',
      );
    }
    final actualHash = (await sha256.bind(File(recordPath).openRead()).first)
        .toString();
    if (actualHash != expectedHash) {
      throw FormatException(
        'Контрольная сумма JSONL-файла $expectedFileName не совпадает.',
      );
    }

    final expectedRows = prepared.rowCounts[xmlPath];
    if (expectedRows == null) {
      throw FormatException(
        'Для $expectedFileName отсутствует ожидаемое количество записей.',
      );
    }

    var lineNumber = 0;
    await for (final line in File(recordPath)
        .openRead()
        .transform(utf8.decoder)
        .transform(const LineSplitter())) {
      lineNumber++;
      if (line.trim().isEmpty) {
        throw FormatException(
          'Пустая строка в JSONL-файле $expectedFileName, строка ' +
              lineNumber.toString() +
              '.',
        );
      }

      final Object? decoded;
      try {
        decoded = jsonDecode(line);
      } on FormatException catch (error) {
        throw FormatException(
          'Повреждён JSONL-файл $expectedFileName, строка ' +
              lineNumber.toString() +
              ': ' +
              error.message,
        );
      }

      if (decoded is! Map<String, dynamic>) {
        throw FormatException(
          'Строка ' +
              lineNumber.toString() +
              ' файла $expectedFileName должна содержать JSON-объект.',
        );
      }

      final attributes = <String, String>{};
      for (final entry in decoded.entries) {
        if (entry.value is! String) {
          throw FormatException(
            'Атрибут ' +
                entry.key +
                ' в $expectedFileName, строка ' +
                lineNumber.toString() +
                ', должен быть строкой.',
          );
        }
        attributes[entry.key] = entry.value as String;
      }

      yield _StagedRecord(lineNumber, attributes);
    }

    if (lineNumber != expectedRows) {
      throw FormatException(
        'Количество записей в $expectedFileName изменилось: ожидалось ' +
            expectedRows.toString() +
            ', прочитано ' +
            lineNumber.toString() +
            '.',
      );
    }
  }

  void _validateXmlShape(
    PreparedImport prepared,
    String fileName, {
    required String expectedRoot,
    required String expectedRecord,
  }) {
    final xmlPath = _findXmlPath(prepared, fileName);
    final actualRoot = prepared.rootElementNames[xmlPath]?.toUpperCase();
    final expectedRows = prepared.rowCounts[xmlPath] ?? 0;
    final actualRecord = prepared.recordElementNames[xmlPath]?.toUpperCase();

    if (actualRoot != expectedRoot) {
      throw FormatException(
        'Ожидался корневой элемент $expectedRoot в $fileName, '
        'получен: ${actualRoot ?? 'неизвестно'}.',
      );
    }
    if (expectedRows > 0 && actualRecord != expectedRecord) {
      throw FormatException(
        'Ожидался элемент записи $expectedRecord в $fileName, '
        'получен: ${actualRecord ?? 'неизвестно'}.',
      );
    }
  }

  String _findXmlPath(PreparedImport prepared, String expectedFileName) {
    final matches = prepared.recordFiles.keys
        .where(
          (path) => p.basename(path).toUpperCase() == expectedFileName,
        )
        .toList(growable: false);
    if (matches.length != 1) {
      throw FormatException(
        'В подготовленном выпуске должен быть ровно один файл ' +
            expectedFileName +
            ', найдено: ' +
            matches.length.toString() +
            '.',
      );
    }
    return matches.single;
  }
}

class _StagedRecord {
  const _StagedRecord(this.lineNumber, this.attributes);

  final int lineNumber;
  final Map<String, String> attributes;
}
