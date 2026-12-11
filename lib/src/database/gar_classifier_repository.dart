import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../update/gar_address_object_record.dart';
import '../update/gar_administrative_hierarchy_record.dart';
import '../update/gar_municipal_hierarchy_record.dart';
import 'gar_database.dart';

/// Вид иерархии, сохраняемой в локальном классификаторе.
enum GarHierarchyKind {
  administrative('administrative'),
  municipal('municipal');

  const GarHierarchyKind(this.storageValue);

  final String storageValue;
}

/// Репозиторий записей адресных объектов и иерархий ГАР.
///
/// Исторические версии пока не записываются: их состав будет утверждён после
/// проверки реального delta-архива и правил применения операций.
class GarClassifierRepository {
  const GarClassifierRepository(this._database);

  final GarDatabase _database;

  /// Добавляет или обновляет адресный объект по GAR ID записи.
  void upsertAddressObject(GarAddressObjectRecord record) {
    final db = _database.database;
    db.execute(
      '''
      INSERT INTO gar_addr_object_records (
        record_id, object_id, object_guid, name, type_name, level,
        operation_type_id, change_id, update_date, start_date, end_date,
        is_actual, is_active, previous_record_id, next_record_id,
        attributes_json
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(record_id) DO UPDATE SET
        object_id = excluded.object_id,
        object_guid = excluded.object_guid,
        name = excluded.name,
        type_name = excluded.type_name,
        level = excluded.level,
        operation_type_id = excluded.operation_type_id,
        change_id = excluded.change_id,
        update_date = excluded.update_date,
        start_date = excluded.start_date,
        end_date = excluded.end_date,
        is_actual = excluded.is_actual,
        is_active = excluded.is_active,
        previous_record_id = excluded.previous_record_id,
        next_record_id = excluded.next_record_id,
        attributes_json = excluded.attributes_json
      ''',
      [
        record.recordId,
        record.objectId,
        record.objectGuid,
        record.name,
        record.typeName,
        record.level,
        record.operationTypeId,
        record.changeId,
        record.updateDate,
        record.startDate,
        record.endDate,
        record.isActual,
        record.isActive,
        record.previousObjectId,
        record.nextObjectId,
        jsonEncode(record.attributes),
      ],
    );
  }

  /// Добавляет или обновляет запись административной иерархии.
  void upsertAdministrativeHierarchy(GarAdministrativeHierarchyRecord record) {
    _upsertHierarchy(
      kind: GarHierarchyKind.administrative,
      id: record.id,
      objectId: record.objectId,
      parentObjectId: record.parentObjectId,
      changeId: record.changeId,
      isActive: record.isActive,
      updateDate: record.updateDate,
      startDate: record.startDate,
      endDate: record.endDate,
      path: record.path,
      attributes: record.attributes,
    );
  }

  /// Добавляет или обновляет запись муниципальной иерархии.
  void upsertMunicipalHierarchy(GarMunicipalHierarchyRecord record) {
    _upsertHierarchy(
      kind: GarHierarchyKind.municipal,
      id: record.id,
      objectId: record.objectId,
      parentObjectId: record.parentObjectId,
      changeId: record.changeId,
      isActive: record.isActive,
      updateDate: record.updateDate,
      startDate: record.startDate,
      endDate: record.endDate,
      path: record.path,
      attributes: record.attributes,
    );
  }

  void _upsertHierarchy({
    required GarHierarchyKind kind,
    required String id,
    required String objectId,
    required String? parentObjectId,
    required String changeId,
    required String isActive,
    required String updateDate,
    required String startDate,
    required String endDate,
    required String path,
    required Map<String, String> attributes,
  }) {
    _database.database.execute(
      '''
      INSERT INTO gar_hierarchy_records (
        hierarchy_kind, record_id, object_id, parent_object_id, change_id,
        is_active, update_date, start_date, end_date, path, attributes_json
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(hierarchy_kind, record_id) DO UPDATE SET
        object_id = excluded.object_id,
        parent_object_id = excluded.parent_object_id,
        change_id = excluded.change_id,
        is_active = excluded.is_active,
        update_date = excluded.update_date,
        start_date = excluded.start_date,
        end_date = excluded.end_date,
        path = excluded.path,
        attributes_json = excluded.attributes_json
      ''',
      [
        kind.storageValue,
        id,
        objectId,
        parentObjectId,
        changeId,
        isActive,
        updateDate,
        startDate,
        endDate,
        path,
        jsonEncode(attributes),
      ],
    );
  }

