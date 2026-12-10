import 'dart:convert';

import 'gar_database.dart';

/// Сводка фактического распределения адресных объектов ГАР.
class GarObjectClassificationGroup {
  const GarObjectClassificationGroup({
    required this.level,
    required this.typeName,
    required this.totalCount,
    required this.actualCount,
    required this.activeCount,
    required this.samples,
  });

  final String level;
  final String typeName;
  final int totalCount;
  final int actualCount;
  final int activeCount;
  final List<String> samples;
}

/// Краткое содержимое справочного XML-семейства.
class GarDictionaryFamilySummary {
  const GarDictionaryFamilySummary({
    required this.family,
    required this.recordCount,
    required this.samples,
  });

  final String family;
  final int recordCount;
  final List<Map<String, String>> samples;
}

/// Классификация проблем ссылки из иерархии на AS_ADDR_OBJ.
class GarHierarchyReferenceIssue {
  const GarHierarchyReferenceIssue({
    required this.side,
    required this.objectId,
    required this.referenceCount,
    required this.resolvedCurrentCount,
    required this.message,
  });

  final String side;
  final String objectId;
  final int referenceCount;
  final int resolvedCurrentCount;
  final String message;
}

/// Диагностика одного семейства иерархии.
class GarHierarchyClassificationSummary {
  const GarHierarchyClassificationSummary({
    required this.kind,
    required this.totalCount,
    required this.activeCount,
    required this.withParentCount,
    required this.missingChildCount,
    required this.historicalOnlyChildCount,
    required this.ambiguousChildCount,
    required this.missingParentCount,
    required this.historicalOnlyParentCount,
    required this.ambiguousParentCount,
    required this.issues,
  });

  final String kind;
  final int totalCount;
  final int activeCount;
  final int withParentCount;
  final int missingChildCount;
  final int historicalOnlyChildCount;
  final int ambiguousChildCount;
  final int missingParentCount;
  final int historicalOnlyParentCount;
  final int ambiguousParentCount;
  final List<GarHierarchyReferenceIssue> issues;
}

/// Полный read-only профиль классификатора для подготовки сопоставления ADR.
class GarClassificationProfile {
  const GarClassificationProfile({
    required this.releaseId,
    required this.totalAddressObjects,
    required this.actualAddressObjects,
    required this.activeActualAddressObjects,
    required this.duplicateActualObjectIdGroups,
    required this.groups,
    required this.dictionaries,
    required this.hierarchies,
  });

  final String? releaseId;
  final int totalAddressObjects;
  final int actualAddressObjects;
  final int activeActualAddressObjects;
  final int duplicateActualObjectIdGroups;
  final List<GarObjectClassificationGroup> groups;
  final List<GarDictionaryFamilySummary> dictionaries;
  final List<GarHierarchyClassificationSummary> hierarchies;

  bool get hasDictionaryData =>
      dictionaries.any((item) => item.recordCount > 0);
}

/// Формирует профиль по локальной SQLite ГАР. Никаких записей не выполняет.
class GarClassificationProfileService {
  const GarClassificationProfileService(this._database);

  final GarDatabase _database;

