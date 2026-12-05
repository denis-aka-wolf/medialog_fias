import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  test('создаёт поле базовой версии в новой таблице', () {
    final statement = SqlSupportSchema.statements.firstWhere(
      (sql) => sql.contains('CREATE TABLE dbo.FIAS_APPLIED_VERSION'),
    );

    expect(statement, contains('BASE_RELEASE_ID varchar(100) NULL'));
  });

  test('добавляет поле базовой версии в существующую таблицу', () {
    final migration = SqlSupportSchema.statements.firstWhere(
      (sql) => sql.contains("COL_LENGTH('dbo.FIAS_APPLIED_VERSION'"),
    );

    expect(migration, contains("IS NULL"));
    expect(migration, contains('ALTER TABLE dbo.FIAS_APPLIED_VERSION'));
    expect(migration, contains('ADD BASE_RELEASE_ID varchar(100) NULL'));
  });

  test('не объявляет старые записи подтверждённой полной базой', () {
    final migration = SqlSupportSchema.statements.firstWhere(
      (sql) => sql.contains("COL_LENGTH('dbo.FIAS_APPLIED_VERSION'"),
    );

    expect(migration, isNot(contains('DEFAULT')));
    expect(migration, isNot(contains('UPDATE dbo.FIAS_APPLIED_VERSION')));
  });
}
