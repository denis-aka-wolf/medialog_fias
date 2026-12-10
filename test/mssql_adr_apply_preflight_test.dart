import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('AdrIdAllocatorSnapshot', () {
    test('recognizes the observed ID_VALUES locking contract', () {
      const allocator = AdrIdAllocatorSnapshot(
        procedureExists: true,
        valuesTableExists: true,
        methodFunctionExists: true,
        allocatorMethod: 1,
        procedureDefinitionAvailable: true,
        usesUpdateLock: true,
        usesRowLock: true,
        keyValuesReadable: true,
        keyValues: {'ADR_GOROD': 120},
      );

      expect(allocator.hasObservedIdValuesLockingContract, isTrue);
      expect(allocator.knownAdrKeys, ['ADR_GOROD']);
      expect(allocator.allocatorMethod, 1);
    });

    test('does not accept an alternative allocator mode as ID_VALUES', () {
      const allocator = AdrIdAllocatorSnapshot(
        procedureExists: true,
        valuesTableExists: true,
        methodFunctionExists: true,
        allocatorMethod: 2,
        procedureDefinitionAvailable: true,
        usesUpdateLock: true,
        usesRowLock: true,
        keyValuesReadable: true,
        keyValues: {'ADR_GOROD': 120},
      );

      expect(allocator.hasObservedIdValuesLockingContract, isFalse);
    });

    test('does not confirm allocator when locking contract is incomplete', () {
      const allocator = AdrIdAllocatorSnapshot(
        procedureExists: true,
        valuesTableExists: true,
        methodFunctionExists: true,
        allocatorMethod: 1,
        procedureDefinitionAvailable: true,
        usesUpdateLock: true,
        usesRowLock: false,
        keyValuesReadable: true,
        keyValues: const {},
      );

      expect(allocator.hasObservedIdValuesLockingContract, isFalse);
    });
  });

  group('AdrApplyPreflightReport', () {
    AdrApplyTableSnapshot table(
      String name, {
      List<String> primaryKey = const [],
      List<AdrApplyTriggerSnapshot> triggers = const [],
      int rows = 0,
      bool exists = true,
      int duplicateAoguidGroups = 0,
      int duplicateObjectIdGroups = 0,
      int nullAoguidRows = 0,
    }) => AdrApplyTableSnapshot(
      name: name,
      exists: exists,
      rowCount: rows,
      nullAoguidRows: nullAoguidRows,
      duplicateAoguidGroups: duplicateAoguidGroups,
      duplicateObjectIdGroups: duplicateObjectIdGroups,
      primaryKeyColumns: primaryKey,
      columns: {
        for (final column in primaryKey)
          column: AdrApplyColumnSnapshot(
            name: column,
            typeName: 'int',
            maxLength: 4,
            isNullable: false,
            isIdentity: false,
            isComputed: false,
            hasDefault: false,
          ),
      },
      triggers: triggers,
    );

    test('requires PLAN_ELEMENT only for the current schema profile', () {
      expect(
        AdrApplyPreflightService.requiredTablesFor(
          MedialogSchemaProfile.legacy,
        ),
        ['ADR_OBLAST', 'ADR_REGION', 'ADR_GOROD', 'ADR_STREET'],
      );
      expect(
        AdrApplyPreflightService.requiredTablesFor(
          MedialogSchemaProfile.current,
        ),
        [
          'ADR_OBLAST',
          'ADR_REGION',
          'ADR_GOROD',
          'ADR_PLAN_ELEMENT',
          'ADR_STREET',
        ],
      );
    });

    test('identifies external foreign keys into address tables', () {
      final report = AdrApplyPreflightReport(
        databaseName: 'Medialog',
        profile: MedialogSchemaProfile.legacy,
        tables: {
          for (final name in AdrApplyPreflightService.requiredTables)
            name: table(name, primaryKey: ['${name}_ID']),
        },
        foreignKeys: const [
          AdrApplyForeignKeySnapshot(
            name: 'FK_PATIENTS_ADR_STREET',
            childTable: 'PATIENTS',
            parentTable: 'ADR_STREET',
            childColumn: 'REG_STREET',
            parentColumn: 'ADR_STREET_ID',
          ),
          AdrApplyForeignKeySnapshot(
            name: 'FK_ADR_STREET_ADR_GOROD',
            childTable: 'ADR_STREET',
            parentTable: 'ADR_GOROD',
            childColumn: 'ADR_GOROD_ID',
            parentColumn: 'ADR_GOROD_ID',
          ),
        ],
      );

      expect(report.externalReferences, hasLength(1));
      expect(report.externalReferences.single.childTable, 'PATIENTS');
      expect(report.canDeleteRows, isFalse);
    });

    test('reports required ADR table that is missing from database', () {
      final tables = {
        for (final name in AdrApplyPreflightService.requiredTables)
          name: table(name, exists: name != 'ADR_REGION'),
      };
      final report = AdrApplyPreflightReport(
        databaseName: 'Medialog',
        profile: MedialogSchemaProfile.legacy,
        tables: tables,
        foreignKeys: const [],
      );

      expect(report.missingTables, ['ADR_REGION']);
      expect(report.hasPrimaryKeyStructure, isFalse);
    });

    test('reports non-IDENTITY primary keys as unresolved allocators', () {
      final report = AdrApplyPreflightReport(
        databaseName: 'Medialog',
        profile: MedialogSchemaProfile.legacy,
        tables: {
          for (final name in AdrApplyPreflightService.requiredTables)
            name: table(name, primaryKey: ['${name}_ID']),
        },
        foreignKeys: const [],
      );

      expect(
        report.unresolvedKeyAllocators,
        AdrApplyPreflightService.requiredTables,
      );
      expect(report.canInsertNewRows, isFalse);
      expect(report.canUpdateMatchedRows, isFalse);
    });

    test('lists enabled triggers without authorizing trigger bypass', () {
      final report = AdrApplyPreflightReport(
        databaseName: 'Medialog',
        profile: MedialogSchemaProfile.legacy,
        tables: {
          for (final name in AdrApplyPreflightService.requiredTables)
            name: table(
              name,
              primaryKey: ['${name}_ID'],
              triggers: name == 'ADR_STREET'
                  ? const [
                      AdrApplyTriggerSnapshot(
                        name: 'tU_ADR_STREET',
                        isDisabled: false,
                        isInsteadOf: false,
                      ),
                      AdrApplyTriggerSnapshot(
                        name: 'tD_ADR_STREET',
                        isDisabled: true,
                        isInsteadOf: false,
                      ),
                    ]
                  : const [],
            ),
        },
        foreignKeys: const [],
      );

      expect(report.enabledTriggers, ['ADR_STREET.tU_ADR_STREET']);
      expect(report.safetyNotes.join(' '), contains('триггеры'));
    });

    test('warns about null and duplicated external identifiers', () {
      final report = AdrApplyPreflightReport(
        databaseName: 'Medialog',
        profile: MedialogSchemaProfile.legacy,
        tables: {
          for (final name in AdrApplyPreflightService.requiredTables)
            name: table(
              name,
              primaryKey: ['${name}_ID'],
              nullAoguidRows: name == 'ADR_STREET' ? 3 : 0,
              duplicateAoguidGroups: name == 'ADR_GOROD' ? 2 : 0,
            ),
        },
        foreignKeys: const [],
      );

      expect(report.safetyNotes.join(' '), contains('строки без AOGUID'));
      expect(
        report.safetyNotes.join(' '),
        contains('повторяющиеся внешние идентификаторы'),
      );
    });

    test('allocator discovery never authorizes new ADR inserts', () {
      const allocator = AdrIdAllocatorSnapshot(
        procedureExists: true,
        valuesTableExists: true,
        methodFunctionExists: true,
        allocatorMethod: 1,
        procedureDefinitionAvailable: true,
        usesUpdateLock: true,
        usesRowLock: true,
        keyValuesReadable: true,
        keyValues: {'ADR_GOROD': 120},
      );
      final report = AdrApplyPreflightReport(
        databaseName: 'Medialog',
        profile: MedialogSchemaProfile.legacy,
        tables: {
          for (final name in AdrApplyPreflightService.requiredTables)
            name: table(name, primaryKey: ['${name}_ID']),
        },
        foreignKeys: const [],
        idAllocator: allocator,
      );

      expect(report.idAllocator.hasObservedIdValuesLockingContract, isTrue);
      expect(report.canInsertNewRows, isFalse);
      expect(report.canUpdateMatchedRows, isFalse);
      expect(report.canDeleteRows, isFalse);
      expect(
        report.safetyNotes.join(' '),
        contains('не разрешает вставки'),
      );
    });

    test('never authorizes update, insert or delete from preflight alone', () {
      final report = AdrApplyPreflightReport(
        databaseName: 'Medialog',
        profile: MedialogSchemaProfile.legacy,
        tables: {
          for (final name in AdrApplyPreflightService.requiredTables)
            name: table(name, primaryKey: ['${name}_ID']),
        },
        foreignKeys: const [],
      );

      expect(report.hasPrimaryKeyStructure, isTrue);
      expect(report.canUpdateMatchedRows, isFalse);
      expect(report.canInsertNewRows, isFalse);
      expect(report.canDeleteRows, isFalse);
    });
  });
}
