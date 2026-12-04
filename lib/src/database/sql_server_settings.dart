/// SQL Server connection settings.
///
/// Keep the connection string in the OS credential store in the desktop app.
/// Do not commit credentials or write them to the application log.
class SqlServerSettings {
  const SqlServerSettings({
    required this.connectionString,
    this.allowLegacyTlsLogin = false,
  });

  final String connectionString;
  final bool allowLegacyTlsLogin;
}
