import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/src/worker/worker_options.dart';

void main() {
  group('WorkerOptions', () {
    test('без аргументов показывает справку', () {
      expect(
        WorkerOptions.parse(const []).command,
        WorkerCommand.help,
      );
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

    test('справка предупреждает о пока отключённом импорте', () {
      expect(WorkerOptions.usage, contains('не изменяет базу данных'));
    });
  });
}
