import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

class _FakeCommandRunner implements TaskSchedulerCommandRunner {
  final calls = <({String executable, List<String> arguments})>[];
  TaskSchedulerCommandResult nextResult = const TaskSchedulerCommandResult(
    exitCode: 0,
    stdout: '',
    stderr: '',
  );

  @override
  Future<TaskSchedulerCommandResult> run(
    String executable,
    List<String> arguments,
  ) async {
    calls.add((executable: executable, arguments: arguments));
    return nextResult;
  }

  String get lastScript {
    final bytes = base64.decode(calls.last.arguments.last);
    final codeUnits = <int>[];
    for (var i = 0; i < bytes.length; i += 2) {
      codeUnits.add(bytes[i] | (bytes[i + 1] << 8));
    }
    return String.fromCharCodes(codeUnits);
  }
}

void main() {
  group('WindowsTaskScheduleConfig', () {
    test('defaults to daily 03:00 for the current user', () {
      const config = WindowsTaskScheduleConfig(
        executablePath: r'C:\Program Files\Medialog FIAS\worker.exe',
        workingDirectory: r'C:\Program Files\Medialog FIAS',
      );
      config.validate();
      expect(config.scheduledTime, '03:00');
      expect(config.runAs, TaskRunAs.currentUser);
      expect(config.userName, isNull);
    });

    test('requires an account name for a selected user', () {
      const config = WindowsTaskScheduleConfig(
        executablePath: r'C:\worker.exe',
        workingDirectory: r'C:\',
        runAs: TaskRunAs.selectedUser,
      );
      expect(config.validate, throwsArgumentError);
    });

    test('rejects invalid time values', () {
      const config = WindowsTaskScheduleConfig(
        executablePath: r'C:\worker.exe',
        workingDirectory: r'C:\',
        hour: 24,
      );
      expect(config.validate, throwsArgumentError);
    });
  });

  group('WindowsTaskScheduler', () {
    late _FakeCommandRunner runner;
    late WindowsTaskScheduler scheduler;

    setUp(() {
      runner = _FakeCommandRunner();
      scheduler = WindowsTaskScheduler(commandRunner: runner);
    });

    test('registers a daily task for the current user', () async {
      const config = WindowsTaskScheduleConfig(
        executablePath: r'C:\Program Files\Medialog FIAS\worker.exe',
        workingDirectory: r'C:\Program Files\Medialog FIAS',
        arguments: [
          '--scheduled',
          '--config',
          r'C:\ProgramData\Medialog FIAS\config.json',
        ],
      );
      await scheduler.register(config);
      expect(runner.calls, hasLength(1));
      expect(runner.calls.single.executable, 'powershell.exe');
      final script = runner.lastScript;
      expect(script, contains('New-ScheduledTaskTrigger -Daily -At'));
      expect(script, contains('-LogonType Interactive'));
      expect(script, contains('-StartWhenAvailable'));
      expect(script, contains('-MultipleInstances IgnoreNew'));
      expect(script, contains('-ExecutionTimeLimit (New-TimeSpan -Hours 12)'));
      expect(
        script,
        contains(
          r'[System.Security.Principal.WindowsIdentity]::GetCurrent().Name',
        ),
      );
      expect(script, contains(r'C:\Program Files\Medialog FIAS\worker.exe'));
      expect(script, contains('--scheduled'));
      expect(script, contains('Medialog FIAS'));
      expect(script, contains('ProgramData'));
    });

    test('encodes PowerShell command as UTF-16LE including Cyrillic', () async {
      const config = WindowsTaskScheduleConfig(
        executablePath: r'C:\worker.exe',
        workingDirectory: r'C:\',
        arguments: ['--name', 'Рабочая база'],
      );
      await scheduler.register(config);
      expect(runner.lastScript, contains('Рабочая база'));
    });

    test('uses the selected daily time', () async {
      await scheduler.register(
        const WindowsTaskScheduleConfig(
          executablePath: r'C:\worker.exe',
          workingDirectory: r'C:\',
          hour: 4,
          minute: 45,
        ),
      );
      expect(
        runner.lastScript,
        contains('Get-Date -Hour 4 -Minute 45 -Second 0'),
      );
    });

    test('registers for a selected user without storing a password', () async {
      const config = WindowsTaskScheduleConfig(
        executablePath: r'C:\worker.exe',
        workingDirectory: r'C:\',
        runAs: TaskRunAs.selectedUser,
        userName: r'OFFICE\operator',
      );
      await scheduler.register(config);
      final script = runner.lastScript;
      expect(script, contains(r'OFFICE\operator'));
      expect(script, contains('-LogonType Interactive'));
      expect(script, isNot(contains('-Password')));
    });

    test('queries whether a task exists', () async {
      runner.nextResult = const TaskSchedulerCommandResult(
        exitCode: 0,
        stdout: 'PRESENT',
        stderr: '',
      );
      final result = await scheduler.isRegistered(taskName: 'Automatic Update');
      expect(result, isTrue);
      expect(runner.lastScript, contains('Get-ScheduledTask'));
    });

    test('removes a task without prompting', () async {
      await scheduler.unregister(taskName: 'Automatic Update');
      expect(runner.lastScript, contains('Unregister-ScheduledTask'));
      expect(runner.lastScript, contains(r'-Confirm:$false'));
    });

    test('reports PowerShell failures', () async {
      runner.nextResult = const TaskSchedulerCommandResult(
        exitCode: 1,
        stdout: '',
        stderr: 'Access is denied.',
      );
      await expectLater(
        scheduler.register(
          const WindowsTaskScheduleConfig(
            executablePath: r'C:\worker.exe',
            workingDirectory: r'C:\',
          ),
        ),
        throwsA(isA<ProcessException>()),
      );
    });
  });
}
