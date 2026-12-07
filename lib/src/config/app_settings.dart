/// Shared settings consumed by both the desktop client and background worker.
class AppSettings {
  const AppSettings({
    this.sqlServer = 'localhost',
    this.sqlPort = '',
    this.sqlDatabase = 'Medialog',
    this.sqlIntegratedSecurity = true,
    this.sqlUsername = '',
    this.allowLegacyTlsLogin = false,
    this.schedule = const <String, Object?>{},
  });

  final String sqlServer;
  final String sqlPort;
  final String sqlDatabase;
  final bool sqlIntegratedSecurity;
  final String sqlUsername;

  /// Legacy field retained when reading older settings files. The connection
  /// layer now detects the required compatibility mode automatically.
  @Deprecated('TLS login compatibility is detected automatically.')
  final bool allowLegacyTlsLogin;

  /// Reserved for the shared Windows Task Scheduler configuration.
  final Map<String, Object?> schedule;

  factory AppSettings.fromJson(Map<String, Object?> json) => AppSettings(
    sqlServer: json['sqlServer'] as String? ?? 'localhost',
    sqlPort: json['sqlPort'] as String? ?? '',
    sqlDatabase: json['sqlDatabase'] as String? ?? 'Medialog',
    sqlIntegratedSecurity: json['sqlIntegratedSecurity'] as bool? ?? true,
    sqlUsername: json['sqlUsername'] as String? ?? '',
    allowLegacyTlsLogin: json['allowLegacyTlsLogin'] as bool? ?? false,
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
    'schedule': schedule,
  };

  AppSettings copyWith({
    String? sqlServer,
    String? sqlPort,
    String? sqlDatabase,
    bool? sqlIntegratedSecurity,
    String? sqlUsername,
    bool? allowLegacyTlsLogin,
    Map<String, Object?>? schedule,
  }) => AppSettings(
    sqlServer: sqlServer ?? this.sqlServer,
    sqlPort: sqlPort ?? this.sqlPort,
    sqlDatabase: sqlDatabase ?? this.sqlDatabase,
    sqlIntegratedSecurity:
        sqlIntegratedSecurity ?? this.sqlIntegratedSecurity,
    sqlUsername: sqlUsername ?? this.sqlUsername,
    allowLegacyTlsLogin: allowLegacyTlsLogin ?? this.allowLegacyTlsLogin,
    schedule: schedule ?? this.schedule,
  );
}
