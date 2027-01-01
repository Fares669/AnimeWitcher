import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../account/account_providers.dart';
import '../account/animewitcher_account_service.dart';
import '../domain/entity/multimedia_item.dart';
import '../utils/safe_uri.dart';
import 'background_sync.dart';
import 'history_repository.dart';
import 'storage_service.dart';

bool? episodeExplicitStateFor(
  EpisodeWatchRepository repository,
  MultimediaItem item,
  Episode episode,
) => repository.getExplicitState(item.url, episode);

bool episodeIsWatchedFor(
  EpisodeWatchRepository repository,
  MultimediaItem item,
  Episode episode,
) => repository.isWatched(item.url, episode);

Future<void> setEpisodeWatchedFor(
  EpisodeWatchRepository repository,
  MultimediaItem item,
  Episode episode,
  bool watched,
) => repository.setWatched(item.url, episode, watched);

Future<void> setEpisodesWatchedFor(
  EpisodeWatchRepository repository,
  MultimediaItem item,
  Iterable<Episode> episodes,
  bool watched,
) => repository.setManyWatched(item.url, episodes, watched);

Future<void> reconcileEpisodeWatchFor(
  EpisodeWatchRepository repository,
  MultimediaItem item,
  Iterable<Episode> episodes,
) => repository.reconcileWithCloud(item.url, episodes);

final episodeWatchRevisionProvider =
    NotifierProvider<EpisodeWatchRevision, int>(EpisodeWatchRevision.new);

class EpisodeWatchRevision extends Notifier<int> {
  @override
  int build() => 0;

  void bump() {
    state++;
  }
}

final episodeWatchRepositoryProvider = Provider<EpisodeWatchRepository>((ref) {
  return EpisodeWatchRepository(
    ref.watch(storageServiceProvider),
    ref.watch(historyRepositoryProvider),
    ref.watch(animeWitcherAccountServiceProvider),
    () => ref.read(episodeWatchRevisionProvider.notifier).bump(),
  );
});

class EpisodeWatchRepository {
  EpisodeWatchRepository(
    this._storageService,
    this._historyRepository,
    this._accountService,
    this._notifyChanged,
  ) : _v2Digest = _sha256Identity;

  @visibleForTesting
  EpisodeWatchRepository.test(
    this._storageService,
    this._historyRepository,
    this._accountService,
    this._notifyChanged, {
    required String Function(String identity) v2Digest,
  }) : _v2Digest = v2Digest;

  final StorageService _storageService;
  final HistoryRepository _historyRepository;
  final AnimeWitcherAccountService _accountService;
  final void Function() _notifyChanged;
  final String Function(String identity) _v2Digest;
  final _v2EpisodeKeys = Expando<String>();

  static String _sha256Identity(String identity) =>
      sha256.convert(utf8.encode(identity)).toString();


  static const String _legacyStorageKey = 'episode_watch_overrides_v1';
  static const String _storageKey = 'episode_watch_states_v2';
  static const String _cloudMigrationPrefix = 'episode_watch_cloud_migrated_v1';
  static const _syncLabel = 'sync watched episode';

  Map<String, _EpisodeWatchState>? _cachedStates;

  String _canonicalMainUrl(String mainUrl) {
    final value = mainUrl.trim();
    final uri = safeTryParseUri(value);
    if (uri == null) return value;

    // Search/home results can carry the original hit query while the details
    // page is reopened with the canonical AnimeWitcher route. Those URLs
    // identify the same anime, so query data must not affect watch state.
    final host = uri.host.toLowerCase();
    if ((host == 'animewitcher.com' || host == 'www.animewitcher.com') &&
        uri.pathSegments.isNotEmpty &&
        uri.pathSegments.first == 'watch') {
      return uri.replace(query: '', fragment: '').toString();
    }
    return value;
  }

