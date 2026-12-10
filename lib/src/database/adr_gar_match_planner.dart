import '../update/gar_address_object_record.dart';

/// One existing Medialog address row used by the read-only GAR matcher.
class AdrExistingAddressRow {
  const AdrExistingAddressRow({
    required this.tableName,
    required this.recordId,
    this.aoguid,
    this.objectId,
    this.name,
    this.socr,
  });

  final String tableName;
  final int recordId;
  final String? aoguid;
  final int? objectId;
  final String? name;
  final String? socr;

  String get stableKey => '$tableName:$recordId';
}

enum AdrGarMatchStatus {
  uniqueGuid,
  ambiguousGuid,
  objectIdCandidate,
  ambiguousObjectId,
  identityConflict,
  unmatched,
  duplicateSourceGuid,
}

/// Read-only match result for one GAR address object.
class AdrGarMatchResult {
  const AdrGarMatchResult({
    required this.recordId,
    required this.objectId,
    required this.objectGuid,
    required this.name,
    required this.level,
    required this.typeName,
    required this.status,
    required this.guidMatches,
    required this.objectIdMatches,
    required this.explanation,
  });

  final String recordId;
  final String objectId;
  final String objectGuid;
  final String name;
  final String level;
  final String typeName;
  final AdrGarMatchStatus status;
  final List<AdrExistingAddressRow> guidMatches;
  final List<AdrExistingAddressRow> objectIdMatches;
  final String explanation;
}

/// Aggregated, non-mutating preview. Samples are bounded to avoid retaining a
/// full GAR release in memory.
class AdrGarMatchReport {
  const AdrGarMatchReport({
    required this.totalGarObjects,
    required this.nonActualGarRecords,
    required this.uniqueGuidMatches,
    required this.ambiguousGuidMatches,
    required this.objectIdCandidates,
    required this.ambiguousObjectIdMatches,
    required this.identityConflicts,
    required this.unmatched,
    required this.duplicateSourceGuidOccurrences,
    required this.samples,
    required this.sourceTableCounts,
  });

  final int totalGarObjects;
  final int nonActualGarRecords;
  final int uniqueGuidMatches;
  final int ambiguousGuidMatches;
  final int objectIdCandidates;
  final int ambiguousObjectIdMatches;
  final int identityConflicts;
  final int unmatched;
  final int duplicateSourceGuidOccurrences;
  final List<AdrGarMatchResult> samples;
  final Map<String, int> sourceTableCounts;

  bool get hasIdentityProblems =>
      ambiguousGuidMatches > 0 ||
      ambiguousObjectIdMatches > 0 ||
      identityConflicts > 0 ||
      duplicateSourceGuidOccurrences > 0;
}

/// Matches GAR identity fields against a read-only snapshot of ADR_* rows.
///
/// Only ISACTUAL=1 records are analyzed. GAR packages can contain historical
/// versions with the same OBJECTGUID; those rows are counted separately and
/// never mistaken for duplicate current objects.
///
/// A unique AOGUID match is an identity observation, not permission to update:
/// GAR LEVEL/TYPENAME to ADR table mapping and field conversion rules remain
/// separately unverified. OBJECTID is deliberately candidate-only.
class AdrGarMatchPlanner {
  const AdrGarMatchPlanner();

