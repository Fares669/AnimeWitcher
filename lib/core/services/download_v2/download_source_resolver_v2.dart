final class ResolvedDownloadSourceV2 {
  const ResolvedDownloadSourceV2({
    required this.url,
    this.headers = const <String, String>{},
    this.expectedBytes,
  }) : assert(url != '');

  final String url;
  final Map<String, String> headers;
  final int? expectedBytes;
}

/// User-confirmed video URL and headers, valid for short-lived reuse in memory
/// only. The durable descriptor still handles reloads, expiry and renewal.
final class PreparedVideoDownloadSourceV2 {
  const PreparedVideoDownloadSourceV2({
    required this.source,
    required this.checkedAtMillis,
  });

  static const maxAge = Duration(seconds: 90);

  final ResolvedDownloadSourceV2 source;
  final int checkedAtMillis;

  bool isFreshAt(int nowMillis) {
    final age = nowMillis - checkedAtMillis;
    return age >= 0 && age < maxAge.inMilliseconds;
  }
}

/// Resolves a fresh transport source from stable application-owned provider
/// metadata. Signed URLs and auth headers remain transient and are never
/// persisted in the logical download store.
abstract interface class DownloadSourceResolverV2 {
  Future<ResolvedDownloadSourceV2> resolve(Map<String, Object?> descriptor);
}