  /// Потоково читает записи ГАР страницами из локальной SQLite.
  ///
  /// По умолчанию возвращает и актуальные, и исторические версии, чтобы
  /// анализатор мог посчитать их отдельно. Используется внутренний SQLite
  /// rowid как курсор, без загрузки всего выпуска в память и OFFSET.
  Stream<GarAddressObjectRecord> streamAddressObjects({
    int pageSize = 1000,
    bool actualOnly = false,
  }) async* {
    if (pageSize < 1 || pageSize > 10000) {
      throw ArgumentError.value(pageSize, 'pageSize');
    }

    final db = _database.database;
    var lastRowId = 0;
    while (true) {
      final rows = db.select(
        '''
        SELECT rowid AS cursor_id, attributes_json
        FROM gar_addr_object_records
        WHERE ${actualOnly ? "is_actual = '1' AND " : ''}rowid > ?
        ORDER BY rowid
        LIMIT ?
        ''',
        [lastRowId, pageSize],
      );
      if (rows.isEmpty) return;

      for (final row in rows) {
        lastRowId = row['cursor_id'] as int;
        final decoded = jsonDecode(row['attributes_json'] as String);
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException(
            'В локальном хранилище ГАР повреждены атрибуты адресного объекта.',
          );
        }
        yield GarAddressObjectRecord.parse(
          decoded.map((key, value) {
            if (value is! String) {
              throw FormatException(
                'Атрибут $key в локальном хранилище ГАР должен быть строкой.',
              );
            }
            return MapEntry(key, value);
          }),
        );
      }
      if (rows.length < pageSize) return;
    }
  }

  /// Возвращает GUID, повторяющиеся среди актуальных записей.
  ///
  /// SQL GROUP BY использует индекс по object_guid. В память попадают только
  /// сами повторяющиеся GUID, а не весь набор из миллионов адресных объектов.
  Set<String> findDuplicateActualObjectGuids() {
    final rows = _database.database.select('''
      SELECT lower(object_guid) AS object_guid
      FROM gar_addr_object_records
      WHERE is_actual = '1'
      GROUP BY lower(object_guid)
      HAVING COUNT(*) > 1
    ''');
    return rows
        .map((row) => (row['object_guid'] as String).trim().toLowerCase())
        .toSet();
  }

  /// Ищет адресный объект по GUID и возвращает все сохранённые атрибуты.
  Map<String, Object?>? findAddressObjectByGuid(String guid) {
    final rows = _database.database.select(
      '''
      SELECT record_id, object_id, object_guid, name, type_name, level,
             operation_type_id, change_id, update_date, start_date, end_date,
             is_actual, is_active, attributes_json
      FROM gar_addr_object_records
      WHERE object_guid = ?
      ORDER BY record_id
      LIMIT 1
      ''',
      [guid],
    );
    if (rows.isEmpty) return null;

    final row = rows.first;
    final result = <String, Object?>{for (final key in row.keys) key: row[key]};
    result['attributes'] = jsonDecode(row['attributes_json'] as String);
    result.remove('attributes_json');
    return result;
  }

  /// Возвращает список субъектов РФ из административной иерархии ГАР.
  ///
  /// REGIONCODE берётся из AS_ADM_HIERARCHY, а название и уровень объекта
  /// сверяются с актуальной записью AS_ADDR_OBJ. Метод выполняет только чтение.
  List<GarRegionInfo> listRegions() {
    final rows = _database.database.select(r'''
      SELECT DISTINCT
        trim(CAST(json_extract(h.attributes_json, '$.REGIONCODE') AS TEXT))
          AS region_code,
        a.name AS region_name
      FROM gar_hierarchy_records h
      INNER JOIN gar_addr_object_records a
        ON a.object_id = h.object_id
      WHERE h.hierarchy_kind = 'administrative'
        AND a.level = '1'
        AND a.is_actual = '1'
        AND a.is_active = '1'
        AND json_extract(h.attributes_json, '$.REGIONCODE') IS NOT NULL
        AND trim(CAST(json_extract(h.attributes_json, '$.REGIONCODE') AS TEXT)) <> ''
      ORDER BY CAST(region_code AS INTEGER), region_name
    ''');
    return rows
        .map(
          (row) => GarRegionInfo(
            code: row['region_code'] as String,
            name: row['region_name'] as String,
          ),
        )
        .toList(growable: false);
  }

  /// Удаляет сохранённые записи внутри транзакции вызывающего кода.
  ///
  /// Метод не запускает транзакцию сам, чтобы вызывающий код мог очищать
  /// несколько семейств как единую операцию.
  void clearClassifierRecords() {
    final db = _database.database;
    db.execute('DELETE FROM gar_addr_object_records');
    db.execute('DELETE FROM gar_hierarchy_records');
  }
}

