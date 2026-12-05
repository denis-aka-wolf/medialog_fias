enum TaskRunAs { currentUser, selectedUser }

/// Configuration for the Windows scheduled GAR update task.
class WindowsTaskScheduleConfig {
  const WindowsTaskScheduleConfig({
    required this.executablePath,
    required this.workingDirectory,
    this.arguments = const ['--scheduled'],
    this.taskName = 'Automatic Update',
    this.taskPath = r'\Medialog FIAS\',
    this.hour = 3,
    this.minute = 0,
    this.runAs = TaskRunAs.currentUser,
    this.userName,
  });

  final String executablePath;
  final String workingDirectory;
  final List<String> arguments;
  final String taskName;
  final String taskPath;
  final int hour;
  final int minute;
  final TaskRunAs runAs;

  /// DOMAIN\User or COMPUTER\User. Passwords are not stored. Interactive
  /// logon means the task runs while the selected user is signed in.
  final String? userName;

  void validate() {
    if (executablePath.trim().isEmpty) {
      throw ArgumentError.value(executablePath, 'executablePath');
    }
    if (workingDirectory.trim().isEmpty) {
      throw ArgumentError.value(workingDirectory, 'workingDirectory');
    }
    if (taskName.trim().isEmpty) {
      throw ArgumentError.value(taskName, 'taskName');
    }
    if (!taskPath.startsWith(r'\') || !taskPath.endsWith(r'\')) {
      throw ArgumentError.value(taskPath, 'taskPath');
    }
    if (hour < 0 || hour > 23) {
      throw ArgumentError.value(hour, 'hour');
    }
    if (minute < 0 || minute > 59) {
      throw ArgumentError.value(minute, 'minute');
    }
    if (runAs == TaskRunAs.selectedUser &&
        (userName == null || userName!.trim().isEmpty)) {
      throw ArgumentError('userName is required for selectedUser.');
    }
    if (runAs == TaskRunAs.currentUser && userName != null) {
      throw ArgumentError('userName must be omitted for currentUser.');
    }
  }

  String get scheduledTime =>
      hour.toString().padLeft(2, '0') + ':' + minute.toString().padLeft(2, '0');
}
