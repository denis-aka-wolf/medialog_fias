import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'update_contracts.dart';

/// Безопасно распаковывает официальный архив XSD-схем ГАР в отдельный каталог.
class GarSchemaArchiveProcessor {
  GarSchemaArchiveProcessor({
    this.maxEntries = 10000,
    this.maxFileBytes = 20 * 1024 * 1024,
    this.maxExtractedBytes = 200 * 1024 * 1024,
  }) {
    if (maxEntries <= 0 || maxFileBytes <= 0 || maxExtractedBytes <= 0) {
      throw ArgumentError('Лимиты распаковки должны быть больше нуля.');
    }
  }

  final int maxEntries;
  final int maxFileBytes;
  final int maxExtractedBytes;

  Future<GarSchemaArchiveResult> extract(
    DownloadedPackage package, {
    required Directory destination,
  }) async {
    final archiveFile = File(package.filePath);
    if (!await archiveFile.exists()) {
      throw const GarSchemaArchiveException('ZIP-архив XSD не найден.');
    }
    if (await archiveFile.length() != package.byteLength ||
        package.byteLength == 0) {
      throw const GarSchemaArchiveException(
        'Размер ZIP-архива XSD не совпадает с данными загрузки.',
      );
    }

    final expectedHash = package.sha256.trim().toLowerCase();
    if (!RegExp(r'^[a-f0-9]{64}
    if (await target.exists()) {
      final existing = await _countXsd(target);
      if (existing > 0) {
        return GarSchemaArchiveResult(
          directoryPath: target.path,
          xsdFileCount: existing,
        );
      }
      throw const GarSchemaArchiveException(
        'Каталог схем уже существует, но не содержит XSD-файлов.',
      );
    }

    final work = await destination.createTemp('.gar_schemas_');
    InputFileStream? input;
    try {
      input = InputFileStream(archiveFile.path);
      final archive = ZipDecoder().decodeStream(input, verify: true);
      if (archive.isEmpty || archive.length > maxEntries) {
        throw GarSchemaArchiveException(
          'Недопустимое количество элементов в ZIP XSD: ${archive.length}.',
        );
      }

      final root = p.normalize(p.absolute(work.path));
      final seen = <String>{};
      var extracted = 0;
      var xsdCount = 0;

      for (final entry in archive) {
        final relative = _safePath(entry.name);
        final outputPath = p.normalize(p.join(root, relative));
        if (!p.isWithin(root, outputPath)) {
          throw GarSchemaArchiveException(
            'Путь XSD выходит за пределы каталога: ${entry.name}',
          );
        }
        if (!seen.add(outputPath.toLowerCase())) {
          throw GarSchemaArchiveException(
            'В архиве повторяется путь: ${entry.name}',
          );
        }
        if (entry.isSymbolicLink) {
          throw GarSchemaArchiveException(
            'Символические ссылки в архиве XSD запрещены: ${entry.name}',
          );
        }

        if (!entry.isFile) {
          await Directory(outputPath).create(recursive: true);
          continue;
        }

        if (entry.size < 0 || entry.size > maxFileBytes) {
          throw GarSchemaArchiveException(
            'Недопустимый размер файла XSD: ${entry.name}',
          );
        }
        extracted += entry.size;
        if (extracted > maxExtractedBytes) {
          throw const GarSchemaArchiveException(
            'Распакованный архив XSD превышает установленный лимит.',
          );
        }

        final file = File(outputPath);
        await file.parent.create(recursive: true);
        final output = OutputFileStream(file.path);
        try {
          entry.writeContent(output);
        } finally {
          output.closeSync();
        }
        if (await file.length() != entry.size) {
          throw GarSchemaArchiveException(
            'Размер распакованного файла не совпадает с ZIP: ${entry.name}',
          );
        }
        if (p.extension(entry.name).toLowerCase() == '.xsd') {
          xsdCount++;
        }
      }

      if (xsdCount == 0) {
        throw const GarSchemaArchiveException(
          'В архиве не найдены файлы XSD.',
        );
      }

      final committed = await work.rename(target.path);
      return GarSchemaArchiveResult(
        directoryPath: committed.path,
        xsdFileCount: xsdCount,
      );
    } on GarSchemaArchiveException {
      if (await work.exists()) await work.delete(recursive: true);
      rethrow;
    } on ArchiveException catch (error) {
      if (await work.exists()) await work.delete(recursive: true);
      throw GarSchemaArchiveException(
        'Не удалось проверить или распаковать архив XSD: $error',
      );
    } catch (_) {
      if (await work.exists()) await work.delete(recursive: true);
      rethrow;
    } finally {
      input?.closeSync();
    }
  }

  static Future<int> _countXsd(Directory directory) async {
    var count = 0;
    await for (final entity in directory.list(recursive: true, followLinks: false)) {
      if (entity is File && p.extension(entity.path).toLowerCase() == '.xsd') {
        count++;
      }
    }
    return count;
  }

  static String _safePath(String raw) {
    if (raw.isEmpty ||
        raw.contains('\u0000') ||
        raw.startsWith('/') ||
        raw.startsWith(r'\\') ||
        RegExp(r'^[A-Za-z]:').hasMatch(raw)) {
      throw GarSchemaArchiveException('Недопустимый путь в ZIP XSD: $raw');
    }
    final normalized = raw.replaceAll('\\', '/');
    final segments = normalized.split('/');
    final checkedSegments = normalized.endsWith('/')
        ? segments.take(segments.length - 1)
        : segments;
    if (checkedSegments.any((part) =>
        part.isEmpty ||
        part == '.' ||
        part == '..' ||
        part.contains(':') ||
        part.endsWith('.') ||
        part.endsWith(' '))) {
      throw GarSchemaArchiveException('Недопустимый путь в ZIP XSD: $raw');
    }
    final result = p.posix.normalize(normalized);
    if (result == '.' || p.posix.isAbsolute(result)) {
      throw GarSchemaArchiveException('Недопустимый путь в ZIP XSD: $raw');
    }
    return result;
  }
}

class GarSchemaArchiveResult {
  const GarSchemaArchiveResult({
    required this.directoryPath,
    required this.xsdFileCount,
  });

  final String directoryPath;
  final int xsdFileCount;
}

class GarSchemaArchiveException implements Exception {
  const GarSchemaArchiveException(this.message);

  final String message;

  @override
  String toString() => message;
}
).hasMatch(expectedHash)) {
      throw const GarSchemaArchiveException('Некорректная SHA-256 архива XSD.');
    }
    final actualHash = (await sha256.bind(archiveFile.openRead()).first).toString();
    if (actualHash != expectedHash) {
      throw const GarSchemaArchiveException('Контрольная сумма ZIP-архива XSD изменилась после загрузки.');
    }

    await destination.create(recursive: true);
    final target = Directory(
      p.join(destination.path, 'gar_schemas_${expectedHash.substring(0, 16)}'),
    );
    if (await target.exists()) {
      final existing = await _countXsd(target);
      if (existing > 0) {
        return GarSchemaArchiveResult(
          directoryPath: target.path,
          xsdFileCount: existing,
        );
      }
      throw const GarSchemaArchiveException(
        'Каталог схем уже существует, но не содержит XSD-файлов.',
      );
    }

    final work = await destination.createTemp('.gar_schemas_');
    InputFileStream? input;
    try {
      input = InputFileStream(archiveFile.path);
      final archive = ZipDecoder().decodeStream(input, verify: true);
      if (archive.isEmpty || archive.length > maxEntries) {
        throw GarSchemaArchiveException(
          'Недопустимое количество элементов в ZIP XSD: ${archive.length}.',
        );
      }

      final root = p.normalize(p.absolute(work.path));
      final seen = <String>{};
      var extracted = 0;
      var xsdCount = 0;

      for (final entry in archive) {
        final relative = _safePath(entry.name);
        final outputPath = p.normalize(p.join(root, relative));
        if (!p.isWithin(root, outputPath)) {
          throw GarSchemaArchiveException(
            'Путь XSD выходит за пределы каталога: ${entry.name}',
          );
        }
        if (!seen.add(outputPath.toLowerCase())) {
          throw GarSchemaArchiveException(
            'В архиве повторяется путь: ${entry.name}',
          );
        }
        if (entry.isSymbolicLink) {
          throw GarSchemaArchiveException(
            'Символические ссылки в архиве XSD запрещены: ${entry.name}',
          );
        }

        if (!entry.isFile) {
          await Directory(outputPath).create(recursive: true);
          continue;
        }

        if (entry.size < 0 || entry.size > maxFileBytes) {
          throw GarSchemaArchiveException(
            'Недопустимый размер файла XSD: ${entry.name}',
          );
        }
        extracted += entry.size;
        if (extracted > maxExtractedBytes) {
          throw const GarSchemaArchiveException(
            'Распакованный архив XSD превышает установленный лимит.',
          );
        }

        final file = File(outputPath);
        await file.parent.create(recursive: true);
        final output = OutputFileStream(file.path);
        try {
          entry.writeContent(output);
        } finally {
          output.closeSync();
        }
        if (await file.length() != entry.size) {
          throw GarSchemaArchiveException(
            'Размер распакованного файла не совпадает с ZIP: ${entry.name}',
          );
        }
        if (p.extension(entry.name).toLowerCase() == '.xsd') {
          xsdCount++;
        }
      }

      if (xsdCount == 0) {
        throw const GarSchemaArchiveException(
          'В архиве не найдены файлы XSD.',
        );
      }

      final committed = await work.rename(target.path);
      return GarSchemaArchiveResult(
        directoryPath: committed.path,
        xsdFileCount: xsdCount,
      );
    } on GarSchemaArchiveException {
      if (await work.exists()) await work.delete(recursive: true);
      rethrow;
    } on ArchiveException catch (error) {
      if (await work.exists()) await work.delete(recursive: true);
      throw GarSchemaArchiveException(
        'Не удалось проверить или распаковать архив XSD: $error',
      );
    } catch (_) {
      if (await work.exists()) await work.delete(recursive: true);
      rethrow;
    } finally {
      input?.closeSync();
    }
  }

  static Future<int> _countXsd(Directory directory) async {
    var count = 0;
    await for (final entity in directory.list(recursive: true, followLinks: false)) {
      if (entity is File && p.extension(entity.path).toLowerCase() == '.xsd') {
        count++;
      }
    }
    return count;
  }

  static String _safePath(String raw) {
    if (raw.isEmpty ||
        raw.contains('\u0000') ||
        raw.startsWith('/') ||
        raw.startsWith(r'\\') ||
        RegExp(r'^[A-Za-z]:').hasMatch(raw)) {
      throw GarSchemaArchiveException('Недопустимый путь в ZIP XSD: $raw');
    }
    final normalized = raw.replaceAll('\\', '/');
    final segments = normalized.split('/');
    if (segments.any((part) =>
        part.isEmpty ||
        part == '.' ||
        part == '..' ||
        part.contains(':') ||
        part.endsWith('.') ||
        part.endsWith(' '))) {
      throw GarSchemaArchiveException('Недопустимый путь в ZIP XSD: $raw');
    }
    final result = p.posix.normalize(normalized);
    if (result == '.' || p.posix.isAbsolute(result)) {
      throw GarSchemaArchiveException('Недопустимый путь в ZIP XSD: $raw');
    }
    return result;
  }
}

class GarSchemaArchiveResult {
  const GarSchemaArchiveResult({
    required this.directoryPath,
    required this.xsdFileCount,
  });

  final String directoryPath;
  final int xsdFileCount;
}

class GarSchemaArchiveException implements Exception {
  const GarSchemaArchiveException(this.message);

  final String message;

  @override
  String toString() => message;
}
