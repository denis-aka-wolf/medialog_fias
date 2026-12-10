import '../update/gar_address_object_record.dart';
import 'adr_gar_match_planner.dart';
import 'mssql_adr_apply_preflight.dart';
import 'mssql_database.dart';
import 'sql_server_bridge_client.dart';

/// Executes the GAR-to-ADR identity preview using bounded SELECT-only queries.
///
/// The caller supplies the same preflight report shown in the UI, so missing
/// tables and schema differences are handled explicitly. No SQL write method
/// is called by this service.
class MssqlAdrGarMatchService {
  MssqlAdrGarMatchService(this.database);

  final MssqlDatabase database;

  static const _tableIds = <String, String>{
    'ADR_OBLAST': 'ADR_OBLAST_ID',
    'ADR_REGION': 'ADR_REGION_ID',
    'ADR_GOROD': 'ADR_GOROD_ID',
    'ADR_PLAN_ELEMENT': 'ADR_PLAN_ELEMENT_ID',
    'ADR_STREET': 'ADR_STREET_ID',
  };

  /// Analyzes actual GAR records in bounded batches.
  ///
  /// The query uses at most two parameters per GAR row. A batch size of 400
  /// stays below SQL Server's 2,100-parameter limit with room to spare.
  Future<AdrGarMatchReport> analyze({
    required AdrApplyPreflightReport preflight,
    required Stream<GarAddressObjectRecord> garObjects,
    Set<String> duplicateSourceGuids = const <String>{},
    int batchSize = 400,
    int sampleLimit = 500,
  }) async {
    if (batchSize < 1 || batchSize > 900) {
      throw ArgumentError.value(
        batchSize,
        'batchSize',
        'Допустимо от 1 до 900.',
      );
    }
    if (sampleLimit < 0 || sampleLimit > 10000) {
      throw ArgumentError.value(sampleLimit, 'sampleLimit');
    }
    if (preflight.missingTables.isNotEmpty) {
      throw StateError(
        'Нельзя анализировать ADR: отсутствуют таблицы '
        '${preflight.missingTables.join(', ')}.',
      );
    }

    final planner = const AdrGarMatchPlanner();
    final totals = <AdrGarMatchStatus, int>{
      for (final status in AdrGarMatchStatus.values) status: 0,
    };
    final samples = <AdrGarMatchResult>[];
    final tableCounts = <String, int>{};
    var totalGarObjects = 0;
    var nonActualGarRecords = 0;
    var duplicateSourceGuidOccurrences = 0;
    var batch = <GarAddressObjectRecord>[];

    Future<void> processBatch() async {
      if (batch.isEmpty) return;
      final rows = await _loadAdrCandidates(preflight, batch);
      final remainingSamples = sampleLimit - samples.length;
      final report = planner.plan(
        garObjects: batch,
        adrRows: rows,
        sampleLimit: remainingSamples < 500 ? remainingSamples : 500,
      );
      totals[AdrGarMatchStatus.uniqueGuid] =
          totals[AdrGarMatchStatus.uniqueGuid]! + report.uniqueGuidMatches;
      totals[AdrGarMatchStatus.ambiguousGuid] =
          totals[AdrGarMatchStatus.ambiguousGuid]! + report.ambiguousGuidMatches;
      totals[AdrGarMatchStatus.objectIdCandidate] =
          totals[AdrGarMatchStatus.objectIdCandidate]! +
          report.objectIdCandidates;
      totals[AdrGarMatchStatus.ambiguousObjectId] =
          totals[AdrGarMatchStatus.ambiguousObjectId]! +
          report.ambiguousObjectIdMatches;
      totals[AdrGarMatchStatus.identityConflict] =
          totals[AdrGarMatchStatus.identityConflict]! + report.identityConflicts;
      totals[AdrGarMatchStatus.unmatched] =
          totals[AdrGarMatchStatus.unmatched]! + report.unmatched;
      totals[AdrGarMatchStatus.duplicateSourceGuid] =
          totals[AdrGarMatchStatus.duplicateSourceGuid]! +
          report.duplicateSourceGuidOccurrences;
      duplicateSourceGuidOccurrences += report.duplicateSourceGuidOccurrences;
      for (final entry in report.sourceTableCounts.entries) {
        tableCounts[entry.key] = (tableCounts[entry.key] ?? 0) + entry.value;
      }
      if (samples.length < sampleLimit) {
        samples.addAll(
          report.samples.take(sampleLimit - samples.length),
        );
      }
      batch = <GarAddressObjectRecord>[];
    }

    await for (final record in garObjects) {
      totalGarObjects++;
      if (record.isActual != '1') {
        nonActualGarRecords++;
        continue;
      }

      final guid = record.objectGuid.trim().toLowerCase();
      if (duplicateSourceGuids.contains(guid)) {
        duplicateSourceGuidOccurrences++;
        totals[AdrGarMatchStatus.duplicateSourceGuid] =
            totals[AdrGarMatchStatus.duplicateSourceGuid]! + 1;
        if (samples.length < sampleLimit) {
          samples.add(
            AdrGarMatchResult(
              recordId: record.recordId,
              objectId: record.objectId,
              objectGuid: record.objectGuid,
              name: record.name,
              level: record.level,
              typeName: record.typeName,
              status: AdrGarMatchStatus.duplicateSourceGuid,
              guidMatches: const [],
              objectIdMatches: const [],
              explanation:
                  'В текущем наборе ГАР повторяется OBJECTGUID. '
                  'Запись исключена из автоматического сопоставления.',
            ),
          );
        }
        continue;
      }

      batch.add(record);
      if (batch.length >= batchSize) await processBatch();
    }
    await processBatch();

    return AdrGarMatchReport(
      totalGarObjects: totalGarObjects,
      nonActualGarRecords: nonActualGarRecords,
      uniqueGuidMatches: totals[AdrGarMatchStatus.uniqueGuid]!,
      ambiguousGuidMatches: totals[AdrGarMatchStatus.ambiguousGuid]!,
      objectIdCandidates: totals[AdrGarMatchStatus.objectIdCandidate]!,
      ambiguousObjectIdMatches: totals[AdrGarMatchStatus.ambiguousObjectId]!,
      identityConflicts: totals[AdrGarMatchStatus.identityConflict]!,
      unmatched: totals[AdrGarMatchStatus.unmatched]!,
      duplicateSourceGuidOccurrences: duplicateSourceGuidOccurrences,
      samples: List.unmodifiable(samples),
      sourceTableCounts: Map.unmodifiable(tableCounts),
    );
  }

