import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// Версия схемы локального хранилища ГАР.
const int garDatabaseSchemaVersion = 2;

/// Открытая локальная база классификатора ГАР.
class GarDatabase {
  GarDatabase._(this._database, this.path);

  final Database _database;

  /// Абсолютный путь к файлу SQLite. Для in-memory базы равен ':memory:'.
  final String path;

  bool _isClosed = false;

  /// Открывает или создаёт локальную базу SQLite.
  ///
  /// Каталог создаётся автоматически. SQL Server Medialog здесь не
  /// используется и не затрагивается.
  factory GarDatabase.open(String filePath) {
    final absolutePath = p.normalize(p.absolute(filePath));
    Directory(p.dirname(absolutePath)).createSync(recursive: true);

    final database = sqlite3.open(absolutePath);
    try {
      return _initialize(database, absolutePath);
    } catch (_) {
      database.dispose();
      rethrow;
    }
  }

  /// Открывает базу в стандартном подкаталоге каталога данных приложения.
  ///
  /// Фактический путь: <dataDirectory>/classifier/gar.sqlite.
  factory GarDatabase.openInDataDirectory(Directory dataDirectory) {
    final classifierDirectory = Directory(
      p.join(dataDirectory.path, 'classifier'),
    );
    _restorePreviousDatabaseIfNeeded(classifierDirectory);
    return GarDatabase.open(p.join(classifierDirectory.path, 'gar.sqlite'));
  }

  static void _restorePreviousDatabaseIfNeeded(Directory classifierDirectory) {
    final active = File(p.join(classifierDirectory.path, 'gar.sqlite'));
    if (active.existsSync()) return;

    final backups = Directory(p.join(classifierDirectory.path, 'backups'));
    if (!backups.existsSync()) return;

    final candidates =
        backups
            .listSync()
            .whereType<File>()
            .where(
              (file) =>
                  p.basename(file.path).startsWith('gar_') &&
                  p.extension(file.path).toLowerCase() == '.sqlite',
            )
            .toList()
          ..sort((left, right) => right.path.compareTo(left.path));
    if (candidates.isNotEmpty) {
      classifierDirectory.createSync(recursive: true);
      candidates.first.renameSync(active.path);
    }
  }

  /// Создаёт временную базу в памяти, преимущественно для тестов.
  factory GarDatabase.openInMemory() {
    final database = sqlite3.openInMemory();
    try {
      return _initialize(database, ':memory:');
    } catch (_) {
      database.dispose();
      rethrow;
    }
  }

  static GarDatabase _initialize(Database database, String path) {
    database.execute('PRAGMA foreign_keys = ON');
    database.execute('PRAGMA busy_timeout = 5000');
    if (path != ':memory:') {
      database.execute('PRAGMA journal_mode = WAL');
      database.execute('PRAGMA synchronous = NORMAL');
    }

    final result = GarDatabase._(database, path);
    result._migrate();
    return result;
  }

  int get schemaVersion {
    _ensureOpen();
    return (_database.select('PRAGMA user_version').first['user_version']
        as int);
  }

