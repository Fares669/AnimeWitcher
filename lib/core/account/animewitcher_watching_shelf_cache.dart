import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../domain/entity/multimedia_item.dart';
import '../domain/entity/native_upcoming_airing.dart';
import '../storage/library_category.dart';
import '../storage/storage_service.dart';
import 'animewitcher_account_service.dart';
import 'animewitcher_account_models.dart';
import 'animewitcher_sync_ids.dart';

/// The native Watching list's device-local snapshot, shared by Library and
/// Home. Only Library entry/refresh and an incomplete cold fill read the list
/// remotely; refreshing the airing dates does not read membership again.
class AnimeWitcherWatchingShelfCache extends ChangeNotifier {
  AnimeWitcherWatchingShelfCache(this._account, this._storage);

  static const _maxCards = 300;
  static const _pagesPerFill = 6;
  static const _retryDelay = Duration(minutes: 2);

  final AnimeWitcherAccountService _account;
  final StorageService _storage;
  final _cards = <String, MultimediaItem>{};
  final _airing = <String, NativeUpcomingAiringRecord>{};
  List<MultimediaItem>? _cardProjection;
  Map<String, NativeUpcomingAiringRecord>? _airingProjection;
  final _edits = <String, ({int version, MultimediaItem? item})>{};
  final _pageReads = <AnimeWitcherLibraryCursor?, Future<AnimeWitcherLibraryPage>>{};
  Object? _owner;
  String? _storageKey;
  int _changeVersion = 0;
  int _firstGeneration = 0;
  AnimeWitcherLibraryCursor? _cursor;
  bool _hasSnapshot = false;
  bool _complete = false;
  bool _truncated = false;
  bool _projectionIncomplete = false;
  bool _disposed = false;
  DateTime? _retryAfter;
  Future<void>? _fill;
  // All live caches using one StorageService share the serial pending writes.
  // An A -> B -> A switch (or provider recreation during a write) may read
  // the newest queued snapshot immediately, but never another account's key.
  static final _diskQueues = Expando<_WatchingDiskQueue>();
  late final _WatchingDiskQueue _diskQueue =
      _diskQueues[_storage] ??= _WatchingDiskQueue();

  bool _isCurrent(Object owner) =>
      !_disposed &&
      owner == _owner &&
      owner == _account.animeLibrarySessionIdentity;

  /// Empty while switching accounts, including during an old account's read.
  List<MultimediaItem> get cards {
    final owner = _owner;
    return owner != null && _isCurrent(owner)
        ? (_cardProjection ??= List<MultimediaItem>.unmodifiable(_cards.values))
        : const [];
  }

  Map<String, NativeUpcomingAiringRecord> get airingRecords {
    final owner = _owner;
    return owner != null && _isCurrent(owner)
        ? (_airingProjection ??=
            Map<String, NativeUpcomingAiringRecord>.unmodifiable(_airing))
        : const {};
  }

  // Detached immutable projections survive unrelated reads, not mutations or
  // another account generation. Never expose a live view of the backing maps.
  void _invalidateProjections() {
    _cardProjection = null;
    _airingProjection = null;
  }

  /// Home calls this during its first build, before any background work. The
  /// cache is a local projection, not Riverpod state, and this read must not
  /// notify listeners during the widget's build.
  void restoreLocalSnapshot() => _activate(notify: false);

  /// Merge only timing for the current authoritative membership. Negative and
  /// denial observations replace a positive date, while unreturned rows keep
  /// their last known valid date on transient network failures.
  void rememberAiring(
    Object owner,
    Map<String, NativeUpcomingAiringRecord> records,
  ) {
    if (!_isCurrent(owner)) return;
    var changed = false;
    for (final MapEntry(key: id, value: value) in records.entries) {
      if (!_cards.containsKey(id)) continue;
      final previous = _airing[id];
      if (previous != null && previous.observedAtMs > value.observedAtMs &&
          !value.denied &&
          previous.observedAtMs <= DateTime.now().millisecondsSinceEpoch) {
        continue;
      }
      if (previous != value) {
        _airingProjection = null;
        _airing[id] = value;
        changed = true;
      }
    }
    if (changed) _publish(owner, membershipChanged: false);
  }

