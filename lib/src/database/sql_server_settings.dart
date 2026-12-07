/// Параметры подключения к SQL Server.
///
/// Пароли существуют только в памяти на время подключения. Сохранение
/// учётных данных выполняется отдельным защищённым хранилищем приложения.
class SqlServerSettings {
  const SqlServerSettings({
    required this.host,
    this.port = 1433,
    required this.database,
    this.integratedSecurity = true,
    this.username = '',
    this.password = '',
    this.useCurrentWindowsAccount = true,
    this.windowsUsername = '',
    this.windowsPassword = '',
    this.encrypt = false,
    this.trustServerCertificate = true,
  });

  final String host;
  final int port;
  final String database;

  /// true: Windows Authentication; false: SQL Server Authentication.
  final bool integratedSecurity;

  /// SQL Server login and password.
  final String username;
  final String password;

  /// When integratedSecurity is true, choose the current Windows identity
  /// or an explicitly supplied Windows account.
  final bool useCurrentWindowsAccount;
  final String windowsUsername;
  final String windowsPassword;

  /// Encrypt the SQL Server connection when supported by the server.
  final bool encrypt;

  /// Skip certificate-chain validation. Use only with trusted SQL Server endpoints.
  final bool trustServerCertificate;

  Map<String, Object?> toBridgeArguments() => {
    'host': host,
    'port': port,
    'database': database,
    'encrypt': encrypt,
    'trustServerCertificate': trustServerCertificate,
    'authMode': !integratedSecurity
        ? 'sqlServer'
        : useCurrentWindowsAccount
        ? 'windowsCurrent'
        : 'windowsOther',
    if (!integratedSecurity) 'username': username,
    if (!integratedSecurity) 'password': password,
    if (integratedSecurity && !useCurrentWindowsAccount)
      'windowsUsername': windowsUsername,
    if (integratedSecurity && !useCurrentWindowsAccount)
      'windowsPassword': windowsPassword,
  };
}
