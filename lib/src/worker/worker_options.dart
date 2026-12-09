enum WorkerCommand {
  help,
  version,
  checkCatalog,
  runOnce,
  installSchedule,
  removeSchedule,
}

class WorkerOptions {
  const WorkerOptions(this.command, {this.helpFor});

  final WorkerCommand command;
  final WorkerCommand? helpFor;

  static WorkerOptions parse(List<String> arguments) {
    if (arguments.isEmpty) {
      return const WorkerOptions(WorkerCommand.help);
    }

    WorkerCommand? selected;
    var helpRequested = false;

    for (final argument in arguments) {
      final command = switch (argument) {
        '--help' || '-h' => null,
        '--version' || '-v' => WorkerCommand.version,
        '--check-catalog' || '-c' => WorkerCommand.checkCatalog,
        '--once' || '-o' => WorkerCommand.runOnce,
        '--scheduled' || '-s' => WorkerCommand.runOnce,
        '--install-schedule' => WorkerCommand.installSchedule,
        '--remove-schedule' => WorkerCommand.removeSchedule,
        _ => throw FormatException('Неизвестный аргумент: $argument'),
      };

      if (argument == '--help' || argument == '-h') {
        helpRequested = true;
        continue;
      }

      if (selected != null && selected != command) {
        throw const FormatException(
          'Укажите только одну команду за один запуск.',
        );
      }
      selected = command;
    }

    if (helpRequested) {
      return WorkerOptions(WorkerCommand.help, helpFor: selected);
    }

    return WorkerOptions(selected!);
  }

  static String usageFor(WorkerCommand? command) {
    switch (command) {
      case WorkerCommand.version:
        return '''
Команда --version (-v)

Показывает версию Medialog FIAS Worker.

Использование:
  medialog_fias_worker.exe --version
  medialog_fias_worker.exe -v
''';
      case WorkerCommand.checkCatalog:
        return '''
Команда --check-catalog (-c)

Проверяет доступность официального каталога выпусков ФНС и показывает
сведения о последнем опубликованном выпуске. Команда не скачивает архив
и не обращается к базе данных.

Использование:
  medialog_fias_worker.exe --check-catalog
  medialog_fias_worker.exe -c

Требования:
  Доступ к fias.nalog.ru по HTTPS (порт TCP 443).
  VPN, прокси, антивирус или сетевой фильтр не должны блокировать соединение.

Если соединение не устанавливается, проверьте доступность сайта без VPN
и настройки прокси/межсетевого экрана. Ошибка сети не означает, что обновлений
нет: команда завершится с ненулевым кодом возврата.
''';
      case WorkerCommand.installSchedule:
        return '''
Команда --install-schedule

Регистрирует ежедневную задачу Windows Task Scheduler на 03:00.
Задача запускает текущий worker с параметром --scheduled от имени
текущего пользователя Windows. Пользователь должен быть авторизован в Windows.

Использование:
  medialog_fias_worker.exe --install-schedule
''';
      case WorkerCommand.removeSchedule:
        return '''
Команда --remove-schedule

Удаляет задачу Medialog FIAS из Планировщика Windows.

Использование:
  medialog_fias_worker.exe --remove-schedule
''';
      case WorkerCommand.runOnce:
        return '''
Команда --once (-o)

Выполняет один цикл фонового обновления. Псевдоним --scheduled (-s)
предназначен для запуска Планировщиком Windows.

Использование:
  medialog_fias_worker.exe --once
  medialog_fias_worker.exe -o
  medialog_fias_worker.exe --scheduled
  medialog_fias_worker.exe -s

Выполняет проверку каталога ФНС, скачивание полного выпуска, проверку XML,
  импорт в отдельную локальную SQLite и публикацию новой версии.
  До реализации полного цикла дельт выбирается полный архив.
  Таблицы ADR/FIAC в SQL Server этой командой пока не изменяются.
''';
      case WorkerCommand.help:
      case null:
        return usage;
    }
  }

  static const usage = '''
Medialog FIAS Worker

Использование:
  medialog_fias_worker.exe --help
  medialog_fias_worker.exe -h
  medialog_fias_worker.exe --version
  medialog_fias_worker.exe -v
  medialog_fias_worker.exe --check-catalog
  medialog_fias_worker.exe -c
  medialog_fias_worker.exe --once
  medialog_fias_worker.exe -o
  medialog_fias_worker.exe --scheduled
  medialog_fias_worker.exe -s
  medialog_fias_worker.exe --install-schedule
  medialog_fias_worker.exe --remove-schedule

Команды:
  --help, -h             Показать общую справку.
  --version, -v          Показать версию worker.
  --check-catalog, -c    Проверить каталог выпусков ФНС.
  --once, -o             Выполнить один цикл обновления.
  --scheduled, -s        Запуск из Планировщика Windows (эквивалент --once).
  --install-schedule     Ежедневная задача Windows на 03:00.
  --remove-schedule      Удалить задачу Windows.

Для справки по конкретной команде добавьте --help или -h:
  medialog_fias_worker.exe --check-catalog --help
  medialog_fias_worker.exe --once -h

Сетевой доступ:
  Проверка каталога требует HTTPS-доступа к fias.nalog.ru (TCP 443).
  Если сайт недоступен при включённом VPN, отключите VPN либо настройте
  исключение для fias.nalog.ru. Ошибка подключения не означает отсутствие
  новых выпусков.

Команда --once обновляет локальный SQLite-классификатор ГАР из полного
выпуска и сохраняет предыдущую версию. Она пока не синхронизирует данные
с таблицами ADR/FIAC SQL Server. Дельта-обновления пока не применяются.
''';
}
