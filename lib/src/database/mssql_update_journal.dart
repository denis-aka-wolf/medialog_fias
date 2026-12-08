import 'dart:convert';

import '../domain/fias_release.dart';
import '../update/update_contracts.dart';
import 'sql_server_bridge_client.dart';
import 'mssql_database.dart';

class MssqlUpdateJournal implements UpdateJournal {
  MssqlUpdateJournal(this.database);

  final MssqlDatabase database;

  @override
  Future<void> start(String runId, FiasRelease release) async {
    await database.connection.execute(
      '''
      INSERT INTO dbo.FIAS_UPDATE_RUN
        (RUN_ID, RELEASE_ID, RELEASE_VERSION, STATUS, STARTED_AT)
      VALUES
        (@runId, @releaseId, @version, 'RUNNING', GETDATE())
      ''',
      parameters: {
        'runId': runId,
        'releaseId': release.id,
        'version': release.version,
      },
    );
  }

  @override
  Future<void> write(
    String runId, {
    required String phase,
    required String message,
    Map<String, Object?> details = const {},
  }) async {
    await database.connection.execute(
      '''
      INSERT INTO dbo.FIAS_UPDATE_LOG
        (RUN_ID, LOGGED_AT, PHASE, MESSAGE, DETAILS)
      VALUES
        (@runId, GETDATE(), @phase, @message, @details)
      ''',
      parameters: {
        'runId': runId,
        'phase': phase,
        'message': message,
        'details': MssqlValue.varchar(
          details.isEmpty ? null : jsonEncode(details),
          size: 0,
        ),
      },
    );
  }

  @override
  Future<void> complete(
    String runId, {
    required BackupReceipt backup,
    required ApplyResult result,
  }) async {
    await write(
      runId,
      phase: 'completed',
      message: 'Update completed successfully.',
      details: {
        'backupId': backup.backupId,
        'inserted': result.inserted,
        'updated': result.updated,
        'archived': result.archived,
      },
    );
    await database.connection.execute(
      "UPDATE dbo.FIAS_UPDATE_RUN "
      "SET STATUS = 'COMPLETED', FINISHED_AT = GETDATE() "
      'WHERE RUN_ID = @runId',
      parameters: {'runId': runId},
    );
  }

  @override
  Future<void> fail(String runId, Object error, StackTrace stackTrace) async {
    await write(
      runId,
      phase: 'failed',
      message: error.toString(),
      details: {'stackTrace': stackTrace.toString()},
    );
    await database.connection.execute(
      "UPDATE dbo.FIAS_UPDATE_RUN "
      "SET STATUS = 'FAILED', FINISHED_AT = GETDATE(), ERROR_TEXT = @error "
      'WHERE RUN_ID = @runId',
      parameters: {
        'runId': runId,
        'error': error.toString().substring(
          0,
          error.toString().length > 3900 ? 3900 : error.toString().length,
        ),
      },
    );
  }
}
