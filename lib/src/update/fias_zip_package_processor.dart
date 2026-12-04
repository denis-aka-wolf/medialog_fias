import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../domain/fias_release.dart';
import 'update_contracts.dart';

/// Ошибка распаковки или подготовки архива ФИАС/ГАР.
class FiasPackageProcessingException implements Exception {
  const FiasPackageProcessingException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Распаковка ZIP в изолированный staging-каталог без обращения к БД.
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
    if (!RegExp(r'^[a-f0-9]{64}
    final safeId = release.id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final workDirectory = await stagingDirectory.createTemp(
      'release_${safeId}_',
    );
    final input = InputFileStream(archiveFile.path);

    try {
      final archive = ZipDecoder().decodeStream(input, verify: true);
      if (archive.length == 0) {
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
      return PreparedImport(
        directoryPath: workDirectory.path,
        release: release,
        rowCounts: const {},
      );
    } on FiasPackageProcessingException {
      await workDirectory.delete(recursive: true);
      rethrow;
    } on ArchiveException catch (error) {
      await workDirectory.delete(recursive: true);
      throw FiasPackageProcessingException(
        'Не удалось проверить или распаковать ZIP-архив: $error',
      );
    } catch (_) {
      await workDirectory.delete(recursive: true);
      rethrow;
    } finally {
      input.closeSync();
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
    var xmlFiles = 0;
    await for (final entity in directory.list(recursive: true)) {
      if (entity is File && p.extension(entity.path).toLowerCase() == '.xml') {
        xmlFiles++;
      }
    }
    if (xmlFiles == 0) {
      return const ImportValidation(
        isValid: false,
        errors: ['В подготовленном каталоге отсутствуют XML-файлы.'],
      );
    }
    return const ImportValidation(
      isValid: true,
      errors: [],
      warnings: [
        'XML распакованы, но содержимое XML и межфайловые ссылки ещё не проверены.',
      ],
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
).hasMatch(expectedSha256)) {
      throw const FiasPackageProcessingException(
        'Для архива не задана корректная контрольная сумма SHA-256.',
      );
    }
    final actualSha256 =
        (await sha256.bind(archiveFile.openRead()).first).toString();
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
    final input = InputFileStream(archiveFile.path);

    try {
      final archive = ZipDecoder().decodeStream(input, verify: true);
      if (archive.length == 0) {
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
      return PreparedImport(
        directoryPath: workDirectory.path,
        release: release,
        rowCounts: const {},
      );
    } on FiasPackageProcessingException {
      await workDirectory.delete(recursive: true);
      rethrow;
    } on ArchiveException catch (error) {
      await workDirectory.delete(recursive: true);
      throw FiasPackageProcessingException(
        'Не удалось проверить или распаковать ZIP-архив: $error',
      );
    } catch (_) {
      await workDirectory.delete(recursive: true);
      rethrow;
    } finally {
      input.closeSync();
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
    var xmlFiles = 0;
    await for (final entity in directory.list(recursive: true)) {
      if (entity is File && p.extension(entity.path).toLowerCase() == '.xml') {
        xmlFiles++;
      }
    }
    if (xmlFiles == 0) {
      return const ImportValidation(
        isValid: false,
        errors: ['В подготовленном каталоге отсутствуют XML-файлы.'],
      );
    }
    return const ImportValidation(
      isValid: true,
      errors: [],
      warnings: [
        'XML распакованы, но содержимое XML и межфайловые ссылки ещё не проверены.',
      ],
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