  bool get hasCompleteSnapshot {
    final owner = _owner;
    return owner != null && _isCurrent(owner) && _complete;
  }

  Object? _activate({bool notify = true}) {
    if (_disposed) return null;
    final owner = _account.animeLibrarySessionIdentity;
    if (owner == _owner) return owner;
    _owner = owner;
    _storageKey = null;
    _invalidateProjections();
    _cards.clear();
    _airing.clear();
    _edits.clear();
    _pageReads.clear();
    _cursor = null;
    _hasSnapshot = false;
    _complete = false;
    _truncated = false;
    _projectionIncomplete = false;
    _retryAfter = null;
    _fill = null;

    if (owner == null) return null;
    final uid = _account.accountUid;
    if (uid == null) return owner;
    final profile = _account.snapshot.profile?.documentId;
    final scope = base64Url.encode(utf8.encode(jsonEncode([uid, profile])));
    final key = 'native_watching_shelf_v1:$scope';
    _storageKey = key;
    try {
      final raw = _diskQueue.readPending(key) ?? _storage.getString(key);
      if (raw == null) return owner;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final rows = (data['cards'] as List).take(_maxCards);
      var damaged = false;
      for (final row in rows) {
        try {
          // The standard decoder owns these fresh string-keyed maps. The
          // model still parses its fields and detaches nested mutable data.
          final itemJson = row is Map<String, dynamic>
              ? row
              : Map<String, dynamic>.from(row as Map);
          final item = MultimediaItem.fromJson(itemJson);
          final id = _nativeId(item);
          if (id != null) {
            _cards[id] = item;
          } else {
            damaged = true;
          }
        } catch (_) {
          damaged = true;
        }
      }
      if (data['airing'] case final Map values) {
        for (final id in _cards.keys) {
          final value = decodeNativeUpcomingAiring(values[id]);
          if (value != null) _airing[id] = value;
        }
      }
      _hasSnapshot = data['hasSnapshot'] == true;
      _truncated = data['truncated'] == true;
      // Schema 2 already verified canonical membership. Upgrade it without
      // another list read; only the new timing map needs its first fill.
      final schema = data['schema'];
      _complete = (schema == 2 || schema == 3) &&
          _hasSnapshot && !_truncated && !damaged && data['complete'] == true;
      _invalidateProjections();
      if (notify && _cards.isNotEmpty) notifyListeners();
    } catch (_) {
      _invalidateProjections();
      _cards.clear();
      _airing.clear();
      _hasSnapshot = false;
      _complete = false;
    }
    return owner;
  }

  static String? _nativeId(MultimediaItem item) {
    if (item.provider != AnimeWitcherAccountService.animeWitcherProvider &&
        item.provider != 'AnimeWitcher') {
      return null;
    }
    return AnimeWitcherSyncIds.nativePreviewAnimeId(item);
  }

