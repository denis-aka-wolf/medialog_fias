import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart' show XmlException;
import 'package:xml/xml_events.dart';

import '../domain/fias_release.dart';
import 'gar_archive_version.dart';
import 'gar_package_manifest.dart';
import 'update_contracts.dart';

class _StagedXmlInspection {
  const _StagedXmlInspection({
    required this.rowCounts,
    required this.recordFiles,
    required this.recordFileSha256,
    required this.rootElementNames,
    required this.recordElementNames,
  });

  final Map<String, int> rowCounts;
  final Map<String, String> recordFiles;
  final Map<String, String> recordFileSha256;
  final Map<String, String> rootElementNames;
  final Map<String, String> recordElementNames;
}

/// Ошибка распаковки или подготовки архива ФИАС/ГАР.
class FiasPackageProcessingException implements Exception {
  const FiasPackageProcessingException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Распаковка ZIP и потоковая проверка XML в изолированном staging-каталоге.
/// Процессор не подключается к БД и не изменяет таблицы Medialog.
class FiasZipPackageProcessor implements FiasPackageProcessor {
  FiasZipPackageProcessor({
    required this.stagingDirectory,
    this.maxEntries = 100000,
    this.maxFileBytes = 4 * 1024 * 1024 * 1024,
    this.maxExtractedBytes = 30 * 1024 * 1024 * 1024,
  }) {
    if (maxEntries <= 0 || maxFileBytes <= 0 || maxExtractedBytes <= 0) {
      throw ArgumentError('Лимиты распаковки должны быть больше нуля.');
    }
  }

  final Directory stagingDirectory;
  final int maxEntries;
  final int maxFileBytes;
  final int maxExtractedBytes;

  @override
  Future<PreparedImport> prepare(
    FiasRelease release,
    DownloadedPackage package,
  ) async {
    final archiveFile = File(package.filePath);
    if (!await archiveFile.exists()) {
      throw const FiasPackageProcessingException(
        'Файл загруженного архива не найден.',
      );
    }
    final actualLength = await archiveFile.length();
    if (actualLength != package.byteLength || actualLength == 0) {
      throw const FiasPackageProcessingException(
        'Размер загруженного архива не совпадает с данными загрузки.',
      );
    }

    final expectedSha256 = package.sha256.trim().toLowerCase();
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(expectedSha256)) {
      throw const FiasPackageProcessingException(
        'Для архива не задана корректная контрольная сумма SHA-256.',
      );
    }
    final actualSha256 = (await sha256.bind(archiveFile.openRead()).first)
        .toString();
    if (actualSha256 != expectedSha256) {
      throw const FiasPackageProcessingException(
        'Контрольная сумма ZIP-архива изменилась после загрузки.',
      );
    }

    await stagingDirectory.create(recursive: true);
    final safeId = release.id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final workDirectory = await stagingDirectory.createTemp(
      'release_${safeId}_',
    );
    InputFileStream? input;

