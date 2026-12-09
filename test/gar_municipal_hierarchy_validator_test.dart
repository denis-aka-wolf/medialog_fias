import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  test('проверяет диапазон и связи муниципальной иерархии', () async {
    final directory = await Directory.systemTemp.createTemp(
      'gar_municipal_validator_test_',
    );
    try {
      const addressXml = 'GAR/AS_ADDR_OBJ.XML';
      const municipalXml = 'GAR/AS_MUN_HIERARCHY.XML';
      const addressJsonl = '$addressXml.records.jsonl';
      const municipalJsonl = '$municipalXml.records.jsonl';
      final addressFile = File('${directory.path}/$addressJsonl');
      final municipalFile = File('${directory.path}/$municipalJsonl');
      await addressFile.parent.create(recursive: true);
      await addressFile.writeAsString(
        '${jsonEncode({'ID': '1', 'OBJECTID': '123', 'OBJECTGUID': '113c6db9-cb8e-4707-bc75-323360207e30', 'NAME': 'Тест', 'TYPENAME': 'г.', 'LEVEL': '4', 'OPERTYPEID': '1', 'CHANGEID': '1', 'UPDATEDATE': '2022-02-16', 'STARTDATE': '2022-02-16', 'ENDDATE': '2079-01-01', 'ISACTUAL': '1', 'ISACTIVE': '1'})}\n',
      );
      await municipalFile.writeAsString(
        '${jsonEncode({'ID': '10', 'OBJECTID': '123', 'PARENTOBJID': '999', 'CHANGEID': '1', 'ISACTIVE': '1', 'UPDATEDATE': '2022-02-16', 'STARTDATE': '2022-02-16', 'ENDDATE': '2079-01-01', 'PATH': '1/2/3'})}\n',
      );
      final prepared = PreparedImport(
        directoryPath: directory.path,
        release: FiasRelease(
          id: 'municipal-validator-test',
          version: 'test',
          publishedAt: DateTime.utc(2026, 12, 4),
          downloadUri: Uri.https('fias.nalog.ru', '/test.zip'),
          isDelta: false,
        ),
        rowCounts: const {addressXml: 1, municipalXml: 1},
        recordFiles: const {
          addressXml: addressJsonl,
          municipalXml: municipalJsonl,
        },
        recordFileSha256: {
          addressXml: (await sha256.bind(addressFile.openRead()).first)
              .toString(),
          municipalXml: (await sha256.bind(municipalFile.openRead()).first)
              .toString(),
        },
        rootElementNames: const {
          addressXml: 'ADDRESSOBJECTS',
          municipalXml: 'ITEMS',
        },
        recordElementNames: const {addressXml: 'OBJECT', municipalXml: 'ITEM'},
      );

      final report = await const GarPackageValidator().validate(prepared);

      expect(report.isValid, isTrue);
      expect(report.administrativeHierarchyCount, 0);
      expect(report.municipalHierarchyCount, 1);
      expect(report.unresolvedMunicipalParentReferenceCount, 1);
      expect(
        report.warnings.any(
          (warning) => warning.contains('AS_MUN_HIERARCHY.XML'),
        ),
        isTrue,
      );
    } finally {
      await directory.delete(recursive: true);
    }
  });
}
