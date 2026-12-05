import '../domain/fias_release.dart';

/// Ошибка, при которой цепочку дельта-обновлений нельзя считать безопасной.
class FiasDeltaChainException implements Exception {
  const FiasDeltaChainException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Проверяет историю ФНС и строит последовательность дельт после версии БД.
///
/// Служба каталога не публикует отдельное поле BaseVersionId. Поэтому
/// планировщик опирается на упорядоченный GetAllDownloadFileInfo: исходный
/// выпуск должен присутствовать в истории, целевой выпуск должен быть
/// последним, а у каждого последующего выпуска должна быть ссылка на дельту.
/// Если хотя бы одно условие не выполнено, план не строится.
class FiasDeltaChainPlanner {
  const FiasDeltaChainPlanner();

  FiasDeltaChainPlan plan({
    required AppliedFiasVersion appliedVersion,
    required String latestReleaseId,
    required List<FiasRelease> history,
  }) {
    final appliedReleaseId = appliedVersion.releaseId;
    final baseReleaseId = appliedVersion.baseReleaseId;
    if (!appliedVersion.canApplyDeltas || baseReleaseId == null) {
      throw const FiasDeltaChainException(
        'Для базы не подтверждена исходная полная выгрузка. '
        'Сначала необходимо выполнить полную загрузку ГАР.',
      );
    }
    final appliedId = _parseId(appliedReleaseId);
    final baseId = _parseId(baseReleaseId);
    if (baseId > appliedId) {
      throw const FiasDeltaChainException(
        'Базовая полная версия новее текущей применённой версии.',
      );
    }
    final latestId = _parseId(latestReleaseId);
    if (latestId < appliedId) {
      throw const FiasDeltaChainException(
        'Версия базы новее последнего выпуска, опубликованного ФНС.',
      );
    }

    final ordered = List<FiasRelease>.of(history)
      ..sort((a, b) => _parseId(a.id).compareTo(_parseId(b.id)));

    for (var index = 1; index < ordered.length; index++) {
      if (ordered[index - 1].id == ordered[index].id) {
        throw FiasDeltaChainException(
          'История ФНС содержит повторяющийся VersionId ${ordered[index].id}.',
        );
      }
    }

    final baseIndex = ordered.indexWhere((item) => item.id == baseReleaseId);
    if (baseIndex < 0) {
      throw const FiasDeltaChainException(
        'Исходная полная версия базы отсутствует в истории ФНС.',
      );
    }

    final appliedIndex = ordered.indexWhere(
      (item) => item.id == appliedReleaseId,
    );
    if (appliedIndex < 0) {
      throw const FiasDeltaChainException(
        'Версия, применённая в базе, отсутствует в истории ФНС. '
        'Непрерывность дельт подтвердить нельзя.',
      );
    }
    if (ordered.isEmpty || ordered.last.id != latestReleaseId) {
      throw const FiasDeltaChainException(
        'Последний выпуск GetLastDownloadFileInfo не совпадает с концом '
        'истории GetAllDownloadFileInfo.',
      );
    }

    final nextReleases = ordered.skip(appliedIndex + 1).toList();
    for (final release in nextReleases) {
      if (release.deltaDownloadUri == null) {
        throw FiasDeltaChainException(
          'Для выпуска ${release.id} отсутствует дельта. '
          'Автоматическое продолжение цепочки запрещено.',
        );
      }
    }

    return FiasDeltaChainPlan(
      appliedReleaseId: appliedReleaseId,
      baseReleaseId: baseReleaseId,
      latestReleaseId: latestReleaseId,
      releases: List.unmodifiable(
        nextReleases.map((release) => release.forDeltaDownload()),
      ),
    );
  }

  static BigInt _parseId(String value) {
    final id = BigInt.tryParse(value);
    if (id == null || id.isNegative) {
      throw FiasDeltaChainException(
        'Некорректный VersionId в цепочке ФИАС: $value.',
      );
    }
    return id;
  }
}

/// Неизменяемый план последовательного применения дельт.
class FiasDeltaChainPlan {
  const FiasDeltaChainPlan({
    required this.appliedReleaseId,
    required this.baseReleaseId,
    required this.latestReleaseId,
    required this.releases,
  });

  final String appliedReleaseId;
  final String baseReleaseId;
  final String latestReleaseId;
  final List<FiasRelease> releases;

  bool get isUpToDate => releases.isEmpty;
}
