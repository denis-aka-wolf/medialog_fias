enum WorkerCommand { help, version, checkCatalog, runOnce }

class WorkerOptions {
  const WorkerOptions(this.command);

  final WorkerCommand command;

  static WorkerOptions parse(List<String> arguments) {
    if (arguments.isEmpty) {
      return const WorkerOptions(WorkerCommand.help);
    }

    WorkerCommand? selected;
    for (final argument in arguments) {
      final command = switch (argument) {
        '--help' || '-h' => WorkerCommand.help,
        '--version' => WorkerCommand.version,
        '--check-catalog' => WorkerCommand.checkCatalog,
        '--once' || '--scheduled' => WorkerCommand.runOnce,
        _ => throw FormatException('Неизвестный аргумент: $argument'),
      };

      if (selected != null && selected != command) {
        throw const FormatException(
          'Укажите только одну команду за один запуск.',
        );
      }
      selected = command;
    }

    return WorkerOptions(selected!);
  }

  static const usage = '''
Medialog FIAS Worker

Использование:
  medialog_fias_worker.exe --help
  medialog_fias_worker.exe --version
  medialog_fias_worker.exe --check-catalog
  medialog_fias_worker.exe --once
  medialog_fias_worker.exe --scheduled

Команды:
  --check-catalog  Проверить доступность каталога ФНС и показать последний выпуск.
  --once           Выполнить один цикл обновления.
  --scheduled      Режим запуска Планировщиком Windows (эквивалент --once).

Внимание: цикл применения данных пока отключён до реализации и интеграционной
проверки SQL-адаптера импорта. Команда --once не изменяет базу данных.
''';
}
