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
    this.allowLegacyTlsLogin = false,
  });

  final String host;
  final int port;
  final String database;

  /// TCP connects directly to a host and port; SQL Browser instance discovery
  /// is not used, so discard an optional `\instance` suffix.
  String get tcpHost {
    final instanceSeparator = host.indexOf(r'\');
    return instanceSeparator < 0 ? host : host.substring(0, instanceSeparator);
  }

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

  /// Permit a legacy TLS 1.0 login handshake only after explicit user consent.
  final bool allowLegacyTlsLogin;

  Map<String, Object?> toBridgeArguments() => {
    'host': tcpHost,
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