  /// Called by the ordinary Watching grid as well as a bounded cold Home fill.
  /// Sharing in-flight pages prevents two surfaces duplicating a shelf request.
  Future<AnimeWitcherLibraryPage> readPage({
    AnimeWitcherLibraryCursor? cursor,
  }) {
    final owner = _activate();
    if (owner == null) {
      return Future.error(StateError('No native Watching account'));
    }
    final existing = _pageReads[cursor];
    if (existing != null) return existing;
    final changes = _changeVersion;
    final generation = cursor == null ? ++_firstGeneration : _firstGeneration;
    final read = _account
        .fetchLibraryPage(category: LibraryCategory.watching, cursor: cursor)
        .timeout(const Duration(seconds: 25));
    late final Future<AnimeWitcherLibraryPage> request;
    request = read.then((page) {
      if (_isCurrent(owner) &&
          generation == _firstGeneration &&
          (cursor == null || identical(cursor, _cursor))) {
        _invalidateProjections();
        if (cursor == null) {
          _cards.clear();
          _truncated = false;
          _projectionIncomplete = false;
        }
        _projectionIncomplete |= page.incomplete;
        // The display cache holds only canonical native anime cards, never
        // auth headers, playback data, or an episode badge from a recent row.
        for (final item in page.items) {
          final id = _nativeId(item);
          if (id == null) continue;
          if (!_cards.containsKey(id) && _cards.length >= _maxCards) {
            _truncated = true;
            break;
          }
          _cards[id] = _card(item, id);
        }
        _edits.removeWhere(
          (id, edit) =>
              edit.version <= changes &&
              !_account.hasPendingAnimeLibraryChange(id),
        );
        for (final MapEntry(key: id, value: edit) in _edits.entries) {
          final item = edit.item;
          if (item == null) {
            _cards.remove(id);
          } else {
            _cards[id] = item;
          }
        }
        _trim();
        _hasSnapshot = true;
        final next = page.nextCursor;
        final advanced = next != null &&
            (cursor == null ||
                (next.loaded > cursor.loaded &&
                    next.document.path != cursor.document.path));
        _cursor = advanced ? next : null;
        _complete = !page.hasMore && !_projectionIncomplete && !_truncated;
        _publish(owner);
      }
      return page;
    }).catchError((Object error, StackTrace stack) {
      if (_isCurrent(owner) && generation == _firstGeneration &&
          error is AnimeWitcherAccountException &&
          const {
            'permission-denied', 'unauthenticated', 'not-signed-in',
            'invalid-session',
          }.contains(error.code)) {
        // The membership itself was denied. A previous local snapshot is
        // not permission to keep showing an account's private Watching list.
        _invalidateProjections();
        _cards.clear();
        _airing.clear();
        _edits.clear();
        _cursor = null;
        _hasSnapshot = false;
        _complete = false;
        _truncated = false;
        _projectionIncomplete = true;
        _publish(owner);
      }
      Error.throwWithStackTrace(error, stack);
    }).whenComplete(() {
      if (identical(_pageReads[cursor], request)) _pageReads.remove(cursor);
    });
    _pageReads[cursor] = request;
    return request;
  }

  /// Refresh an absent or incomplete prefix only, and cap background work.
  /// A partial/error response never becomes a confirmed empty library.
  Future<void> ensureSnapshot({
    bool retry = false,
    bool Function()? isDemanded,
  }) {
    final owner = _activate();
    if (owner == null || _complete || _cards.length >= _maxCards) {
      return Future.value();
    }
    if (_fill case final pending?) return pending;
    if (!retry && _retryAfter?.isAfter(DateTime.now()) == true) {
      return Future.value();
    }
    late final Future<void> fill;
    fill = () async {
      try {
        var cursor = _cursor;
        for (var page = 0; page < _pagesPerFill; page++) {
          if (!_isCurrent(owner) ||
              isDemanded?.call() == false ||
              _cards.length >= _maxCards) {
            break;
          }
          final result = await readPage(cursor: cursor);
          if (!result.hasMore || _cursor == null || identical(_cursor, cursor)) {
            break;
          }
          cursor = _cursor;
        }
      } catch (_) {
        // Retain any successful prefix. Ordinary Library opens can still
        // refresh immediately; Home does not spin on a failed read.
      } finally {
        if (_isCurrent(owner)) _retryAfter = DateTime.now().add(_retryDelay);
      }
    }().whenComplete(() {
      if (identical(_fill, fill)) _fill = null;
    });
    return _fill = fill;
  }

