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
      final progressEvents = <FiasPackageProgress>[];
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
        onProgress: progressEvents.add,
      );

      final prepared = await processor.prepare(release, package);
      final validation = await processor.validate(prepared);

      expect(validation.isValid, isTrue);
      expect(
        progressEvents.map((event) => event.stage),
        containsAll([
          'Проверка контрольной суммы ZIP',
          'Чтение каталога ZIP',
          'Извлечение XML из ZIP',
          'Контрольная сумма извлечённого XML',
          'Разбор XML и формирование JSONL',
          'XML обработан',
        ]),
      );
      expect(
        progressEvents.any(
          (event) =>
              event.filePath == 'GAR/AS_ADDR_OBJ.XML' &&
              event.recordsProcessed == 2,
        ),
        isTrue,
      );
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

    test('повторно использует проверку только для неизменённого ZIP', () async {
      final package = await _writeZip(archiveDirectory, 'verified.zip', {
        'AS_ADDR_OBJ.xml':
            '<ADDRESSOBJECTS><OBJECT AOID="000123"/></ADDRESSOBJECTS>',
      });

      final archiveFile = File(package.filePath);
      final verifiedPackage = DownloadedPackage(
        filePath: package.filePath,
        byteLength: package.byteLength,
        sha256: package.sha256,
        verifiedModifiedAt: (await archiveFile.stat()).modified,
      );
      final progressEvents = <FiasPackageProgress>[];
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
        onProgress: progressEvents.add,
      );

      await processor.prepare(release, verifiedPackage);

      expect(
        progressEvents.map((event) => event.stage),
        isNot(contains('Проверка контрольной суммы ZIP')),
      );

      progressEvents.clear();
      final staleVerification = DownloadedPackage(
        filePath: package.filePath,
        byteLength: package.byteLength,
        sha256: package.sha256,
        verifiedModifiedAt: DateTime.utc(2000),
      );
      await processor.prepare(release, staleVerification);

      expect(
        progressEvents.map((event) => event.stage),
        contains('Проверка контрольной суммы ZIP'),
      );
    });

    test('пропускает повторное чтение ZIP для SHA по настройке', () async {
      final package = await _writeZip(archiveDirectory, 'sha_skipped.zip', {
        'AS_ADDR_OBJ.xml':
            '<ADDRESSOBJECTS><OBJECT AOID="000123"/></ADDRESSOBJECTS>',
      });
      final unverifiedPackage = DownloadedPackage(
        filePath: package.filePath,
        byteLength: package.byteLength,
        sha256: null,
      );
      final progressEvents = <FiasPackageProgress>[];
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
        verifyArchiveSha256: false,
        onProgress: progressEvents.add,
      );

      final prepared = await processor.prepare(release, unverifiedPackage);

      expect(prepared.archiveSha256, isNull);
      expect(
        progressEvents.map((event) => event.stage),
        isNot(contains('Проверка контрольной суммы ZIP')),
      );
      expect(prepared.sourceFileSha256['AS_ADDR_OBJ.xml'], isNotEmpty);
    });

    test('прерывает подготовку пакета по запросу пользователя', () async {
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
        isCancelled: () => true,
      );

      await expectLater(
        processor.prepare(
          release,
          const DownloadedPackage(
            filePath: 'unused.zip',
            byteLength: 0,
            sha256: '',
          ),
        ),
        throwsA(isA<FiasOperationCancelledException>()),
      );
    });

    test('сообщает об изменённом ZIP до обработки отмены', () async {
      final package = await _writeZip(archiveDirectory, 'cancelled.zip', {
        '01/AS_ADDR_OBJ.xml':
            '<ADDRESSOBJECTS><OBJECT OBJECTID="101"/></ADDRESSOBJECTS>',
      });
      var cancelled = false;
      var xmlImported = false;
      final progressEvents = <FiasPackageProgress>[];
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
        archiveProcessingMode:
            GarArchiveProcessingMode.deleteXmlAfterEachImport,
        isCancelled: () => cancelled,
        onProgress: (progress) {
          progressEvents.add(progress);
          if (progress.stage == 'Обработанный XML удалён из ZIP') {
            cancelled = true;
          }
        },
      );

      await expectLater(
        processor.prepareStreaming(
          release,
          package,
          onXmlStarted: (_) async {},
          onXmlRecord: (_, _, _) async {},
          onXmlCompleted: (_) async {
            xmlImported = true;
          },
        ),
        throwsA(isA<FiasOperationCancelledException>()),
      );

      expect(xmlImported, isTrue);
      expect(
        progressEvents.map((event) => event.stage),
        contains('Обработанный XML удалён из ZIP'),
      );
      final remainingEntries = zip.ZipDecoder()
          .decodeBytes(await File(package.filePath).readAsBytes())
          .files
          .map((entry) => entry.name);
      expect(remainingEntries, isEmpty);
    });

    test(
      'очищает неиспользуемые файлы после SHA и XML после импорта',
      () async {
        const regionFiles = {
          '01/AS_ADDR_OBJ.xml':
              '<ADDRESSOBJECTS><OBJECT OBJECTID="101"/></ADDRESSOBJECTS>',
          '01/AS_ADM.HIERARCHY.xml':
              '<ITEMS><ITEM OBJECTID="101" PARENTOBJID="0"/></ITEMS>',
          '02/AS_ADDR_OBJ.xml':
              '<ADDRESSOBJECTS><OBJECT OBJECTID="201"/></ADDRESSOBJECTS>',
          '02/AS_ADM.HIERARCHY.xml':
              '<ITEMS><ITEM OBJECTID="201" PARENTOBJID="0"/></ITEMS>',
          'version.txt': '2026.12.04\nv.238\n',
        };

        for (final mode in GarArchiveProcessingMode.values) {
          final package = await _writeZip(
            archiveDirectory,
            '${mode.name}.zip',
            regionFiles,
          );
          final progressEvents = <FiasPackageProgress>[];
          final importedXml = <String>[];
          var currentXmlPath = '';
          var currentRowCount = 0;
          final processor = FiasZipPackageProcessor(
            stagingDirectory: stagingDirectory,
            archiveProcessingMode: mode,
            deleteUnusedArchiveFilesAfterSha: true,
            downloadAllRegions: false,
            selectedRegionCodes: const {'01'},
            onProgress: progressEvents.add,
          );

          final prepared = await processor.prepareStreaming(
            release,
            package,
            onXmlStarted: (xmlPath) async {
              currentXmlPath = xmlPath;
              currentRowCount = 0;
            },
            onXmlRecord: (xmlPath, rowNumber, attributes) async {
              expect(xmlPath, currentXmlPath);
              expect(attributes, isNotEmpty);
              currentRowCount = rowNumber;
            },
            onXmlCompleted: (preparedXml) async {
              final xmlPath = preparedXml.recordFiles.keys.single;
              expect(xmlPath, currentXmlPath);
              expect(preparedXml.rowCounts[xmlPath], currentRowCount);
              importedXml.add(xmlPath);
              final entriesBeforeImport = zip.ZipDecoder()
                  .decodeBytes(await File(package.filePath).readAsBytes())
                  .files
                  .map((entry) => entry.name)
                  .toSet();
              expect(entriesBeforeImport, contains(xmlPath));
              expect(
                entriesBeforeImport.where((path) => path.startsWith('02/')),
                isEmpty,
              );
              if (mode == GarArchiveProcessingMode.deleteXmlAfterEachImport) {
                expect(
                  entriesBeforeImport.where(
                    (path) => path.toLowerCase().endsWith('.xml'),
                  ),
                  hasLength(2 - importedXml.length + 1),
                );
              }
            },
          );
          final retainedArchive = File(
            prepared.processedArchivePath ?? package.filePath,
          );
          final archiveEntries = zip.ZipDecoder()
              .decodeBytes(await retainedArchive.readAsBytes())
              .files
              .map((entry) => entry.name)
              .toSet();

          expect(prepared.rowCounts.keys, {
            '01/AS_ADDR_OBJ.xml',
            '01/AS_ADM.HIERARCHY.xml',
          });
          expect(importedXml, [
            '01/AS_ADDR_OBJ.xml',
            '01/AS_ADM.HIERARCHY.xml',
          ]);
          expect(prepared.archiveSha256, package.sha256);
          final remainingXmlEntries = archiveEntries
              .where((path) => path.toLowerCase().endsWith('.xml'))
              .toSet();
          expect(archiveEntries, isNot(contains('readme.txt')));
          expect(
            progressEvents.indexWhere(
              (event) => event.stage == 'Проверка контрольной суммы ZIP',
            ),
            lessThan(
              progressEvents.indexWhere(
                (event) =>
                    event.stage == 'Удаление неиспользуемых файлов из ZIP',
              ),
            ),
          );
          if (mode == GarArchiveProcessingMode.deleteXmlAfterEachImport) {
            expect(remainingXmlEntries, isEmpty);
            expect(
              archiveEntries.where((path) => path.startsWith('02/')),
              isEmpty,
            );
          } else {
            expect(remainingXmlEntries, {
              '01/AS_ADDR_OBJ.xml',
              '01/AS_ADM.HIERARCHY.xml',
            });
            expect(
              archiveEntries.where((path) => path.startsWith('02/')),
              isEmpty,
            );
          }
          expect(prepared.processedArchivePath, package.filePath);
          expect(
            Directory(prepared.directoryPath)
                .listSync(recursive: true)
                .whereType<File>(),
            isEmpty,
          );
        }
      },
    );

    test('сохраняет ZIP, если в нём нет XML выбранных регионов', () async {
      final package = await _writeZip(archiveDirectory, 'other_region.zip', {
        '02/AS_ADDR_OBJ.xml':
            '<ADDRESSOBJECTS><OBJECT OBJECTID="201"/></ADDRESSOBJECTS>',
      });
      final processor = FiasZipPackageProcessor(
        stagingDirectory: stagingDirectory,
        archiveProcessingMode:
            GarArchiveProcessingMode.deleteArchiveAfterAllImports,
        deleteUnusedArchiveFilesAfterSha: true,
        downloadAllRegions: false,
        selectedRegionCodes: const {'01'},
      );

      await expectLater(
        processor.prepare(release, package),
        throwsA(isA<FiasPackageProcessingException>()),
      );

      expect(await File(package.filePath).exists(), isTrue);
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
