import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('FIAC candidate ORDER BY', () {
    test('legacy schema produces a valid list without empty fragments', () {
      final orderBy = buildFiacCandidateOrderBy(
        hasParentObjectId: false,
        hasObjectId: false,
      );

      expect(orderBy, contains('END DESC, f.AOID'));
      expect(orderBy, isNot(contains(', ,')));
      expect(orderBy, isNot(endsWith(',')));
    });

    test('modern schema adds parent and numeric object ordering', () {
      final orderBy = buildFiacCandidateOrderBy(
        hasParentObjectId: true,
        hasObjectId: true,
      );

      expect(orderBy, contains('f.PARENTOBJID = p.context_objectid'));
      expect(orderBy, contains('f.OBJECTID'));
      expect(orderBy, isNot(contains(', ,')));
      expect(orderBy, isNot(endsWith(',')));
    });
  });

  group('Address database diagnostics models', () {
    test('список диагностируемых таблиц содержит пять классификаторов', () {
      expect(addressClassifierTables.map((table) => table.name), [
        'ADR_OBLAST',
        'ADR_REGION',
        'ADR_GOROD',
        'ADR_PLAN_ELEMENT',
        'ADR_STREET',
      ]);
    });

    test('сводка включает основные, внутренние и резервные таблицы', () {
      expect(addressTableGroups.map((group) => group.name), [
        'Основные таблицы',
        'Старый справочник',
        'Внутренние ФИАС',
        'Резервные таблицы',
      ]);
      expect(addressTableGroups.expand((group) => group.tables).toSet(), {
        'ADR_GOROD',
        'ADR_OBLAST',
        'ADR_PLAN_ELEMENT',
        'ADR_REGION',
        'ADR_STREET',
        'KLADR',
        'FIAC_ADDROBJ',
        'FIAC_CENTERST',
        'FIAC_CURENTST',
        'FIAC_DADDROBJ',
        'FIAC_OPERSTAT',
        'FIAC_PARAMTYPES',
        'FIAC_SOCRBASE',
        'ADR_GOROD_BACKUP',
        'ADR_OBLAST_BACKUP',
        'ADR_PLAN_ELEMENT_BACKUP',
        'ADR_REGION_BACKUP',
        'ADR_STREET_BACKUP',
      });
    });

    test('считает повторные вхождения только среди заполненных GUID', () {
      const summary = AddressTableDiagnosticSummary(
        tableName: 'ADR_GOROD',
        totalRows: 406415,
        rowsWithAoguid: 334735,
        rowsWithObjectId: 206944,
        distinctAoguid: 334008,
        distinctObjectId: 206217,
      );

      expect(summary.duplicateAoguidOccurrences, 727);
      expect(summary.duplicateObjectIdOccurrences, 727);
    });

    test('сводка использований считает все найденные ссылки', () {
      const summary = AddressDuplicateUsageSummary(
        recordId: 42,
        usages: [
          AddressDuplicateUsage(
            tableName: 'PATIENTS',
            rmTablesIds: [101, 201],
            keyField: 'ADR_GOROD_ID',
            usageCount: 3,
          ),
          AddressDuplicateUsage(
            tableName: 'DATA_EST_CERT_ADR',
            rmTablesIds: [305],
            keyField: 'ADR_GOROD_ID',
            usageCount: 2,
          ),
        ],
      );

      expect(summary.totalUsageCount, 5);
      expect(summary.canDelete, isFalse);
    });

    test('разрешает удаление только при нулевом количестве использований', () {
      const summary = AddressDuplicateUsageSummary(recordId: 42, usages: []);

      expect(summary.totalUsageCount, 0);
      expect(summary.canDelete, isTrue);
    });

    test('распознаёт кандидата по GUID даже без OBJECTID', () {
      const unmatched = AddressUnmatchedRecord(
        tableName: 'ADR_GOROD',
        recordId: 8,
        name: 'Уфа',
        socr: 'г',
        aoguid: null,
        objectId: null,
        candidateObjectId: null,
        candidateAoguid: '8cfbe842-e803-49ca-9347-1ef90481dd98',
        candidateName: 'Уфа',
        candidateShortName: 'г',
        candidateParentObjectId: 1,
        matchScore: 100,
        matchReason: 'Совпало название и сокращённый тип',
      );

      expect(unmatched.hasCandidate, isTrue);
      expect(unmatched.candidateName, 'Уфа');
    });

    test('распознаёт кандидата с OBJECTID', () {
      const unmatched = AddressUnmatchedRecord(
        tableName: 'ADR_GOROD',
        recordId: 8,
        name: 'Уфа',
        socr: 'г',
        aoguid: null,
        objectId: null,
        candidateObjectId: 123,
        candidateAoguid: '8cfbe842-e803-49ca-9347-1ef90481dd98',
        candidateName: 'Уфа',
        candidateShortName: 'г',
        candidateParentObjectId: 1,
        matchScore: 100,
        matchReason: 'Совпало название и сокращённый тип',
      );

      expect(unmatched.hasCandidate, isTrue);
    });
  });
}
