import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Separate from the app's general client so provider credentials never enter
/// shared interceptors, diagnostics, media requests, or redirect hops.
final externalClearLogoServiceProvider = Provider<ExternalClearLogoService>((
  ref,
) {
  final service = ExternalClearLogoService();
  ref.onDispose(service.dispose);
  return service;
});

/// Opt-in read-only artwork API access. All URLs returned by this service are
/// public CDN URLs without credentials; no images are fetched by the client.
final class ExternalClearLogoService {
  ExternalClearLogoService({Dio? dio, DateTime Function()? now})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 3),
              sendTimeout: const Duration(seconds: 3),
              receiveTimeout: const Duration(seconds: 4),
              followRedirects: false,
              maxRedirects: 0,
            ),
          ),
      _now = now ?? DateTime.now;

  static const _tmdbApi = 'https://api.themoviedb.org/3';
  static const _tvdbApi = 'https://api4.thetvdb.com/v4';
  static const _tmdbBudget = Duration(seconds: 4);
  static const _tvdbBudget = Duration(seconds: 6);
  static const _authCooldown = Duration(seconds: 45);
  static const _tokenLife = Duration(days: 26);
  static const _typesLife = Duration(days: 1);
  static const _typesMissLife = Duration(minutes: 20);
  static final _tmdbKey = RegExp(r'^[0-9a-fA-F]{32}$');
  static final _secretText = RegExp(r'^[A-Za-z0-9._~-]+$');
  static final _tmdbFile = RegExp(
    r'^/[A-Za-z0-9_-]+\.(png|webp|svg)$',
    caseSensitive: false,
  );
  static final _tvdbPath = RegExp(r'^/banners/[A-Za-z0-9._/-]+$');
  static final _rasterFile = RegExp(r'\.(png|webp)$', caseSensitive: false);
  static final _nonLetters = RegExp(r'[^a-z]');
  static const _tvdbImageHosts = {
    'artworks.thetvdb.com',
    'www.thetvdb.com',
    'thetvdb.com',
  };

  final Dio _dio;
  final DateTime Function() _now;
  _TmdbSession? _tmdb;
  _TvdbSession? _tvdb;
  bool _disposed = false;

  /// Accepts the v3 API key or the API Read Access Token, with or without a
  /// copied "Bearer " prefix. Unconfigured providers do not make a request.
  Future<List<String>> tmdbLogos({
    required int id,
    required bool isMovie,
    required String credential,
  }) {
    if (_disposed) return Future.value(const []);
    final value = credential.trim();
    final explicitBearer = value.toLowerCase().startsWith('bearer ');
    final secret = _secret(explicitBearer ? value.substring(7) : value);
    final asQuery =
        !explicitBearer && secret != null && _tmdbKey.hasMatch(secret);
    var session = _tmdb;
    if (session?.key != secret || session?.asQuery != asQuery) {
      session?.close();
      session = secret == null ? null : _TmdbSession(secret, asQuery, _now);
      _tmdb = session;
    }
    if (session == null || !_validId(id)) return Future.value(const []);
    final active = session;
    return active.cached((
      id: id,
      isMovie: isMovie,
    ), () => _loadTmdb(active, id, isMovie));
  }

  /// User-supported TVDB keys may require a subscriber PIN for v4 /login.
  Future<List<String>> tvdbLogos({
    required int id,
    required bool isMovie,
    required String apiKey,
    String? pin,
  }) {
    if (_disposed) return Future.value(const []);
    final secret = _secret(apiKey);
    final pinSet = pin != null && pin.trim().isNotEmpty;
    final pinValue = _secret(pin);
    var session = _tvdb;
    if (session?.key != secret ||
        session?.pin != pinValue ||
        (pinSet && pinValue == null)) {
      session?.close();
      session = secret == null || (pinSet && pinValue == null)
          ? null
          : _TvdbSession(secret, pinValue, _now);
      _tvdb = session;
    }
    if (session == null || !_validId(id)) return Future.value(const []);
    final active = session;
    return active.cached((
      id: id,
      isMovie: isMovie,
    ), () => _loadTvdb(active, id, isMovie));
  }

  /// Forget cached artwork and active auth sessions after removing or changing
  /// the saved credentials, without closing the app-scoped HTTP client.
  void clearCredentials() {
    _tmdb?.close();
    _tvdb?.close();
    _tmdb = null;
    _tvdb = null;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    clearCredentials();
    _dio.close(force: true);
  }

  static String? _secret(String? raw) {
    final value = raw?.trim();
    if (value == null ||
        value.isEmpty ||
        value.length > 4096 ||
        !_secretText.hasMatch(value)) {
      return null;
    }
    return value;
  }

  static bool _validId(int id) => id > 0 && id <= 0x7fffffff;

  Future<_LogoAnswer?> _loadTmdb(
    _TmdbSession session,
    int id,
    bool isMovie,
  ) async {
    final kind = isMovie ? 'movie' : 'tv';
    final response = await _request(
      session,
      _RequestBudget(_tmdbBudget),
      '$_tmdbApi/$kind/$id/images',
      query: session.asQuery ? {'api_key': session.key} : null,
      authorization: session.asQuery ? null : session.key,
    );
    final status = response?.statusCode;
    if (status == 404) return const _LogoAnswer([]);
    if (status == 401 || status == 403) session.blockFor(_authCooldown);
    if (status != 200) return null;
    final body = response?.data;
    if (body is! Map<Object?, Object?> || !_matchingId(body['id'], id)) {
      return null;
    }
    final logos = body['logos'];
    if (logos is! List<Object?>) return null;
    // Leave language unfiltered: lower-priority languages remain usable if
    // none of the preferred languages have artwork for this work.
    final selected = _rankLogos(logos, (raw, order) {
      final path = raw['file_path'];
      if (path is! String || !_tmdbFile.hasMatch(path)) return null;
      final raster = path.toLowerCase().endsWith('.svg')
          ? '${path.substring(0, path.length - 4)}.png'
          : path;
      return _LogoCandidate(
        url: 'https://image.tmdb.org/t/p/w500$raster',
        language: _languagePreference(raw['iso_639_1']),
        quality: _stat(raw['vote_average']),
        votes: _stat(raw['vote_count']),
        width: _stat(raw['width']),
        order: order,
      );
    });
    return _LogoAnswer(selected);
  }

  Future<_LogoAnswer?> _loadTvdb(
    _TvdbSession session,
    int id,
    bool isMovie,
  ) async {
    final budget = _RequestBudget(_tvdbBudget);
    final types = await _tvdbArtworkTypes(session, budget);
    if (types == null || session.closed) return null;
    final accepted = isMovie ? types.movies : types.series;
    if (accepted.isEmpty) return const _LogoAnswer([]);

    final response = await _tvdbGet(
      session,
      budget,
      isMovie
          ? '$_tvdbApi/movies/$id/extended'
          : '$_tvdbApi/series/$id/artworks',
      // Query one logo type when the server reports a unique series type.
      // Still check the returned type locally rather than trusting filtering.
      query: !isMovie && accepted.length == 1
          ? {'type': accepted.single}
          : null,
    );
    if (response?.statusCode == 404) return const _LogoAnswer([]);
    final data = _tvdbData(response);
    if (data is! Map<Object?, Object?> || !_matchingId(data['id'], id)) {
      return null;
    }
    final items = data['artworks'];
    if (items == null && data.containsKey('artworks')) {
      return const _LogoAnswer([]);
    }
    if (items is! List<Object?>) return null;
    final selected = _rankLogos(items, (raw, order) {
      final type = raw['type'];
      if (type is! int || !accepted.contains(type)) return null;
      final url = _tvdbImageUrl(raw['image']);
      if (url == null) return null;
      return _LogoCandidate(
        url: url,
        language: _languagePreference(raw['language']),
        quality: _stat(raw['score']),
        votes: 0,
        width: _stat(raw['width']),
        order: order,
      );
    });
    return _LogoAnswer(selected);
  }

  Future<_TvdbTypes?> _tvdbArtworkTypes(
    _TvdbSession session,
    _RequestBudget budget,
  ) {
    final cached = session.types;
    if (cached != null && _now().isBefore(cached.expires)) {
      return Future.value(cached.value);
    }
    return session.typesFlight ??= _fetchTvdbTypes(
      session,
      budget,
    ).whenComplete(() => session.typesFlight = null);
  }

  Future<_TvdbTypes?> _fetchTvdbTypes(
    _TvdbSession session,
    _RequestBudget budget,
  ) async {
    final answer = _tvdbData(
      await _tvdbGet(session, budget, '$_tvdbApi/artwork/types'),
    );
    if (answer is! List<Object?> || session.closed) return null;
    final series = <int>{};
    final movies = <int>{};
    for (final raw in answer) {
      if (raw is! Map<Object?, Object?>) continue;
      final id = raw['id'];
      if (id is! int || !_validId(id)) continue;
      final slug = _artTypeName(raw['slug']);
      final name = _artTypeName(raw['name']);
      if (!_isClearLogoType(slug) && !_isClearLogoType(name)) continue;
      final record = _artTypeName(raw['recordType']);
      if (record == 'series' || record == 'tv' || record == 'tvseries') {
        series.add(id);
      } else if (record == 'movie' || record == 'movies') {
        movies.add(id);
      } else if (record.isEmpty) {
        if (slug.startsWith('series') || name.startsWith('series')) {
          series.add(id);
        } else if (slug.startsWith('movie') || name.startsWith('movie')) {
          movies.add(id);
        } else {
          // A generic declared ClearLogo type can appear in either namespace.
          series.add(id);
          movies.add(id);
        }
      }
    }
    final types = (series: series, movies: movies);
    session.types = (
      value: types,
      expires: _now().add(
        series.isEmpty && movies.isEmpty ? _typesMissLife : _typesLife,
      ),
    );
    return types;
  }

  static String _artTypeName(Object? raw) =>
      raw is String ? raw.toLowerCase().replaceAll(_nonLetters, '') : '';

  static bool _isClearLogoType(String normalized) =>
      normalized == 'clearlogo' ||
      normalized == 'seriesclearlogo' ||
      normalized == 'movieclearlogo' ||
      normalized == 'tvseriesclearlogo';

  Future<Response<dynamic>?> _tvdbGet(
    _TvdbSession session,
    _RequestBudget budget,
    String url, {
    Map<String, Object>? query,
  }) async {
    final token = await _tvdbToken(session, budget);
    if (token == null) return null;
    final first = await _request(
      session,
      budget,
      url,
      query: query,
      authorization: token,
    );
    if (first?.statusCode == 403) session.blockFor(_authCooldown);
    if (first?.statusCode != 401) return first;

    // Other denied requests may already be reacquiring the token.
    if (session.token?.value == token) session.token = null;
    final refreshed = await _tvdbToken(session, budget);
    if (refreshed == null) return first;
    final second = await _request(
      session,
      budget,
      url,
      query: query,
      authorization: refreshed,
    );
    if (second?.statusCode == 401 || second?.statusCode == 403) {
      if (session.token?.value == refreshed) session.token = null;
      session.blockFor(_authCooldown);
    }
    return second;
  }

  Future<String?> _tvdbToken(_TvdbSession session, _RequestBudget budget) {
    if (session.closed ||
        session.blocked ||
        budget.remaining <= Duration.zero) {
      return Future.value(null);
    }
    final cached = session.token;
    if (cached != null && _now().isBefore(cached.expires)) {
      return Future.value(cached.value);
    }
    return session.tokenFlight ??= _tvdbLogin(
      session,
      budget,
    ).whenComplete(() => session.tokenFlight = null);
  }

  Future<String?> _tvdbLogin(
    _TvdbSession session,
    _RequestBudget budget,
  ) async {
    final response = await _request(
      session,
      budget,
      '$_tvdbApi/login',
      method: 'POST',
      data: {
        'apikey': session.key,
        if (session.pin case final pin?) 'pin': pin,
      },
    );
    if (response?.statusCode == 401 || response?.statusCode == 403) {
      session.blockFor(_authCooldown);
      return null;
    }
    final result = _tvdbData(response);
    final raw = result is Map<Object?, Object?> ? result['token'] : null;
    final token = raw is String ? _secret(raw) : null;
    if (token == null || session.closed) return null;
    session.token = (value: token, expires: _now().add(_tokenLife));
    return token;
  }

  static Object? _tvdbData(Response<dynamic>? response) {
    if (response?.statusCode != 200) return null;
    final body = response?.data;
    if (body is! Map<Object?, Object?> ||
        (body['status'] != null && body['status'] != 'success')) {
      return null;
    }
    return body['data'];
  }

  Future<Response<dynamic>?> _request(
    _CredentialSession session,
    _RequestBudget budget,
    String url, {
    String method = 'GET',
    Map<String, Object>? query,
    Map<String, Object>? data,
    String? authorization,
  }) async {
    final remaining = budget.remaining;
    if (session.closed || session.blocked || remaining <= Duration.zero) {
      return null;
    }
    final token = CancelToken();
    session.requests.add(token);
    try {
      final pending = _dio.request<dynamic>(
        url,
        queryParameters: query,
        data: data,
        cancelToken: token,
        options: Options(
          method: method,
          followRedirects: false,
          maxRedirects: 0,
          responseType: ResponseType.json,
          contentType: Headers.jsonContentType,
          validateStatus: (status) => status != null,
          headers: {
            'Accept': Headers.jsonContentType,
            if (authorization != null) 'Authorization': 'Bearer $authorization',
          },
        ),
      );
      // Keep Dio's non-nullable response type. Future.timeout's onTimeout
      // callback is checked against the *runtime* Future type; a widened
      // Future<Response?> variable does not make a null callback type-safe.
      final response = await pending.timeout(remaining);
      if (session.closed) return null;
      if (response.statusCode == 429) {
        final values = response.headers['retry-after'];
        final seconds = values == null || values.isEmpty
            ? null
            : int.tryParse(values.first);
        session.blockFor(
          Duration(seconds: (seconds ?? 30).clamp(1, 1800).toInt()),
        );
      }
      return response;
    } on TimeoutException {
      token.cancel();
      return null;
    } on DioException {
      // Neither URI, headers, request body nor provider errors are logged.
      return null;
    } finally {
      session.requests.remove(token);
    }
  }

  static bool _matchingId(Object? returned, int expected) =>
      returned == null || returned == expected;

  static String? _tvdbImageUrl(Object? raw) {
    if (raw is! String || raw.length > 4096) return null;
    final input = raw.trim();
    if (input.isEmpty || input.startsWith('//')) return null;
    final parsed = Uri.tryParse(input);
    if (parsed == null ||
        parsed.hasQuery ||
        parsed.hasFragment ||
        parsed.userInfo.isNotEmpty ||
        parsed.hasPort ||
        input.contains('%') ||
        input.contains(r'\') ||
        input.contains('/../')) {
      return null;
    }
    final String path;
    if (parsed.hasScheme || parsed.hasAuthority) {
      if (parsed.scheme != 'https' || !_tvdbImageHosts.contains(parsed.host)) {
        return null;
      }
      path = parsed.path;
    } else {
      final stripped = input.startsWith('/') ? input.substring(1) : input;
      path = stripped.startsWith('banners/')
          ? '/$stripped'
          : '/banners/$stripped';
    }
    if (!_tvdbPath.hasMatch(path) ||
        !_rasterFile.hasMatch(path) ||
        path.split('/').any((segment) => segment == '.' || segment == '..')) {
      return null;
    }
    return 'https://artworks.thetvdb.com$path';
  }

  static int _languagePreference(Object? raw) {
    if (raw is! String) return 3;
    final code = raw.trim().toLowerCase().split(RegExp('[-_]')).first;
    return switch (code) {
      'ar' || 'ara' => 0,
      'en' || 'eng' => 1,
      'ja' || 'jpn' => 2,
      _ => 3,
    };
  }

  static num _stat(Object? raw) => raw is num && raw.isFinite ? raw : 0;

  static List<String> _rankLogos(
    List<Object?> artwork,
    _LogoCandidate? Function(Map<Object?, Object?>, int) parse,
  ) {
    final best = <_LogoCandidate>[];
    const limit = 3;
    for (var index = 0; index < artwork.length; index++) {
      final raw = artwork[index];
      if (raw is! Map<Object?, Object?>) continue;
      final logo = parse(raw, index);
      if (logo == null) continue;
      final duplicate = best.indexWhere(
        (candidate) => candidate.url == logo.url,
      );
      if (duplicate >= 0) {
        if (best[duplicate].compareTo(logo) <= 0) continue;
        best.removeAt(duplicate);
      }
      final above = best.indexWhere(
        (candidate) => candidate.compareTo(logo) > 0,
      );
      if (above >= 0) {
        best.insert(above, logo);
      } else if (best.length < limit) {
        best.add(logo);
      }
      if (best.length > limit) best.removeLast();
    }
    return List<String>.unmodifiable(best.map((entry) => entry.url));
  }
}

