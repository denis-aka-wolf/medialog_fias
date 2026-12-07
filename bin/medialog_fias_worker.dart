import 'dart:io';

import 'package:medialog_fias/medialog_fias.dart';
import 'package:medialog_fias/src/worker_version.dart';

Future<void> main(List<String> arguments) async {
  late final WorkerOptions options;
  try {
    options = WorkerOptions.parse(arguments);
  } on FormatException catch (error) {
    stderr.writeln('Ошибка аргументов: ${error.message}');
    stderr.writeln(WorkerOptions.usage);
    exitCode = 64;
    return;
  }

  switch (options.command) {
    case WorkerCommand.help:
      stdout.write(WorkerOptions.usageFor(options.helpFor));
      break;
    case WorkerCommand.version:
      stdout.writeln('Medialog FIAS Worker $workerVersion');
      break;
    case WorkerCommand.checkCatalog:
      await _checkCatalog();
      break;
    case WorkerCommand.runOnce:
      await _runOnce();
      break;
  }
}

Future<void> _runOnce() async {
  try {
    final settings = await AppSettingsService().load();
    stdout.writeln('Общие настройки прочитаны:');
    stdout.writeln('SQL Server: ${settings.sqlServer}');
    stdout.writeln('База данных: ${settings.sqlDatabase}');
    stderr.writeln(
      'Импорт пока недоступен: SQL-адаптер транзакционного импорта адресных '
      'данных ещё не реализован. База данных не изменялась.',
    );
    exitCode = 78;
  } catch (error) {
    stderr.writeln('Не удалось прочитать общие настройки: $error');
    exitCode = 1;
  }
}

Future<void> _checkCatalog() async {
  try {
    stdout.writeln('Проверка каталога выпусков ФНС...');
    final catalog = FiasReleaseCatalogClient();
    final release = await catalog.findLatestRelease();
    if (release == null) {
      stdout.writeln('Каталог доступен, опубликованный выпуск не найден.');
      return;
    }

    stdout.writeln('Каталог доступен.');
    stdout.writeln('Последний выпуск: ${release.version}');
    stdout.writeln('VersionId: ${release.id}');
    stdout.writeln('Дата публикации: ${release.publishedAt.toIso8601String()}');
    stdout.writeln(
      'Полная выгрузка: ${release.fullDownloadUri == null ? "нет" : "доступна"}',
    );
    stdout.writeln(
      'Дельта: ${release.deltaDownloadUri == null ? "нет" : "доступна"}',
    );
  } on FiasReleaseCatalogException catch (error) {
    stderr.writeln('Не удалось проверить каталог ФНС: $error');
    if (error.message.contains('подключиться') ||
        error.message.contains('время ожидания')) {
      stderr.writeln(
        'Проверьте интернет-соединение, доступ к fias.nalog.ru по HTTPS '
        '(TCP 443), настройки VPN, прокси и межсетевого экрана. '
        'Ошибка подключения не означает, что новых выпусков нет.',
      );
    }
    exitCode = 1;
  } catch (error) {
    stderr.writeln('Не удалось проверить каталог ФНС: $error');
    exitCode = 1;
  }
}
