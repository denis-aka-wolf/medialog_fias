import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('WorkerOptions', () {
    test('без аргументов показывает справку', () {
      expect(WorkerOptions.parse(const []).command, WorkerCommand.help);
    });

    test('распознаёт проверку каталога', () {
      expect(
        WorkerOptions.parse(const ['--check-catalog']).command,
        WorkerCommand.checkCatalog,
      );
    });

    test('распознаёт однократный запуск', () {
      expect(
        WorkerOptions.parse(const ['--once']).command,
        WorkerCommand.runOnce,
      );
    });

    test('режим планировщика эквивалентен однократному запуску', () {
      expect(
        WorkerOptions.parse(const ['--scheduled']).command,
        WorkerCommand.runOnce,
      );
    });

    test('распознаёт версию', () {
      expect(
        WorkerOptions.parse(const ['--version']).command,
        WorkerCommand.version,
      );
    });

    test('распознаёт короткие псевдонимы команд', () {
      expect(
        WorkerOptions.parse(const ['-c']).command,
        WorkerCommand.checkCatalog,
      );
      expect(WorkerOptions.parse(const ['-o']).command, WorkerCommand.runOnce);
      expect(WorkerOptions.parse(const ['-s']).command, WorkerCommand.runOnce);
      expect(WorkerOptions.parse(const ['-v']).command, WorkerCommand.version);
      expect(WorkerOptions.parse(const ['-h']).command, WorkerCommand.help);
    });

    test('показывает справку выбранной команды', () {
      final options = WorkerOptions.parse(const ['--check-catalog', '--help']);
      expect(options.command, WorkerCommand.help);
      expect(options.helpFor, WorkerCommand.checkCatalog);
      expect(WorkerOptions.usageFor(options.helpFor), contains('VPN'));
    });

    test('отклоняет неизвестные аргументы', () {
      expect(
        () => WorkerOptions.parse(const ['--unknown']),
        throwsFormatException,
      );
    });

    test('не допускает несколько команд', () {
      expect(
        () => WorkerOptions.parse(const ['--once', '--check-catalog']),
        throwsFormatException,
      );
    });

    test('общая справка содержит короткие псевдонимы и сетевое пояснение', () {
      expect(WorkerOptions.usage, contains('--check-catalog, -c'));
      expect(WorkerOptions.usage, contains('VPN'));
    });

    test('распознаёт команды регистрации и удаления расписания', () {
      expect(
        WorkerOptions.parse(const ['--install-schedule']).command,
        WorkerCommand.installSchedule,
      );
      expect(
        WorkerOptions.parse(const ['--remove-schedule']).command,
        WorkerCommand.removeSchedule,
      );
      expect(WorkerOptions.usage, contains('--install-schedule'));
      expect(WorkerOptions.usage, contains('--remove-schedule'));
    });

    test('справка объясняет, что worker пока не синхронизирует Medialog', () {
      expect(WorkerOptions.usage, contains('ADR/FIAC SQL Server'));
      expect(
        WorkerOptions.usage,
        contains('Дельта-обновления пока не применяются'),
      );
    });
  });
}