final class _RequestBudget {
  _RequestBudget(this.total);

  final Duration total;
  final Stopwatch _stopwatch = Stopwatch()..start();

  Duration get remaining => total - _stopwatch.elapsed;
}

final class _LogoAnswer {
  const _LogoAnswer(this.urls);
  final List<String> urls;
}

final class _LogoCandidate implements Comparable<_LogoCandidate> {
  const _LogoCandidate({
    required this.url,
    required this.language,
    required this.quality,
    required this.votes,
    required this.width,
    required this.order,
  });

  final String url;
  final int language;
  final num quality;
  final num votes;
  final num width;
  final int order;

  @override
  int compareTo(_LogoCandidate other) {
    final locale = language.compareTo(other.language);
    if (locale != 0) return locale;
    final score = other.quality.compareTo(quality);
    if (score != 0) return score;
    final counted = other.votes.compareTo(votes);
    if (counted != 0) return counted;
    final resolution = other.width.compareTo(width);
    if (resolution != 0) return resolution;
    return order.compareTo(other.order);
  }
}

typedef _LogoTarget = ({int id, bool isMovie});
typedef _Expiring<T> = ({T value, DateTime expires});

class _CredentialSession {
  _CredentialSession(this.key, this.now);

  static const _maxCached = 128;
  static const _maxPending = 8;
  static const _hitLife = Duration(hours: 12);
  static const _missLife = Duration(minutes: 20);