  /// Optimistic updates follow only a known category change, not a favorite
  /// change or storage from a different native sign-in session.
  void applyCategory({
    required Object? owner,
    required String url,
    MultimediaItem? item,
    required LibraryCategory? category,
  }) {
    if (owner == null || owner != _account.animeLibrarySessionIdentity) return;
    if (_activate() != owner) return;
    final id = item == null
        ? AnimeWitcherSyncIds.animeIdFromUrl(url)
        : _nativeId(item);
    if (id == null) return;
    final card = category == LibraryCategory.watching && item != null
        ? _card(item, id)
        : null;
    _edits[id] = (version: ++_changeVersion, item: card);
    if (card == null && !_cards.containsKey(id) && !_airing.containsKey(id)) {
      return;
    }
    _invalidateProjections();
    if (card == null) {
      _airing.remove(id);
      if (_cards.remove(id) == null) return;
    } else {
      _cards[id] = card;
    }
    _trim();
    _publish(owner);
  }

  static MultimediaItem _card(MultimediaItem item, String id) => MultimediaItem(
    url: AnimeWitcherSyncIds.mainUrl(id),
    title: item.title,
    posterUrl: item.posterUrl,
    provider: AnimeWitcherAccountService.animeWitcherProvider,
    contentType: item.contentType,
    catalogType: item.catalogType,
    score: item.score,
    syncData: {
      for (final key in const [
        'awMalScore', 'awImdbScore', 'awScore', 'awEnglishTitle', 'englishTitle',
      ])
        if (item.syncData?[key] case final value?) key: value,
    },
    tags: item.tags,
    status: item.status,
  );

  void _trim() {
    while (_cards.length > _maxCards) {
      _truncated = true;
      _complete = false;
      _cards.remove(_cards.keys.first);
    }
    _airing.removeWhere((id, _) => !_cards.containsKey(id));
    while (_edits.length > _maxCards) {
      _edits.remove(_edits.keys.first);
    }
  }

  void _publish(Object owner, {bool membershipChanged = true}) {
    if (!_isCurrent(owner)) return;
    if (membershipChanged) _cardProjection = null;
    _airingProjection = null;
    final key = _storageKey;
    if (key != null) {
      final encoded = jsonEncode({
        'schema': 3,
        'hasSnapshot': _hasSnapshot,
        'complete': _complete,
        'truncated': _truncated,
        'cards': [for (final item in _cards.values) item.toJson()],
        'airing': {
          for (final MapEntry(key: id, value: value) in _airing.entries)
            if (_cards.containsKey(id)) id: encodeNativeUpcomingAiring(value),
        },
      });
      _diskQueue.write(_storage, key, encoded);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _invalidateProjections();
    super.dispose();
  }
}

/// Serialize writes and coalesce superseded snapshots for the same scope.
/// An already validated snapshot can finish writing after account switch,
/// exclusively to its captured private key. Pending values prevent a fast
/// re-entry from restoring an older disk value while that write is held.
class _WatchingDiskQueue {
  final _pending = <String, ({Object token, String encoded})>{};
  final _failed = <String>{};
  Future<void> _serial = Future<void>.value();

  String? readPending(String key) => _pending[key]?.encoded;

  void write(StorageService storage, String key, String encoded) {
    final token = Object();
    _pending[key] = (token: token, encoded: encoded);
    _failed.remove(key);
    _serial = _serial.then((_) async {
      if (!identical(_pending[key]?.token, token)) return;
      try {
        await storage.setString(key, encoded);
        if (identical(_pending[key]?.token, token)) {
          _pending.remove(key);
          _failed.remove(key);
        }
      } catch (_) {
        if (identical(_pending[key]?.token, token)) {
          // Preserve the newest local projection even when disk is
          // temporarily unavailable, bounded across account changes.
          _failed.add(key);
          while (_failed.length > 8) {
            final oldest = _failed.first;
            _failed.remove(oldest);
            _pending.remove(oldest);
          }
        }
      }
    });
  }
}