    try {
      input = InputFileStream(archiveFile.path);
      final archive = ZipDecoder().decodeStream(input, verify: true);
      if (archive.isEmpty) {
        throw const FiasPackageProcessingException(
          'ZIP-архив не содержит файлов.',
        );
      }
      if (archive.length > maxEntries) {
        throw FiasPackageProcessingException(
          'Количество элементов архива превышает лимит $maxEntries.',
        );
      }

      final root = p.normalize(p.absolute(workDirectory.path));
      final seenPaths = <String>{};
      var extractedBytes = 0;
      var xmlFiles = 0;

      for (final entry in archive) {
        final relativePath = _validateEntryPath(entry.name);
        final destinationPath = p.normalize(p.join(root, relativePath));
        if (!p.isWithin(root, destinationPath)) {
          throw FiasPackageProcessingException(
            'Элемент архива выходит за пределы staging-каталога: ${entry.name}',
          );
        }
        if (!seenPaths.add(destinationPath.toLowerCase())) {
          throw FiasPackageProcessingException(
            'В архиве обнаружены повторяющиеся пути: ${entry.name}',
          );
        }
        if (entry.isSymbolicLink) {
          throw FiasPackageProcessingException(
            'Символические ссылки в архиве запрещены: ${entry.name}',
          );
        }

        if (entry.isFile) {
          if (entry.size < 0 || entry.size > maxFileBytes) {
            throw FiasPackageProcessingException(
              'Недопустимый размер файла в архиве: ${entry.name}',
            );
          }
          extractedBytes += entry.size;
          if (extractedBytes > maxExtractedBytes) {
            throw FiasPackageProcessingException(
              'Суммарный размер распаковки превышает лимит '
              '$maxExtractedBytes байт.',
            );
          }

          final outputFile = File(destinationPath);
          await outputFile.parent.create(recursive: true);
          final output = OutputFileStream(outputFile.path);
          try {
            entry.writeContent(output);
          } finally {
            output.closeSync();
          }
          if (await outputFile.length() != entry.size) {
            throw FiasPackageProcessingException(
              'Фактический размер распакованного файла не совпадает с ZIP: '
              '${entry.name}',
            );
          }
          if (p.extension(entry.name).toLowerCase() == '.xml') {
            xmlFiles++;
          }
        } else {
          await Directory(destinationPath).create(recursive: true);
        }
      }

      if (xmlFiles == 0) {
        throw const FiasPackageProcessingException(
          'В ZIP-архиве не найдены XML-файлы ГАР.',
        );
      }

      // XML разбирается потоково: крупные файлы ГАР не загружаются целиком
      // в память. В rowCounts сохраняется число непосредственных записей
      // внутри корневого элемента каждого файла.
      final archiveVersion = await _readArchiveVersion(workDirectory);
      final inspection = await _stageXmlFiles(workDirectory);
      return PreparedImport(
        directoryPath: workDirectory.path,
        release: release,
        rowCounts: inspection.rowCounts,
        recordFiles: inspection.recordFiles,
        recordFileSha256: inspection.recordFileSha256,
        rootElementNames: inspection.rootElementNames,
        recordElementNames: inspection.recordElementNames,
        archiveVersion: archiveVersion,
        archiveSha256: package.sha256,
        manifest: GarPackageManifest.inspect(
          release: release,
          rowCounts: inspection.rowCounts,
          rootElementNames: inspection.rootElementNames,
          recordElementNames: inspection.recordElementNames,
        ),
      );
    } on FiasPackageProcessingException {
      await workDirectory.delete(recursive: true);
      rethrow;
    } on ArchiveException catch (error) {
      await workDirectory.delete(recursive: true);
      throw FiasPackageProcessingException(
        'Не удалось проверить или распаковать ZIP-архив: $error',
      );
    } on XmlException catch (error) {
      await workDirectory.delete(recursive: true);
      throw FiasPackageProcessingException(
        'XML-файл ГАР не прошёл структурную проверку: $error',
      );
    } on FormatException catch (error) {
      await workDirectory.delete(recursive: true);
      throw FiasPackageProcessingException(
        'Не удалось декодировать XML-файл ГАР как UTF-8: $error',
      );
    } catch (_) {
      await workDirectory.delete(recursive: true);
      rethrow;
    } finally {
      input?.closeSync();
    }
  }

