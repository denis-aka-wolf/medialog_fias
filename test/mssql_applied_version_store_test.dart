import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

void main() {
  group('MssqlAppliedVersionStore.fromRow', () {
    test('читает выпуск и подтверждённую базовую версию', () {
      final appliedAt = DateTime.utc(2026, 12, 4, 10, 30);
      final result = MssqlAppliedVersionStore.fromRow({
        'release_id': '105000001',
        'release_version': '2026-12-04',
        'base_release_id': '104000001',
        'applied_at': appliedAt,
      });

      expect(result.releaseId, '105000001');
      expect(result.version, '2026-12-04');
      expect(result.baseReleaseId, '104000001');
      expect(result.appliedAt, appliedAt);
      expect(result.canApplyDeltas, isTrue);
    });

    test('сохраняет неизвестное происхождение старой записи', () {
      final result = MssqlAppliedVersionStore.fromRow({
        'release_id': '105000001',
        'release_version': '2026-12-04',
        'base_release_id': null,
        'applied_at': '2026-12-04T10:30:00',
      });

      expect(result.baseReleaseId, isNull);
      expect(result.canApplyDeltas, isFalse);
    });

    test('отклоняет отсутствующий идентификатор выпуска', () {
      expect(
        () => MssqlAppliedVersionStore.fromRow({
          'release_id': null,
          'release_version': '2026-12-04',
          'base_release_id': null,
          'applied_at': DateTime.utc(2026, 12, 4),
        }),
        throwsFormatException,
      );
    });

    test('отклоняет неизвестный тип базового идентификатора', () {
      expect(
        () => MssqlAppliedVersionStore.fromRow({
          'release_id': '105000001',
          'release_version': '2026-12-04',
          'base_release_id': 123,
          'applied_at': DateTime.utc(2026, 12, 4),
        }),
        throwsFormatException,
      );
    });

    test('отклоняет неверную дату применения', () {
      expect(
        () => MssqlAppliedVersionStore.fromRow({
          'release_id': '105000001',
          'release_version': '2026-12-04',
          'base_release_id': '104000001',
          'applied_at': 'not-a-date',
        }),
        throwsFormatException,
      );
    });
  });
}
