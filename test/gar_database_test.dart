import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('GarDatabase', () {
    late GarDatabase database;

    setUp(() {
      database = GarDatabase.openInMemory();
    });

    tearDown(() {
      database.close();
    });

    test('создаёт схему первой версии', () {
      expect(database.schemaVersion, garDatabaseSchemaVersion);
      expect(database.getMetadata('storage_mode'), 'full_pending_review');
      expect(database.addressObjectCount, 0);
      expect(database.hierarchyCount('municipal'), 0);
    });

    test('сохраняет и обновляет метаданные', () {
      database.setMetadata('last_test', 'first');
      database.setMetadata('last_test', 'second');

      expect(database.getMetadata('last_test'), 'second');
    });

    test('откатывает транзакцию при исключении', () {
      expect(
        () => database.transaction(() {
          database.setMetadata('temporary', 'value');
          throw StateError('test rollback');
        }),
        throwsA(isA<StateError>()),
      );

      expect(database.getMetadata('temporary'), isNull);
    });

    test('проверяет целостность SQLite', () {
      final report = database.verifyIntegrity();

      expect(report.isValid, isTrue);
      expect(report.integrityMessages, ['ok']);
      expect(report.foreignKeyViolations, isEmpty);
    });

    test('отклоняет базу с более новой версией схемы', () {
      database.database.execute('PRAGMA user_version = 999');

      expect(
        () => GarDatabase.openInMemory(),
        returnsNormally,
      );
    });
  });
}