  final String key;
  final DateTime Function() now;
  final requests = <CancelToken>{};
  final _answers = <_LogoTarget, _Expiring<List<String>>>{};
  final _pending = <_LogoTarget, Future<List<String>>>{};
  DateTime? _blockedUntil;
  bool closed = false;

  bool get blocked => _blockedUntil?.isAfter(now()) ?? false;

  void blockFor(Duration delay) {
    final until = now().add(delay);
    if (_blockedUntil?.isAfter(until) != true) _blockedUntil = until;
  }

  Future<List<String>> cached(
    _LogoTarget target,
    Future<_LogoAnswer?> Function() load,
  ) {
    if (closed) return Future.value(const []);
    final hit = _answers.remove(target);
    if (hit != null && now().isBefore(hit.expires)) {
      _answers[target] = hit;
      return Future.value(hit.value);
    }
    final running = _pending[target];
    if (running != null) return running;
    if (blocked || _pending.length >= _maxPending)
      return Future.value(const []);
    final future = load()
        .then((answer) {
          if (answer == null || closed) return const <String>[];
          final urls = answer.urls;
          _answers[target] = (
            value: urls,
            expires: now().add(urls.isEmpty ? _missLife : _hitLife),
          );
          if (_answers.length > _maxCached)
            _answers.remove(_answers.keys.first);
          return urls;
        })
        .whenComplete(() {
          _pending.remove(target);
        });
    _pending[target] = future;
    return future;
  }

  void close() {
    closed = true;
    for (final token in requests) {
      token.cancel();
    }
    requests.clear();
    _answers.clear();
    _pending.clear();
  }
}

final class _TmdbSession extends _CredentialSession {
  _TmdbSession(String key, this.asQuery, DateTime Function() now)
    : super(key, now);

  final bool asQuery;
}

typedef _TvdbTypes = ({Set<int> series, Set<int> movies});

final class _TvdbSession extends _CredentialSession {
  _TvdbSession(String key, this.pin, DateTime Function() now) : super(key, now);

  final String? pin;
  _Expiring<String>? token;
  Future<String?>? tokenFlight;
  _Expiring<_TvdbTypes>? types;
  Future<_TvdbTypes?>? typesFlight;

  @override
  void close() {
    super.close();
    token = null;
    tokenFlight = null;
    types = null;
    typesFlight = null;
  }
}
