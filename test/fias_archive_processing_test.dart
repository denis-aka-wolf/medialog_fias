import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('FiasZipPackageProcessor', () {
    late Directory temporaryDirectory;
    late Directory archiveDirectory;
    late Directory stagingDirectory;
    late FiasRelease release;

    setUp(() async {
      temporaryDirectory =
          await Directory.systemTemp.createTemp('fias_processor_test_');
      archiveDirectory = Directory('${temporaryDirectory.path}/archives');
      stagingDirectory = Directory('${temporaryDirectory.path}/staging');
      await archiveDirectory.create();
      release = FiasRelease(
        id: 'test-release',
        version: '04.12.2026',
        publishedAt: DateTime.utc(2026, 12, 4),
        downloadUri: Uri.https('fias.nalog.ru', '/test.zip'),
        isDelta: false,
      );
    });

    tearDown(() async {
      if (await temporaryDirectory.exists()) {
        await temporaryDirectory.delete(recursive: true);
      }
    });

    test('распаковывает XML в отдельный staging-каталог', () async {
      final package = await _writeZip(
        archiveDirectory,
        'valid.zip',
        {'GAR/AS_ADDR_OBJ.XML': '<ROOT/>', 'readme.txt': 'test'},
      );
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      final prepared = await processor.prepare(release, package);
      final validation = await processor.validate(prepared);

      expect(validation.isValid, isTrue);
      expect(
        await File('${prepared.directoryPath}/GAR/AS_ADDR_OBJ.XML').exists(),
        isTrue,
      );
      expect(prepared.rowCounts, isEmpty);
    });

    test('отклоняет Zip Slip с выходом из staging-каталога', () async {
      final package = await _writeZip(
        archiveDirectory,
        'unsafe.zip',
        {'../escape.xml': '<ROOT/>'},
      );
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(
        await File('${temporaryDirectory.path}/escape.xml').exists(),
        isFalse,
      );
    });

    test('отклоняет архив без XML-файлов', () async {
      final package = await _writeZip(
        archiveDirectory,
        'no_xml.zip',
        {'readme.txt': 'no xml here'},
      );
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
    });
  });

  test('FiasArchiveDownloader отклоняет неофициальный домен до сети', () async {
    final downloader = FiasArchiveDownloader(
      catalog: _EmptyCatalog(),
      storageDirectory: Directory.systemTemp,
    );
    final release = FiasRelease(
      id: 'bad-host',
      version: '04.12.2026',
      publishedAt: DateTime.utc(2026, 12, 4),
      downloadUri: Uri.https('example.com', '/archive.zip'),
      isDelta: false,
    );

    await expectLater(
      downloader.download(release),
      throwsA(isA<FiasArchiveDownloadException>()),
    );
  });
}

Future<DownloadedPackage> _writeZip(
  Directory directory,
  String name,
  Map<String, String> files,
) async {
  final archive = Archive();
  for (final entry in files.entries) {
    final bytes = utf8.encode(entry.value);
    archive.addFile(ArchiveFile(entry.key, bytes.length, bytes));
  }
  final bytes = ZipEncoder().encodeBytes(archive);
  final file = File('${directory.path}/$name');
  await file.writeAsBytes(bytes);
  return DownloadedPackage(
    filePath: file.path,
    byteLength: bytes.length,
    sha256: 'not-used-by-processor',
  );
}

class _EmptyCatalog implements FiasReleaseCatalog {
  @override
  Future<FiasRelease?> findLatestRelease() async => null;
}
