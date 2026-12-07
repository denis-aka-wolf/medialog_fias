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
    this.sqlEncrypt = false,
    this.sqlTrustServerCertificate = true,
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

  /// SQL connection transport options.
  final bool sqlEncrypt;
  final bool sqlTrustServerCertificate;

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
    sqlEncrypt: json['sqlEncrypt'] as bool? ?? false,
    sqlTrustServerCertificate:
        json['sqlTrustServerCertificate'] as bool? ?? true,
    schedule:
        (json['schedule'] as Map?)?.cast<String, Object?>() ??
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
    'sqlEncrypt': sqlEncrypt,
    'sqlTrustServerCertificate': sqlTrustServerCertificate,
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
    bool? sqlEncrypt,
    bool? sqlTrustServerCertificate,
    Map<String, Object?>? schedule,
  }) => AppSettings(
    sqlServer: sqlServer ?? this.sqlServer,
    sqlPort: sqlPort ?? this.sqlPort,
    sqlDatabase: sqlDatabase ?? this.sqlDatabase,
    sqlIntegratedSecurity: sqlIntegratedSecurity ?? this.sqlIntegratedSecurity,
    sqlUsername: sqlUsername ?? this.sqlUsername,
    sqlWindowsUseCurrentAccount:
        sqlWindowsUseCurrentAccount ?? this.sqlWindowsUseCurrentAccount,
    sqlWindowsUsername: sqlWindowsUsername ?? this.sqlWindowsUsername,
    sqlEncrypt: sqlEncrypt ?? this.sqlEncrypt,
    sqlTrustServerCertificate:
        sqlTrustServerCertificate ?? this.sqlTrustServerCertificate,
    schedule: schedule ?? this.schedule,
  );
}
