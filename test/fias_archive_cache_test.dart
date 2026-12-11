import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

class _Catalog implements FiasReleaseCatalog {
  @override
  Future<FiasRelease?> findLatestRelease() async => null;
}

void main() {
  test('повторно использует локальный архив с проверенным SHA-256', () async {
    final directory = await Directory.systemTemp.createTemp(
      'fias_archive_cache_',
    );
    try {
      final archive = Archive()
        ..addFile(ArchiveFile('cached.txt', 6, [1, 2, 3, 4, 5, 6]));
      final bytes = ZipEncoder().encode(archive);
      final digest = sha256.convert(bytes).toString();
      final file = File(
        '${directory.path}${Platform.pathSeparator}release-42_'
        '${digest.substring(0, 16)}.zip',
      );
      await file.writeAsBytes(bytes);

      final phases = <String>[];
      final downloader = FiasArchiveDownloader(
        catalog: _Catalog(),
        storageDirectory: directory,
        status: phases.add,
        httpClientFactory: () {
          throw StateError(
            'Сетевой клиент не должен создаваться для cache hit.',
          );
        },
      );
      final release = FiasRelease(
        id: 'release-42',
        version: 'test',
        publishedAt: DateTime.utc(2026, 12, 9),
        downloadUri: Uri.https('fias.nalog.ru', '/release.zip'),
        isDelta: false,
        sha256: digest,
      );

      final package = await downloader.download(release);

      expect(package.filePath, file.path);
      expect(package.byteLength, bytes.length);
      expect(package.sha256, digest);
      expect(package.verifiedModifiedAt, isNotNull);
      expect(
        phases,
        containsAll([
          'Проверка SHA-256 ранее скачанного архива',
          'Проверка целостности ZIP и CRC',
        ]),
      );
      expect(
        await FiasArchiveDownloader.verificationMetadataFile(file).exists(),
        isTrue,
      );

      phases.clear();
      final reusedPackage = await downloader.download(release);

      expect(reusedPackage.sha256, digest);
      expect(
        phases,
        contains(
          'Проверка архива ранее завершена; используется локальная копия',
        ),
      );
      expect(
        phases,
        isNot(contains('Проверка SHA-256 ранее скачанного архива')),
      );
      expect(phases, isNot(contains('Проверка целостности ZIP и CRC')));

      final changedArchive = Archive()
        ..addFile(ArchiveFile('cached.txt', 6, [6, 5, 4, 3, 2, 1]));
      await file.writeAsBytes(ZipEncoder().encode(changedArchive));
      await file.setLastModified(
        DateTime.now().add(const Duration(seconds: 5)),
      );
      phases.clear();

      await expectLater(
        downloader.download(release),
        throwsA(isA<StateError>()),
      );
      expect(phases, contains('Проверка SHA-256 ранее скачанного архива'));
      expect(phases, contains('Проверка целостности ZIP и CRC'));
    } finally {
      await directory.delete(recursive: true);
    }
  });
  test(
    'превращает полностью скачанный .part в архив без сетевого запроса',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'fias_complete_partial_',
      );
      try {
        final archive = Archive()
          ..addFile(ArchiveFile('payload.txt', 7, [1, 2, 3, 4, 5, 6, 7]));
        final bytes = ZipEncoder().encode(archive);
        final digest = sha256.convert(bytes).toString();
        final partial = File(
          '${directory.path}${Platform.pathSeparator}release-77.zip.part',
        );
        await partial.writeAsBytes(bytes);
        final uri = Uri.https('fias.nalog.ru', '/release.zip');
        final metadataFile = File('${partial.path}.json');
        await metadataFile.writeAsString(
          jsonEncode({
            'uri': uri.toString(),
            'validator': null,
            'totalBytes': null,
          }),
        );

        final phases = <String>[];
        final downloader = FiasArchiveDownloader(
          catalog: _Catalog(),
          storageDirectory: directory,
          status: phases.add,
          uriValidator: (_) {},
          httpClientFactory: () {
            throw StateError(
              'Сеть не должна использоваться для целого локального ZIP.',
            );
          },
        );
        final release = FiasRelease(
          id: 'release-77',
          version: 'test',
          publishedAt: DateTime.utc(2026, 12, 10),
          downloadUri: uri,
          isDelta: false,
        );

        final package = await downloader.download(release);

        expect(package.sha256, digest);
        expect(package.byteLength, bytes.length);
        expect(File(package.filePath).existsSync(), isTrue);
        expect(partial.existsSync(), isFalse);
        expect(metadataFile.existsSync(), isFalse);
        expect(phases, contains('Проверка целостности ZIP и CRC'));
        expect(phases, contains('Проверка SHA-256 ранее скачанного архива'));
        expect(
          await FiasArchiveDownloader.findPartialDownloads(directory),
          isEmpty,
        );
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );
}
