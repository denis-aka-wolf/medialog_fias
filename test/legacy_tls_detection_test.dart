import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('MssqlDatabase.isLegacyTlsLoginFailure', () {
    test('recognizes the explicit old SQL Server TLS login diagnostic', () {
      final error = Exception(
        'If the server is SQL Server 2014 or earlier without the TLS 1.2 '
        'update, this is its login handshake being refused: TDS 7.4 encrypts '
        'the login packet, such a server offers only TLS 1.0 there.',
      );

      expect(MssqlDatabase.isLegacyTlsLoginFailure(error), isTrue);
    });

    test('does not treat a generic TDS 20002 error as a TLS failure', () {
      expect(
        MssqlDatabase.isLegacyTlsLoginFailure(
          Exception('MssqlConnectionException(code=20002): TDS server connection failed'),
        ),
        isFalse,
      );
    });

    test('does not retry unrelated TLS or handshake errors', () {
      expect(
        MssqlDatabase.isLegacyTlsLoginFailure(
          Exception('TLS certificate validation failed during handshake'),
        ),
        isFalse,
      );
    });
  });
}
