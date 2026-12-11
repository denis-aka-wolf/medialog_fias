/// Shared settings consumed by both the desktop client and background worker.
enum GarArchiveProcessingMode {
  deleteXmlAfterEachImport,
  deleteArchiveAfterAllImports,
}

GarArchiveProcessingMode _archiveProcessingModeFromJson(Object? value) =>
    switch (value) {
      'deleteXmlAfterEachImport' || 'rewriteAfterEachXml' =>
        GarArchiveProcessingMode.deleteXmlAfterEachImport,
      'deleteArchiveAfterAllImports' ||
      'filterOnceByRegions' ||
      'skipWithoutRepacking' =>
        GarArchiveProcessingMode.deleteArchiveAfterAllImports,
      _ => GarArchiveProcessingMode.deleteArchiveAfterAllImports,
    };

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
    this.sqlAllowLegacyTlsLogin = false,
    this.schedule = const <String, Object?>{},
    this.loadAdr = false,
    this.useFiac = false,
    this.fiacCleanupPending = false,
    this.removeKladr = false,
    this.kladrCleanupPending = false,
    this.hierarchyKind = 'municipal',
    this.backupMode = 'none',
    this.loggingLevel = 'info',
    this.dataDirectory = '',
    this.loadApartments = true,
    this.verifyArchiveSha256 = true,
    this.deleteUnusedArchiveFilesAfterSha = true,
    this.downloadAllRegions = true,
    this.selectedRegionCodes = const <String>[],
    this.archiveProcessingMode =
        GarArchiveProcessingMode.deleteArchiveAfterAllImports,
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

  /// Explicitly allow a weak TLS 1.0 handshake for legacy SQL Server login.
  final bool sqlAllowLegacyTlsLogin;

  /// Reserved for the shared Windows Task Scheduler configuration.
  final Map<String, Object?> schedule;

  /// Synchronize the GAR address objects with the Medialog ADR_* tables.
  final bool loadAdr;

  /// Enable the FIAC_* compatibility dataset in Medialog.
  ///
  /// When disabled, FIAC must be cleared and excluded from every application
  /// workflow. The transition is tracked by [fiacCleanupPending].
  final bool useFiac;

  /// Persisted cleanup request while FIAC is disabled. Re-enabling FIAC
  /// explicitly cancels the pending cleanup request.
  final bool fiacCleanupPending;

  /// Explicit one-time request to remove the obsolete dbo.KLADR dataset.
  final bool removeKladr;

  /// Durable marker retained until dbo.KLADR cleanup commits successfully.
  final bool kladrCleanupPending;

  /// 'municipal' or 'administrative'.
  final String hierarchyKind;

  /// 'none', 'adrBackup' or 'sqlFile'.
  final String backupMode;

  /// 'error', 'info' or 'none'.
  final String loggingLevel;

  /// User-selected root for application data. Empty means the platform
  /// default is used.
  final String dataDirectory;

  final bool loadApartments;

  /// Verify the downloaded ZIP against its SHA-256 digest.
  final bool verifyArchiveSha256;

  /// Remove ZIP members not used by the selected-region import before XML import.
  final bool deleteUnusedArchiveFilesAfterSha;

  /// Whether the worker should include every GAR region.
  final bool downloadAllRegions;

  /// Selected REGIONCODE values when [downloadAllRegions] is false.
  final List<String> selectedRegionCodes;

  /// How the verified full-release ZIP is reduced while importing.
  final GarArchiveProcessingMode archiveProcessingMode;

  bool get isFiacAvailable => useFiac;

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
    sqlAllowLegacyTlsLogin: json['sqlAllowLegacyTlsLogin'] as bool? ?? false,
    schedule:
        (json['schedule'] as Map?)?.cast<String, Object?>() ??
        const <String, Object?>{},
    loadAdr: json['loadAdr'] as bool? ?? false,
    useFiac: json['useFiac'] as bool? ?? false,
    fiacCleanupPending: json['fiacCleanupPending'] as bool? ?? false,
    removeKladr: json['removeKladr'] as bool? ?? false,
    kladrCleanupPending: json['kladrCleanupPending'] as bool? ?? false,
    hierarchyKind: json['hierarchyKind'] as String? ?? 'municipal',
    backupMode: json['backupMode'] as String? ?? 'none',
    loggingLevel: json['loggingLevel'] as String? ?? 'info',
    dataDirectory: json['dataDirectory'] as String? ?? '',
    loadApartments: json['loadApartments'] as bool? ?? true,
    verifyArchiveSha256: json['verifyArchiveSha256'] as bool? ?? true,
    deleteUnusedArchiveFilesAfterSha:
        json['deleteUnusedArchiveFilesAfterSha'] as bool? ?? true,
    downloadAllRegions: json['downloadAllRegions'] as bool? ?? true,
    selectedRegionCodes: (json['selectedRegionCodes'] as List? ?? const [])
        .whereType<String>()
        .toList(growable: false),
    archiveProcessingMode: _archiveProcessingModeFromJson(
      json['archiveProcessingMode'],
    ),
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'schemaVersion': 5,
    'sqlServer': sqlServer,
    'sqlPort': sqlPort,
    'sqlDatabase': sqlDatabase,
    'sqlIntegratedSecurity': sqlIntegratedSecurity,
    'sqlUsername': sqlUsername,
    'sqlWindowsUseCurrentAccount': sqlWindowsUseCurrentAccount,
    'sqlWindowsUsername': sqlWindowsUsername,
    'sqlEncrypt': sqlEncrypt,
    'sqlTrustServerCertificate': sqlTrustServerCertificate,
    'sqlAllowLegacyTlsLogin': sqlAllowLegacyTlsLogin,
    'schedule': schedule,
    'loadAdr': loadAdr,
    'useFiac': useFiac,
    'fiacCleanupPending': fiacCleanupPending,
    'removeKladr': removeKladr,
    'kladrCleanupPending': kladrCleanupPending,
    'hierarchyKind': hierarchyKind,
    'backupMode': backupMode,
    'loggingLevel': loggingLevel,
    'dataDirectory': dataDirectory,
    'loadApartments': loadApartments,
    'verifyArchiveSha256': verifyArchiveSha256,
    'deleteUnusedArchiveFilesAfterSha': deleteUnusedArchiveFilesAfterSha,
    'downloadAllRegions': downloadAllRegions,
    'selectedRegionCodes': selectedRegionCodes,
    'archiveProcessingMode': archiveProcessingMode.name,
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
    bool? sqlAllowLegacyTlsLogin,
    Map<String, Object?>? schedule,
    bool? loadAdr,
    bool? useFiac,
    bool? fiacCleanupPending,
    bool? removeKladr,
    bool? kladrCleanupPending,
    String? hierarchyKind,
    String? backupMode,
    String? loggingLevel,
    String? dataDirectory,
    bool? loadApartments,
    bool? verifyArchiveSha256,
    bool? deleteUnusedArchiveFilesAfterSha,
    bool? downloadAllRegions,
    List<String>? selectedRegionCodes,
    GarArchiveProcessingMode? archiveProcessingMode,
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
    sqlAllowLegacyTlsLogin:
        sqlAllowLegacyTlsLogin ?? this.sqlAllowLegacyTlsLogin,
    schedule: schedule ?? this.schedule,
    loadAdr: loadAdr ?? this.loadAdr,
    useFiac: useFiac ?? this.useFiac,
    fiacCleanupPending: fiacCleanupPending ?? this.fiacCleanupPending,
    removeKladr: removeKladr ?? this.removeKladr,
    kladrCleanupPending: kladrCleanupPending ?? this.kladrCleanupPending,
    hierarchyKind: hierarchyKind ?? this.hierarchyKind,
    backupMode: backupMode ?? this.backupMode,
    loggingLevel: loggingLevel ?? this.loggingLevel,
    dataDirectory: dataDirectory ?? this.dataDirectory,
    loadApartments: loadApartments ?? this.loadApartments,
    verifyArchiveSha256: verifyArchiveSha256 ?? this.verifyArchiveSha256,
    deleteUnusedArchiveFilesAfterSha:
        deleteUnusedArchiveFilesAfterSha ??
        this.deleteUnusedArchiveFilesAfterSha,
    downloadAllRegions: downloadAllRegions ?? this.downloadAllRegions,
    selectedRegionCodes: selectedRegionCodes ?? this.selectedRegionCodes,
    archiveProcessingMode: archiveProcessingMode ?? this.archiveProcessingMode,
  );
}
