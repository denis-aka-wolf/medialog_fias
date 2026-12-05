/// Опубликованный выпуск ФИАС/ГАР и ссылки на его архивы.
///
/// [id] — стабильный идентификатор выпуска из каталога ФНС. Полная и
/// дельта-выгрузки хранятся отдельно: при первоначальной загрузке нужна
/// полная база, а для последовательного обновления может использоваться дельта.
class FiasRelease {
  const FiasRelease({
    required this.id,
    required this.version,
    required this.publishedAt,
    required this.downloadUri,
    required this.isDelta,
    this.fullDownloadUri,
    this.deltaDownloadUri,
    this.sha256,
  });

  final String id;
  final String version;
  final DateTime publishedAt;

  /// Ссылка, выбранная для текущей операции загрузки.
  final Uri downloadUri;

  /// Признак того, что [downloadUri] указывает на дельта-выгрузку.
  final bool isDelta;

  /// Ссылка на полную XML-выгрузку, если она опубликована.
  final Uri? fullDownloadUri;

  /// Ссылка на XML-дельту, если она опубликована.
  final Uri? deltaDownloadUri;

  final String? sha256;

  /// Возвращает вариант выпуска для первоначальной полной загрузки.
  ///
  /// Если ФНС не опубликовала полную выгрузку, операция завершается ошибкой:
  /// нельзя незаметно использовать дельту как начальную базу.
  FiasRelease forFullDownload() {
    final uri = fullDownloadUri;
    if (uri == null) {
      if (isDelta) {
        throw StateError(
          'В каталоге ФИАС отсутствует ссылка на полную выгрузку.',
        );
      }
      return this;
    }
    return _withDownload(uri, false);
  }

  /// Возвращает вариант выпуска для обновления дельтой.
  ///
  /// Если дельта отсутствует, используется полная выгрузка.
  FiasRelease forDeltaDownload() {
    final uri = deltaDownloadUri ?? fullDownloadUri;
    if (uri == null) return this;
    return _withDownload(uri, deltaDownloadUri != null);
  }

  FiasRelease _withDownload(Uri uri, bool delta) => FiasRelease(
    id: id,
    version: version,
    publishedAt: publishedAt,
    downloadUri: uri,
    isDelta: delta,
    fullDownloadUri: fullDownloadUri,
    deltaDownloadUri: deltaDownloadUri,
    sha256: sha256,
  );

  @override
  String toString() => 'FiasRelease($version, delta: $isDelta)';
}

/// Local information about the last successfully applied source release.
class AppliedFiasVersion {
  const AppliedFiasVersion({
    required this.releaseId,
    required this.version,
    required this.appliedAt,
    this.baseReleaseId,
  });

  final String releaseId;
  final String version;
  final DateTime appliedAt;

  /// Идентификатор полной выгрузки, от которой построено текущее состояние.
  /// Null означает, что происхождение базы не подтверждено и дельты запрещены.
  final String? baseReleaseId;

  bool get canApplyDeltas => baseReleaseId != null && baseReleaseId!.isNotEmpty;
}
