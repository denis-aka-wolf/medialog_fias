import 'dart:convert';

import 'gar_classification_profile.dart';
import 'gar_database.dart';
import 'mssql_adr_apply_preflight.dart';
import 'mssql_database.dart';

/// Одно значение SOCR из конкретной таблицы ADR и число его употреблений.
class AdrGarSocrValue {
  const AdrGarSocrValue({
    required this.value,
    required this.rowCount,
  });

  final String value;
  final int rowCount;
}

/// Набор фактических SOCR в одной таблице Medialog.
class AdrGarSocrTableSnapshot {
  const AdrGarSocrTableSnapshot({
    required this.tableName,
    required this.exists,
    required this.hasSocrColumn,
    required this.values,
  });

  final String tableName;
  final bool exists;
  final bool hasSocrColumn;
  final List<AdrGarSocrValue> values;
}

/// Строка AS_ADDR_OBJ_TYPES, в которой значение TYPENAME найдено
/// в одном или нескольких исходных XML-атрибутах.
class AdrGarDictionaryTypeCandidate {
  const AdrGarDictionaryTypeCandidate({
    required this.attributes,
    required this.matchingAttributeNames,
    required this.levelMatches,
  });

  final Map<String, String> attributes;
  final List<String> matchingAttributeNames;

  /// null означает, что в строке справочника нет атрибута LEVEL.
  final bool? levelMatches;
}

/// Кандидатное соответствие группы ГАР таблицам ADR_*.
/// Совпадение SOCR является только текстовым признаком, не правилом записи.
class AdrGarClassificationCandidate {
  const AdrGarClassificationCandidate({
    required this.level,
    required this.typeName,
    required this.actualCount,
    required this.activeCount,
    required this.samples,
    required this.dictionaryCandidates,
    required this.socrTableMatches,
  });

  final String level;
  final String typeName;
  final int actualCount;
  final int activeCount;
  final List<String> samples;
  final List<AdrGarDictionaryTypeCandidate> dictionaryCandidates;
  final List<String> socrTableMatches;

  bool get hasExactSocrMatch => socrTableMatches.isNotEmpty;
}

/// Отчёт сопоставления словаря ГАР с реальными значениями SOCR Medialog.
class AdrGarClassificationCrosscheckReport {
  const AdrGarClassificationCrosscheckReport({
    required this.releaseId,
    required this.candidates,
    required this.socrTables,
    required this.dictionaryRecordCount,
  });

  final String? releaseId;
  final List<AdrGarClassificationCandidate> candidates;
  final List<AdrGarSocrTableSnapshot> socrTables;
  final int dictionaryRecordCount;

  int get groupsWithSocrMatch =>
      candidates.where((item) => item.hasExactSocrMatch).length;

  int get groupsWithoutDictionaryMatch =>
      candidates.where((item) => item.dictionaryCandidates.isEmpty).length;
}

/// Читает SOCR из Medialog и сравнивает его с TYPENAME и исходным словарём ГАР.
/// Никаких записей в обе базы не выполняет.
class AdrGarClassificationCrosscheckService {
  const AdrGarClassificationCrosscheckService({
    required this.garDatabase,
    required this.medialogDatabase,
  });

  final GarDatabase garDatabase;
  final MssqlDatabase medialogDatabase;

  Future<AdrGarClassificationCrosscheckReport> inspect({
    required AdrApplyPreflightReport preflight,
    int sampleLimit = 5,
  }) async {
    if (sampleLimit < 1 || sampleLimit > 20) {
      throw ArgumentError.value(sampleLimit, 'sampleLimit');
    }

    final profile = GarClassificationProfileService(
      garDatabase,
    ).inspect(sampleLimit: sampleLimit);
    final releaseId = profile.releaseId;
    final dictionaryRows = _readAddressObjectTypes(releaseId);
    final socrTables = await _readSocrTables(preflight);
    final candidates = AdrGarClassificationCandidatePlanner.build(
      groups: profile.groups,
      dictionaryRows: dictionaryRows,
      socrTables: socrTables,
    );

    return AdrGarClassificationCrosscheckReport(
      releaseId: releaseId,
      candidates: candidates,
      socrTables: socrTables,
      dictionaryRecordCount: dictionaryRows.length,
    );
  }

