/// Shared settings consumed by both the desktop client and background worker.
class AppSettings {
  const AppSettings({
    this.sqlServer = 'localhost',
    this.sqlPort = '',
    this.sqlDatabase = 'Medialog',
    this.sqlIntegratedSecurity = true,
    this.sqlUsername = '',
    this.sqlWindowsUseCurrentAccount = true,
    this.sqlWindowsUsername = '',
    this.schedule = const <String, Object?>{},
  });

  final String sqlServer;
  final String sqlPort;
  final String sqlDatabase;
  final bool sqlIntegratedSecurity;
  final String sqlUsername;

  /// When Windows Authentication is selected, choose the current identity
  /// or an explicitly entered Windows account.
  final bool sqlWindowsUseCurrentAccount;
  final String sqlWindowsUsername;

  /// Reserved for the shared Windows Task Scheduler configuration.
  final Map<String, Object?> schedule;

  factory AppSettings.fromJson(Map<String, Object?> json) => AppSettings(
    sqlServer: json['sqlServer'] as String? ?? 'localhost',
    sqlPort: json['sqlPort'] as String? ?? '',
    sqlDatabase: json['sqlDatabase'] as String? ?? 'Medialog',
    sqlIntegratedSecurity: json['sqlIntegratedSecurity'] as bool? ?? true,
    sqlUsername: json['sqlUsername'] as String? ?? '',
    sqlWindowsUseCurrentAccount:
        json['sqlWindowsUseCurrentAccount'] as bool? ?? true,
    sqlWindowsUsername: json['sqlWindowsUsername'] as String? ?? '',
    schedule: (json['schedule'] as Map?)?.cast<String, Object?>() ??
        const <String, Object?>{},
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': 1,
    'sqlServer': sqlServer,
    'sqlPort': sqlPort,
    'sqlDatabase': sqlDatabase,
    'sqlIntegratedSecurity': sqlIntegratedSecurity,
    'sqlUsername': sqlUsername,
    'sqlWindowsUseCurrentAccount': sqlWindowsUseCurrentAccount,
    'sqlWindowsUsername': sqlWindowsUsername,
    'schedule': schedule,
  };

  AppSettings copyWith({
    String? sqlServer,
    String? sqlPort,
    String? sqlDatabase,
    bool? sqlIntegratedSecurity,
    String? sqlUsername,
    bool? sqlWindowsUseCurrentAccount,
    String? sqlWindowsUsername,
    Map<String, Object?>? schedule,
  }) => AppSettings(
    sqlServer: sqlServer ?? this.sqlServer,
    sqlPort: sqlPort ?? this.sqlPort,
    sqlDatabase: sqlDatabase ?? this.sqlDatabase,
    sqlIntegratedSecurity:
        sqlIntegratedSecurity ?? this.sqlIntegratedSecurity,
    sqlUsername: sqlUsername ?? this.sqlUsername,
    sqlWindowsUseCurrentAccount:
        sqlWindowsUseCurrentAccount ?? this.sqlWindowsUseCurrentAccount,
    sqlWindowsUsername: sqlWindowsUsername ?? this.sqlWindowsUsername,
    schedule: schedule ?? this.schedule,
  );
}
