import 'package:flutter_test/flutter_test.dart';
import 'package:medialog_fias/medialog_fias.dart';

FiasRelease _release(String id, {bool hasDelta = true}) {
  final date = DateTime.utc(2026, 12, 1).add(Duration(days: int.parse(id) - 1));
  final delta = hasDelta
      ? Uri.https('fias-file.nalog.ru', '/delta/$id.zip')
      : null;
  final full = Uri.https('fias-file.nalog.ru', '/full/$id.zip');
  return FiasRelease(
    id: id,
    version: 'БД ГАР от ${date.day.toString().padLeft(2, '0')}.12.2026',
    publishedAt: date,
    downloadUri: delta ?? full,
    isDelta: delta != null,
    fullDownloadUri: full,
    deltaDownloadUri: delta,
  );
}

AppliedFiasVersion _applied(
  String id, {
  String? baseReleaseId,
  bool unknownBase = false,
}) => AppliedFiasVersion(
  releaseId: id,
  version: 'test-$id',
  appliedAt: DateTime.utc(2026, 12, 4),
  baseReleaseId: unknownBase ? null : baseReleaseId ?? id,
);

void main() {
  const planner = FiasDeltaChainPlanner();

  test('строит последовательность всех выпусков после применённого', () {
    final plan = planner.plan(
      appliedVersion: _applied('10'),
      latestReleaseId: '13',
      history: [_release('13'), _release('10'), _release('12'), _release('11')],
    );

    expect(plan.releases.map((release) => release.id), ['11', '12', '13']);
    expect(plan.releases.every((release) => release.isDelta), isTrue);
    expect(plan.isUpToDate, isFalse);
  });

  test('возвращает пустую цепочку, если база уже на последней версии', () {
    final plan = planner.plan(
      appliedVersion: _applied('13', baseReleaseId: '10'),
      latestReleaseId: '13',
      history: [_release('10'), _release('12'), _release('13')],
    );

    expect(plan.releases, isEmpty);
    expect(plan.isUpToDate, isTrue);
  });

  test('отказывает, если версия базы отсутствует в истории ФНС', () {
    expect(
      () => planner.plan(
        appliedVersion: _applied('9'),
        latestReleaseId: '12',
        history: [_release('10'), _release('11'), _release('12')],
      ),
      throwsA(isA<FiasDeltaChainException>()),
    );
  });

  test('отказывает, если история не заканчивается последним выпуском', () {
    expect(
      () => planner.plan(
        appliedVersion: _applied('10'),
        latestReleaseId: '12',
        history: [_release('10'), _release('11')],
      ),
      throwsA(isA<FiasDeltaChainException>()),
    );
  });

  test('отказывает, если для промежуточного выпуска нет дельты', () {
    expect(
      () => planner.plan(
        appliedVersion: _applied('10'),
        latestReleaseId: '12',
        history: [
          _release('10'),
          _release('11', hasDelta: false),
          _release('12'),
        ],
      ),
      throwsA(isA<FiasDeltaChainException>()),
    );
  });

  test(
    'отказывает, если у установленной базы не подтверждена полная основа',
    () {
      expect(
        () => planner.plan(
          appliedVersion: _applied('10', unknownBase: true),
          latestReleaseId: '12',
          history: [_release('10'), _release('11'), _release('12')],
        ),
        throwsA(isA<FiasDeltaChainException>()),
      );
    },
  );

  test('отказывает, если базовая полная версия отсутствует в истории', () {
    expect(
      () => planner.plan(
        appliedVersion: _applied('11', baseReleaseId: '9'),
        latestReleaseId: '12',
        history: [_release('10'), _release('11'), _release('12')],
      ),
      throwsA(isA<FiasDeltaChainException>()),
    );
  });

  test('отказывает, если VersionId базы больше последнего выпуска', () {
    expect(
      () => planner.plan(
        appliedVersion: _applied('20', baseReleaseId: '10'),
        latestReleaseId: '12',
        history: [_release('12'), _release('20')],
      ),
      throwsA(isA<FiasDeltaChainException>()),
    );
  });
}
