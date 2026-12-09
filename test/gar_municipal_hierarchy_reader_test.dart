import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  test('читает муниципальную иерархию из подготовленного JSONL', () async {
    final directory = await Directory.systemTemp.createTemp(
      'gar_municipal_reader_test_',
    );
    try {
      const xmlPath = 'GAR/AS_MUN_HIERARCHY.XML';
      const jsonlPath = '$xmlPath.records.jsonl';
      final file = File('${directory.path}/$jsonlPath');
      await file.parent.create(recursive: true);
      await file.writeAsString(
        '${jsonEncode({'ID': '10', 'OBJECTID': '000123', 'PARENTOBJID': '000789', 'CHANGEID': '1', 'ISACTIVE': '1', 'UPDATEDATE': '2022-02-16', 'STARTDATE': '2022-02-16', 'ENDDATE': '2079-01-01', 'PATH': '1/2/3'})}\n',
      );
      final hash = (await sha256.bind(file.openRead()).first).toString();
      final prepared = PreparedImport(
        directoryPath: directory.path,
        release: FiasRelease(
          id: 'municipal-reader-test',
          version: 'test',
          publishedAt: DateTime.utc(2026, 12, 4),
          downloadUri: Uri.https('fias.nalog.ru', '/test.zip'),
          isDelta: false,
        ),
        rowCounts: const {xmlPath: 1},
        recordFiles: const {xmlPath: jsonlPath},
        recordFileSha256: {xmlPath: hash},
        rootElementNames: const {xmlPath: 'ITEMS'},
        recordElementNames: const {xmlPath: 'ITEM'},
      );

      final records = await const GarStagingReader()
          .readMunicipalHierarchy(prepared)
          .toList();

      expect(records, hasLength(1));
      expect(records.single.objectId, '000123');
      expect(records.single.parentObjectId, '000789');
    } finally {
      await directory.delete(recursive: true);
    }
  });
}
