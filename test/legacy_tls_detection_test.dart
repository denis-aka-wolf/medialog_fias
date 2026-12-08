import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('SqlServerSettings bridge arguments', () {
    test('uses the current Windows identity by default', () {
      const settings = SqlServerSettings(
        host: 'localhost',
        port: 1433,
        database: 'Medialog',
      );

      expect(settings.toBridgeArguments(), {
        'host': 'localhost',
        'port': 1433,
        'database': 'Medialog',
        'encrypt': false,
        'trustServerCertificate': true,
        'authMode': 'windowsCurrent',
      });
    });

    test('passes explicit TLS settings to the bridge', () {
      const settings = SqlServerSettings(
        host: 'sql01',
        database: 'Medialog',
        encrypt: true,
        trustServerCertificate: false,
      );

      final args = settings.toBridgeArguments();
      expect(args['encrypt'], isTrue);
      expect(args['trustServerCertificate'], isFalse);
    });

    test('uses the host name when an instance and TCP port are provided', () {
      const settings = SqlServerSettings(
        host: r'MEDIALOG\MSSQL',
        port: 1433,
        database: 'Medialog',
      );

      expect(settings.tcpHost, 'MEDIALOG');
      expect(settings.toBridgeArguments()['host'], 'MEDIALOG');
    });

    test('passes explicit Windows credentials only to the bridge process', () {
      const settings = SqlServerSettings(
        host: 'sql01',
        port: 1433,
        database: 'Medialog',
        integratedSecurity: true,
        useCurrentWindowsAccount: false,
        windowsUsername: r'DOMAIN\\mark',
        windowsPassword: 'secret',
      );

      final args = settings.toBridgeArguments();
      expect(args['authMode'], 'windowsOther');
      expect(args['windowsUsername'], r'DOMAIN\\mark');
      expect(args['windowsPassword'], 'secret');
      expect(args.containsKey('username'), isFalse);
    });

    test('passes SQL Server credentials in SQL authentication mode', () {
      const settings = SqlServerSettings(
        host: 'sql01',
        database: 'Medialog',
        integratedSecurity: false,
        username: 'medialog_user',
        password: 'secret',
      );

      final args = settings.toBridgeArguments();
      expect(args['authMode'], 'sqlServer');
      expect(args['username'], 'medialog_user');
      expect(args['password'], 'secret');
      expect(args.containsKey('windowsUsername'), isFalse);
    });
  });
}