/// Reuses SQLite statements while importing large GAR releases.
class GarClassifierImportWriter {
  factory GarClassifierImportWriter(GarDatabase database) {
    final addressObject = database.database.prepare('''
        INSERT INTO gar_addr_object_records (
          record_id, object_id, object_guid, name, type_name, level,
          operation_type_id, change_id, update_date, start_date, end_date,
          is_actual, is_active, previous_record_id, next_record_id,
          attributes_json
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(record_id) DO UPDATE SET
          object_id = excluded.object_id,
          object_guid = excluded.object_guid,
          name = excluded.name,
          type_name = excluded.type_name,
          level = excluded.level,
          operation_type_id = excluded.operation_type_id,
          change_id = excluded.change_id,
          update_date = excluded.update_date,
          start_date = excluded.start_date,
          end_date = excluded.end_date,
          is_actual = excluded.is_actual,
          is_active = excluded.is_active,
          previous_record_id = excluded.previous_record_id,
          next_record_id = excluded.next_record_id,
          attributes_json = excluded.attributes_json
        ''');
    PreparedStatement? hierarchy;
    try {
      hierarchy = database.database.prepare('''
        INSERT INTO gar_hierarchy_records (
          hierarchy_kind, record_id, object_id, parent_object_id, change_id,
          is_active, update_date, start_date, end_date, path, attributes_json
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(hierarchy_kind, record_id) DO UPDATE SET
          object_id = excluded.object_id,
          parent_object_id = excluded.parent_object_id,
          change_id = excluded.change_id,
          is_active = excluded.is_active,
          update_date = excluded.update_date,
          start_date = excluded.start_date,
          end_date = excluded.end_date,
          path = excluded.path,
          attributes_json = excluded.attributes_json
        ''');
      final familyRecord = database.database.prepare('''
        INSERT INTO gar_family_records (
          release_id, family, source_path, row_number,
          record_id, object_id, parent_object_id, attributes_json
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ''');
      return GarClassifierImportWriter._(
        addressObject,
        hierarchy,
        familyRecord,
      );
    } catch (_) {
      addressObject.close();
      hierarchy?.close();
      rethrow;
    }
  }

  GarClassifierImportWriter._(
    this._addressObjectStatement,
    this._hierarchyStatement,
    this._familyRecordStatement,
  );

  final PreparedStatement _addressObjectStatement;
  final PreparedStatement _hierarchyStatement;
  final PreparedStatement _familyRecordStatement;
  var _closed = false;

  void upsertAddressObject(GarAddressObjectRecord record) {
    _ensureOpen();
    _addressObjectStatement.execute([
      record.recordId,
      record.objectId,
      record.objectGuid,
      record.name,
      record.typeName,
      record.level,
      record.operationTypeId,
      record.changeId,
      record.updateDate,
      record.startDate,
      record.endDate,
      record.isActual,
      record.isActive,
      record.previousObjectId,
      record.nextObjectId,
      jsonEncode(record.attributes),
    ]);
  }

  void upsertAdministrativeHierarchy(GarAdministrativeHierarchyRecord record) {
    _ensureOpen();
    _hierarchyStatement.execute([
      GarHierarchyKind.administrative.storageValue,
      record.id,
      record.objectId,
      record.parentObjectId,
      record.changeId,
      record.isActive,
      record.updateDate,
      record.startDate,
      record.endDate,
      record.path,
      jsonEncode(record.attributes),
    ]);
  }

  void upsertMunicipalHierarchy(GarMunicipalHierarchyRecord record) {
    _ensureOpen();
    _hierarchyStatement.execute([
      GarHierarchyKind.municipal.storageValue,
      record.id,
      record.objectId,
      record.parentObjectId,
      record.changeId,
      record.isActive,
      record.updateDate,
      record.startDate,
      record.endDate,
      record.path,
      jsonEncode(record.attributes),
    ]);
  }

  void insertFamilyRecord({
    required String releaseId,
    required String family,
    required String sourcePath,
    required int rowNumber,
    required Map<String, String> attributes,
  }) {
    _ensureOpen();
    _familyRecordStatement.execute([
      releaseId,
      family,
      sourcePath,
      rowNumber,
      attributes['ID'],
      attributes['OBJECTID'],
      attributes['PARENTOBJID'],
      jsonEncode(attributes),
    ]);
  }

  void close() {
    if (_closed) return;
    _addressObjectStatement.close();
    _hierarchyStatement.close();
    _familyRecordStatement.close();
    _closed = true;
  }

  void _ensureOpen() {
    if (_closed) {
      throw StateError('Писатель импорта ГАР уже закрыт.');
    }
  }
}

/// Субъект РФ в локальном классификаторе ГАР.
class GarRegionInfo {
  const GarRegionInfo({required this.code, required this.name});

  /// Код региона из REGIONCODE административной иерархии.
  final String code;
  final String name;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GarRegionInfo && other.code == code && other.name == name;

  @override
  int get hashCode => Object.hash(code, name);
}
