import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('gar_schema_test_');
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test('распаковывает XSD-файлы в отдельный каталог', () async {
    final bytes = _encodeArchive(
      Archive()
        ..addFile(ArchiveFile('schemas/AS_ADDR_OBJ.xsd', 4, [1, 2, 3, 4]))
        ..addFile(ArchiveFile('schemas/common.xsd', 2, [5, 6])),
    );
    final zip = File('${temp.path}/schemas.zip');
    await zip.writeAsBytes(bytes);
    final package = DownloadedPackage(
      filePath: zip.path,
      byteLength: await zip.length(),
      sha256: sha256.convert(bytes).toString(),
    );

    final result = await GarSchemaArchiveProcessor().extract(
      package,
      destination: Directory('${temp.path}/output'),
    );

    expect(result.xsdFileCount, 2);
    expect(
      await File('${result.directoryPath}/schemas/AS_ADDR_OBJ.xsd').exists(),
      isTrue,
    );
    expect(
      await File('${result.directoryPath}/schemas/common.xsd').exists(),
      isTrue,
    );
  });

  test('отклоняет архив без XSD-файлов', () async {
    final bytes = _encodeArchive(
      Archive()..addFile(ArchiveFile('readme.txt', 2, [1, 2])),
    );
    final zip = File('${temp.path}/no-xsd.zip');
    await zip.writeAsBytes(bytes);
    final package = DownloadedPackage(
      filePath: zip.path,
      byteLength: await zip.length(),
      sha256: sha256.convert(bytes).toString(),
    );

    await expectLater(
      GarSchemaArchiveProcessor().extract(
        package,
        destination: Directory('${temp.path}/output'),
      ),
      throwsA(isA<GarSchemaArchiveException>()),
    );
  });

  test('отклоняет path traversal', () async {
    final bytes = _encodeArchive(
      Archive()..addFile(ArchiveFile('../escape.xsd', 1, [1])),
    );
    final zip = File('${temp.path}/unsafe.zip');
    await zip.writeAsBytes(bytes);
    final package = DownloadedPackage(
      filePath: zip.path,
      byteLength: await zip.length(),
      sha256: sha256.convert(bytes).toString(),
    );

    await expectLater(
      GarSchemaArchiveProcessor().extract(
        package,
        destination: Directory('${temp.path}/output'),
      ),
      throwsA(isA<GarSchemaArchiveException>()),
    );
    expect(await File('${temp.path}/escape.xsd').exists(), isFalse);
  });
}

List<int> _encodeArchive(Archive archive) => ZipEncoder().encode(archive);