  String _stableEpisodeId(Episode episode) {
    final episodeUrl = episode.url.trim();
    if (episodeUrl.isNotEmpty) {
      // Episode URLs are the provider's actual episode identity. Using the
      // season/number pair here caused a watched episode to disappear when
      // AniZip enrichment changed the season value or when AnimeWitcher
      // returned a duplicate/renumbered document.
      return ['url', episodeUrl, episode.dubStatus.name].join(':');
    }

    return [
      'number',
      episode.season,
      episode.episode,
      episode.name,
      episode.dubStatus.name,
    ].join(':');
  }

  String _episodeKey(Episode episode) {
    // Only the concrete model guarantees immutable identity fields. A
    // subclass can override a getter, so always re-read it on that path.
    if (episode.runtimeType != Episode) return _calculateEpisodeKey(episode);
    return _v2EpisodeKeys[episode] ??= _calculateEpisodeKey(episode);
  }

  String _calculateEpisodeKey(Episode episode) {
    // v2 intentionally keys a non-empty episode by its own stable URL rather
    // than by the transient parent item URL and mutable metadata fields.
    final identity = 'episode_watch_v2|${_stableEpisodeId(episode)}';
    return _v2Digest(identity);
  }

  String _legacyEpisodeKey(
    String mainUrl,
    Episode episode, {
    String Function()? resolveCanonicalMain,
  }) {
    final stableEpisodeId = episode.episode > 0
        ? [episode.season, episode.episode, episode.dubStatus.name].join(':')
        : [episode.url, episode.name, episode.dubStatus.name].join(':');

    return sha256
        .convert(utf8.encode(
          '${resolveCanonicalMain?.call() ?? _canonicalMainUrl(mainUrl)}|$stableEpisodeId',
        ))
        .toString();
  }