  AdrGarMatchReport plan({
    required Iterable<GarAddressObjectRecord> garObjects,
    required Iterable<AdrExistingAddressRow> adrRows,
    int sampleLimit = 500,
  }) {
    if (sampleLimit < 0 || sampleLimit > 10000) {
      throw ArgumentError.value(sampleLimit, 'sampleLimit');
    }

    final byGuid = <String, List<AdrExistingAddressRow>>{};
    final byObjectId = <int, List<AdrExistingAddressRow>>{};
    for (final row in adrRows) {
      final guid = _normalizeGuid(row.aoguid);
      if (guid != null) {
        byGuid.putIfAbsent(guid, () => []).add(row);
      }
      final objectId = row.objectId;
      if (objectId != null) {
        byObjectId.putIfAbsent(objectId, () => []).add(row);
      }
    }

    final counts = <AdrGarMatchStatus, int>{
      for (final status in AdrGarMatchStatus.values) status: 0,
    };
    final samples = <AdrGarMatchResult>[];
    final seenSourceGuids = <String>{};
    final sourceTableCounts = <String, int>{};
    var total = 0;
    var nonActualGarRecords = 0;
    var duplicateSourceGuidOccurrences = 0;

    for (final record in garObjects) {
      total++;
      if (record.isActual != '1') {
        nonActualGarRecords++;
        continue;
      }
      final guid = _normalizeGuid(record.objectGuid)!;
      final objectId = int.tryParse(record.objectId);
      final guidMatches = List<AdrExistingAddressRow>.unmodifiable(
        byGuid[guid] ?? const <AdrExistingAddressRow>[],
      );
      final objectIdMatches = List<AdrExistingAddressRow>.unmodifiable(
        objectId == null
            ? const <AdrExistingAddressRow>[]
            : byObjectId[objectId] ?? const <AdrExistingAddressRow>[],
      );

      final duplicateSourceGuid = !seenSourceGuids.add(guid);
      if (duplicateSourceGuid) duplicateSourceGuidOccurrences++;

      final AdrGarMatchStatus status;
      final String explanation;
      if (duplicateSourceGuid) {
        status = AdrGarMatchStatus.duplicateSourceGuid;
        explanation = 'В текущем наборе ГАР повторяется OBJECTGUID.';
      } else if (guidMatches.length > 1) {
        status = AdrGarMatchStatus.ambiguousGuid;
        explanation = 'В ADR_* найдено несколько строк с таким AOGUID.';
      } else if (guidMatches.length == 1 &&
          objectIdMatches.isNotEmpty &&
          (objectIdMatches.length > 1 ||
              !objectIdMatches.any(
                (row) => row.stableKey == guidMatches.single.stableKey,
              ))) {
        status = AdrGarMatchStatus.identityConflict;
        explanation =
            'AOGUID и OBJECTID указывают на разные строки Medialog.';
      } else if (guidMatches.length == 1) {
        status = AdrGarMatchStatus.uniqueGuid;
        explanation =
            'Найдено одно совпадение AOGUID. Таблица и поля для обновления '
            'ещё должны быть подтверждены профилем классификации.';
      } else if (objectIdMatches.length > 1) {
        status = AdrGarMatchStatus.ambiguousObjectId;
        explanation =
            'AOGUID не найден; OBJECTID совпадает с несколькими строками ADR_*.';
      } else if (objectIdMatches.length == 1) {
        status = AdrGarMatchStatus.objectIdCandidate;
        explanation =
            'AOGUID не найден; OBJECTID даёт только кандидата для ручной '
            'проверки, автоматическое сопоставление запрещено.';
      } else {
        status = AdrGarMatchStatus.unmatched;
        explanation = 'Совпадения по AOGUID и OBJECTID не найдены.';
      }

      counts[status] = counts[status]! + 1;
      if (samples.length < sampleLimit) {
        samples.add(
          AdrGarMatchResult(
            recordId: record.recordId,
            objectId: record.objectId,
            objectGuid: record.objectGuid,
            name: record.name,
            level: record.level,
            typeName: record.typeName,
            status: status,
            guidMatches: guidMatches,
            objectIdMatches: objectIdMatches,
            explanation: explanation,
          ),
        );
      }
      final matchedRows = <String, AdrExistingAddressRow>{
        for (final row in [...guidMatches, ...objectIdMatches])
          row.stableKey: row,
      };
      for (final row in matchedRows.values) {
        sourceTableCounts[row.tableName] =
            (sourceTableCounts[row.tableName] ?? 0) + 1;
      }
    }

    return AdrGarMatchReport(
      totalGarObjects: total,
      nonActualGarRecords: nonActualGarRecords,
      uniqueGuidMatches: counts[AdrGarMatchStatus.uniqueGuid]!,
      ambiguousGuidMatches: counts[AdrGarMatchStatus.ambiguousGuid]!,
      objectIdCandidates: counts[AdrGarMatchStatus.objectIdCandidate]!,
      ambiguousObjectIdMatches: counts[AdrGarMatchStatus.ambiguousObjectId]!,
      identityConflicts: counts[AdrGarMatchStatus.identityConflict]!,
      unmatched: counts[AdrGarMatchStatus.unmatched]!,
      duplicateSourceGuidOccurrences: duplicateSourceGuidOccurrences,
      samples: List.unmodifiable(samples),
      sourceTableCounts: Map.unmodifiable(sourceTableCounts),
    );
  }

  static String? _normalizeGuid(String? value) {
    final normalized = value?.trim().toLowerCase();
    return normalized == null || normalized.isEmpty ? null : normalized;
  }
}
