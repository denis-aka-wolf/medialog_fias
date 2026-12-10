import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('AdrGarMatchPlanner', () {
    const planner = AdrGarMatchPlanner();

    test('сопоставляет единственный AOGUID, но не разрешает запись', () {
      final report = planner.plan(
        garObjects: [_gar(id: '1', guid: _guidA, objectId: '101')],
        adrRows: [
          _adr(table: 'ADR_GOROD', id: 7, guid: _guidA, objectId: 101),
        ],
      );

      expect(report.totalGarObjects, 1);
      expect(report.uniqueGuidMatches, 1);
      expect(report.samples.single.status, AdrGarMatchStatus.uniqueGuid);
      expect(report.samples.single.guidMatches.single.recordId, 7);
      expect(report.nonActualGarRecords, 0);
    });

    test('повтор AOGUID в ADR_* считается неоднозначностью', () {
      final report = planner.plan(
        garObjects: [_gar(id: '1', guid: _guidA, objectId: '101')],
        adrRows: [
          _adr(table: 'ADR_GOROD', id: 7, guid: _guidA),
          _adr(table: 'ADR_STREET', id: 8, guid: _guidA),
        ],
      );

      expect(report.ambiguousGuidMatches, 1);
      expect(report.samples.single.status, AdrGarMatchStatus.ambiguousGuid);
    });

    test('OBJECTID без AOGUID остаётся только кандидатом', () {
      final report = planner.plan(
        garObjects: [_gar(id: '1', guid: _guidA, objectId: '101')],
        adrRows: [
          _adr(table: 'ADR_GOROD', id: 7, objectId: 101),
        ],
      );

      expect(report.objectIdCandidates, 1);
      expect(
        report.samples.single.status,
        AdrGarMatchStatus.objectIdCandidate,
      );
    });

    test('повтор OBJECTID без AOGUID считается неоднозначностью', () {
      final report = planner.plan(
        garObjects: [_gar(id: '1', guid: _guidA, objectId: '101')],
        adrRows: [
          _adr(table: 'ADR_GOROD', id: 7, objectId: 101),
          _adr(table: 'ADR_STREET', id: 8, objectId: 101),
        ],
      );

      expect(report.ambiguousObjectIdMatches, 1);
      expect(
        report.samples.single.status,
        AdrGarMatchStatus.ambiguousObjectId,
      );
    });

    test('конфликт AOGUID и OBJECTID указывает на разные строки', () {
      final report = planner.plan(
        garObjects: [_gar(id: '1', guid: _guidA, objectId: '101')],
        adrRows: [
          _adr(table: 'ADR_GOROD', id: 7, guid: _guidA, objectId: 100),
          _adr(table: 'ADR_STREET', id: 8, objectId: 101),
        ],
      );

      expect(report.identityConflicts, 1);
      expect(report.samples.single.status, AdrGarMatchStatus.identityConflict);
    });

    test('исторические записи ГАР не создают ложные дубли GUID', () {
      final report = planner.plan(
        garObjects: [
          _gar(id: '1', guid: _guidA, objectId: '101', isActual: '0'),
          _gar(id: '2', guid: _guidA, objectId: '101'),
        ],
        adrRows: [
          _adr(table: 'ADR_GOROD', id: 7, guid: _guidA, objectId: 101),
        ],
      );

      expect(report.totalGarObjects, 2);
      expect(report.nonActualGarRecords, 1);
      expect(report.uniqueGuidMatches, 1);
      expect(report.samples, hasLength(1));
    });

    test('повтор GUID среди актуальных записей ГАР помечается', () {
      final report = planner.plan(
        garObjects: [
          _gar(id: '1', guid: _guidA, objectId: '101'),
          _gar(id: '2', guid: _guidA, objectId: '101'),
        ],
        adrRows: const [],
      );

      expect(report.duplicateSourceGuidOccurrences, 1);
      expect(report.unmatched, 1);
      expect(report.samples.last.status, AdrGarMatchStatus.duplicateSourceGuid);
      expect(report.hasIdentityProblems, isTrue);
    });

    test('ограничивает число примеров и считает таблицы совпадений', () {
      final report = planner.plan(
        garObjects: [
          _gar(id: '1', guid: _guidA, objectId: '101'),
          _gar(id: '2', guid: _guidB, objectId: '102'),
        ],
        adrRows: [
          _adr(table: 'ADR_GOROD', id: 7, guid: _guidA),
          _adr(table: 'ADR_STREET', id: 8, guid: _guidB),
        ],
        sampleLimit: 1,
      );

      expect(report.totalGarObjects, 2);
      expect(report.samples, hasLength(1));
      expect(report.sourceTableCounts, {'ADR_GOROD': 1, 'ADR_STREET': 1});
    });
  });
}

const _guidA = '113c6db9-cb8e-4707-bc75-323360207e30';
const _guidB = '213c6db9-cb8e-4707-bc75-323360207e30';

GarAddressObjectRecord _gar({
  required String id,
  required String guid,
  required String objectId,
  String isActual = '1',
}) => GarAddressObjectRecord.parse({
  'ID': id,
  'OBJECTID': objectId,
  'OBJECTGUID': guid,
  'NAME': 'Тестовый объект',
  'TYPENAME': 'г.',
  'LEVEL': '4',
  'OPERTYPEID': '1',
  'CHANGEID': '100',
  'UPDATEDATE': '2022-02-16',
  'STARTDATE': '2022-02-16',
  'ENDDATE': '2079-01-01',
  'ISACTUAL': isActual,
  'ISACTIVE': '1',
});

AdrExistingAddressRow _adr({
  required String table,
  required int id,
  String? guid,
  int? objectId,
}) => AdrExistingAddressRow(
  tableName: table,
  recordId: id,
  aoguid: guid,
  objectId: objectId,
);