  Map<String, _EpisodeWatchState> _readStates() {
    final cached = _cachedStates;
    if (cached != null) {
      return cached;
    }

    final raw = _storageService.getString(_storageKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final states = <String, _EpisodeWatchState>{};
          decoded.forEach((dynamic key, dynamic value) {
            if (value is Map) {
              // The default JSON decoder owns these newly decoded rows.
              // Hydration only reads scalars and retains no source map.
              states[key.toString()] = _EpisodeWatchState.fromJson(
                value is Map<String, dynamic>
                    ? value
                    : Map<String, dynamic>.from(value),
              );
            }
          });
          return _cachedStates = states;
        }
      } catch (_) {
        // Fall through to the v1 migration.
      }
    }

    final legacyRaw = _storageService.getString(_legacyStorageKey);
    if (legacyRaw == null || legacyRaw.isEmpty) {
      return _cachedStates = <String, _EpisodeWatchState>{};
    }
    try {
      final decoded = jsonDecode(legacyRaw);
      if (decoded is! Map) {
        return _cachedStates = <String, _EpisodeWatchState>{};
      }
      return _cachedStates = decoded.map<String, _EpisodeWatchState>(
        (key, value) => MapEntry(
          key.toString(),
          _EpisodeWatchState(watched: value == true),
        ),
      );
    } catch (_) {
      return _cachedStates = <String, _EpisodeWatchState>{};
    }
  }

  Future<void> _persist(Map<String, _EpisodeWatchState> states) async {
    _cachedStates = states;
    // The JSON encoder invokes each immutable state's toJson directly.
    // Avoid eagerly materializing a second map of every watched episode.
    await _storageService.setString(
      _storageKey,
      jsonEncode(states),
    );
    await _storageService.remove(_legacyStorageKey);
    _notifyChanged();
  }

  bool? getExplicitStateFor(MultimediaItem item, Episode episode) =>
      getExplicitState(item.url, episode);

  bool isWatchedFor(MultimediaItem item, Episode episode) =>
      isWatched(item.url, episode);

  Future<void> setWatchedFor(
    MultimediaItem item,
    Episode episode,
    bool watched,
  ) => setWatched(item.url, episode, watched);

  Future<void> setManyWatchedFor(
    MultimediaItem item,
    Iterable<Episode> episodes,
    bool watched,
  ) => setManyWatched(item.url, episodes, watched);

  bool? getExplicitState(String mainUrl, Episode episode) {
    final states = _readStates();
    // Before any explicit watch marks exist, neither digest can match.
    // Cloud and history fallback still run in isWatched.
    if (states.isEmpty) return null;
    final current = _visibleState(states[_episodeKey(episode)]);
    if (current != null) return current.watched;

    // Read states written by v1 so existing users do not lose their watched
    // marks after upgrading. New writes use the URL-based v2 identity above.
    return _visibleState(states[_legacyEpisodeKey(mainUrl, episode)])?.watched;
  }

  _EpisodeWatchState? _visibleState(_EpisodeWatchState? state) {
    if (state == null) return null;
    final currentUid = _accountService.accountUid;
    if (currentUid == null ||
        state.ownerUid == null ||
        state.ownerUid == currentUid) {
      return state;
    }
    return null;
  }

  bool isWatched(String mainUrl, Episode episode) {
    final explicit = getExplicitState(mainUrl, episode);
    if (explicit != null) {
      return explicit;
    }

    if (_accountService.isEpisodeWatchedCached(mainUrl, episode.url)) {
      return true;
    }

    final position = _historyRepository.getEpisodePosition(
      episode.url,
      mainUrl: mainUrl,
      season: episode.season,
      episode: episode.episode,
    );
    final duration = _historyRepository.getEpisodeDuration(
      episode.url,
      mainUrl: mainUrl,
      season: episode.season,
      episode: episode.episode,
    );

    return duration > 0 && position / duration >= 0.90;
  }

  Future<void> setWatched(String mainUrl, Episode episode, bool watched) async {
    final states = Map<String, _EpisodeWatchState>.from(_readStates());
    states[_episodeKey(episode)] = _EpisodeWatchState(
      watched: watched,
      ownerUid: _accountService.accountUid,
    );
    await _persist(states);
    reportBackgroundSyncFailure(
      _accountService.setEpisodeWatched(
        mainUrl: mainUrl,
        episodeUrl: episode.url,
        watched: watched,
      ),
      _syncLabel,
    );
  }

  Future<void> setManyWatched(
    String mainUrl,
    Iterable<Episode> episodes,
    bool watched,
  ) async {
    final episodeList = episodes.toList(growable: false);
    final states = Map<String, _EpisodeWatchState>.from(_readStates());

    for (final episode in episodeList) {
      states[_episodeKey(episode)] = _EpisodeWatchState(
        watched: watched,
        ownerUid: _accountService.accountUid,
      );
    }

    await _persist(states);
    for (final episode in episodeList) {
      reportBackgroundSyncFailure(
        _accountService.setEpisodeWatched(
          mainUrl: mainUrl,
          episodeUrl: episode.url,
          watched: watched,
        ),
        _syncLabel,
      );
    }
  }

  /// Reconciles the local cache with AnimeWitcher's watched array after the
  /// provider has resolved the real episode document IDs.
  ///
  /// Only an unsent local mutation may override the server. Once a mutation is
  /// acknowledged, the cloud becomes authoritative so a watched/unwatched
  /// change made on another device is not overwritten by an old local bool.
  /// Existing pre-account watched=true values are uploaded once on first sync;
  /// legacy watched=false values never erase a remote watched mark.
  Future<void> reconcileWithCloud(
    String mainUrl,
    Iterable<Episode> episodes,
  ) async {
    if (!_accountService.isSignedIn) return;
    // A details page can be opened from search/home long after the account's
    // first sync. Refresh this one document so watched changes made on another
    // device are visible immediately instead of serving a stale process cache.
    final remote = await _accountService.watchedEpisodeIds(
      mainUrl,
      refresh: true,
    );
    // Every writer copies the published state map before editing it. Capture
    // that same stable snapshot here, but only copy when this reconciliation
    // actually writes a state. An unchanged details refresh needs no clone.
    var states = _readStates();
    var changed = false;
    Map<String, _EpisodeWatchState> writableStates() {
      if (!changed) {
        states = Map<String, _EpisodeWatchState>.from(states);
        changed = true;
      }
      return states;
    }
    final accountUid = _accountService.accountUid;
    // The parent URL is immutable throughout this reconciliation. Resolve it
    // at its first original use so legacy getter/error ordering stays intact
    // even when an alternate account service has no UID.
    String? canonicalMain;
    String resolveMain() => canonicalMain ??= _canonicalMainUrl(mainUrl);
    final migrationKey = accountUid == null
        ? null
        : '$_cloudMigrationPrefix:'
              '${sha256.convert(utf8.encode('$accountUid|${resolveMain()}'))}';
    final firstAccountMerge =
        migrationKey != null && _storageService.getString(migrationKey) != '1';

    for (final episode in episodes) {
      final currentKey = _episodeKey(episode);
      final legacyKey = _legacyEpisodeKey(
        mainUrl,
        episode,
        resolveCanonicalMain: resolveMain,
      );
      final storedState = states[currentKey] ?? states[legacyKey];
      final visibleState = _visibleState(storedState);
      final explicit = visibleState?.watched;
      final pending = _accountService.hasPendingEpisodeWatched(
        mainUrl,
        episode.url,
      );
      if (pending) {
        if (explicit != null) {
          await _accountService.setEpisodeWatched(
            mainUrl: mainUrl,
            episodeUrl: episode.url,
            watched: explicit,
          );
          final writable = writableStates();
          writable[currentKey] = _EpisodeWatchState(
            watched: explicit,
            ownerUid: accountUid,
          );
          writable.remove(legacyKey);
        }
        continue;
      }

      final episodeId = _decodeEpisodeId(episode.url);
      final remoteWatched =
          (episodeId != null && remote.contains(episodeId)) ||
          _accountService.isEpisodeWatchedCached(mainUrl, episode.url);

      if (firstAccountMerge &&
          storedState?.ownerUid == null &&
          explicit == true &&
          !remoteWatched) {
        await _accountService.setEpisodeWatched(
          mainUrl: mainUrl,
          episodeUrl: episode.url,
          watched: true,
        );
        final writable = writableStates();
        writable[currentKey] = _EpisodeWatchState(
          watched: true,
          ownerUid: accountUid,
        );
        writable.remove(legacyKey);
        continue;
      }

      final target = _EpisodeWatchState(
        watched: remoteWatched,
        ownerUid: accountUid,
      );
      // If storedState is null, neither key exists in this private typed
      // snapshot. An unwatched, absent row therefore has nothing to remove.
      if (storedState != null || remoteWatched) {
        if (states[currentKey] != target || states.containsKey(legacyKey)) {
          final writable = writableStates();
          writable[currentKey] = target;
          writable.remove(legacyKey);
        }
      }
    }

    if (migrationKey != null && firstAccountMerge) {
      await _storageService.setString(migrationKey, '1');
    }

    if (changed) {
      await _persist(states);
    } else {
      _notifyChanged();
    }
  }

  String? _decodeEpisodeId(String rawUrl) {
    final parts = rawUrl.split('|');
    if (parts.length < 2) return null;
    final raw = parts.sublist(1).join('|');
    try {
      return safeDecodeUriComponent(raw);
    } catch (_) {
      return raw;
    }
  }
}

class _EpisodeWatchState {
  const _EpisodeWatchState({required this.watched, this.ownerUid});

  final bool watched;
  final String? ownerUid;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'watched': watched,
    if (ownerUid != null) 'owner_uid': ownerUid,
  };

  factory _EpisodeWatchState.fromJson(Map<String, dynamic> json) {
    final owner = json['owner_uid']?.toString().trim();
    return _EpisodeWatchState(
      watched: json['watched'] == true,
      ownerUid: owner == null || owner.isEmpty ? null : owner,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _EpisodeWatchState &&
      other.watched == watched &&
      other.ownerUid == ownerUid;

  @override
  int get hashCode => Object.hash(watched, ownerUid);
}