  List<Map<String, String>> _readAddressObjectTypes(String? releaseId) {
    final where = releaseId == null
        ? 'family = ?'
        : 'family = ? AND release_id = ?';
    final args = releaseId == null
        ? <Object?>['addressObjectTypes']
        : <Object?>['addressObjectTypes', releaseId];
    final rows = garDatabase.database.select(
      '''
      SELECT attributes_json
      FROM gar_family_records
      WHERE $where
      ORDER BY source_path, row_number
      ''',
      args,
    );
    final result = <Map<String, String>>[];
    for (final row in rows) {
      final decoded = jsonDecode(row['attributes_json'] as String);
      if (decoded is! Map<String, dynamic>) continue;
      result.add({
        for (final entry in decoded.entries)
          if (entry.value is String)
            entry.key.toUpperCase(): (entry.value as String).trim(),
      });
    }
    return result;
  }

  Future<List<AdrGarSocrTableSnapshot>> _readSocrTables(
    AdrApplyPreflightReport preflight,
  ) async {
    final result = <AdrGarSocrTableSnapshot>[];
    for (final tableName in AdrApplyPreflightService.addressTables.toList()
      ..sort()) {
      final table = preflight.tables[tableName];
      if (table == null || !table.exists) {
        result.add(
          AdrGarSocrTableSnapshot(
            tableName: tableName,
            exists: false,
            hasSocrColumn: false,
            values: const [],
          ),
        );
        continue;
      }
      if (!table.columns.containsKey('SOCR')) {
        result.add(
          AdrGarSocrTableSnapshot(
            tableName: tableName,
            exists: true,
            hasSocrColumn: false,
            values: const [],
          ),
        );
        continue;
      }

      final rows = await medialogDatabase.connection.queryRows('''
        SELECT
          LTRIM(RTRIM(CAST(SOCR AS nvarchar(4000)))) AS socr,
          COUNT_BIG(*) AS row_count
        FROM dbo.[$tableName]
        WHERE SOCR IS NOT NULL
          AND LTRIM(RTRIM(CAST(SOCR AS nvarchar(4000)))) <> ''
        GROUP BY LTRIM(RTRIM(CAST(SOCR AS nvarchar(4000))))
        ORDER BY LTRIM(RTRIM(CAST(SOCR AS nvarchar(4000))))
      ''');
      result.add(
        AdrGarSocrTableSnapshot(
          tableName: tableName,
          exists: true,
          hasSocrColumn: true,
          values: rows
              .map(
                (row) => AdrGarSocrValue(
                  value: row['socr']?.toString() ?? '',
                  rowCount: (row['row_count'] as num).toInt(),
                ),
              )
              .where((item) => item.value.isNotEmpty)
              .toList(growable: false),
        ),
      );
    }
    return result;
  }
}

/// Чистая логика текстового сравнения, изолированная от SQL и SQLite.
class AdrGarClassificationCandidatePlanner {
  const AdrGarClassificationCandidatePlanner._();

  static List<AdrGarClassificationCandidate> build({
    required List<GarObjectClassificationGroup> groups,
    required List<Map<String, String>> dictionaryRows,
    required List<AdrGarSocrTableSnapshot> socrTables,
  }) {
    final result = <AdrGarClassificationCandidate>[];
    for (final group in groups.where((item) => item.actualCount > 0)) {
      final normalizedType = _normalize(group.typeName);
      final dictionaryCandidates = <AdrGarDictionaryTypeCandidate>[];
      if (normalizedType.isNotEmpty) {
        for (final attributes in dictionaryRows) {
          final matchingNames = attributes.entries
              .where((entry) => _normalize(entry.value) == normalizedType)
              .map((entry) => entry.key)
              .toList(growable: false);
          if (matchingNames.isEmpty) continue;
          final dictionaryLevel = attributes['LEVEL'];
          dictionaryCandidates.add(
            AdrGarDictionaryTypeCandidate(
              attributes: Map<String, String>.unmodifiable(attributes),
              matchingAttributeNames: matchingNames,
              levelMatches: dictionaryLevel == null
                  ? null
                  : _normalize(dictionaryLevel) == _normalize(group.level),
            ),
          );
        }
      }

      final matchingTables = <String>[];
      for (final table in socrTables) {
        if (normalizedType.isEmpty ||
            !table.exists ||
            !table.hasSocrColumn) {
          continue;
        }
        if (table.values.any(
          (value) => _normalize(value.value) == normalizedType,
        )) {
          matchingTables.add(table.tableName);
        }
      }
      result.add(
        AdrGarClassificationCandidate(
          level: group.level,
          typeName: group.typeName,
          actualCount: group.actualCount,
          activeCount: group.activeCount,
          samples: group.samples,
          dictionaryCandidates: dictionaryCandidates,
          socrTableMatches: matchingTables,
        ),
      );
    }
    return result;
  }

  static String _normalize(String value) => value.trim().toLowerCase();
}