  GarClassificationProfile inspect({int sampleLimit = 5}) {
    if (sampleLimit < 1 || sampleLimit > 20) {
      throw ArgumentError.value(sampleLimit, 'sampleLimit');
    }

    final db = _database.database;
    final releaseId = _database.getMetadata('current_release_id');
    final objectTotals = db.select('''
      SELECT COUNT(*) AS total_count,
             SUM(CASE WHEN is_actual = '1' THEN 1 ELSE 0 END) AS actual_count,
             SUM(CASE WHEN is_actual = '1' AND is_active = '1'
                      THEN 1 ELSE 0 END) AS active_count
      FROM gar_addr_object_records
    ''').first;
    final duplicateIds =
        db.select('''
      SELECT COUNT(*) AS group_count
      FROM (
        SELECT object_id
        FROM gar_addr_object_records
        WHERE is_actual = '1'
        GROUP BY object_id
        HAVING COUNT(*) > 1
      )
    ''').first['group_count']
            as int;

    final groups = <GarObjectClassificationGroup>[];
    final distributionRows = db.select('''
      SELECT level, type_name,
             COUNT(*) AS total_count,
             SUM(CASE WHEN is_actual = '1' THEN 1 ELSE 0 END) AS actual_count,
             SUM(CASE WHEN is_actual = '1' AND is_active = '1'
                      THEN 1 ELSE 0 END) AS active_count
      FROM gar_addr_object_records
      GROUP BY level, type_name
      ORDER BY CAST(level AS INTEGER), type_name COLLATE NOCASE
    ''');
    for (final row in distributionRows) {
      final level = row['level'] as String;
      final typeName = row['type_name'] as String;
      final samples = db
          .select(
            '''
        SELECT name
        FROM gar_addr_object_records
        WHERE level = ? AND type_name = ? AND is_actual = '1'
        ORDER BY name COLLATE NOCASE
        LIMIT ?
        ''',
            [level, typeName, sampleLimit],
          )
          .map((item) => item['name'] as String)
          .toList(growable: false);
      groups.add(
        GarObjectClassificationGroup(
          level: level,
          typeName: typeName,
          totalCount: row['total_count'] as int,
          actualCount: row['actual_count'] as int,
          activeCount: row['active_count'] as int,
          samples: samples,
        ),
      );
    }

    final dictionaries = [
      _readDictionary('objectLevels', releaseId, sampleLimit),
      _readDictionary('addressObjectTypes', releaseId, sampleLimit),
    ];
    final hierarchies = [
      _readHierarchy('administrative', sampleLimit),
      _readHierarchy('municipal', sampleLimit),
    ];

    return GarClassificationProfile(
      releaseId: releaseId,
      totalAddressObjects: objectTotals['total_count'] as int? ?? 0,
      actualAddressObjects: objectTotals['actual_count'] as int? ?? 0,
      activeActualAddressObjects: objectTotals['active_count'] as int? ?? 0,
      duplicateActualObjectIdGroups: duplicateIds,
      groups: groups,
      dictionaries: dictionaries,
      hierarchies: hierarchies,
    );
  }

  GarDictionaryFamilySummary _readDictionary(
    String family,
    String? releaseId,
    int sampleLimit,
  ) {
    final db = _database.database;
    final where = releaseId == null
        ? 'family = ?'
        : 'family = ? AND release_id = ?';
    final args = releaseId == null
        ? <Object?>[family]
        : <Object?>[family, releaseId];
    final count =
        db
                .select(
                  'SELECT COUNT(*) AS row_count FROM gar_family_records WHERE $where',
                  args,
                )
                .first['row_count']
            as int;
    final rows = db.select(
      '''
      SELECT attributes_json
      FROM gar_family_records
      WHERE $where
      ORDER BY source_path, row_number
      LIMIT ?
      ''',
      [...args, sampleLimit],
    );
    final samples = <Map<String, String>>[];
    for (final row in rows) {
      final decoded = jsonDecode(row['attributes_json'] as String);
      if (decoded is! Map<String, dynamic>) continue;
      samples.add({
        for (final entry in decoded.entries)
          if (entry.value is String) entry.key: entry.value as String,
      });
    }
    return GarDictionaryFamilySummary(
      family: family,
      recordCount: count,
      samples: samples,
    );
  }