  /// Читает служебное значение из gar_metadata.
  String? getMetadata(String key) {
    _ensureOpen();
    final rows = _database.select(
      'SELECT value FROM gar_metadata WHERE key = ?',
      [key],
    );
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  /// Создаёт или обновляет служебное значение.
  void setMetadata(String key, String value) {
    _ensureOpen();
    _database.execute(
      '''
      INSERT INTO gar_metadata(key, value, updated_at)
      VALUES (?, ?, ?)
      ON CONFLICT(key) DO UPDATE SET
        value = excluded.value,
        updated_at = excluded.updated_at
      ''',
      [key, value, DateTime.now().toUtc().toIso8601String()],
    );
  }

  /// Выполняет синхронную транзакцию с откатом при исключении.
  ///
  /// В callback нельзя выполнять await: транзакция должна оставаться
  /// в одном синхронном участке исполнения.
  T transaction<T>(T Function() action) {
    _ensureOpen();
    _database.execute('BEGIN IMMEDIATE');
    try {
      final result = action();
      _database.execute('COMMIT');
      return result;
    } catch (_) {
      try {
        _database.execute('ROLLBACK');
      } catch (_) {
        // Сохраняем исходную ошибку, даже если SQLite уже завершил транзакцию.
      }
      rethrow;
    }
  }

  /// Проверяет физическую целостность SQLite и внешние ключи.
  GarDatabaseIntegrityReport verifyIntegrity() {
    _ensureOpen();
    final integrityRows = _database.select('PRAGMA integrity_check');
    final integrityMessages = integrityRows
        .map((row) => row['integrity_check'] as String)
        .toList(growable: false);
    final foreignKeyViolations = _database
        .select('PRAGMA foreign_key_check')
        .map((row) => Map<String, Object?>.from(row))
        .toList(growable: false);

    return GarDatabaseIntegrityReport(
      integrityMessages: integrityMessages,
      foreignKeyViolations: foreignKeyViolations,
    );
  }

  /// Количество сохранённых записей AS_ADDR_OBJ.
  int get addressObjectCount {
    _ensureOpen();
    return _count('gar_addr_object_records');
  }

  /// Количество сохранённых записей выбранного типа иерархии.
  int hierarchyCount(String hierarchyKind) {
    _ensureOpen();
    final rows = _database.select(
      'SELECT COUNT(*) AS row_count FROM gar_hierarchy_records '
      'WHERE hierarchy_kind = ?',
      [hierarchyKind],
    );
    return rows.first['row_count'] as int;
  }

  /// Внутренний доступ репозиториям этого модуля.
  Database get database {
    _ensureOpen();
    return _database;
  }

  int _count(String tableName) {
    // Имя таблицы выбирается только из закрытого списка вызовов.
    final rows = _database.select(
      'SELECT COUNT(*) AS row_count FROM $tableName',
    );
    return rows.first['row_count'] as int;
  }

  void _migrate() {
    final currentVersion = schemaVersion;
    if (currentVersion > garDatabaseSchemaVersion) {
      throw StateError(
        'Версия локальной базы $currentVersion новее поддерживаемой '
        '$garDatabaseSchemaVersion. Обновите приложение.',
      );
    }
    if (currentVersion == 0) {
      transaction(() {
        _createVersionOne();
        _database.execute('PRAGMA user_version = 1');
      });
    }
    if (currentVersion <= 1) {
      transaction(() {
        _createVersionTwo();
        _database.execute('PRAGMA user_version = 2');
      });
    }
  }

  void _createVersionOne() {
    _database.execute('''
      CREATE TABLE gar_metadata (
        key TEXT NOT NULL PRIMARY KEY,
        value TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    _database.execute('''
      CREATE TABLE gar_releases (
        release_id TEXT NOT NULL PRIMARY KEY,
        version TEXT NOT NULL,
        published_at TEXT,
        is_delta INTEGER NOT NULL CHECK (is_delta IN (0, 1)),
        status TEXT NOT NULL CHECK (
          status IN ('discovered', 'downloaded', 'staged', 'validated',
                     'applied', 'failed', 'superseded')
        ),
        base_release_id TEXT,
        previous_release_id TEXT,
        archive_sha256 TEXT,
        created_at TEXT NOT NULL,
        applied_at TEXT
      )
    ''');

    _database.execute('''
      CREATE TABLE gar_import_runs (
        run_id TEXT NOT NULL PRIMARY KEY,
        release_id TEXT,
        status TEXT NOT NULL CHECK (
          status IN ('created', 'reading', 'validating', 'committed', 'failed')
        ),
        started_at TEXT NOT NULL,
        finished_at TEXT,
        error_message TEXT,
        counters_json TEXT NOT NULL DEFAULT '{}',
        FOREIGN KEY (release_id) REFERENCES gar_releases(release_id)
      )
    ''');

    _database.execute('''
      CREATE TABLE gar_source_files (
        source_file_id INTEGER PRIMARY KEY,
        run_id TEXT NOT NULL,
        relative_path TEXT NOT NULL,
        family TEXT NOT NULL,
        byte_size INTEGER,
        sha256 TEXT,
        record_count INTEGER NOT NULL DEFAULT 0,
        validation_status TEXT NOT NULL DEFAULT 'pending'
          CHECK (validation_status IN ('pending', 'valid', 'warning', 'failed')),
        UNIQUE (run_id, relative_path),
        FOREIGN KEY (run_id) REFERENCES gar_import_runs(run_id)
          ON DELETE CASCADE
      )
    ''');

    _database.execute('''
      CREATE TABLE gar_validation_results (
        validation_result_id INTEGER PRIMARY KEY,
        run_id TEXT NOT NULL,
        severity TEXT NOT NULL CHECK (severity IN ('info', 'warning', 'error')),
        code TEXT NOT NULL,
        message TEXT NOT NULL,
        source_path TEXT,
        row_number INTEGER,
        created_at TEXT NOT NULL,
        FOREIGN KEY (run_id) REFERENCES gar_import_runs(run_id)
          ON DELETE CASCADE
      )
    ''');

    _database.execute('''
      CREATE TABLE gar_addr_object_records (
        record_id TEXT NOT NULL PRIMARY KEY,
        object_id TEXT NOT NULL,
        object_guid TEXT NOT NULL,
        name TEXT NOT NULL,
        type_name TEXT NOT NULL,
        level TEXT NOT NULL,
        operation_type_id TEXT NOT NULL,
        change_id TEXT NOT NULL,
        update_date TEXT NOT NULL,
        start_date TEXT NOT NULL,
        end_date TEXT NOT NULL,
        is_actual TEXT NOT NULL CHECK (is_actual IN ('0', '1')),
        is_active TEXT NOT NULL CHECK (is_active IN ('0', '1')),
        previous_record_id TEXT,
        next_record_id TEXT,
        attributes_json TEXT NOT NULL
      )
    ''');

    _database.execute('''
      CREATE TABLE gar_hierarchy_records (
        hierarchy_kind TEXT NOT NULL CHECK (
          hierarchy_kind IN ('administrative', 'municipal')
        ),
        record_id TEXT NOT NULL,
        object_id TEXT NOT NULL,
        parent_object_id TEXT,
        change_id TEXT NOT NULL,
        is_active TEXT NOT NULL CHECK (is_active IN ('0', '1')),
        update_date TEXT NOT NULL,
        start_date TEXT NOT NULL,
        end_date TEXT NOT NULL,
        path TEXT NOT NULL,
        attributes_json TEXT NOT NULL,
        PRIMARY KEY (hierarchy_kind, record_id)
      )
    ''');

    _database.execute(
      'CREATE INDEX idx_gar_addr_objects_object_id '
      'ON gar_addr_object_records(object_id)',
    );
    _database.execute(
      'CREATE INDEX idx_gar_addr_objects_guid '
      'ON gar_addr_object_records(object_guid)',
    );
    _database.execute(
      'CREATE INDEX idx_gar_addr_objects_name '
      'ON gar_addr_object_records(name)',
    );
    _database.execute(
      'CREATE INDEX idx_gar_hierarchy_object '
      'ON gar_hierarchy_records(hierarchy_kind, object_id)',
    );
    _database.execute(
      'CREATE INDEX idx_gar_hierarchy_parent '
      'ON gar_hierarchy_records(hierarchy_kind, parent_object_id)',
    );

    _database.execute(
      '''
      INSERT INTO gar_metadata(key, value, updated_at)
      VALUES ('storage_mode', 'pending_review', ?)
      ''',
      [DateTime.now().toUtc().toIso8601String()],
    );
  }

  void _createVersionTwo() {
    _database.execute('''
      CREATE TABLE gar_family_records (
        release_id TEXT NOT NULL,
        family TEXT NOT NULL,
        source_path TEXT NOT NULL,
        row_number INTEGER NOT NULL,
        record_id TEXT,
        object_id TEXT,
        parent_object_id TEXT,
        attributes_json TEXT NOT NULL,
        PRIMARY KEY (release_id, source_path, row_number),
        FOREIGN KEY (release_id) REFERENCES gar_releases(release_id)
          ON DELETE CASCADE
      )
    ''');
    _database.execute(
      'CREATE INDEX idx_gar_family_records_family '
      'ON gar_family_records(family, record_id)',
    );
    _database.execute(
      'CREATE INDEX idx_gar_family_records_object '
      'ON gar_family_records(family, object_id)',
    );
    _database.execute(
      'CREATE INDEX idx_gar_family_records_parent '
      'ON gar_family_records(family, parent_object_id)',
    );
  }

  /// Принудительно сбрасывает WAL перед закрытием файла-кандидата.
  void checkpointAndClose() {
    _ensureOpen();
    if (path != ':memory:') {
      _database.select('PRAGMA wal_checkpoint(TRUNCATE)');
    }
    close();
  }

  void _ensureOpen() {
    if (_isClosed) {
      throw StateError('Локальная база ГАР уже закрыта.');
    }
  }

  void close() {
    if (_isClosed) return;
    _database.dispose();
    _isClosed = true;
  }
}

/// Результат проверки целостности SQLite.
class GarDatabaseIntegrityReport {
  const GarDatabaseIntegrityReport({
    required this.integrityMessages,
    required this.foreignKeyViolations,
  });

  final List<String> integrityMessages;
  final List<Map<String, Object?>> foreignKeyViolations;

  bool get isValid =>
      integrityMessages.length == 1 &&
      integrityMessages.single.toLowerCase() == 'ok' &&
      foreignKeyViolations.isEmpty;
}
