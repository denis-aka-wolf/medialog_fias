/// Параметры подключения к SQL Server.
///
/// Учётные данные хранятся только в памяти на время работы приложения.
/// Пароль не записывается в общие настройки.
class SqlServerSettings {
  const SqlServerSettings({
    required this.host,
    this.port = 1433,
    required this.database,
    this.integratedSecurity = true,
    this.username = '',
    this.password = '',
    this.allowLegacyTlsLogin = false,
  });

  final String host;
  final int port;
  final String database;
  final bool integratedSecurity;
  final String username;
  final String password;
  final bool allowLegacyTlsLogin;
}
