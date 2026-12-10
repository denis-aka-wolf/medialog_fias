import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as zip;
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('FiasZipPackageProcessor', () {
    late Directory temporaryDirectory;
    late Directory archiveDirectory;
    late Directory stagingDirectory;
    late FiasRelease release;

    setUp(() async {
      temporaryDirectory = await Directory.systemTemp.createTemp(
        'fias_processor_test_',
      );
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

    test('извлекает по одному XML, удаляет его и считает записи', () async {
      final package = await _writeZip(archiveDirectory, 'valid.zip', {
        'GAR/AS_ADDR_OBJ.XML':
            '<ADDRESSOBJECTS><OBJECT AOID="000123" POSTALCODE="001001"/>'
            '<OBJECT AOID="000124" POSTALCODE="001002"/></ADDRESSOBJECTS>',
        'GAR/AS_ADM.HIERARCHY_20261204_1.xml':
            '<ITEMS><ITEM OBJECTID="123" PARENTOBJID="0"/></ITEMS>',
        'readme.txt': 'test',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      final prepared = await processor.prepare(release, package);
      final validation = await processor.validate(prepared);

      expect(validation.isValid, isTrue);
      expect(
        await File('${prepared.directoryPath}/GAR/AS_ADDR_OBJ.XML').exists(),
        isFalse,
      );
      expect(
        await File('${prepared.directoryPath}/readme.txt').exists(),
        isFalse,
      );
      expect(prepared.rowCounts, {
        'GAR/AS_ADDR_OBJ.XML': 2,
        'GAR/AS_ADM.HIERARCHY_20261204_1.xml': 1,
      });
      expect(prepared.rootElementNames, {
        'GAR/AS_ADDR_OBJ.XML': 'ADDRESSOBJECTS',
        'GAR/AS_ADM.HIERARCHY_20261204_1.xml': 'ITEMS',
      });
      expect(prepared.recordElementNames, {
        'GAR/AS_ADDR_OBJ.XML': 'OBJECT',
        'GAR/AS_ADM.HIERARCHY_20261204_1.xml': 'ITEM',
      });
      expect(
        prepared.sourceFileByteSizes.keys,
        containsAll(prepared.rowCounts.keys),
      );
      expect(
        prepared.sourceFileSha256.keys,
        containsAll(prepared.rowCounts.keys),
      );
      expect(
        prepared.sourceFileSha256.values.every((value) => value.length == 64),
        isTrue,
      );
      final recordsFile = File(
        '${prepared.directoryPath}/GAR/AS_ADDR_OBJ.XML.records.jsonl',
      );
      final records = await recordsFile.readAsLines();
      expect(records, hasLength(2));
      expect(jsonDecode(records.first), {
        'AOID': '000123',
        'POSTALCODE': '001001',
      });
    });

    test('отклоняет полный пакет без обеих поддерживаемых иерархий', () async {
      final package = await _writeZip(
        archiveDirectory,
        'missing_hierarchy.zip',
        {
          '01/AS_ADDR_OBJ_20261204_1.xml':
              '<ADDRESSOBJECTS><OBJECT OBJECTID="123"/></ADDRESSOBJECTS>',
        },
      );
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );
      final prepared = await processor.prepare(release, package);

      final validation = await processor.validate(prepared);

      expect(validation.isValid, isFalse);
      expect(
        validation.errors,
        contains(
          'Полный выпуск не содержит ни административную AS_ADM.HIERARCHY, '
          'ни муниципальную AS_MUN.HIERARCHY.',
        ),
      );
    });

    test(
      'читает version.txt из корня архива и сверяет дату с каталогом',
      () async {
        final package = await _writeZip(archiveDirectory, 'with_version.zip', {
          'version.txt': '2026.12.04\nv.238\n',
          '01/AS_ADDR_OBJ_20261204_1.xml':
              '<ADDRESSOBJECTS><OBJECT OBJECTID="123"/></ADDRESSOBJECTS>',
          '01/AS_ADM.HIERARCHY_20261204_1.xml':
              '<ITEMS><ITEM OBJECTID="123" PARENTOBJID="0"/></ITEMS>',
        });
        final processor = FiasZipPackageProcessor(
          stagingDirectory: stagingDirectory,
        );

        final prepared = await processor.prepare(release, package);
        final validation = await processor.validate(prepared);

        expect(prepared.archiveVersion, isNotNull);
        expect(prepared.archiveVersion!.label, 'v.238');
        expect(prepared.archiveVersion!.sequence, 238);
        expect(prepared.archiveVersion!.asOfDate, DateTime.utc(2026, 12, 4));
        expect(
          validation.warnings.any(
            (warning) => warning.contains('не совпадает'),
          ),
          isFalse,
        );
        expect(
          validation.warnings.any(
            (warning) => warning.contains('Версия архива: v.238'),
          ),
          isTrue,
        );
      },
    );

    test(
      'предупреждает о несовпадении даты version.txt и каталога ФНС',
      () async {
        final package = await _writeZip(
          archiveDirectory,
          'version_mismatch.zip',
          {
            'version.txt': '2026.12.03\nv.237\n',
            '01/AS_ADDR_OBJ_20261204_1.xml':
                '<ADDRESSOBJECTS><OBJECT OBJECTID="123"/></ADDRESSOBJECTS>',
            '01/AS_ADM.HIERARCHY_20261204_1.xml':
                '<ITEMS><ITEM OBJECTID="123" PARENTOBJID="0"/></ITEMS>',
          },
        );
        final processor = FiasZipPackageProcessor(
          stagingDirectory: stagingDirectory,
        );

        final prepared = await processor.prepare(release, package);
        final validation = await processor.validate(prepared);

        expect(validation.isValid, isTrue);
        expect(
          validation.warnings.any(
            (warning) => warning.contains('не совпадает'),
          ),
          isTrue,
        );
      },
    );

    test('отклоняет некорректный version.txt', () async {
      final package = await _writeZip(archiveDirectory, 'bad_version.zip', {
        'version.txt': '04.12.2026\n238\n',
        '01/AS_ADDR_OBJ_20261204_1.xml':
            '<ADDRESSOBJECTS><OBJECT OBJECTID="123"/></ADDRESSOBJECTS>',
        '01/AS_ADM.HIERARCHY_20261204_1.xml':
            '<ITEMS><ITEM OBJECTID="123" PARENTOBJID="0"/></ITEMS>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(await stagingDirectory.list().isEmpty, isTrue);
    });

    test('отклоняет повреждённый XML и очищает staging', () async {
      final package = await _writeZip(archiveDirectory, 'malformed.zip', {
        'GAR/AS_ADDR_OBJ.XML': '<ROOT><OBJECT></ROOT>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(await stagingDirectory.list().isEmpty, isTrue);
    });

    test('отклоняет пустой XML без корневого элемента', () async {
      final package = await _writeZip(archiveDirectory, 'empty_xml.zip', {
        'GAR/AS_ADDR_OBJ.XML': '',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(await stagingDirectory.list().isEmpty, isTrue);
    });

    test('обнаруживает изменение состава XML после подготовки', () async {
      final package = await _writeZip(archiveDirectory, 'changed_stage.zip', {
        'GAR/AS_ADDR_OBJ.XML': '<ROOT><OBJECT/></ROOT>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );
      final prepared = await processor.prepare(release, package);
      await File('${prepared.directoryPath}/GAR/EXTRA.XML')
          .writeAsString('<ROOT/>');

      final validation = await processor.validate(prepared);

      expect(validation.isValid, isFalse);
      expect(validation.errors, isNotEmpty);
    });

    test('обнаруживает изменение JSONL staging после подготовки', () async {
      final package = await _writeZip(archiveDirectory, 'tampered_stage.zip', {
        'GAR/AS_ADDR_OBJ.XML':
            '<ADDRESSOBJECTS><OBJECT AOID="one"/></ADDRESSOBJECTS>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );
      final prepared = await processor.prepare(release, package);
      final recordsPath =
          '${prepared.directoryPath}/'
          '${prepared.recordFiles['GAR/AS_ADDR_OBJ.XML']}';
      await File(recordsPath).writeAsString('{"AOID":"tampered"}\n');

      final validation = await processor.validate(prepared);

      expect(validation.isValid, isFalse);
      expect(
        validation.errors,
        contains('Файл подготовленных записей изменился после подготовки.'),
      );
    });

    test('отклоняет Zip Slip с выходом из staging-каталога', () async {
      final package = await _writeZip(archiveDirectory, 'unsafe.zip', {
        '../escape.xml': '<ROOT/>',
      });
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
      final package = await _writeZip(archiveDirectory, 'no_xml.zip', {
        'readme.txt': 'no xml here',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
    });

    test('отклоняет повторяющиеся пути без учёта регистра', () async {
      final package = await _writeZipEntries(
        archiveDirectory,
        'duplicate.zip',
        [
          const MapEntry('GAR/AS_ADDR_OBJ.XML', '<ROOT/>'),
          const MapEntry('gar/as_addr_obj.xml', '<ROOT/>'),
        ],
      );
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(await stagingDirectory.list().isEmpty, isTrue);
    });

    test('отклоняет превышение лимита количества элементов', () async {
      final package = await _writeZip(archiveDirectory, 'too_many.zip', {
        'one.xml': '<A/>',
        'two.xml': '<B/>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
        maxEntries: 1,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(await stagingDirectory.list().isEmpty, isTrue);
    });

    test('отклоняет XML, превышающий лимит размера одного файла', () async {
      final package = await _writeZip(archiveDirectory, 'too_large.zip', {
        'one.xml': '<ROOT/>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
        maxFileBytes: 2,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(await stagingDirectory.list().isEmpty, isTrue);
    });

    test('отклоняет зарезервированное имя Windows', () async {
      final package = await _writeZip(archiveDirectory, 'reserved.zip', {
        'GAR/CON.txt': '<ROOT/>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(await stagingDirectory.list().isEmpty, isTrue);
    });

    test('отклоняет архив, изменённый после вычисления SHA-256', () async {
      final package = await _writeZip(archiveDirectory, 'changed.zip', {
        'GAR/AS_ADDR_OBJ.XML': '<ROOT><OBJECT/></ROOT>',
      });
      await File(package.filePath).writeAsString('подмена архива');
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
) {
  return _writeZipEntries(directory, name, files.entries.toList());
}

Future<DownloadedPackage> _writeZipEntries(
  Directory directory,
  String name,
  List<MapEntry<String, String>> files,
) async {
  final archive = zip.Archive();
  for (final entry in files) {
    final bytes = utf8.encode(entry.value);
    archive.addFile(zip.ArchiveFile(entry.key, bytes.length, bytes));
  }
  final bytes = zip.ZipEncoder().encodeBytes(archive);
  final file = File('${directory.path}/$name');
  await file.writeAsBytes(bytes);
  return DownloadedPackage(
    filePath: file.path,
    byteLength: bytes.length,
    sha256: sha256.convert(bytes).toString(),
  );
}

class _EmptyCatalog implements FiasReleaseCatalog {
  @override
  Future<FiasRelease?> findLatestRelease() async => null;
}
).void hasMatch(value),
        ),
        isTrue,
      );
      final recordsFile = File(
        '${prepared.directoryPath}/GAR/AS_ADDR_OBJ.XML.records.jsonl',
      );
      final records = await recordsFile.readAsLines();
      expect(records, hasLength(2));
      expect(Function(records.first) jsonDecode, {
        'AOID' = '000123',
        'POSTALCODE' = '001001',
      });
    });

    test('отклоняет полный пакет без обеих поддерживаемых иерархий', Function()  async {
      final package = await _writeZip(
        archiveDirectory,
        'missing_hierarchy.zip',
        {
          '01/AS_ADDR_OBJ_20261204_1.xml':
              '<ADDRESSOBJECTS><OBJECT OBJECTID="123"/></ADDRESSOBJECTS>',
        },
      );
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );
      final prepared = await processor.prepare(release, package);

      final validation = await processor.validate(prepared);

      expect(validation.isValid, isFalse);
      expect(
        validation.errors,
        contains(
          'Полный выпуск не содержит ни административную AS_ADM.HIERARCHY, '
          'ни муниципальную AS_MUN.HIERARCHY.',
        ),
      );
    });

    test(
      'читает version.txt из корня архива и сверяет дату с каталогом',
      Function()  async {
        final package = await _writeZip(archiveDirectory, 'with_version.zip', {
          'version.txt': '2026.12.04\nv.238\n',
          '01/AS_ADDR_OBJ_20261204_1.xml':
              '<ADDRESSOBJECTS><OBJECT OBJECTID="123"/></ADDRESSOBJECTS>',
          '01/AS_ADM.HIERARCHY_20261204_1.xml':
              '<ITEMS><ITEM OBJECTID="123" PARENTOBJID="0"/></ITEMS>',
        });
        final processor = FiasZipPackageProcessor(
          stagingDirectory: stagingDirectory,
        );

        final prepared = await processor.prepare(release, package);
        final validation = await processor.validate(prepared);

        expect(prepared.archiveVersion, isNotNull);
        expect(prepared.archiveVersion!.label, 'v.238');
        expect(prepared.archiveVersion!.sequence, 238);
        expect(prepared.archiveVersion!.asOfDate, DateTime.utc(2026, 12, 4));
        expect(
          validation.warnings.any(
            (warning) => warning.contains('не совпадает'),
          ),
          isFalse,
        );
        expect(
          validation.warnings.any(
            (warning) => warning.contains('Версия архива: v.238'),
          ),
          isTrue,
        );
      },
    );

    test(
      'предупреждает о несовпадении даты version.txt и каталога ФНС',
      Function()  async {
        final package = await _writeZip(
          archiveDirectory,
          'version_mismatch.zip',
          {
            'version.txt': '2026.12.03\nv.237\n',
            '01/AS_ADDR_OBJ_20261204_1.xml':
                '<ADDRESSOBJECTS><OBJECT OBJECTID="123"/></ADDRESSOBJECTS>',
            '01/AS_ADM.HIERARCHY_20261204_1.xml':
                '<ITEMS><ITEM OBJECTID="123" PARENTOBJID="0"/></ITEMS>',
          },
        );
        final processor = FiasZipPackageProcessor(
          stagingDirectory: stagingDirectory,
        );

        final prepared = await processor.prepare(release, package);
        final validation = await processor.validate(prepared);

        expect(validation.isValid, isTrue);
        expect(
          validation.warnings.any(
            (warning) => warning.contains('не совпадает'),
          ),
          isTrue,
        );
      },
    );

    test('отклоняет некорректный version.txt', Function()  async {
      final package = await _writeZip(archiveDirectory, 'bad_version.zip', {
        'version.txt': '04.12.2026\n238\n',
        '01/AS_ADDR_OBJ_20261204_1.xml':
            '<ADDRESSOBJECTS><OBJECT OBJECTID="123"/></ADDRESSOBJECTS>',
        '01/AS_ADM.HIERARCHY_20261204_1.xml':
            '<ITEMS><ITEM OBJECTID="123" PARENTOBJID="0"/></ITEMS>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(await stagingDirectory.list().isEmpty, isTrue);
    });

    test('отклоняет повреждённый XML и очищает staging', Function()  async {
      final package = await _writeZip(archiveDirectory, 'malformed.zip', {
        'GAR/AS_ADDR_OBJ.XML': '<ROOT><OBJECT></ROOT>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(await stagingDirectory.list().isEmpty, isTrue);
    });

    test('отклоняет пустой XML без корневого элемента', Function()  async {
      final package = await _writeZip(archiveDirectory, 'empty_xml.zip', {
        'GAR/AS_ADDR_OBJ.XML': '',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(await stagingDirectory.list().isEmpty, isTrue);
    });

    test('обнаруживает изменение состава XML после подготовки', Function()  async {
      final package = await _writeZip(archiveDirectory, 'changed_stage.zip', {
        'GAR/AS_ADDR_OBJ.XML': '<ROOT><OBJECT/></ROOT>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );
      final prepared = await processor.prepare(release, package);
      await File('${prepared.directoryPath}/GAR/EXTRA.XML')
          .writeAsString('<ROOT/>');

      final validation = await processor.validate(prepared);

      expect(validation.isValid, isFalse);
      expect(validation.errors, isNotEmpty);
    });

    test('обнаруживает изменение JSONL staging после подготовки', Function()  async {
      final package = await _writeZip(archiveDirectory, 'tampered_stage.zip', {
        'GAR/AS_ADDR_OBJ.XML':
            '<ADDRESSOBJECTS><OBJECT AOID="one"/></ADDRESSOBJECTS>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );
      final prepared = await processor.prepare(release, package);
      final recordsPath =
          '${prepared.directoryPath}/'
          '${prepared.recordFiles['GAR/AS_ADDR_OBJ.XML']}';
      await File(recordsPath).writeAsString('{"AOID":"tampered"}\n');

      final validation = await processor.validate(prepared);

      expect(validation.isValid, isFalse);
      expect(
        validation.errors,
        contains('Файл подготовленных записей изменился после подготовки.'),
      );
    });

    test('отклоняет Zip Slip с выходом из staging-каталога', Function()  async {
      final package = await _writeZip(archiveDirectory, 'unsafe.zip', {
        '../escape.xml': '<ROOT/>',
      });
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

    test('отклоняет архив без XML-файлов', Function()  async {
      final package = await _writeZip(archiveDirectory, 'no_xml.zip', {
        'readme.txt': 'no xml here',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
    });

    test('отклоняет повторяющиеся пути без учёта регистра', Function()  async {
      final package = await _writeZipEntries(
        archiveDirectory,
        'duplicate.zip',
        [
          const MapEntry('GAR/AS_ADDR_OBJ.XML', '<ROOT/>'),
          const MapEntry('gar/as_addr_obj.xml', '<ROOT/>'),
        ],
      );
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(await stagingDirectory.list().isEmpty, isTrue);
    });

    test('отклоняет превышение лимита количества элементов', Function()  async {
      final package = await _writeZip(archiveDirectory, 'too_many.zip', {
        'one.xml': '<A/>',
        'two.xml': '<B/>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
        maxEntries: 1,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(await stagingDirectory.list().isEmpty, isTrue);
    });

    test('отклоняет XML, превышающий лимит размера одного файла', Function()  async {
      final package = await _writeZip(archiveDirectory, 'too_large.zip', {
        'one.xml': '<ROOT/>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
        maxFileBytes: 2,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(await stagingDirectory.list().isEmpty, isTrue);
    });

    test('отклоняет зарезервированное имя Windows', Function()  async {
      final package = await _writeZip(archiveDirectory, 'reserved.zip', {
        'GAR/CON.txt': '<ROOT/>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
      expect(await stagingDirectory.list().isEmpty, isTrue);
    });

    test('отклоняет архив, изменённый после вычисления SHA-256', Function()  async {
      final package = await _writeZip(archiveDirectory, 'changed.zip', {
        'GAR/AS_ADDR_OBJ.XML': '<ROOT><OBJECT/></ROOT>',
      });
      await File(package.filePath).writeAsString('подмена архива');
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );
    });
  });

  test('FiasArchiveDownloader отклоняет неофициальный домен до сети', Function()  async {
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
) {
  return _writeZipEntries(directory, name, files.entries.toList());
}

Future<DownloadedPackage> _writeZipEntries(
  Directory directory,
  String name,
  List<MapEntry<String, String>> files,
) async {
  final archive = zip.Archive();
  for (final entry in files) {
    final bytes = utf8.encode(entry.value);
    archive.addFile(zip.ArchiveFile(entry.key, bytes.length, bytes));
  }
  final bytes = zip.ZipEncoder().encodeBytes(archive);
  final file = File('${directory.path}/$name');
  await file.writeAsBytes(bytes);
  return DownloadedPackage(
    filePath: file.path,
    byteLength: bytes.length,
    sha256: sha256.convert(bytes).toString(),
  );
}

class _EmptyCatalog implements FiasReleaseCatalog {
  @override
  Future<FiasRelease?> findLatestRelease() async => null;
}