  GarHierarchyClassificationSummary _readHierarchy(
    String kind,
    int sampleLimit,
  ) {
    final db = _database.database;
    final totals = db
        .select(
          '''
      SELECT COUNT(*) AS total_count,
             SUM(CASE WHEN is_active = '1' THEN 1 ELSE 0 END) AS active_count,
             SUM(CASE WHEN parent_object_id IS NOT NULL
                       AND parent_object_id <> '' THEN 1 ELSE 0 END) AS parent_count
      FROM gar_hierarchy_records
      WHERE hierarchy_kind = ?
      ''',
          [kind],
        )
        .first;

    const objectIndex = '''
      WITH object_index AS (
        SELECT object_id,
               COUNT(*) AS all_count,
               SUM(CASE WHEN is_actual = '1' THEN 1 ELSE 0 END) AS actual_count,
               SUM(CASE WHEN is_actual = '1' AND is_active = '1'
                        THEN 1 ELSE 0 END) AS current_count
        FROM gar_addr_object_records
        GROUP BY object_id
      )
    ''';
    final missingChild =
        db
                .select(
                  '''
      $objectIndex
      SELECT COUNT(*) AS issue_count
      FROM gar_hierarchy_records h
      LEFT JOIN object_index i ON i.object_id = h.object_id
      WHERE h.hierarchy_kind = ? AND h.is_active = '1' AND i.object_id IS NULL
      ''',
                  [kind],
                )
                .first['issue_count']
            as int;
    final historicalChild =
        db
                .select(
                  '''
      $objectIndex
      SELECT COUNT(*) AS issue_count
      FROM gar_hierarchy_records h
      JOIN object_index i ON i.object_id = h.object_id
      WHERE h.hierarchy_kind = ? AND h.is_active = '1' AND i.actual_count = 0
      ''',
                  [kind],
                )
                .first['issue_count']
            as int;
    final ambiguousChild =
        db
                .select(
                  '''
      $objectIndex
      SELECT COUNT(*) AS issue_count
      FROM gar_hierarchy_records h
      JOIN object_index i ON i.object_id = h.object_id
      WHERE h.hierarchy_kind = ? AND h.is_active = '1' AND i.current_count > 1
      ''',
                  [kind],
                )
                .first['issue_count']
            as int;

    final missingParent =
        db
                .select(
                  '''
      ${objectIndex}
      SELECT COUNT(*) AS issue_count
      FROM gar_hierarchy_records h
      LEFT JOIN object_index i ON i.object_id = h.parent_object_id
      WHERE h.hierarchy_kind = ? AND h.is_active = '1'
        AND h.parent_object_id IS NOT NULL AND h.parent_object_id <> ''
        AND i.object_id IS NULL
      ''',
                  [kind],
                )
                .first['issue_count']
            as int;
    final historicalParent =
        db
                .select(
                  '''
      $objectIndex
      SELECT COUNT(*) AS issue_count
      FROM gar_hierarchy_records h
      JOIN object_index i ON i.object_id = h.parent_object_id
      WHERE h.hierarchy_kind = ? AND h.is_active = '1'
        AND h.parent_object_id IS NOT NULL AND h.parent_object_id <> ''
        AND i.actual_count = 0
      ''',
                  [kind],
                )
                .first['issue_count']
            as int;
    final ambiguousParent =
        db
                .select(
                  '''
      $objectIndex
      SELECT COUNT(*) AS issue_count
      FROM gar_hierarchy_records h
      JOIN object_index i ON i.object_id = h.parent_object_id
      WHERE h.hierarchy_kind = ? AND h.is_active = '1'
        AND h.parent_object_id IS NOT NULL AND h.parent_object_id <> ''
        AND i.current_count > 1
      ''',
                  [kind],
                )
                .first['issue_count']
            as int;

    final issues = <GarHierarchyReferenceIssue>[];
    void addIssues(String side, String joinColumn, String label) {
      final rows = db.select(
        '''
        $objectIndex
        SELECT h.$joinColumn AS object_id, COUNT(*) AS reference_count,
               COALESCE(i.current_count, 0) AS current_count,
               COALESCE(i.actual_count, 0) AS actual_count
        FROM gar_hierarchy_records h
        LEFT JOIN object_index i ON i.object_id = h.$joinColumn
        WHERE h.hierarchy_kind = ? AND h.is_active = '1'
          AND h.$joinColumn IS NOT NULL AND h.$joinColumn <> ''
          AND (i.object_id IS NULL OR COALESCE(i.actual_count, 0) = 0
               OR COALESCE(i.current_count, 0) > 1)
        GROUP BY h.$joinColumn
        ORDER BY reference_count DESC, object_id
        LIMIT ?
        ''',
        [kind, sampleLimit],
      );
      for (final row in rows) {
        final current = row['current_count'] as int;
        final actual = row['actual_count'] as int;
        final message = actual == 0
            ? 'Ссылка $label не разрешается в актуальную запись AS_ADDR_OBJ.'
            : current > 1
            ? 'Для ссылки $label найдено несколько активных актуальных записей.'
            : 'Объект $label отсутствует в AS_ADDR_OBJ.';
        issues.add(
          GarHierarchyReferenceIssue(
            side: side,
            objectId: row['object_id'] as String,
            referenceCount: row['reference_count'] as int,
            resolvedCurrentCount: current,
            message: message,
          ),
        );
      }
    }

    addIssues('child', 'object_id', 'OBJECTID');
    addIssues('parent', 'parent_object_id', 'PARENTOBJID');

    return GarHierarchyClassificationSummary(
      kind: kind,
      totalCount: totals['total_count'] as int? ?? 0,
      activeCount: totals['active_count'] as int? ?? 0,
      withParentCount: totals['parent_count'] as int? ?? 0,
      missingChildCount: missingChild,
      historicalOnlyChildCount: historicalChild,
      ambiguousChildCount: ambiguousChild,
      missingParentCount: missingParent,
      historicalOnlyParentCount: historicalParent,
      ambiguousParentCount: ambiguousParent,
      issues: issues,
    );
  }
}
