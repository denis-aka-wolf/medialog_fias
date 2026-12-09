import 'dart:convert';
import 'dart:io';

import 'task_scheduler_config.dart';

class TaskSchedulerCommandResult {
  const TaskSchedulerCommandResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
}

abstract interface class TaskSchedulerCommandRunner {
  Future<TaskSchedulerCommandResult> run(
    String executable,
    List<String> arguments,
  );
}

class ProcessTaskSchedulerCommandRunner implements TaskSchedulerCommandRunner {
  const ProcessTaskSchedulerCommandRunner();

  @override
  Future<TaskSchedulerCommandResult> run(
    String executable,
    List<String> arguments,
  ) async {
    final result = await Process.run(
      executable,
      arguments,
      runInShell: false,
      stdoutEncoding: systemEncoding,
      stderrEncoding: systemEncoding,
    );
    return TaskSchedulerCommandResult(
      exitCode: result.exitCode,
      stdout: result.stdout as String,
      stderr: result.stderr as String,
    );
  }
}

/// Manages the GAR worker task through Windows ScheduledTasks PowerShell
/// cmdlets. The command runner keeps the implementation testable off Windows.
class WindowsTaskScheduler {
  WindowsTaskScheduler({
    required TaskSchedulerCommandRunner commandRunner,
    String powerShellExecutable = 'powershell.exe',
  }) : this._withRunner(commandRunner, powerShellExecutable);

  WindowsTaskScheduler._withRunner(
    this._commandRunner,
    this.powerShellExecutable,
  );

  final TaskSchedulerCommandRunner _commandRunner;
  final String powerShellExecutable;

  Future<void> register(WindowsTaskScheduleConfig config) async {
    config.validate();
    final result = await _runScript(_registrationScript(config));
    _throwOnFailure('register the scheduled task', result);
  }

  Future<void> unregister({
    required String taskName,
    String taskPath = r'\Medialog FIAS\',
  }) async {
    if (taskName.trim().isEmpty) {
      throw ArgumentError.value(taskName, 'taskName');
    }
    if (!taskPath.startsWith(r'\') || !taskPath.endsWith(r'\')) {
      throw ArgumentError.value(taskPath, 'taskPath');
    }
    final script =
        '''
\$ErrorActionPreference = 'Stop'
Unregister-ScheduledTask -TaskName ${_psQuote(taskName)} -TaskPath ${_psQuote(taskPath)} -Confirm:\$false -ErrorAction SilentlyContinue
''';
    final result = await _runScript(script);
    _throwOnFailure('remove the scheduled task', result);
  }

  Future<bool> isRegistered({
    required String taskName,
    String taskPath = r'\Medialog FIAS\',
  }) async {
    if (taskName.trim().isEmpty) {
      throw ArgumentError.value(taskName, 'taskName');
    }
    final script =
        '''
\$task = Get-ScheduledTask -TaskName ${_psQuote(taskName)} -TaskPath ${_psQuote(taskPath)} -ErrorAction SilentlyContinue
if (\$null -eq \$task) { Write-Output 'MISSING' } else { Write-Output 'PRESENT' }
''';
    final result = await _runScript(script);
    _throwOnFailure('query the scheduled task', result);
    return result.stdout.trim() == 'PRESENT';
  }

  Future<TaskSchedulerCommandResult> _runScript(String script) {
    final codeUnits = script.codeUnits;
    final utf16LeBytes = <int>[];
    for (final unit in codeUnits) {
      utf16LeBytes
        ..add(unit & 0xff)
        ..add((unit >> 8) & 0xff);
    }
    final encoded = base64.encode(utf16LeBytes);
    return _commandRunner.run(powerShellExecutable, [
      '-NoLogo',
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-EncodedCommand',
      encoded,
    ]);
  }

  String _registrationScript(WindowsTaskScheduleConfig config) {
    final identity = config.runAs == TaskRunAs.currentUser
        ? r'[System.Security.Principal.WindowsIdentity]::GetCurrent().Name'
        : _psQuote(config.userName!);
    final arguments = config.arguments.map(_quoteWindowsArgument).join(' ');
    return '''
\$ErrorActionPreference = 'Stop'
\$taskName = ${_psQuote(config.taskName)}
\$taskPath = ${_psQuote(config.taskPath)}
\$service = New-Object -ComObject 'Schedule.Service'
\$service.Connect()
try { \$null = \$service.GetFolder(\$taskPath.TrimEnd('\\')) } catch { \$rootFolder = \$service.GetFolder('\\'); \$null = \$rootFolder.CreateFolder(\$taskPath.Trim('\\')) }
\$userId = $identity
\$action = New-ScheduledTaskAction -Execute ${_psQuote(config.executablePath)} -Argument ${_psQuote(arguments)} -WorkingDirectory ${_psQuote(config.workingDirectory)}
\$trigger = New-ScheduledTaskTrigger -Daily -At (Get-Date -Hour ${config.hour} -Minute ${config.minute} -Second 0)
\$principal = New-ScheduledTaskPrincipal -UserId \$userId -LogonType Interactive -RunLevel Limited
\$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 12)
Register-ScheduledTask -TaskName \$taskName -TaskPath \$taskPath -Action \$action -Trigger \$trigger -Principal \$principal -Settings \$settings -Force | Out-Null
''';
  }

  static String _psQuote(String value) => "'${value.replaceAll("'", "''")}'";

  static String _quoteWindowsArgument(String value) {
    if (value.isNotEmpty && !value.contains(RegExp(r'[\s"]'))) {
      return value;
    }
    final result = StringBuffer('"');
    var backslashes = 0;
    for (final unit in value.codeUnits) {
      if (unit == 0x5c) {
        backslashes++;
      } else if (unit == 0x22) {
        result.write('\\' * (backslashes * 2 + 1));
        result.write('"');
        backslashes = 0;
      } else {
        result.write('\\' * backslashes);
        result.writeCharCode(unit);
        backslashes = 0;
      }
    }
    result.write('\\' * (backslashes * 2));
    result.write('"');
    return result.toString();
  }

  static void _throwOnFailure(
    String operation,
    TaskSchedulerCommandResult result,
  ) {
    if (result.exitCode == 0) return;
    final details = result.stderr.trim().isNotEmpty
        ? result.stderr.trim()
        : result.stdout.trim();
    throw ProcessException(
      'powershell.exe',
      const [],
      'Failed to $operation (exit ${result.exitCode}): $details',
      result.exitCode,
    );
  }
}
