/// A published FIAS/GAR package discovered from the official release catalog.
///
/// [id] is the source's stable release identifier. It is deliberately kept
/// separate from the human-readable version/date.
class FiasRelease {
  const FiasRelease({
    required this.id,
    required this.version,
    required this.publishedAt,
    required this.downloadUri,
    required this.isDelta,
    this.sha256,
  });

  final String id;
  final String version;
  final DateTime publishedAt;
  final Uri downloadUri;
  final bool isDelta;
  final String? sha256;

  @override
  String toString() => 'FiasRelease($version, delta: $isDelta)';
}

/// Local information about the last successfully applied source release.
class AppliedFiasVersion {
  const AppliedFiasVersion({
    required this.releaseId,
    required this.version,
    required this.appliedAt,
  });

  final String releaseId;
  final String version;
  final DateTime appliedAt;
}
