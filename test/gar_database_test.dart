import 'dart:io';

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

    test('создаёт схему актуальной версии', () {
      expect(database.schemaVersion, garDatabaseSchemaVersion);
      expect(database.getMetadata('storage_mode'), 'pending_review');
      expect(database.addressObjectCount, 0);
      expect(database.hierarchyCount('municipal'), 0);
    });

    test(
      'сохраняет данные после закрытия и повторного открытия файла',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'gar_database_persistence_',
        );
        final path = '${directory.path}/classifier/gar.sqlite';
        try {
          final first = GarDatabase.open(path);
          first.setMetadata('persisted', 'yes');
          first.close();

          final reopened = GarDatabase.open(path);
          try {
            expect(reopened.schemaVersion, garDatabaseSchemaVersion);
            expect(reopened.getMetadata('persisted'), 'yes');
          } finally {
            reopened.close();
          }
        } finally {
          await directory.delete(recursive: true);
        }
      },
    );

    test('открывает базу в стандартном подкаталоге каталога данных', () async {
      final directory = await Directory.systemTemp.createTemp(
        'gar_database_data_directory_',
      );
      try {
        final opened = GarDatabase.openInDataDirectory(directory);
        try {
          expect(
            opened.path,
            endsWith(
              '${Platform.pathSeparator}classifier'
              '${Platform.pathSeparator}gar.sqlite',
            ),
          );
        } finally {
          opened.close();
        }
      } finally {
        await directory.delete(recursive: true);
      }
    });

    test(
      'восстанавливает активную базу из последней резервной копии',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'gar_database_recovery_',
        );
        final backupDirectory = Directory(
          '${directory.path}/classifier/backups',
        );
        await backupDirectory.create(recursive: true);
        final backup = GarDatabase.open(
          '${backupDirectory.path}/gar_9999999999999999.sqlite',
        );
        backup.setMetadata('current_release_id', 'restored-release');
        backup.checkpointAndClose();

        try {
          final restored = GarDatabase.openInDataDirectory(directory);
          try {
            expect(
              restored.getMetadata('current_release_id'),
              'restored-release',
            );
            expect(
              File('${directory.path}/classifier/gar.sqlite').existsSync(),
              isTrue,
            );
          } finally {
            restored.checkpointAndClose();
          }
        } finally {
          await directory.delete(recursive: true);
        }
      },
    );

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

    test('отклоняет файл базы с более новой версией схемы', () async {
      final directory = await Directory.systemTemp.createTemp(
        'gar_database_future_version_',
      );
      final path = '${directory.path}/future.sqlite';
      try {
        final futureDatabase = GarDatabase.open(path)
          ..database.execute('PRAGMA user_version = 999');
        futureDatabase.close();

        expect(() => GarDatabase.open(path), throwsA(isA<StateError>()));
      } finally {
        await directory.delete(recursive: true);
      }
    });
  });
}