  @override
  Future<ImportValidation> validate(PreparedImport prepared) async {
    final directory = Directory(prepared.directoryPath);
    if (!await directory.exists()) {
      return const ImportValidation(
        isValid: false,
        errors: ['Каталог подготовленных данных не найден.'],
      );
    }

    final actualXmlFiles = <String>{};
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is Link) {
        return const ImportValidation(
          isValid: false,
          errors: ['В staging-каталоге обнаружена символическая ссылка.'],
        );
      }
      if (entity is File && p.extension(entity.path).toLowerCase() == '.xml') {
        actualXmlFiles.add(_portableRelativePath(entity.path, directory.path));
      }
    }

    if (actualXmlFiles.isEmpty) {
      return const ImportValidation(
        isValid: false,
        errors: ['В подготовленном каталоге отсутствуют XML-файлы.'],
      );
    }

    final inspectedXmlFiles = prepared.rowCounts.keys.toSet();
    if (actualXmlFiles.length != inspectedXmlFiles.length ||
        !actualXmlFiles.containsAll(inspectedXmlFiles)) {
      return const ImportValidation(
        isValid: false,
        errors: [
          'Состав XML-файлов изменился после структурной проверки архива.',
        ],
      );
    }

    if (!prepared.recordFiles.keys.toSet().containsAll(inspectedXmlFiles) ||
        prepared.recordFiles.length != inspectedXmlFiles.length ||
        !prepared.recordFileSha256.keys.toSet().containsAll(
          inspectedXmlFiles,
        ) ||
        prepared.recordFileSha256.length != inspectedXmlFiles.length) {
      return const ImportValidation(
        isValid: false,
        errors: ['Набор подготовленных файлов записей неполон или изменён.'],
      );
    }

    final root = p.normalize(p.absolute(directory.path));
    for (final entry in prepared.recordFiles.entries) {
      final recordPath = p.normalize(
        p.absolute(p.join(directory.path, entry.value)),
      );
      if (!p.isWithin(root, recordPath)) {
        return const ImportValidation(
          isValid: false,
          errors: ['Путь файла подготовленных записей выходит за staging.'],
        );
      }
      if (await FileSystemEntity.type(recordPath, followLinks: false) !=
          FileSystemEntityType.file) {
        return const ImportValidation(
          isValid: false,
          errors: ['Файл подготовленных записей отсутствует или небезопасен.'],
        );
      }
      final actualHash = (await sha256.bind(File(recordPath).openRead()).first)
          .toString();
      if (actualHash != prepared.recordFileSha256[entry.key]) {
        return const ImportValidation(
          isValid: false,
          errors: ['Файл подготовленных записей изменился после подготовки.'],
        );
      }
    }

    final manifest = prepared.manifest;
    if (manifest == null) {
      return const ImportValidation(
        isValid: false,
        errors: ['Для подготовленного архива отсутствует манифест ГАР.'],
      );
    }
    if (!manifest.isValid) {
      return ImportValidation(
        isValid: false,
        errors: manifest.errors,
        warnings: manifest.warnings,
      );
    }

    return ImportValidation(
      isValid: true,
      errors: const [],
      warnings: [
        if (prepared.archiveVersion == null) 'В корне архива отсутствует version.txt; версия пакета не подтверждена.',
        if (prepared.archiveVersion != null &&
            !prepared.archiveVersion!.hasSameDateAs(
              prepared.release.publishedAt,
            ))
          'Дата version.txt (${prepared.archiveVersion!.asOfDate.toIso8601String().substring(0, 10)}) '
              'не совпадает с датой каталога ФНС '
              '(${prepared.release.publishedAt.toIso8601String().substring(0, 10)}).',
        if (prepared.archiveVersion != null)
          'Версия архива: ${prepared.archiveVersion!.label}, дата данных: '
              '${prepared.archiveVersion!.asOfDate.toIso8601String().substring(0, 10)}.',
        'XML разобран потоково; атрибуты записей сохранены в JSONL staging. '
            'Сопоставление полей с таблицами Medialog, XSD и межфайловые '
            'ссылки пока не проверяются.',
        ...manifest.warnings,
      ],
    );
  }

  static String _portableRelativePath(String entityPath, String rootPath) =>
      p.relative(entityPath, from: rootPath).replaceAll('\\', '/');

  Future<GarArchiveVersion?> _readArchiveVersion(Directory directory) async {
    File? versionFile;
    await for (final entity in directory.list(followLinks: false)) {
      if (p.basename(entity.path).toLowerCase() == 'version.txt') {
        if (entity is Link || entity is! File) {
          throw const FiasPackageProcessingException(
            'Корневой version.txt не является обычным файлом.',
          );
        }
        versionFile = entity;
        break;
      }
    }

    if (versionFile == null) return null;
    final length = await versionFile.length();
    if (length == 0 || length > 4096) {
      throw const FiasPackageProcessingException(
        'Размер version.txt должен быть от 1 до 4096 байт.',
      );
    }

    try {
      final source = utf8.decode(await versionFile.readAsBytes());
      return GarArchiveVersion.parse(source);
    } on FormatException catch (error) {
      throw FiasPackageProcessingException(
        'Не удалось прочитать версию архива из version.txt: $error',
      );
    }
  }

  Future<_StagedXmlInspection> _stageXmlFiles(Directory directory) async {
    final rowCounts = <String, int>{};
    final recordFiles = <String, String>{};
    final recordFileSha256 = <String, String>{};
    final rootElementNames = <String, String>{};
    final recordElementNames = <String, String>{};

    await for (final entity in directory.list(recursive: true)) {
      if (entity is! File || p.extension(entity.path).toLowerCase() != '.xml') {
        continue;
      }

      final relativePath = _portableRelativePath(entity.path, directory.path);
      final recordRelativePath = '$relativePath.records.jsonl';
      final recordFile = File(p.join(directory.path, recordRelativePath));
      if (await recordFile.exists()) {
        throw FiasPackageProcessingException(
          'Путь для служебного JSONL-файла уже занят в архиве: '
          '$recordRelativePath',
        );
      }
      await recordFile.parent.create(recursive: true);

      var depth = 0;
      var rootName = '';
      var recordName = '';
      var recordCount = 0;
      IOSink? sink;

      try {
        sink = recordFile.openWrite();
        await for (final batch
            in entity
                .openRead()
                .transform(utf8.decoder)
                .toXmlEvents(validateDocument: true, validateNesting: true)) {
          for (final event in batch) {
            if (event is XmlStartElementEvent) {
              if (depth == 0) {
                rootName = event.localName;
              } else if (depth == 1) {
                if (recordName.isEmpty) {
                  recordName = event.localName;
                } else if (recordName != event.localName) {
                  throw FiasPackageProcessingException(
                    'XML-файл содержит разные типы записей верхнего уровня: '
                    '$relativePath ($recordName, ${event.localName}).',
                  );
                }

                final attributes = <String, String>{
                  for (final attribute in event.attributes)
                    attribute.localName: attribute.value,
                };
                sink.writeln(jsonEncode(attributes));
                recordCount++;
              }
              if (!event.isSelfClosing) {
                depth++;
              }
            } else if (event is XmlEndElementEvent) {
              depth--;
            }
          }
        }
        await sink.flush();
        await sink.close();
        sink = null;
      } finally {
        await sink?.close();
      }

      if (rootName.isEmpty) {
        throw FiasPackageProcessingException(
          'XML-файл не содержит корневого элемента: $relativePath',
        );
      }

      rowCounts[relativePath] = recordCount;
      recordFiles[relativePath] = recordRelativePath;
      rootElementNames[relativePath] = rootName;
      recordElementNames[relativePath] = recordName;
      recordFileSha256[relativePath] =
          (await sha256.bind(recordFile.openRead()).first).toString();
    }

    return _StagedXmlInspection(
      rowCounts: rowCounts,
      recordFiles: recordFiles,
      recordFileSha256: recordFileSha256,
      rootElementNames: rootElementNames,
      recordElementNames: recordElementNames,
    );
  }

  static String _validateEntryPath(String rawPath) {
    if (rawPath.isEmpty ||
        rawPath.contains('\u0000') ||
        rawPath.startsWith('/') ||
        rawPath.startsWith(r'\\') ||
        RegExp(r'^[A-Za-z]:').hasMatch(rawPath)) {
      throw FiasPackageProcessingException(
        'Недопустимый путь элемента ZIP: $rawPath',
      );
    }

    final normalizedSeparators = rawPath.replaceAll('\\', '/');
    final segments = normalizedSeparators.split('/');
    final hasWindowsUnsafeSegment = segments.any((segment) {
      final trimmedName = segment.toUpperCase().replaceFirst(
        RegExp(r'[. ]+$'),
        '',
      );
      final deviceName = trimmedName.split('.').first;

      return segment.contains(':') ||
          segment.endsWith('.') ||
          segment.endsWith(' ') ||
          RegExp(r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$').hasMatch(deviceName);
    });

    if (hasWindowsUnsafeSegment ||
        segments.any((segment) => segment == '..' || segment == '.')) {
      throw FiasPackageProcessingException(
        'Путь элемента ZIP содержит запрещённый сегмент: $rawPath',
      );
    }

    final normalized = p.normalize(normalizedSeparators);
    if (normalized == '.' || p.isAbsolute(normalized)) {
      throw FiasPackageProcessingException(
        'Недопустимый путь элемента ZIP: $rawPath',
      );
    }
    return normalized;
  }
}
