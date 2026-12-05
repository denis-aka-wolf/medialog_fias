import 'package:mssql_native/mssql_native.dart';

import '../domain/fias_release.dart';
import 'mssql_database.dart';

/// Читает и фиксирует метаданные последнего применённого выпуска ГАР.
///
/// Класс не применяет адресные данные. Его методы записи принимают
/// [MssqlSession], чтобы вызывающий SQL-импортёр мог записать версию
/// в той же транзакции, что и изменения адресных таблиц.
class MssqlAppliedVersionStore {
  MssqlAppliedVersionStore(this.database);

  final MssqlDatabase database;

  /// Читает последнюю запись служебной таблицы.
  ///
  /// Старые строки без BASE_RELEASE_ID возвращаются с null:
  /// это состояние нельзя считать подтверждённой полной базой.
  Future<AppliedFiasVersion?> readLatest() async {
    final rows = await database.connection.queryRows('''
      SELECT TOP 1
        RELEASE_ID AS release_id,
        RELEASE_VERSION AS release_version,
        BASE_RELEASE_ID AS base_release_id,
        APPLIED_AT AS applied_at
      FROM dbo.FIAS_APPLIED_VERSION
      ORDER BY VERSION_ID DESC
    ''');

    if (rows.isEmpty) return null;
    return fromRow(rows.single);
  }

  /// Выполняет операции SQL в одной транзакции.
  ///
  /// Если callback выбрасывает исключение, драйвер откатывает транзакцию.
  /// Запись версии следует выполнять через [recordApplied] с переданным tx.
  Future<T> transaction<T>(
    Future<T> Function(MssqlSession tx) action,
  ) {
    return database.connection.transaction<T>(action);
  }

  /// Добавляет запись о применённом выпуске в текущую транзакцию.
  ///
  /// Не открывает отдельную транзакцию: это принципиально важно, чтобы
  /// RELEASE_ID и BASE_RELEASE_ID фиксировались вместе с данными импорта.
  Future<void> recordApplied(
    MssqlSession tx, {
    required String releaseId,
    required String releaseVersion,
    required String baseReleaseId,
  }) async {
    _validateValue(releaseId, 'releaseId');
    _validateValue(releaseVersion, 'releaseVersion');
    _validateValue(baseReleaseId, 'baseReleaseId');

    await tx.execute(
      '''
      INSERT INTO dbo.FIAS_APPLIED_VERSION
        (RELEASE_ID, RELEASE_VERSION, BASE_RELEASE_ID, APPLIED_AT)
      VALUES
        (@releaseId, @releaseVersion, @baseReleaseId, GETDATE())
      ''',
      parameters: {
        'releaseId': MssqlValue.varchar(releaseId, size: 100),
        'releaseVersion': MssqlValue.varchar(releaseVersion, size: 100),
        'baseReleaseId': MssqlValue.varchar(baseReleaseId, size: 100),
      },
    );
  }

  /// Преобразует строку SQL Server в доменную модель.
  ///
  /// Метод открыт для изолированной проверки преобразования без подключения
  /// к реальной базе данных.
  static AppliedFiasVersion fromRow(Map<String, Object?> row) {
    final releaseId = row['release_id'];
    final releaseVersion = row['release_version'];
    final baseReleaseId = row['base_release_id'];
    final appliedAt = row['applied_at'];

    if (releaseId is! String || releaseId.isEmpty) {
      throw const FormatException(
        'FIAS_APPLIED_VERSION.RELEASE_ID имеет неверный формат.',
      );
    }
    if (releaseVersion is! String || releaseVersion.isEmpty) {
      throw const FormatException(
        'FIAS_APPLIED_VERSION.RELEASE_VERSION имеет неверный формат.',
      );
    }
    if (baseReleaseId != null && baseReleaseId is! String) {
      throw const FormatException(
        'FIAS_APPLIED_VERSION.BASE_RELEASE_ID имеет неверный формат.',
      );
    }

    return AppliedFiasVersion(
      releaseId: releaseId,
      version: releaseVersion,
      baseReleaseId: baseReleaseId as String?,
      appliedAt: _dateTime(appliedAt),
    );
  }

  static DateTime _dateTime(Object? value) {
    if (value is DateTime) return value;
    if (value is String) {
      final parsed = DateTime.tryParse(value);
      if (parsed != null) return parsed;
    }
    throw const FormatException(
      'FIAS_APPLIED_VERSION.APPLIED_AT имеет неверный формат.',
    );
  }

  static void _validateValue(String value, String field) {
    if (value.isEmpty || value.length > 100) {
      throw ArgumentError.value(
        value,
        field,
        'Значение должно содержать от 1 до 100 символов.',
      );
    }
  }
}