  Future<List<AdrExistingAddressRow>> _loadAdrCandidates(
    AdrApplyPreflightReport preflight,
    List<GarAddressObjectRecord> records,
  ) async {
    final guids = records
        .map((record) => record.objectGuid.trim().toLowerCase())
        .toSet()
        .toList(growable: false);
    final objectIds = records
        .map((record) => int.tryParse(record.objectId))
        .whereType<int>()
        .where((value) => value >= -2147483648 && value <= 2147483647)
        .toSet()
        .toList(growable: false);

    final parameters = <String, Object?>{};
    final guidParameters = <String>[];
    for (var index = 0; index < guids.length; index++) {
      final name = 'guid_$index';
      guidParameters.add('@$name');
      parameters[name] = SqlServerParameter(
        'varchar',
        guids[index],
        size: 36,
      );
    }
    final objectIdParameters = <String>[];
    for (var index = 0; index < objectIds.length; index++) {
      final name = 'object_id_$index';
      objectIdParameters.add('@$name');
      parameters[name] = SqlServerParameter('int', objectIds[index]);
    }

    final branches = <String>[];
    for (final entry in _tableIds.entries) {
      final table = preflight.tables[entry.key];
      if (table == null || !table.exists) continue;
      final hasGuid = table.columns.containsKey('AOGUID');
      final hasObjectId = table.columns.containsKey('OBJECTID');
      if ((!hasGuid || guidParameters.isEmpty) &&
          (!hasObjectId || objectIdParameters.isEmpty)) {
        continue;
      }

      final predicates = <String>[];
      if (hasGuid && guidParameters.isNotEmpty) {
        predicates.add('t.AOGUID IN (${guidParameters.join(', ')})');
      }
      if (hasObjectId && objectIdParameters.isNotEmpty) {
        predicates.add('t.OBJECTID IN (${objectIdParameters.join(', ')})');
      }
      final aoguid = hasGuid
          ? 'CAST(t.AOGUID AS varchar(36))'
          : 'CAST(NULL AS varchar(36))';
      final objectId = hasObjectId
          ? 'CAST(t.OBJECTID AS int)'
          : 'CAST(NULL AS int)';
      final name = table.columns.containsKey('NAME')
          ? 'CAST(t.NAME AS nvarchar(255))'
          : 'CAST(NULL AS nvarchar(255))';
      final socr = table.columns.containsKey('SOCR')
          ? 'CAST(t.SOCR AS nvarchar(50))'
          : 'CAST(NULL AS nvarchar(50))';

      branches.add('''
        SELECT
          '${entry.key}' AS table_name,
          CAST(t.${entry.value} AS int) AS record_id,
          $aoguid AS aoguid,
          $objectId AS object_id,
          $name AS name,
          $socr AS socr
        FROM dbo.[${entry.key}] AS t
        WHERE ${predicates.join(' OR ')}
      ''');
    }

    if (branches.isEmpty) return const <AdrExistingAddressRow>[];
    final rows = await database.connection.queryRows(
      branches.join('\nUNION ALL\n'),
      parameters: parameters,
    );
    return rows
        .map(
          (row) => AdrExistingAddressRow(
            tableName: row['table_name']?.toString() ?? '',
            recordId: _intValue(row['record_id']),
            aoguid: _nullableString(row['aoguid']),
            objectId: _nullableInt(row['object_id']),
            name: _nullableString(row['name']),
            socr: _nullableString(row['socr']),
          ),
        )
        .toList(growable: false);
  }

  static int _intValue(Object? value) =>
      value is num ? value.toInt() : int.tryParse(value?.toString() ?? '') ?? 0;

  static int? _nullableInt(Object? value) =>
      value == null ? null : _intValue(value);

  static String? _nullableString(Object? value) =>
      value == null ? null : value.toString();
}
