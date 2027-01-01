import 'package:collection/collection.dart' show HeapPriorityQueue;
import 'package:crypto/crypto.dart';

import '../network/poster_cache.dart';

import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path/path.dart' as p;

import 'dart:io';

import 'application_support.dart';
import 'download_persistence_worker.dart';
import 'library_category.dart';
import 'scoped_cache_files.dart';

import '../domain/entity/multimedia_item.dart';
import '../services/animap_service.dart';
import '../services/download_concurrency.dart';
import '../services/download_parallel.dart';
import '../services/download_v2/download_v2_identity.dart';
import '../utils/safe_uri.dart';

part 'storage_service.g.dart';

@Riverpod(keepAlive: true)
StorageService storageService(Ref ref) {
  throw UnimplementedError('StorageService must be initialized');
}

/// An owned, read-only copy of the ordered resume rows. Neither overrides
/// nor callers can mutate it behind the history repository's projection.
final class ContinueWatchingStorageSnapshot
    extends UnmodifiableListView<Map<String, dynamic>> {
  ContinueWatchingStorageSnapshot._(super.source);

  // Hold only this token in the repository. A dormant view need not retain
  // an old copy of all wire rows after storage publishes a newer snapshot.
  final Object projectionIdentity = Object();
}

typedef _StoredLibraryCard = ({
  Map<dynamic, dynamic> row,
  String url,
  String title,
  int updatedAt,
});

typedef LocalLibraryTitleMatches = ({
  List<MultimediaItem> items,
  Set<String> historyOwners,
  bool truncated,
});

/// A last-watched date for an already known local history row.
typedef RecentHistoryUpdate = ({
  String url,
  String? episodeUrl,
  int timestamp,
  int position,
});

class StorageService {
  StorageService({DownloadPersistenceWorker? downloadPersistenceWorker})
    : _providedDownloadWorker = downloadPersistenceWorker,
      _beforeOpenBoxForTest = null;

  @visibleForTesting
  StorageService.test({required Future<void> Function(String) beforeOpenBox})
    : _providedDownloadWorker = null,
      _beforeOpenBoxForTest = beforeOpenBox;

  final DownloadPersistenceWorker? _providedDownloadWorker;
  final Future<void> Function(String)? _beforeOpenBoxForTest;
  Future<DownloadPersistenceWorker>? _downloadPersistenceWorker;

  Future<DownloadPersistenceWorker> _prepareDownloadMetadataWorker() async {
    try {
      final worker =
          _providedDownloadWorker ??
          await DownloadPersistenceWorker.application();
      await worker.run('hive.safeOpen', [kDownloadMetadataBox]);
      return worker;
    } catch (_) {
      _downloadPersistenceWorker = null;
      rethrow;
    }
  }

  Future<dynamic> _downloadMetadata(
    String operation,
    List<Object?> arguments,
  ) async {
    // Downloads own this legacy metadata sidecar; foreground library/history
    // startup must not wait for its worker, disk open or corruption recovery.
    final worker = await (_downloadPersistenceWorker ??=
        _prepareDownloadMetadataWorker());
    return worker.run(operation, <Object?>[kDownloadMetadataBox, ...arguments]);
  }

  Box<dynamic>? _openedLibraryBox;
  Box<dynamic> get _libraryBox => _openedLibraryBox!;
  late Box<dynamic> _settingsBox;
  late Box<dynamic> _historyBox;
  late Box<dynamic> _continueWatchingBox;

  static const String kLibraryBox = 'library_box';
  static const String kSettingsBox = 'settings_box';
  // Older plugin-based installs may still have this file. The built-in
  // catalogue registry no longer reads it; keep it only for factory reset.
  static const String kExtensionsBox = 'extension_data_box';
  static const String kDownloadMetadataBox = 'download_metadata_box';
  static const String kContinueWatchingBox = 'continue_watching_box';

  Future<void> init() async {
    final supportDir = await initializeApplicationSupport();
    Hive.init(supportDir.path);

    // Hive locks individual box names, so overlap independent disk opens in
    // one pair. Keep the two potentially large history stores in separate waves
    // to avoid loading both sets of frames at once on low-memory devices.
    // Future.wait drains both operations even if one fails, and migrations
    // still run only once their input boxes have opened (and recovered).
    final initialBoxes = await Future.wait<Box<dynamic>>([
      _safeOpenBox(kLibraryBox),
      _safeOpenBox(kSettingsBox),
    ]);
    _openedLibraryBox = initialBoxes[0];
    _settingsBox = initialBoxes[1];
    await _migrateDownloadParallelPartsPreference();
    // Do not open/recover an obsolete extension box at every launch. Old
    // data can stay untouched on disk without taking startup I/O or memory.
    await initHistory();
    _continueWatchingBox = await _safeOpenBox(kContinueWatchingBox);
    await _migrateContinueWatchingStorage();
  }

  Future<Box<dynamic>> _safeOpenBox(String boxName) async {
    final beforeOpenBox = _beforeOpenBoxForTest;
    if (beforeOpenBox != null) await beforeOpenBox(boxName);
    try {
      return await Hive.openBox<dynamic>(boxName);
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          "Error opening Hive box '$boxName': $e. Attempting recovery before deleting...",
        );
      }

      // Attempt to salvage any readable entries before wiping the box.
      final Map<dynamic, dynamic> salvaged = {};
      try {
        final recoveryBox = await Hive.openBox<dynamic>(
          boxName,
          crashRecovery: true,
        );
        for (var i = 0; i < recoveryBox.length; i++) {
          final key = recoveryBox.keyAt(i);
          salvaged[key] = recoveryBox.get(key);
        }
        await recoveryBox.close();
      } catch (_) {
        // Box is unreadable even with crash recovery — salvaged stays empty.
      }

      try {
        await Hive.deleteBoxFromDisk(boxName);
      } catch (_) {}

      final fresh = await Hive.openBox<dynamic>(boxName);

      // Re-insert recovered entries.
      if (salvaged.isNotEmpty) {
        await fresh.putAll(salvaged);
        if (kDebugMode) {
          debugPrint(
            "Hive box '$boxName': recovered ${salvaged.length} entries after corruption.",
          );
        }
      }

      return fresh;
    }
  }

  /// Helper to ensure keys do not exceed Hive's 255 char limit.
  /// Generates a stable hash for long URLs.
  String _getKey(String url) {
    if (url.length <= 250) return url;
    return md5.convert(utf8.encode(url)).toString();
  }

  static const _canonicalNativeWatchPrefix = 'https://animewitcher.com/watch/';
  static const _canonicalNativeMangaPrefix = 'https://animewitcher.com/manga/';

  static bool _isCanonicalAsciiNativeMediaUrl(String value) {
    // Both native route prefixes have the same length.
    final prefixLength = _canonicalNativeWatchPrefix.length;
    if (value.length <= prefixLength ||
        value.length > 250 ||
        (!value.startsWith(_canonicalNativeWatchPrefix) &&
            !value.startsWith(_canonicalNativeMangaPrefix))) {
      return false;
    }
    for (var i = prefixLength; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      if (!((code >= 48 && code <= 57) ||
          (code >= 65 && code <= 90) ||
          (code >= 97 && code <= 122) ||
          code == 45 ||
          code == 95)) {
        return false;
      }
    }
    return true;
  }

  String _canonicalMediaUrl(String rawUrl) {
    final value = rawUrl.trim();
    // Normal persisted native rows already have the exact canonical scheme,
    // authority and a single unescaped, nonempty identifier segment. These
    // ASCII characters survive watch URI reconstruction unchanged. Manga
    // routes were already returned verbatim by the original legacy parser.
    // Keep the full legacy parser for every other URL, including long IDs.
    if (_isCanonicalAsciiNativeMediaUrl(value)) return value;
    final uri = safeTryParseUri(value);
    if (uri == null) return value;
    final host = uri.host.toLowerCase();
    if ((host == 'animewitcher.com' || host == 'www.animewitcher.com') &&
        uri.pathSegments.length >= 2 &&
        uri.pathSegments.first == 'watch') {
      final animeId = uri.pathSegments[1].trim();
      if (animeId.isEmpty) return value;
      return Uri(
        scheme: 'https',
        host: 'animewitcher.com',
        pathSegments: <String>['watch', animeId],
      ).toString();
    }
    return value;
  }

  int _historyTimestamp(Map<dynamic, dynamic> raw) {
    final value = raw['timestamp'];
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  bool _historyEntryMatchesUrl(Map<dynamic, dynamic> raw, String canonicalUrl) {
    final storedUrl = (raw['url'] ?? '').toString();
    return storedUrl.isNotEmpty &&
        _canonicalMediaUrl(storedUrl) == canonicalUrl;
  }

  Map<dynamic, dynamic>? _latestHistoryMainEntry(String canonicalUrl) {
    Map<dynamic, dynamic>? latest;
    var latestTimestamp = -1;
    for (final row in _historyRows(_historyBox)) {
      final raw = row.value;
      if (raw is! Map || !_historyEntryMatchesUrl(raw, canonicalUrl)) {
        continue;
      }
      final timestamp = _historyTimestamp(raw);
      if (latest == null || timestamp > latestTimestamp) {
        latest = Map<dynamic, dynamic>.from(raw);
        latestTimestamp = timestamp;
      }
    }
    return latest;
  }

  // --- Library (AnimeWitcher lists) ---

  static const String _defaultLibraryCategory = 'favorite';

  String _normalizeLibraryCategory(dynamic raw) {
    final value = (raw ?? '').toString().trim();
    switch (value) {
      case 'watching':
        return 'watching';
      case 'completed':
        return 'completed';
      case 'on_Hold':
      case 'onHold':
      case 'continueLater':
      case 'continue_later':
        return 'onHold';
      case 'no_watching':
      case 'noWatching':
        return 'noWatching';
      case 'pin':
      case 'pinned':
        return 'pinned';
      case 'favorite':
      case 'favorites':
      case 'fav':
        return 'favorite';
      default:
        return _defaultLibraryCategory;
    }
  }

  String? _normalizePrimaryLibraryCategory(dynamic raw) {
    final value = (raw ?? '').toString().trim();
    switch (value) {
      case 'watching':
        return 'watching';
      case 'completed':
        return 'completed';
      case 'on_Hold':
      case 'onHold':
      case 'continueLater':
      case 'continue_later':
        return 'onHold';
      case 'no_watching':
      case 'noWatching':
        return 'noWatching';
      case 'pin':
      case 'pinned':
        return 'pinned';
      case 'favorite':
      case 'favorites':
      case 'fav':
      case '':
        return null;
      default:
        return null;
    }
  }

  dynamic _rawLibraryCategory(Map<dynamic, dynamic> raw) =>
      raw['libraryCategory'] ?? raw['library_category'] ?? raw['category'];

  String? _storedLibraryCategory(Map<dynamic, dynamic> raw) {
    return _normalizePrimaryLibraryCategory(_rawLibraryCategory(raw));
  }

  bool _storedLibraryFavorite(Map<dynamic, dynamic> raw) {
    final explicit = raw['isFavorite'] ?? raw['is_favorite'] ?? raw['favorite'];
    if (explicit is bool) return explicit;
    if (explicit is num) return explicit != 0;
    if (explicit != null) {
      final value = explicit.toString().trim().toLowerCase();
      if (value == 'true' || value == '1') return true;
      if (value == 'false' || value == '0') return false;
    }

    final legacyCategory = _rawLibraryCategory(raw);
    if (legacyCategory == null) {
      // Bookmarks created before list categories existed were favorites.
      return true;
    }
    return _normalizeLibraryCategory(legacyCategory) == 'favorite';
  }

  @visibleForTesting
  void debugBindLibraryBox(Box<dynamic> box) {
    _openedLibraryBox = box;
  }

  // Hive eager box keys and values walk the same ordered keystore.
  // Finish each scan (or its first match) before issuing storage writes.
  Iterable<({dynamic key, dynamic value})> _libraryRows() sync* {
    final box = _libraryBox;
    final values = box.values.iterator;
    for (final key in box.keys) {
      if (!values.moveNext()) {
        throw StateError('Hive library keys and values are out of sync');
      }
      yield (key: key, value: values.current);
    }
  }

  // The raw Hive row is read synchronously and is never edited in place.
  // Restrict the fast probe to ordinary Dart map literals (eager Hive/app
  // rows). Other map implementations or legacy shapes keep copy-first.
  static final _plainStorageMapTypes = <Type>{
    <dynamic, dynamic>{}.runtimeType,
    <String, dynamic>{}.runtimeType,
    <String, Object?>{}.runtimeType,
    <String, Object>{}.runtimeType,
    <Object?, Object?>{}.runtimeType,
  };

  String? _probePlainLibraryMutationUrl(Map<dynamic, dynamic> raw) {
    if (!_plainStorageMapTypes.contains(raw.runtimeType)) return null;
    // Inspect all keys before skipping a copy. Unusual keys or absent/wrong
    // URL fall through to the exact original decoder/error ordering.
    Object? source;
    for (final key in raw.keys) {
      if (key is! String) return null;
      if (key == 'url') source = raw[key];
    }
    if (source is! String) return null;
    try {
      return _canonicalMediaUrl(source);
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  void Function(int)? debugLibraryMutationRowCopy;

  Map<dynamic, dynamic> _copyLibraryMutationRow(Map<dynamic, dynamic> raw) {
    final copy = Map<dynamic, dynamic>.from(raw);
    assert(() {
      debugLibraryMutationRowCopy?.call(copy.length);
      return true;
    }());
    return copy;
  }

  ({dynamic key, Map<dynamic, dynamic> row})? _firstLibraryRowForMutation(
    String canonicalUrl,
  ) {
    for (final entry in _libraryRows()) {
      final raw = entry.value;
      if (raw is! Map) continue;
      final probedUrl = _probePlainLibraryMutationUrl(raw);
      if (probedUrl != null && probedUrl != canonicalUrl) continue;
      final map = _copyLibraryMutationRow(raw);
      if (_canonicalMediaUrl((map['url'] as String?) ?? '') == canonicalUrl) {
        return (key: entry.key, row: map);
      }
    }
    return null;
  }

  Future<void> addToLibrary(
    MultimediaItem item, {
    String? category,
    bool replaceCategory = false,
    bool? favorite,
    int? updatedAt,
    String? syncedAccountUid,
    int? syncedAt,
  }) async {
    final canonicalUrl = _canonicalMediaUrl(item.url);
    Map<dynamic, dynamic>? previousEntry;
    final staleKeys = <dynamic>[];
    for (final row in _libraryRows()) {
      final key = row.key;
      final raw = row.value;
      if (raw is! Map) continue;
      final storedUrl = (raw['url'] as String?) ?? '';
      if (_canonicalMediaUrl(storedUrl) == canonicalUrl) {
        previousEntry ??= Map<dynamic, dynamic>.from(raw);
        if (key != _getKey(canonicalUrl)) {
          staleKeys.add(key);
        }
      }
    }
    for (final key in staleKeys) {
      await _libraryBox.delete(key);
    }

    final previousCategory = previousEntry == null
        ? null
        : _storedLibraryCategory(previousEntry);
    final previousFavorite = previousEntry == null
        ? false
        : _storedLibraryFavorite(previousEntry);
    final normalizedRequested = category == null
        ? null
        : _normalizeLibraryCategory(category);
    final legacyFavoriteRequest = normalizedRequested == 'favorite';
    final effectiveCategory = replaceCategory
        ? _normalizePrimaryLibraryCategory(category)
        : category == null || legacyFavoriteRequest
        ? previousCategory
        : _normalizePrimaryLibraryCategory(category);
    final effectiveFavorite =
        favorite ??
        (legacyFavoriteRequest
            ? true
            : previousEntry == null && category == null
            ? true
            : previousFavorite);

    final key = _getKey(canonicalUrl);
    if (effectiveCategory == null && !effectiveFavorite) {
      await _libraryBox.delete(key);
      return;
    }

    await _libraryBox.put(key, {
      'title': item.title,
      'url': canonicalUrl,
      'posterUrl': item.posterUrl,
      'bannerUrl': item.bannerUrl,
      'description': item.description,
      'type': item.contentType.name,
      'catalogType': item.catalogType,
      'year': item.year,
      'isDubbed': item.isDubbed,
      'provider': item.provider,
      'status': item.status.name,
      'libraryCategory': effectiveCategory,
      'isFavorite': effectiveFavorite,
      'updatedAt': updatedAt ?? DateTime.now().millisecondsSinceEpoch,
      if (syncedAccountUid != null)
        'animeWitcherSyncedUid': syncedAccountUid
      else if (previousEntry?['animeWitcherSyncedUid'] != null)
        'animeWitcherSyncedUid': previousEntry!['animeWitcherSyncedUid'],
      if (syncedAt != null)
        'animeWitcherSyncedAt': syncedAt
      else if (previousEntry?['animeWitcherSyncedAt'] != null)
        'animeWitcherSyncedAt': previousEntry!['animeWitcherSyncedAt'],
    });
  }

  Future<void> setLibraryItemCategory(String url, String? category) async {
    final canonicalUrl = _canonicalMediaUrl(url);
    final normalizedCategory = _normalizePrimaryLibraryCategory(category);
    final entry = _firstLibraryRowForMutation(canonicalUrl);
    if (entry == null) return;
    final map = entry.row;
    if (normalizedCategory == null && !_storedLibraryFavorite(map)) {
      await _libraryBox.delete(entry.key);
      return;
    }
    map['libraryCategory'] = normalizedCategory;
    map['updatedAt'] = DateTime.now().millisecondsSinceEpoch;
    await _libraryBox.put(entry.key, map);
  }

  int getLibraryItemUpdatedAt(String url) {
    return _libraryMetadataInt(url, 'updatedAt');
  }

  int getLibraryItemSyncedAt(String url) {
    return _libraryMetadataInt(url, 'animeWitcherSyncedAt');
  }

  String? getLibraryItemSyncedAccountUid(String url) {
    final value = _libraryMetadata(
      url,
      'animeWitcherSyncedUid',
    )?.toString().trim();
    return value == null || value.isEmpty ? null : value;
  }

  Future<void> markLibraryItemSynced(
    String url, {
    required String accountUid,
    required int syncedAt,
  }) async {
    final canonicalUrl = _canonicalMediaUrl(url);
    final entry = _firstLibraryRowForMutation(canonicalUrl);
    if (entry == null) return;
    final map = entry.row;
    map['animeWitcherSyncedUid'] = accountUid;
    map['animeWitcherSyncedAt'] = syncedAt;
    await _libraryBox.put(entry.key, map);
  }

  final _libraryRowUrls = Expando<({String source, String canonical})>();

  Map<dynamic, dynamic>? _firstLibraryRow(String canonicalUrl) {
    // Hive's values iterator is in the same key order as getAt(). Iterate
    // current rows, not cached metadata: local/cloud writes take effect now.
    for (final raw in _libraryBox.values) {
      if (raw is! Map) continue;
      final source = (raw['url'] as String?) ?? '';
      final cached = _libraryRowUrls[raw];
      final String canonical;
      if (cached != null && cached.source == source) {
        canonical = cached.canonical;
      } else {
        canonical = _canonicalMediaUrl(source);
        // Weakly associate only pure URL normalization with the live row.
        _libraryRowUrls[raw] = (source: source, canonical: canonical);
      }
      if (canonical == canonicalUrl) return raw;
    }
    return null;
  }

  dynamic _libraryMetadata(String url, String field) =>
      _firstLibraryRow(_canonicalMediaUrl(url))?[field];

  int _libraryMetadataInt(String url, String field) {
    final raw = _libraryMetadata(url, field);
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '') ?? 0;
  }

  Future<void> removeFromLibrary(String url) async {
    final canonicalUrl = _canonicalMediaUrl(url);
    final keys = <dynamic>[];
    for (final row in _libraryRows()) {
      final key = row.key;
      final raw = row.value;
      if (raw is Map &&
          _canonicalMediaUrl((raw['url'] as String?) ?? '') == canonicalUrl) {
        keys.add(key);
      }
    }
    for (final key in keys) {
      await _libraryBox.delete(key);
    }
  }

  bool isInLibrary(String url) {
    final canonicalUrl = _canonicalMediaUrl(url);
    return _libraryBox.containsKey(_getKey(canonicalUrl)) ||
        _firstLibraryRow(canonicalUrl) != null;
  }

  bool isLibraryItemFavorite(String url) {
    final raw = _firstLibraryRow(_canonicalMediaUrl(url));
    return raw != null && _storedLibraryFavorite(raw);
  }

  String? getLibraryItemCategory(String url) {
    final raw = _firstLibraryRow(_canonicalMediaUrl(url));
    return raw == null ? null : _storedLibraryCategory(raw);
  }

  /// A known anime membership from one already-open, account-owned row.
  /// Missing, older ambiguous, and other users' rows are not absence.
  LibraryMembership? peekOwnedAnimeLibraryMembership(
    String url, {
    required String accountUid,
  }) {
    final box = _openedLibraryBox;
    if (box == null || !box.isOpen) return null;
    final canonical = _canonicalMediaUrl(url);
    final row = box.get(_getKey(canonical));
    if (row is! Map ||
        row['url'] != canonical ||
        row['animeWitcherSyncedUid'] != accountUid ||
        !row.containsKey('libraryCategory')) {
      return null;
    }
    final type = row['type'] ?? row['contentType'];
    if (type is! String ||
        MultimediaItem.parseContentType(type) == MultimediaContentType.manga) {
      return null;
    }
    final rawCategory = row['libraryCategory'];
    final favorite = row['isFavorite'];
    if (favorite is! bool || rawCategory is! String?) return null;
    final category = rawCategory == null
        ? null
        : LibraryCategory.fromStorageKey(rawCategory);
    if (category?.isPrimary == false || (category == null && !favorite)) {
      return null;
    }
    return (category: category, favorite: favorite);
  }

  /// The item whose projected library URL exactly matches [url].
  ///
  /// [getLibraryItems] deduplicates in Hive order before sorting. The sort
  /// cannot change the winner for a URL, so point reads can reuse that first
  /// live row without hydrating or sorting unrelated cards. Like the old
  /// list-based lookup, [url] itself is not normalized for equality.
  MultimediaItem? getLibraryItemByExactUrl(String url) {
    if (url.isEmpty || _canonicalMediaUrl(url) != url) return null;
    final row = _firstLibraryRow(url);
    if (row == null) return null;
    return _hydrateLibraryCard((
      row: row,
      url: url,
      title: (row['title'] as String?) ?? '',
      updatedAt: (row['updatedAt'] as num?)?.toInt() ?? 0,
    ), _storedLibraryContentType(row));
  }

  /// A cheap, conservative answer for a background upload after its deletes
  /// have settled. If any row may be dirty, keep the normal sorted snapshot
  /// and its fresh per-item checks after each asynchronous upload.
  bool canSkipPendingLibraryUpload({
    required String accountUid,
    required bool manga,
  }) {
    final box = _openedLibraryBox;
    if (box == null) return false;
    for (final row in box.values) {
      if (row is! Map) continue;
      final type = row['type'] ?? row['contentType'];
      final updatedAt = row['updatedAt'];
      final url = row['url'];
      // Leave exceptional or ambiguous legacy projection data to the original
      // path. We only need to rule out every possible candidate, not to choose
      // which duplicate would win the normal projection.
      if (url is! String? ||
          row['title'] is! String? ||
          row['posterUrl'] is! String? ||
          row['bannerUrl'] is! String? ||
          row['description'] is! String? ||
          row['catalogType'] is! String? ||
          row['provider'] is! String? ||
          row['year'] is! int? ||
          updatedAt is! int? ||
          type is! String?) {
        return false;
      }
      if (url != null) {
        try {
          // The normal projection and its metadata lookups must see the same
          // first row. Leave noncanonical aliases to that exact path.
          if (_canonicalMediaUrl(url) != url) return false;
        } on FormatException {
          return false;
        }
      }
      final owner = row['animeWitcherSyncedUid'];
      if (owner is String && owner.isNotEmpty && owner.trim() == owner) {
        if (owner != accountUid) continue;
        final syncedAt = row['animeWitcherSyncedAt'];
        if (updatedAt is int && syncedAt is int && updatedAt <= syncedAt) {
          continue;
        }
      }
      final isManga =
          MultimediaItem.parseContentType(type) == MultimediaContentType.manga;
      if (isManga == manga) return false;
    }
    return true;
  }

  List<MultimediaItem> getLibraryItems({String? category}) => [
    for (final card in _orderedLibraryRows(category))
      _hydrateLibraryCard(card, _storedLibraryContentType(card.row)),
  ];

  /// Project local fallback cards for one visible native shelf page.
  ///
  /// Keep the same canonical first-row dedup and full ordering as
  /// [getLibraryItems]. When two different URLs decode to one media ID, the
  /// last ordered matching row still wins. A short or unusual legacy snapshot
  /// returns null so the caller can use the original hydration/error path.
  Map<String, MultimediaItem>? tryProjectLibraryFallbackCards({
    required Iterable<String?> neededIds,
    required String? Function(String url, MultimediaContentType type) idFor,
  }) {
    final box = _openedLibraryBox;
    if (box == null || !box.isOpen || box.length < 240) return null;
    final needed = {
      for (final id in neededIds)
        if (id != null) id,
    };
    final winners = <String, (_StoredLibraryCard, MultimediaContentType)>{};
    for (final card in _orderedLibraryRows(null)) {
      final row = card.row;
      final year = row['year'];
      // A bad unrelated row used to fail during full hydration too. Fall
      // back before projecting any cards so those errors retain their order.
      if ((row['type'] ?? row['contentType']) is! String? ||
          row['posterUrl'] is! String? ||
          row['bannerUrl'] is! String? ||
          row['description'] is! String? ||
          row['catalogType'] is! String? ||
          row['provider'] is! String? ||
          row['status'] is! String? ||
          (year != null && (year is! num || !year.isFinite))) {
        return null;
      }
      final type = _storedLibraryContentType(row);
      final id = idFor(card.url, type);
      if (id != null && needed.contains(id)) winners[id] = (card, type);
    }
    return {
      for (final entry in winners.entries)
        entry.key: _hydrateLibraryCard(entry.value.$1, entry.value.$2),
    };
  }

  /// A supported empty answer is distinct from falling back to the legacy
  /// ordered/hydrated path. Native shelf mutations need only one card.
  ({MultimediaItem? item})? tryProjectLibraryMutationCard({
    required String category,
    required bool manga,
    required String identity,
    required String Function(String url) identityFor,
  }) {
    final box = _openedLibraryBox;
    // Preserve virtual list implementations, and avoid an extra path for
    // small libraries or unavailable boxes.
    if (runtimeType != StorageService || box == null || !box.isOpen || box.length < 240) return null;
    try {
      (_StoredLibraryCard, MultimediaContentType)? winner;
      var tied = false;
      for (final card in _orderedLibraryRows(category, sort: false)) {
        final row = card.row;
        final year = row['year'];
        // The old path hydrated every sorted row before finding its match.
        // Do not conceal any unrelated bad legacy field; defer to that path.
        if ((row['type'] ?? row['contentType']) is! String? ||
            row['posterUrl'] is! String? || row['bannerUrl'] is! String? ||
            row['description'] is! String? || row['catalogType'] is! String? ||
            row['provider'] is! String? || row['status'] is! String? ||
            row['isDubbed'] is! bool? ||
            (year != null && (year is! num || !year.isFinite))) return null;
        final type = _storedLibraryContentType(row);
        if ((type == MultimediaContentType.manga) != manga ||
            identityFor(card.url) != identity) continue;
        final rank = winner == null ? -1 : _compareLibraryRows(card, winner.$1);
        if (rank < 0) {
          winner = (card, type);
          tied = false;
        } else if (rank == 0) {
          tied = true;
        }
      }
      // Dart's unstable sort can choose either equal-rank matching alias.
      if (tied) return null;
      return (item: winner == null ? null : _hydrateLibraryCard(winner.$1, winner.$2));
    } catch (_) {
      // The original path controls errors and callback ordering for unusual
      // legacy rows. No storage or state has been changed by this probe.
      return null;
    }
  }

  /// Page of the local shelf in the same order as [getLibraryItems], plus
  /// the full unpaginated count for this media kind. Off-page rows remain raw
  /// Hive metadata, not transient [MultimediaItem]s.
  ({List<MultimediaItem> items, int total}) getLocalLibraryShelf({
    required String category,
    required bool manga,
    required int limit,
  }) => _projectLocalLibraryShelf(
    category,
    rawRows: _libraryBox.values,
    sourceLength: _libraryBox.length,
    manga: manga,
    limit: limit,
  );

  ({List<MultimediaItem> items, int total}) _projectLocalLibraryShelf(
    String? category, {
    required Iterable<dynamic> rawRows,
    required int sourceLength,
    required bool manga,
    required int limit,
  }) {
    if (limit > 0 &&
        limit <= 120 &&
        sourceLength >= 240 &&
        sourceLength >= limit * 8) {
      final rows = _orderedLibraryRows(category, rows: rawRows, sort: false);
      if (rows.length >= 240 && rows.length >= limit * 8) {
        final prefix = _boundedLocalShelf(rows, manga: manga, limit: limit);
        if (prefix != null) return prefix;
      }
      _sortLibraryRows(rows);
      return _hydrateLocalShelf(rows, manga: manga, limit: limit);
    }
    return _hydrateLocalShelf(
      _orderedLibraryRows(category, rows: rawRows),
      manga: manga,
      limit: limit,
    );
  }

  ({List<MultimediaItem> items, int total})? _boundedLocalShelf(
    List<_StoredLibraryCard> rows, {
    required bool manga,
    required int limit,
  }) {
    final winners = HeapPriorityQueue<_StoredLibraryCard>(
      (a, b) => _compareLibraryRows(b, a),
    );
    var total = 0;
    for (final card in rows) {
      final rawType = card.row['type'] ?? card.row['contentType'];
      if (rawType is! String?) return null; // Keep legacy failure ordering.
      final type = MultimediaItem.parseContentType(rawType);
      if ((type == MultimediaContentType.manga) != manga) continue;
      total++;
      if (winners.length < limit) {
        // Saturated exact ties can keep the legacy sort without first
        // filling a heap that would not be used.
        if (winners.isNotEmpty &&
            _compareLibraryRows(card, winners.first) == 0) {
          return null;
        }
        winners.add(card);
        continue;
      }
      final worst = winners.first;
      final rank = _compareLibraryRows(card, worst);
      if (rank == 0) return null;
      if (rank > 0) continue;
      winners
        ..removeFirst()
        ..add(card);
      // A discarded equal-rank row may still tie at the visible boundary.
      if (_compareLibraryRows(worst, winners.first) == 0) return null;
    }
    final visible = winners.toUnorderedList();
    _sortLibraryRows(visible);
    for (var i = 1; i < visible.length; i++) {
      // Dart's full sort may order equal comparator results differently;
      // only use the prefix when its visible order is fully determined.
      if (_compareLibraryRows(visible[i - 1], visible[i]) == 0) return null;
    }
    return (
      items: [
        for (final card in visible)
          _hydrateLibraryCard(card, _storedLibraryContentType(card.row)),
      ],
      total: total,
    );
  }

  /// Search can read several unmounted local shelves together. Bucket raw
  /// row references in Hive order, then use the same per-shelf winners and
  /// ordering as a single shelf. Nothing survives this read.
  Map<String, ({List<MultimediaItem> items, int total})>
  getLocalLibraryShelves({
    required Map<String, int> limits,
    required bool manga,
  }) {
    final rowsByShelf = _localLibraryBuckets(limits.keys, _libraryBox.values);
    final result = <String, ({List<MultimediaItem> items, int total})>{};
    for (final entry in limits.entries) {
      final bucket = rowsByShelf[_normalizeLibraryCategory(entry.key)]!;
      result[entry.key] = _projectLocalLibraryShelf(
        null,
        rawRows: bucket,
        sourceLength: bucket.length,
        manga: manga,
        limit: entry.value,
      );
    }
    return result;
  }

  Map<String, List<Map<dynamic, dynamic>>> _localLibraryBuckets(
    Iterable<String> categories,
    Iterable<dynamic> rows,
  ) {
    final buckets = <String, List<Map<dynamic, dynamic>>>{
      for (final category in categories)
        _normalizeLibraryCategory(category): <Map<dynamic, dynamic>>[],
    };
    if (buckets.isEmpty) return buckets;
    final favorites = buckets['favorite'];
    final hasPrimary = buckets.length > (favorites == null ? 0 : 1);
    for (final raw in rows) {
      if (raw is! Map) continue;
      if (hasPrimary) buckets[_storedLibraryCategory(raw)]?.add(raw);
      if (favorites != null && _storedLibraryFavorite(raw)) favorites.add(raw);
    }
    return buckets;
  }

  /// Scans owned metadata without hydrating unrelated posters. Shelf and
  /// canonical URL winners are established before matching title variants.
  /// A bounded view can refine a large result without retaining raw Hive rows.
  LocalLibraryTitleMatches? findLocalLibraryTitles({
    required Iterable<String> categories,
    required bool manga,
    required bool Function(String title) matchesTitle,
    required Set<String> candidateHistoryUrls,
    required int limit,
    int Function(String, int?, String, int?)? compare,
  }) {
    final box = _openedLibraryBox;
    if (box == null || !box.isOpen || limit <= 0) return null;
    final buckets = _localLibraryBuckets(categories, box.values);
    final seen = <String>{};
    final items = <MultimediaItem>[];
    var truncated = false;
    int rank(
      (_StoredLibraryCard, MultimediaContentType) a,
      (_StoredLibraryCard, MultimediaContentType) b,
    ) {
      final primary =
          compare?.call(
            a.$1.title,
            (a.$1.row['year'] as num?)?.toInt(),
            b.$1.title,
            (b.$1.row['year'] as num?)?.toInt(),
          ) ??
          0;
      return primary == 0 ? _compareLibraryRows(a.$1, b.$1) : primary;
    }

    try {
      for (final rows in buckets.values) {
        final remaining = limit - items.length;
        final matches =
            HeapPriorityQueue<(_StoredLibraryCard, MultimediaContentType)>(
              (a, b) => rank(b, a),
            );
        for (final card in _orderedLibraryRows(null, rows: rows, sort: false)) {
          final type = _storedLibraryContentType(card.row);
          if ((type == MultimediaContentType.manga) != manga ||
              !seen.add(card.url) ||
              !matchesTitle(card.title))
            continue;
          final match = (card, type);
          if (matches.length < remaining) {
            matches.add(match);
          } else {
            truncated = true;
            if (remaining > 0 && rank(match, matches.first) < 0) {
              matches.removeFirst();
              matches.add(match);
            }
          }
        }
        for (final (card, type) in matches.toUnorderedList()..sort(rank)) {
          items.add(_hydrateLibraryCard(card, type));
        }
      }
    } on TypeError {
      // Older malformed storage should leave the normal loaded-only search
      // available, rather than make the entire search route fail.
      return null;
    }
    return (
      items: items,
      historyOwners: candidateHistoryUrls.where(seen.contains).toSet(),
      truncated: truncated,
    );
  }

  ({List<MultimediaItem> items, int total}) _hydrateLocalShelf(
    Iterable<_StoredLibraryCard> cards, {
    required bool manga,
    required int limit,
  }) {
    final items = <MultimediaItem>[];
    var total = 0;
    for (final card in cards) {
      final type = _storedLibraryContentType(card.row);
      if ((type == MultimediaContentType.manga) != manga) continue;
      total++;
      if (items.length < limit) items.add(_hydrateLibraryCard(card, type));
    }
    return (items: items, total: total);
  }

  List<_StoredLibraryCard> _orderedLibraryRows(
    String? category, {
    Iterable<dynamic>? rows,
    bool sort = true,
  }) {
    final entries = <_StoredLibraryCard>[];
    final seen = <String>{};
    final normalizedFilter = category == null
        ? null
        : _normalizeLibraryCategory(category);
    for (final raw in rows ?? _libraryBox.values) {
      if (raw is! Map) continue;
      if (normalizedFilter == 'favorite') {
        if (!_storedLibraryFavorite(raw)) continue;
      } else if (normalizedFilter != null &&
          _storedLibraryCategory(raw) != normalizedFilter) {
        continue;
      }
      final url = _canonicalMediaUrl((raw['url'] as String?) ?? '');
      // The first canonical row in Hive order wins within a category even
      // when it belongs to another media kind or has an older timestamp.
      if (url.isEmpty || !seen.add(url)) continue;
      entries.add((
        row: raw,
        url: url,
        title: (raw['title'] as String?) ?? '',
        updatedAt: (raw['updatedAt'] as num?)?.toInt() ?? 0,
      ));
    }
    if (sort) _sortLibraryRows(entries);
    return entries;
  }

  @visibleForTesting
  void Function(int)? debugLibrarySort;

  @visibleForTesting
  void Function()? debugLibraryHydrate;

  void _sortLibraryRows(List<_StoredLibraryCard> rows) {
    debugLibrarySort?.call(rows.length);
    rows.sort(_compareLibraryRows);
  }

  // Exact same ranking as the direct legacy path above.
  static int _compareLibraryRows(_StoredLibraryCard a, _StoredLibraryCard b) {
    final cmp = b.updatedAt.compareTo(a.updatedAt);
    if (cmp != 0) return cmp;
    return a.title.toLowerCase().compareTo(b.title.toLowerCase());
  }

  MultimediaContentType _storedLibraryContentType(Map<dynamic, dynamic> row) =>
      MultimediaItem.parseContentType(
        (row['type'] as String?) ?? (row['contentType'] as String?),
      );

  MultimediaItem _hydrateLibraryCard(
    _StoredLibraryCard card,
    MultimediaContentType type,
  ) {
    debugLibraryHydrate?.call();
    final row = card.row;
    final status = (row['status'] ?? '').toString();
    return MultimediaItem(
      title: card.title,
      url: card.url,
      posterUrl: (row['posterUrl'] as String?) ?? '',
      bannerUrl: row['bannerUrl'] as String?,
      description: row['description'] as String?,
      contentType: type,
      catalogType: row['catalogType'] as String?,
      year: (row['year'] as num?)?.toInt(),
      isDubbed: row['isDubbed'] == true,
      provider: row['provider'] as String?,
      status: status == 'completed'
          ? ShowStatus.completed
          : status == 'upcoming'
          ? ShowStatus.upcoming
          : ShowStatus.ongoing,
    );
  }

  /// Number of unique local cards by persisted shelf, without hydrating cards.
  Map<String, ({int anime, int manga})> getLocalLibraryCounts() {
    final counts = <String, ({int anime, int manga})>{};
    final seenByCategory = <String, Set<String>>{};
    for (final raw in _libraryBox.values) {
      if (raw is! Map) continue;
      final category = _storedLibraryCategory(raw);
      final favorite = _storedLibraryFavorite(raw);
      if (category == null && !favorite) continue;
      final url = _canonicalMediaUrl((raw['url'] as String?) ?? '');
      if (url.isEmpty) continue;
      // getLibraryItems filters by shelf before deduplicating, and the
      // caller splits kinds after. A cross-kind duplicate keeps the first
      // row for that shelf, even when another shelf has a different winner.
      final newPrimary =
          category != null && (seenByCategory[category] ??= {}).add(url);
      final newFavorite =
          favorite && (seenByCategory['favorite'] ??= {}).add(url);
      if (!newPrimary && !newFavorite) continue;
      final isManga =
          _storedLibraryContentType(raw) == MultimediaContentType.manga;
      void add(String key) {
        final count = counts[key] ?? (anime: 0, manga: 0);
        counts[key] = isManga
            ? (anime: count.anime, manga: count.manga + 1)
            : (anime: count.anime + 1, manga: count.manga);
      }

      if (newPrimary) add(category);
      if (newFavorite) add('favorite');
    }
    return counts;
  }

  Future<void> setSelectedLibraryCategory(String category) async {
    await _settingsBox.put(
      'library_selected_category',
      _normalizeLibraryCategory(category),
    );
  }

  String getSelectedLibraryCategory() {
    return _normalizeLibraryCategory(
      _settingsBox.get(
        'library_selected_category',
        defaultValue: _defaultLibraryCategory,
      ),
    );
  }

  String _libraryCountsCacheKey({
    required String providerKey,
    required String accountKey,
    required String mediaKindKey,
  }) =>
      'library_cached_counts_v1:$providerKey:'
      '${Uri.encodeComponent(accountKey)}:$mediaKindKey';

  Map<String, int> getCachedLibraryCounts({
    required String providerKey,
    required String accountKey,
    required String mediaKindKey,
  }) {
    final raw = getString(
      _libraryCountsCacheKey(
        providerKey: providerKey,
        accountKey: accountKey,
        mediaKindKey: mediaKindKey,
      ),
    );
    if (raw == null || raw.isEmpty) return const <String, int>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const <String, int>{};
      final result = <String, int>{};
      for (final entry in decoded.entries) {
        final key = _normalizeLibraryCategory(entry.key);
        final value = entry.value;
        final count = value is num
            ? value.toInt()
            : int.tryParse(value?.toString() ?? '');
        if (count != null && count >= 0) {
          result[key] = count;
        }
      }
      return result;
    } catch (_) {
      return const <String, int>{};
    }
  }

  Future<void> setCachedLibraryCounts({
    required String providerKey,
    required String accountKey,
    required String mediaKindKey,
    required Map<String, int> counts,
    bool merge = true,
  }) async {
    final current = merge
        ? Map<String, int>.from(
            getCachedLibraryCounts(
              providerKey: providerKey,
              accountKey: accountKey,
              mediaKindKey: mediaKindKey,
            ),
          )
        : <String, int>{};
    for (final entry in counts.entries) {
      if (entry.value >= 0) {
        current[_normalizeLibraryCategory(entry.key)] = entry.value;
      }
    }
    await setString(
      _libraryCountsCacheKey(
        providerKey: providerKey,
        accountKey: accountKey,
        mediaKindKey: mediaKindKey,
      ),
      jsonEncode(current),
    );
  }

  // --- Settings ---

  Future<void> saveThemeMode(String mode) async {
    await _settingsBox.put('theme_mode', mode);
  }

  String? getThemeMode() {
    return _settingsBox.get('theme_mode') as String?;
  }

  // --- Sidebar State ---
  Future<void> setSidebarExpanded(bool expanded) async {
    await _settingsBox.put('sidebar_expanded', expanded);
  }

  bool? getSidebarExpanded() {
    return _settingsBox.get('sidebar_expanded') as bool?;
  }

  Future<void> setDefaultHomeScreen(String path) async {
    await _settingsBox.put('default_home_screen', path);
  }

  String getDefaultHomeScreen() {
    return _settingsBox.get('default_home_screen', defaultValue: '/home')
        as String;
  }

  /// Keep navigation edits in one Hive write. If the backend rejects the
  /// write, Hive rolls back all keys in that batch, not just one preference.
  Future<void> saveTaskbarPreferences({
    required List<String> order,
    required Set<String> hidden,
    String? startRoute,
  }) => _settingsBox.putAll(<String, Object>{
    'taskbar_order': List<String>.of(order, growable: false),
    'hidden_taskbar_items': hidden.toList(growable: false),
    if (startRoute != null) 'default_home_screen': startRoute,
  });

  Future<void> setTaskbarOrder(List<String> order) async {
    await _settingsBox.put('taskbar_order', List<String>.from(order));
  }

  List<String> getTaskbarOrder() {
    final value = _settingsBox.get('taskbar_order');
    if (value is! List) return const <String>[];
    return value.map((item) => item.toString()).toList(growable: false);
  }

  Future<void> setHiddenTaskbarItems(Set<String> hidden) async {
    await _settingsBox.put(
      'hidden_taskbar_items',
      hidden.toList(growable: false),
    );
  }

  Set<String> getHiddenTaskbarItems() {
    final value = _settingsBox.get('hidden_taskbar_items');
    final hidden = value is List
        ? value.map((item) => item.toString()).toSet()
        : <String>{};
    // The manga tab came after these were first saved. Until the order saved
    // beside them knows it, it stays hidden: showing it is the viewer's call,
    // made in the taskbar settings, which then save both lists together.
    if (!getTaskbarOrder().contains('manga')) hidden.add('manga');
    return hidden;
  }

  Future<void> setDevLoadAssets(bool enabled) async {
    await _settingsBox.put('dev_load_assets', enabled);
  }

  bool getDevLoadAssets() {
    return _settingsBox.get('dev_load_assets', defaultValue: false) as bool;
  }

  // --- Active Provider ---

  Future<void> setActiveProviderId(String? id) async {
    await _settingsBox.put('active_provider_id', id ?? '__NONE__');
  }

  String? getActiveProviderId() {
    final id = _settingsBox.get('active_provider_id') as String?;
    if (id == null || id == '__NONE__') return null;
    return id;
  }

  // --- Home Category Persistence ---

  Future<void> setHomeCategory(String? category) async {
    await _settingsBox.put('home_category_filter', category);
  }

  String? getHomeCategory() {
    return _settingsBox.get('home_category_filter') as String?;
  }

  // --- Anime metadata source toggles ---

  static const String _kEpisodeImagesFromAniZip =
      'anime_source_episode_images_anizip';

  Future<void> setEpisodeImagesFromAniZipEnabled(bool enabled) async {
    await _settingsBox.put(_kEpisodeImagesFromAniZip, enabled);
  }

  bool isEpisodeImagesFromAniZipEnabled() {
    return (_settingsBox.get(_kEpisodeImagesFromAniZip, defaultValue: true)
            as bool?) ??
        true;
  }

  static const String _kHighQualityPosters =
      'anime_source_high_quality_posters';

  Future<void> setHighQualityPostersEnabled(bool enabled) async {
    await _settingsBox.put(_kHighQualityPosters, enabled);
  }

  bool isHighQualityPostersEnabled() {
    return (_settingsBox.get(_kHighQualityPosters, defaultValue: true)
            as bool?) ??
        true;
  }

  // --- Download queue ---

  Future<void> setDownloadDiagnosticLog(bool value) async {
    await _settingsBox.put('download_diagnostic_log', value);
  }

  bool getDownloadDiagnosticLog() =>
      _settingsBox.get('download_diagnostic_log') == true;

  Future<void> setDownloadConcurrency(int value) async {
    await _settingsBox.put(
      kDownloadConcurrencyStorageKey,
      clampDownloadConcurrency(value),
    );
  }

  int getDownloadConcurrency() {
    return parseDownloadConcurrency(
      _settingsBox.get(kDownloadConcurrencyStorageKey),
    );
  }

  // Rewrite the obsolete Auto sentinel and unsupported historical widths only
  // in settings storage, never in existing task plans or checkpoint manifests.
  Future<void> _migrateDownloadParallelPartsPreference() async {
    final raw = _settingsBox.get(kDownloadPartsSettingKey);
    final normalized = normalizeDownloadPartPreference(raw);
    if (raw is int && raw == normalized) return;
    try {
      await _settingsBox.put(kDownloadPartsSettingKey, normalized);
    } catch (_) {
      // A read-only/full disk must not block app startup. The synchronous
      // reader still returns the same normalized manual choice, and the next
      // initialization can retry the migration.
      if (kDebugMode) debugPrint('Unable to migrate download connections.');
    }
  }

  Future<void> setDownloadParallelParts(int value) async {
    await _settingsBox.put(
      kDownloadPartsSettingKey,
      normalizeDownloadPartPreference(value),
    );
  }

  int getDownloadParallelParts() => normalizeDownloadPartPreference(
    _settingsBox.get(kDownloadPartsSettingKey),
  );

  Future<void> setDownloadNotificationPrefs(
    DownloadNotificationPrefs prefs,
  ) async {
    await _settingsBox.put(kDownloadNotificationSettingsKey, prefs.toJson());
  }

  DownloadNotificationPrefs getDownloadNotificationPrefs() {
    return parseDownloadNotificationPrefs(
      _settingsBox.get(kDownloadNotificationSettingsKey),
    );
  }

  static const String kIosContinuedProcessingEnabledKey =
      'ios_continued_processing_enabled';

  Future<void> setIosContinuedProcessingEnabled(bool enabled) async {
    await _settingsBox.put(kIosContinuedProcessingEnabledKey, enabled);
  }

  bool getIosContinuedProcessingEnabled() {
    final raw = _settingsBox.get(kIosContinuedProcessingEnabledKey);
    if (raw is bool) return raw;
    return true;
  }

  static const String kIosBackgroundLocationEnabledKey =
      'ios_background_location_enabled';

  Future<void> setIosBackgroundLocationEnabled(bool enabled) async {
    await _settingsBox.put(kIosBackgroundLocationEnabledKey, enabled);
  }

  bool getIosBackgroundLocationEnabled() {
    final raw = _settingsBox.get(kIosBackgroundLocationEnabledKey);
    if (raw is bool) return raw;
    return false;
  }

  @visibleForTesting
  void debugBindSettingsBox(Box<dynamic> box) {
    _settingsBox = box;
  }

  // --- Custom Plugin Overrides ---

  Future<void> setCustomBaseUrl(String packageName, String? url) async {
    final key = 'custom_base_url_$packageName';
    if (url == null) {
      await _settingsBox.delete(key);
    } else {
      await _settingsBox.put(key, url);
    }
  }

  String? getCustomBaseUrl(String packageName) {
    return _settingsBox.get('custom_base_url_$packageName') as String?;
  }

  // --- Language ---
  Future<void> setLanguage(String lang) async {
    await _settingsBox.put('language', lang);
  }

  String getLanguage() {
    final value = _settingsBox.get('language', defaultValue: 'ar');
    return value is String ? value : 'ar';
  }

  Future<void> setExploreLanguage(String lang) async {
    await _settingsBox.put('explore_language', lang);
  }

  String getExploreLanguage() {
    return _settingsBox.get('explore_language', defaultValue: 'en-US')
        as String;
  }

  // --- Window Settings ---
  Future<void> setAlwaysOnTop(bool enabled) async {
    await _settingsBox.put('always_on_top', enabled);
  }

  bool isAlwaysOnTop() {
    return (_settingsBox.get('always_on_top', defaultValue: false) as bool?) ??
        false;
  }

  // --- Artwork hosts ---
  // Remembers whether the MyAnimeList image CDN answered last time it was
  // probed, so the first frame can pick reachable artwork without waiting.
  Future<void> setMalArtworkUnreachable(bool unreachable) {
    return _settingsBox.putAll(<String, Object>{
      'mal_artwork_unreachable': unreachable,
      'mal_artwork_probed_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  bool isMalArtworkUnreachable() {
    return (_settingsBox.get('mal_artwork_unreachable', defaultValue: false)
            as bool?) ??
        false;
  }

  DateTime? malArtworkProbedAt() {
    final raw = _settingsBox.get('mal_artwork_probed_at');
    if (raw is! int) return null;
    return DateTime.fromMillisecondsSinceEpoch(raw);
  }

  // Posters resolved from AniZip/Kitsu for titles whose catalog artwork
  // cannot be reached. Persisted so a restart paints them immediately
  // instead of re-asking for every card.
  /// Off by default; only a viewer whose network blocks the artwork host
  /// needs the app to look anywhere else.
  Future<void> setArtworkFallbackEnabled(bool enabled) async {
    await _settingsBox.put('artwork_fallback_enabled', enabled);
  }

  bool isArtworkFallbackEnabled() {
    final value = _settingsBox.get('artwork_fallback_enabled');
    return value is bool ? value : false;
  }

  Future<void> setFallbackPosters(Map<String, String> value) async {
    await _settingsBox.put('artwork_fallback_posters_json', jsonEncode(value));
  }

  Map<String, String> getFallbackPosters() {
    try {
      final raw = _settingsBox.get('artwork_fallback_posters_json');
      if (raw is! String || raw.trim().isEmpty) return <String, String>{};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, String>{};
      if (decoded is Map<String, dynamic> &&
          decoded.values.every((value) => value is String)) {
        // App-written values are already strings. Return a typed view of this
        // fresh JSON map rather than copying all restored entries again.
        return decoded.cast<String, String>();
      }
      return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
    } catch (_) {
      return <String, String>{};
    }
  }

  // --- Player Settings ---
  Future<void> setPlayerSetting(String key, dynamic value) async {
    await _settingsBox.put(key, value);
  }

  T? getPlayerSetting<T>(String key, {T? defaultValue}) {
    // A stale type must not poison unrelated player/general preferences.
    // Keep an explicit null (e.g. the internal player) distinct from a
    // missing preference, and do not rewrite any values while reading.
    final stored = _settingsBox.get(key, defaultValue: defaultValue);
    if (stored == null) return null;
    return stored is T ? stored : defaultValue;
  }

  // --- General Key-Value ---
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      await _settingsBox.delete(key);
    } else {
      await _settingsBox.put(key, value);
    }
  }

  String? getString(String key) {
    return _settingsBox.get(key) as String?;
  }

  Future<void> remove(String key) async {
    await _settingsBox.delete(key);
  }

  // --- Watch History ---

  static const String kHistoryBox = 'history_box';
  // Box late initialization is handled in init()
  List<Map<String, dynamic>>? _cachedHistory;
  bool _historyCacheDirty = true;

  Future<void> initHistory() async {
    _historyBox = await _safeOpenBox(kHistoryBox);
  }

  static const String _kContinueWatchingMigrationV1 =
      'continue_watching_storage_v1_migrated';
  ContinueWatchingStorageSnapshot? _cachedContinueWatching;
  bool _continueWatchingCacheDirty = true;
  bool _continueWatchingImportProbed = false;
  int _continueWatchingWritesInFlight = 0;

  void _invalidateHistorySnapshot() {
    _historyCacheDirty = true;
    _cachedHistory = null;
  }

  void _invalidateContinueWatchingSnapshot() {
    _continueWatchingCacheDirty = true;
    _cachedContinueWatching = null;
    _continueWatchingImportProbed = false;
  }

  /// Detached raw maps still owned by storage (not external callers or
  /// hydrated presentation models). Count ownership, not process-RSS/GC.
  @visibleForTesting
  ({int history, int continueWatching}) get debugOwnedHistorySnapshotRows => (
    history: _cachedHistory?.length ?? 0,
    continueWatching: _cachedContinueWatching?.length ?? 0,
  );

  @visibleForTesting
  void debugBindHistoryBoxes({
    required Box<dynamic> history,
    required Box<dynamic> continueWatching,
  }) {
    _historyBox = history;
    _continueWatchingBox = continueWatching;
    _invalidateHistorySnapshot();
    _invalidateContinueWatchingSnapshot();
  }

  // Hive's eager box keys and values follow the same keystore order. Pair
  // their sequential iterators instead of seeking by index from the head
  // of the skip list for every row. Callers fully drain this before awaiting
  // any writes, so no mutation can shift the two iterators out of alignment.
  static Iterable<({dynamic key, dynamic value})> _historyRows(
    Box<dynamic> box, {
    bool includeEpisodes = false,
  }) sync* {
    final values = box.values.iterator;
    for (final key in box.keys) {
      if (!values.moveNext()) {
        throw StateError('Hive history keys and values are out of sync');
      }
      if (!includeEpisodes && key is String && key.startsWith('EP_')) {
        continue;
      }
      yield (key: key, value: values.current);
    }
  }

  Future<void> _migrateContinueWatchingStorage() async {
    if (_settingsBox.get(_kContinueWatchingMigrationV1, defaultValue: false) ==
        true) {
      return;
    }

    // Before the two concepts were separated, the home Continue Watching row
    // read directly from history_box. Copy the old entries once so upgrades do
    // not lose the user's resume list. Future history-only entries never enter
    // this box.
    if (_continueWatchingBox.isEmpty) {
      final migrated = <dynamic, dynamic>{};
      for (final row in _historyRows(_historyBox, includeEpisodes: true)) {
        final key = row.key;
        final value = row.value;
        if (key != null && value is Map) {
          migrated[key] = Map<dynamic, dynamic>.from(value);
        }
      }
      if (migrated.isNotEmpty) {
        await _continueWatchingBox.putAll(migrated);
      }
    }
    await _settingsBox.put(_kContinueWatchingMigrationV1, true);
    _invalidateContinueWatchingSnapshot();
  }

  Future<void> saveProgress(
    MultimediaItem item,
    int positionMillis,
    int durationMillis, {
    String? lastStreamUrl,
    String? lastEpisodeUrl,
    int? season,
    int? episode,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
    int? timestamp,
    String? syncedAccountUid,
    int? syncedAt,
  }) async {
    final canonicalUrl = _canonicalMediaUrl(item.url);
    final canonicalKey = _getKey(canonicalUrl);
    final existing = _historyBox.get(canonicalKey);
    final legacy = existing is Map
        ? null
        : _latestHistoryMainEntry(canonicalUrl);
    // A canonical history write replaces the row except for its two sync
    // fields. Capture those shallow references at the original copy point,
    // before reading the remaining item getters. Legacy and nonstandard
    // maps keep their defensive copies and original lookup/error ordering.
    final syncSnapshot = existing is Map<String, dynamic> &&
            _plainStorageMapTypes.contains(existing.runtimeType)
        ? (
            uid: existing['animeWitcherSyncedUid'],
            at: existing['animeWitcherSyncedAt'],
          )
        : null;
    final previous = syncSnapshot != null
        ? null
        : existing is Map
        ? Map<dynamic, dynamic>.from(existing)
        : legacy ?? const <dynamic, dynamic>{};
    final entry = {
      'title': item.title,
      'url': canonicalUrl,
      'posterUrl': item.posterUrl,
      'bannerUrl': item.bannerUrl,
      'description': item.description,
      'contentType': item.contentType.name,
      'catalogType': item.catalogType,
      'year': item.year,
      'isDubbed': item.isDubbed,
      'provider': item.provider,
      'tmdbId': item.tmdbId,
      'imdbId': item.imdbId,
      'position': positionMillis,
      'duration': durationMillis,
      'lastStreamUrl': lastStreamUrl,
      'lastEpisodeUrl': lastEpisodeUrl,
      'season': season,
      'episode': episode,
      'episodeTitle': episodeTitle,
      'episodeServerName': episodeServerName,
      'episodeServerNumber': episodeServerNumber,
      'episodePosterUrl': episodePosterUrl,
      'timestamp': timestamp ?? DateTime.now().millisecondsSinceEpoch,
      if (syncedAccountUid != null)
        'animeWitcherSyncedUid': syncedAccountUid
      else if ((previous == null
              ? syncSnapshot!.uid
              : previous['animeWitcherSyncedUid']) != null)
        'animeWitcherSyncedUid': previous == null
            ? syncSnapshot!.uid
            : previous['animeWitcherSyncedUid'],
      if (syncedAt != null)
        'animeWitcherSyncedAt': syncedAt
      else if ((previous == null
              ? syncSnapshot!.at
              : previous['animeWitcherSyncedAt']) != null)
        'animeWitcherSyncedAt': previous == null
            ? syncSnapshot!.at
            : previous['animeWitcherSyncedAt'],
    };

    // AnimeWitcher stores one last_watched document per anime. Collapse legacy
    // URL variants before saving so opening a newer episode updates and moves
    // the same anime card instead of creating a second card.
    final staleMainKeys = <dynamic>[];
    for (final row in _historyRows(_historyBox)) {
      final key = row.key;
      if (key == canonicalKey) continue;
      final raw = row.value;
      if (raw is Map && _historyEntryMatchesUrl(raw, canonicalUrl)) {
        staleMainKeys.add(key);
      }
    }
    if (staleMainKeys.isNotEmpty) {
      await _historyBox.deleteAll(staleMainKeys);
    }

    // Save main entry (keyed by one canonical series/movie URL).
    await _historyBox.put(canonicalKey, entry);

    // Save episode-specific progress for both series and anime.
    final isSeries =
        item.contentType == MultimediaContentType.series ||
        item.contentType == MultimediaContentType.anime;

    if (isSeries && lastEpisodeUrl != null) {
      final episodeKey = "EP_${_getKey(lastEpisodeUrl)}";
      await _historyBox.put(episodeKey, entry);
    }

    _invalidateHistorySnapshot();
  }

  static ({
    Object? position,
    Object? duration,
    Object? lastStreamUrl,
    Object? lastEpisodeUrl,
  }) _historyOpenSnapshot(Object? raw) {
    // Ordinary eager Hive rows need only these four shallow references.
    // Snapshot them at the original map-copy point, before a later box
    // lookup or an item getter can change the prior row. Leave custom or
    // legacy map validation to the original defensive copy.
    final row = raw is Map<String, dynamic> &&
            _plainStorageMapTypes.contains(raw.runtimeType)
        ? raw
        : raw is Map
        ? Map<String, dynamic>.from(raw)
        : null;
    return (
      position: row?['position'],
      duration: row?['duration'],
      lastStreamUrl: row?['lastStreamUrl'],
      lastEpisodeUrl: row?['lastEpisodeUrl'],
    );
  }

  Future<void> recordHistoryOpen(
    MultimediaItem item, {
    String? lastEpisodeUrl,
    int? season,
    int? episode,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
  }) async {
    final canonicalUrl = _canonicalMediaUrl(item.url);
    final mainRaw =
        _historyBox.get(_getKey(canonicalUrl)) ??
        _latestHistoryMainEntry(canonicalUrl);
    final main = _historyOpenSnapshot(mainRaw);
    var progressSource = main;
    if (lastEpisodeUrl != null && lastEpisodeUrl.isNotEmpty) {
      final episodeRaw = _historyBox.get('EP_${_getKey(lastEpisodeUrl)}');
      if (episodeRaw is Map) {
        progressSource = _historyOpenSnapshot(episodeRaw);
      } else if (main.lastEpisodeUrl != lastEpisodeUrl) {
        progressSource = const (
          position: null,
          duration: null,
          lastStreamUrl: null,
          lastEpisodeUrl: null,
        );
      }
    }

    await saveProgress(
      item,
      (progressSource.position as int?) ?? 0,
      (progressSource.duration as int?) ?? 0,
      lastStreamUrl: progressSource.lastStreamUrl as String?,
      lastEpisodeUrl: lastEpisodeUrl,
      season: season,
      episode: episode,
      episodeTitle: episodeTitle,
      episodeServerName: episodeServerName,
      episodeServerNumber: episodeServerNumber,
      episodePosterUrl: episodePosterUrl,
      timestamp: DateTime.now().millisecondsSinceEpoch,
    );
  }

  Future<void> saveContinueWatchingProgress(
    MultimediaItem item,
    int positionMillis,
    int durationMillis, {
    String? lastStreamUrl,
    String? lastEpisodeUrl,
    int? season,
    int? episode,
    String? episodeTitle,
    String? episodeServerName,
    String? episodeServerNumber,
    String? episodePosterUrl,
    int? progressPercent,
    int? timestamp,
    String? syncedAccountUid,
    int? syncedAt,
  }) async {
    final mainKey = _getKey(item.url);
    final existing = _continueWatchingBox.get(mainKey);
    // A normal playback checkpoint replaces the entire row except for these
    // two sync fields. The eager Hive box retains our typed map between
    // writes. Snapshot just the fields before reading item getters, as the
    // old shallow copy did. Reopened/legacy or nonstandard maps keep the
    // original copy and lookup order (including their validation/errors).
    final syncSnapshot = existing is Map<String, dynamic> &&
            _plainStorageMapTypes.contains(existing.runtimeType)
        ? (
            uid: existing['animeWitcherSyncedUid'],
            at: existing['animeWitcherSyncedAt'],
          )
        : null;
    final previous = syncSnapshot != null
        ? null
        : existing is Map
        ? Map<dynamic, dynamic>.from(existing)
        : const <dynamic, dynamic>{};
    final entry = <String, dynamic>{
      'title': item.title,
      'url': item.url,
      'posterUrl': item.posterUrl,
      'bannerUrl': item.bannerUrl,
      'description': item.description,
      'contentType': item.contentType.name,
      'catalogType': item.catalogType,
      'year': item.year,
      'isDubbed': item.isDubbed,
      'provider': item.provider,
      'tmdbId': item.tmdbId,
      'imdbId': item.imdbId,
      'position': positionMillis,
      'duration': durationMillis,
      'progress':
          (progressPercent ??
                  (durationMillis > 0
                      ? ((positionMillis / durationMillis) * 100).round()
                      : 0))
              .clamp(0, 100),
      'lastStreamUrl': lastStreamUrl,
      'lastEpisodeUrl': lastEpisodeUrl,
      'season': season,
      'episode': episode,
      'episodeTitle': episodeTitle,
      'episodeServerName': episodeServerName,
      'episodeServerNumber': episodeServerNumber,
      'episodePosterUrl': episodePosterUrl,
      'timestamp': timestamp ?? DateTime.now().millisecondsSinceEpoch,
      if (syncedAccountUid != null)
        'animeWitcherSyncedUid': syncedAccountUid
      else if ((previous == null
              ? syncSnapshot!.uid
              : previous['animeWitcherSyncedUid']) != null)
        'animeWitcherSyncedUid': previous == null
            ? syncSnapshot!.uid
            : previous['animeWitcherSyncedUid'],
      if (syncedAt != null)
        'animeWitcherSyncedAt': syncedAt
      else if ((previous == null
              ? syncSnapshot!.at
              : previous['animeWitcherSyncedAt']) != null)
        'animeWitcherSyncedAt': previous == null
            ? syncSnapshot!.at
            : previous['animeWitcherSyncedAt'],
    };

    final isSeries =
        item.contentType == MultimediaContentType.series ||
        item.contentType == MultimediaContentType.anime;
    final episodeKey =
        isSeries && lastEpisodeUrl != null && lastEpisodeUrl.isNotEmpty
        ? 'EP_${_getKey(lastEpisodeUrl)}'
        : null;
    // A remote import can return the exact already-saved entry on every
    // foreground sync. Do not invalidate the list cache or rewrite the two
    // Hive rows unless a value changed or an episode row must be repaired.
    // Hive exposes in-flight values before they commit, so never take this
    // shortcut while another Continue Watching write is still pending.
    if (syncedAccountUid != null &&
        syncedAt != null &&
        syncedAt == timestamp &&
        _continueWatchingWritesInFlight == 0 &&
        _sameContinueWatchingRow(existing, entry)) {
      final episode = episodeKey == null
          ? null
          : _continueWatchingBox.get(episodeKey);
      if (episodeKey == null ||
          identical(existing, episode) ||
          _sameContinueWatchingRow(episode, entry)) {
        return;
      }
    }

    _continueWatchingWritesInFlight++;
    try {
      await _continueWatchingBox.put(mainKey, entry);
      if (episodeKey != null) {
        await _continueWatchingBox.put(episodeKey, entry);
      }
    } finally {
      // A failed second put can still leave the main row changed.
      _invalidateContinueWatchingSnapshot();
      _continueWatchingWritesInFlight--;
    }
  }

  static bool _sameContinueWatchingRow(
    Object? raw,
    Map<String, dynamic> entry,
  ) {
    if (raw is! Map || raw.length != entry.length) return false;
    for (final field in entry.entries) {
      final existing = raw[field.key];
      if (existing.runtimeType != field.value.runtimeType ||
          existing != field.value ||
          (existing == null && !raw.containsKey(field.key))) {
        return false;
      }
    }
    return true;
  }

  Future<void> markContinueWatchingItemSynced(
    String url, {
    required String accountUid,
    required int syncedAt,
  }) async {
    final mainKey = _getKey(url);
    final raw = _continueWatchingBox.get(mainKey);
    if (raw is! Map) return;
    final entry = Map<String, dynamic>.from(raw);
    entry['animeWitcherSyncedUid'] = accountUid;
    entry['animeWitcherSyncedAt'] = syncedAt;
    _continueWatchingWritesInFlight++;
    try {
      await _continueWatchingBox.put(mainKey, entry);

      final lastEpisodeUrl = entry['lastEpisodeUrl'] as String?;
      if (lastEpisodeUrl != null && lastEpisodeUrl.isNotEmpty) {
        final episodeKey = 'EP_${_getKey(lastEpisodeUrl)}';
        final episodeRaw = _continueWatchingBox.get(episodeKey);
        if (episodeRaw is Map) {
          final episodeEntry = Map<String, dynamic>.from(episodeRaw);
          episodeEntry['animeWitcherSyncedUid'] = accountUid;
          episodeEntry['animeWitcherSyncedAt'] = syncedAt;
          await _continueWatchingBox.put(episodeKey, episodeEntry);
        }
      }
    } finally {
      _invalidateContinueWatchingSnapshot();
      _continueWatchingWritesInFlight--;
    }
  }

  Future<void> removeFromContinueWatching(String url) async {
    _continueWatchingWritesInFlight++;
    try {
      final mainKey = _getKey(url);
      await _continueWatchingBox.delete(mainKey);
      final keysToDelete = <dynamic>[];
      for (var i = 0; i < _continueWatchingBox.length; i++) {
        final key = _continueWatchingBox.keyAt(i);
        if (key is! String || !key.startsWith('EP_')) continue;
        final raw = _continueWatchingBox.get(key);
        if (raw is Map && raw['url'] == url) keysToDelete.add(key);
      }
      await _continueWatchingBox.deleteAll(keysToDelete);
    } finally {
      _invalidateContinueWatchingSnapshot();
      _continueWatchingWritesInFlight--;
    }
  }

  Future<void> clearAllContinueWatching() async {
    _continueWatchingWritesInFlight++;
    try {
      await _continueWatchingBox.clear();
    } finally {
      _invalidateContinueWatchingSnapshot();
      _continueWatchingWritesInFlight--;
    }
  }

  @visibleForTesting
  void Function()? debugContinueWatchingRowCopy;

  @visibleForTesting
  void Function()? debugContinueWatchingScan;

  @visibleForTesting
  void Function(int)? debugContinueWatchingSort;

  Map<String, dynamic> _copyContinueWatchingRow(Map<dynamic, dynamic> raw) {
    final copy = Map<String, dynamic>.unmodifiable(raw);
    assert(() {
      debugContinueWatchingRowCopy?.call();
      return true;
    }());
    return copy;
  }

  /// When a remote import needs one prior episode, a dirty large resume
  /// list need not be copied and sorted in full. The first matching row in
  /// the full descending timestamp sort is its unique highest timestamp
  /// match. Return null (fallback, not absence) for ambiguous ties or data
  /// requiring the original snapshot's validation/error ordering.
  /// [animeIdFromUrl] is the caller's pure, synchronous native ID decoder.
  ({Map<String, dynamic>? row})? tryReadContinueWatchingImportRow(
    String animeId, {
    required String? Function(String) animeIdFromUrl,
  }) {
    if (runtimeType != StorageService ||
        !_continueWatchingCacheDirty ||
        _continueWatchingImportProbed ||
        _continueWatchingWritesInFlight != 0 ||
        _continueWatchingBox.length < 240) {
      return null;
    }
    try {
      Map<dynamic, dynamic>? winner;
      var winnerTimestamp = 0;
      var tied = false;
      for (final entry in _historyRows(_continueWatchingBox)) {
        assert(() {
          debugContinueWatchingScan?.call();
          return true;
        }());
        final raw = entry.value;
        if (raw is! Map) continue;
        if (!_plainStorageMapTypes.contains(raw.runtimeType) ||
            (raw is! Map<String, dynamic> &&
                raw.keys.any((key) => key is! String))) {
          return null;
        }
        final timestamp = raw['timestamp'];
        final url = raw['url'];
        if (timestamp is! int? || url is! String?) return null;
        final rank = timestamp ?? 0;
        // A strictly older row cannot precede the already found match.
        // Still check every row's map keys and timestamp as the old sort did.
        if (winner != null && rank < winnerTimestamp) continue;
        if (animeIdFromUrl(url ?? '') != animeId) continue;
        if (winner == null || rank > winnerTimestamp) {
          winner = raw;
          winnerTimestamp = rank;
          tied = false;
        } else {
          tied = true;
        }
      }
      if (tied) return null;
      final row = winner == null ? null : _copyContinueWatchingRow(winner);
      // If this import proves unchanged, the next read should publish the
      // regular list, rather than rescan a still-dirty box indefinitely.
      // Real mutations reset this one-probe budget on invalidation.
      _continueWatchingImportProbed = true;
      return (row: row);
    } catch (_) {
      // The complete snapshot controls legacy decoder and URL failures.
      return null;
    }
  }

  List<Map<String, dynamic>> getContinueWatching() {
    if (!_continueWatchingCacheDirty && _cachedContinueWatching != null) {
      return _cachedContinueWatching!;
    }
    final items = <Map<String, dynamic>>[];
    for (final row in _historyRows(_continueWatchingBox)) {
      assert(() {
        debugContinueWatchingScan?.call();
        return true;
      }());
      final raw = row.value;
      if (raw is Map) items.add(_copyContinueWatchingRow(raw));
    }
    assert(() {
      debugContinueWatchingSort?.call(items.length);
      return true;
    }());
    items.sort(
      (a, b) => ((b['timestamp'] as int?) ?? 0).compareTo(
        (a['timestamp'] as int?) ?? 0,
      ),
    );
    final snapshot = ContinueWatchingStorageSnapshot._(items);
    _cachedContinueWatching = snapshot;
    _continueWatchingCacheDirty = false;
    return snapshot;
  }

  Future<void> markHistoryItemSynced(
    String url, {
    required String accountUid,
    required int syncedAt,
  }) async {
    final mainKey = _getKey(_canonicalMediaUrl(url));
    final raw = _historyBox.get(mainKey);
    if (raw is! Map) return;
    final entry = Map<String, dynamic>.from(raw);
    entry['animeWitcherSyncedUid'] = accountUid;
    entry['animeWitcherSyncedAt'] = syncedAt;
    await _historyBox.put(mainKey, entry);

    final lastEpisodeUrl = entry['lastEpisodeUrl'] as String?;
    if (lastEpisodeUrl != null && lastEpisodeUrl.isNotEmpty) {
      final episodeKey = 'EP_${_getKey(lastEpisodeUrl)}';
      final episodeRaw = _historyBox.get(episodeKey);
      if (episodeRaw is Map) {
        final episodeEntry = Map<String, dynamic>.from(episodeRaw);
        episodeEntry['animeWitcherSyncedUid'] = accountUid;
        episodeEntry['animeWitcherSyncedAt'] = syncedAt;
        await _historyBox.put(episodeKey, episodeEntry);
      }
    }
    _invalidateHistorySnapshot();
  }

  Future<void> removeFromHistory(String url) async {
    await _removeHistory(url);
  }

  /// Bulk selection is an exact media/scope edit. Legacy aliases for the same
  /// row can be removed together, but a conflicting owner or provider wins.
  Future<bool> removeSelectedHistory(
    MultimediaItem item, {
    required String? ownerUid,
  }) => _removeHistory(item.url, selected: item, ownerUid: ownerUid);

  Future<bool> _removeHistory(
    String url, {
    MultimediaItem? selected,
    String? ownerUid,
  }) async {
    final canonicalUrl = _canonicalMediaUrl(url);
    final providerScope = downloadProviderScopeV2(selected?.provider);
    final manga = selected?.contentType == MultimediaContentType.manga;
    final keysToDelete = <dynamic>{
      if (selected == null) ...{_getKey(url), _getKey(canonicalUrl)},
    };
    var foundVisibleRow = false;
    // Validate every matching alias, including episode rows, in Hive order
    // before the single delete. No positional seeks or awaits in the scan.
    for (final row in _historyRows(_historyBox, includeEpisodes: true)) {
      final key = row.key;
      final raw = row.value;
      if (raw is! Map || !_historyEntryMatchesUrl(raw, canonicalUrl)) continue;
      if (selected != null) {
        final owner = raw['animeWitcherSyncedUid']?.toString().trim();
        final type = MultimediaItem.parseContentType(
          (raw['type'] ?? raw['contentType'] ?? 'movie').toString(),
        );
        if ((owner != null && owner.isNotEmpty && owner != ownerUid) ||
            (type == MultimediaContentType.manga) != manga ||
            downloadProviderScopeV2(raw['provider']?.toString()) !=
                providerScope) {
          return false;
        }
        if (key is! String || !key.startsWith('EP_')) foundVisibleRow = true;
      }
      keysToDelete.add(key);
    }
    if (selected != null && !foundVisibleRow) return false;
    await _historyBox.deleteAll(keysToDelete);
    _invalidateHistorySnapshot();
    return true;
  }

  Future<void> updateHistoryItemTimestampAndPosition(
    String url,
    String? lastEpisodeUrl,
    int timestamp,
    int position,
  ) => _updateHistoryItem(
    _canonicalMediaUrl(url),
    lastEpisodeUrl,
    timestamp,
    position,
  );

  /// Applies a contiguous group of known Recently Watched rows in cloud
  /// order. Only legacy keys are indexed, and the lookup lives for this
  /// group, not for the lifetime of the history box.
  Future<void> syncKnownRecentHistoryRows(
    List<RecentHistoryUpdate> updates, {
    required String accountUid,
    required bool Function() isCurrent,
  }) async {
    if (updates.isEmpty || !isCurrent()) return;
    Map<String, List<dynamic>>? aliases;
    // Normal writes only add canonical/episode keys. If a raw box writer
    // adds an alias while this group is committing, rebuild before the next
    // row. Existing indexed entries are also revalidated at the point of use.
    final changes = updates.length < 2
        ? null
        : _historyBox.watch().listen((event) {
            final value = event.value;
            if (!event.deleted &&
                value is Map &&
                _legacyHistoryUrl(event.key, value) != null) {
              aliases = null;
            }
          });
    try {
      for (final update in updates) {
        if (!isCurrent()) return;
        final url = _canonicalMediaUrl(update.url);
        if (changes != null) aliases ??= _indexLegacyHistoryKeys();
        await _updateHistoryItem(
          url,
          update.episodeUrl,
          update.timestamp,
          update.position,
          aliasKeys: aliases == null ? null : aliases![url] ?? const [],
        );
        if (!isCurrent()) return;
        await markHistoryItemSynced(
          url,
          accountUid: accountUid,
          syncedAt: update.timestamp,
        );
      }
    } finally {
      await changes?.cancel();
    }
  }

  String? _legacyHistoryUrl(dynamic key, Map<dynamic, dynamic> entry) {
    if (key is String && key.startsWith('EP_')) return null;
    final rawUrl = (entry['url'] ?? '').toString();
    if (rawUrl.isEmpty) return null;
    final canonicalUrl = _canonicalMediaUrl(rawUrl);
    return key == _getKey(canonicalUrl) ? null : canonicalUrl;
  }

  Map<String, List<dynamic>> _indexLegacyHistoryKeys() {
    final aliases = <String, List<dynamic>>{};
    for (final entry in _historyRows(_historyBox)) {
      final key = entry.key;
      final row = entry.value;
      if (row is! Map) continue;
      final url = _legacyHistoryUrl(key, row);
      if (url != null) (aliases[url] ??= []).add(key);
    }
    return aliases;
  }

  Future<void> _updateHistoryItem(
    String canonicalUrl,
    String? lastEpisodeUrl,
    int timestamp,
    int position, {
    List<dynamic>? aliasKeys,
  }) async {
    final mainKey = _getKey(canonicalUrl);
    Map<dynamic, dynamic>? latestAlias;
    var latestTimestamp = -1;
    final staleMainKeys = <dynamic>[];
    if (aliasKeys != null) {
      for (final key in aliasKeys) {
        final raw = _historyBox.get(key);
        if (raw is! Map || !_historyEntryMatchesUrl(raw, canonicalUrl)) {
          continue;
        }
        staleMainKeys.add(key);
        final timestamp = _historyTimestamp(raw);
        if (latestAlias == null || timestamp > latestTimestamp) {
          latestAlias = raw;
          latestTimestamp = timestamp;
        }
      }
    }
    final entry =
        _historyBox.get(mainKey) ??
        (aliasKeys == null
            ? _latestHistoryMainEntry(canonicalUrl)
            : latestAlias);
    if (entry is Map) {
      final updatedEntry = Map<String, dynamic>.from(entry);
      updatedEntry['url'] = canonicalUrl;
      updatedEntry['timestamp'] = timestamp;
      updatedEntry['position'] = position;

      if (aliasKeys == null) {
        for (var i = 0; i < _historyBox.length; i++) {
          final key = _historyBox.keyAt(i);
          if (key == mainKey || (key is String && key.startsWith('EP_'))) {
            continue;
          }
          final raw = _historyBox.getAt(i);
          if (raw is Map && _historyEntryMatchesUrl(raw, canonicalUrl)) {
            staleMainKeys.add(key);
          }
        }
      }
      if (staleMainKeys.isNotEmpty) {
        await _historyBox.deleteAll(staleMainKeys);
      }
      await _historyBox.put(mainKey, updatedEntry);

      if (lastEpisodeUrl != null) {
        final episodeKey = "EP_${_getKey(lastEpisodeUrl)}";
        final epEntry = _historyBox.get(episodeKey);
        if (epEntry != null) {
          final updatedEpEntry = Map<String, dynamic>.from(epEntry as Map);
          updatedEpEntry['url'] = canonicalUrl;
          updatedEpEntry['timestamp'] = timestamp;
          updatedEpEntry['position'] = position;
          await _historyBox.put(episodeKey, updatedEpEntry);
        }
      }
      _invalidateHistorySnapshot();
    }
  }

  Future<void> clearAllHistory() async {
    await _historyBox.clear();
    _invalidateHistorySnapshot();
  }

  List<Map<String, dynamic>> getWatchHistory() {
    if (!_historyCacheDirty && _cachedHistory != null) {
      return _cachedHistory!;
    }

    final newestByAnime = <String, Map<String, dynamic>>{};
    for (final row in _historyRows(_historyBox)) {
      final key = row.key;
      final raw = row.value;
      if (raw is! Map) continue;
      final map = Map<String, dynamic>.from(raw);
      final rawUrl = (map['url'] ?? '').toString();
      final canonicalUrl = _canonicalMediaUrl(rawUrl);
      if (canonicalUrl.isNotEmpty) map['url'] = canonicalUrl;
      final identity = canonicalUrl.isEmpty
          ? 'legacy-history-${key.toString()}'
          : canonicalUrl;
      final previous = newestByAnime[identity];
      if (previous == null ||
          _historyTimestamp(map) > _historyTimestamp(previous)) {
        newestByAnime[identity] = map;
      }
    }
    final items = newestByAnime.values.toList(growable: false);
    // Sort by timestamp descending (newest first)
    items.sort((a, b) => _historyTimestamp(b).compareTo(_historyTimestamp(a)));

    _cachedHistory = items;
    _historyCacheDirty = false;
    return items;
  }

  Map<dynamic, dynamic>? _playbackEntry(String key) {
    final continueRaw = _continueWatchingBox.get(key);
    if (continueRaw is Map) return continueRaw;
    final historyRaw = _historyBox.get(key);
    if (historyRaw is Map) return historyRaw;
    return null;
  }

  int getPosition(String url) {
    final main = _playbackEntry(_getKey(url));
    if (main != null) return (main['position'] as int?) ?? 0;
    final episode = _playbackEntry('EP_${_getKey(url)}');
    return (episode?['position'] as int?) ?? 0;
  }

  Map<dynamic, dynamic>? _episodePlaybackEntry(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) {
    final exact = _playbackEntry('EP_${_getKey(epUrl)}');
    if (exact != null) return exact;
    if (mainUrl != null && season != null && episode != null) {
      final main = _playbackEntry(_getKey(mainUrl));
      if (main != null && main['season'] == season && main['episode'] == episode) {
        return main;
      }
    }
    return null;
  }

  int getEpisodePosition(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => (_episodePlaybackEntry(
    epUrl,
    mainUrl: mainUrl,
    season: season,
    episode: episode,
  )?['position'] as int?) ?? 0;

  ({int position, int duration}) getEpisodeTimeline(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) {
    final entry = _episodePlaybackEntry(
      epUrl,
      mainUrl: mainUrl,
      season: season,
      episode: episode,
    );
    return (
      position: (entry?['position'] as int?) ?? 0,
      duration: (entry?['duration'] as int?) ?? 0,
    );
  }

  int getDuration(String url) {
    final main = _playbackEntry(_getKey(url));
    if (main != null) return (main['duration'] as int?) ?? 0;
    final episode = _playbackEntry('EP_${_getKey(url)}');
    return (episode?['duration'] as int?) ?? 0;
  }

  int getEpisodeDuration(
    String epUrl, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => (_episodePlaybackEntry(
    epUrl,
    mainUrl: mainUrl,
    season: season,
    episode: episode,
  )?['duration'] as int?) ?? 0;

  String? getLastStreamUrl(String url) {
    return _playbackEntry(_getKey(url))?['lastStreamUrl'] as String?;
  }

  String? getLastEpisodeUrl(String url) {
    return _playbackEntry(_getKey(url))?['lastEpisodeUrl'] as String?;
  }

  Future<void> clearPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.clear();

      // Delete Hive Boxes (Library, History, Settings, Extensions)
      try {
        if (_libraryBox.isOpen) await _libraryBox.close();
        await Hive.deleteBoxFromDisk(kLibraryBox);
      } catch (e) {
        if (kDebugMode) debugPrint('Error deleting library box: $e');
      }
      try {
        if (_settingsBox.isOpen) await _settingsBox.close();
        await Hive.deleteBoxFromDisk(kSettingsBox);
      } catch (e) {
        if (kDebugMode) debugPrint('Error deleting settings box: $e');
      }
      try {
        if (_historyBox.isOpen) await _historyBox.close();
        await Hive.deleteBoxFromDisk(kHistoryBox);
      } catch (e) {
        if (kDebugMode) debugPrint('Error deleting history box: $e');
      }
      try {
        if (_continueWatchingBox.isOpen) await _continueWatchingBox.close();
        await Hive.deleteBoxFromDisk(kContinueWatchingBox);
      } catch (e) {
        if (kDebugMode) debugPrint('Error deleting continue watching box: $e');
      }
      try {
        // Hive deletes closed boxes directly and also closes a box if it
        // was independently opened. Reset must still remove legacy data.
        await Hive.deleteBoxFromDisk(kExtensionsBox);
      } catch (e) {
        if (kDebugMode) debugPrint('Error deleting extensions box: $e');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Error clearing preferences: $e');
    }
  }

  Future<void> saveDownloadMetadata(
    String taskId,
    MultimediaItem item, {
    Episode? episode,
    String? trackingUrl,
    String? filePath,
    String? logicalId,
    Map<String, dynamic>? taskSnapshot,
    bool? queueWaiting,
    bool? userPaused,
    double? lastProgress,
    int? lastExpectedBytes,
  }) async {
    await _downloadMetadata('hive.put', [
      taskId,
      {
        'item': item.toJson(),
        'episode': episode?.toJson(),
        'timestamp': DateTime.now().millisecondsSinceEpoch,
        if (trackingUrl != null && trackingUrl.isNotEmpty)
          'trackingUrl': trackingUrl,
        if (filePath != null && filePath.isNotEmpty) 'filePath': filePath,
        if (logicalId != null && logicalId.trim().isNotEmpty)
          'logicalId': logicalId.trim(),
        if (taskSnapshot != null)
          'taskSnapshot': Map<String, dynamic>.from(taskSnapshot),
        if (queueWaiting != null)
          kDownloadQueueWaitingMetadataKey: queueWaiting,
        if (userPaused != null) kDownloadUserPausedMetadataKey: userPaused,
        if (lastProgress != null)
          kDownloadLastProgressMetadataKey: lastProgress,
        if (lastExpectedBytes != null)
          kDownloadLastExpectedBytesMetadataKey: lastExpectedBytes,
      },
    ]);
  }

  Future<void> patchDownloadMetadata(
    String taskId, {
    String? trackingUrl,
    String? filePath,
    String? logicalId,
    Map<String, dynamic>? taskSnapshot,
    bool? queueWaiting,
    bool? userPaused,
    double? lastProgress,
    int? lastExpectedBytes,
  }) async {
    final map = <String, dynamic>{};
    if (trackingUrl != null && trackingUrl.isNotEmpty) {
      map['trackingUrl'] = trackingUrl;
    }
    if (filePath != null && filePath.isNotEmpty) {
      map['filePath'] = filePath;
    }
    if (logicalId != null && logicalId.trim().isNotEmpty) {
      map['logicalId'] = logicalId.trim();
    }
    if (taskSnapshot != null) {
      map['taskSnapshot'] = Map<String, dynamic>.from(taskSnapshot);
    }
    if (queueWaiting != null) {
      map[kDownloadQueueWaitingMetadataKey] = queueWaiting;
    }
    if (userPaused != null) {
      map[kDownloadUserPausedMetadataKey] = userPaused;
    }
    if (lastProgress != null) {
      map[kDownloadLastProgressMetadataKey] = lastProgress.clamp(0.0, 1.0);
    }
    if (lastExpectedBytes != null) {
      map[kDownloadLastExpectedBytesMetadataKey] = lastExpectedBytes;
    }
    await _downloadMetadata('hive.patch', [taskId, map]);
  }

  Future<Map<String, dynamic>?> getDownloadMetadata(String taskId) async {
    final data = await _downloadMetadata('hive.get', [taskId]);
    if (data == null) return null;
    return Map<String, dynamic>.from(data as Map);
  }

  Future<Map<String, Map<String, dynamic>>> getAllDownloadMetadata() async {
    // The isolate message already owns a detached typed map, including its
    // nested values. Do not copy every row a second time on the UI isolate.
    return await _downloadMetadata('hive.metadataRows', [])
        as Map<String, Map<String, dynamic>>;
  }

  Future<void> removeDownloadMetadata(String taskId) async {
    await _downloadMetadata('hive.delete', [taskId]);
  }

  Future<bool> removeDownloadMetadataIfUnchanged(
    String taskId,
    Map<String, dynamic> expected,
  ) async {
    return await _downloadMetadata('hive.deleteIfUnchanged', [taskId, expected])
        as bool;
  }

  Future<void> deleteAllData() async {
    try {
      // Delete Extensions Folder (Application Support)
      final supportDir = await getApplicationSupportDirectory();
      final extDir = Directory('${supportDir.path}/extensions');
      if (await extDir.exists()) {
        await extDir.delete(recursive: true);
      }

      // The public mapping database lives in Application Support, not the
      // eager settings or image cache. A full reset removes it too.
      try {
        await clearProcessAniMapCache(supportDir);
      } catch (_) {
        // Failure clearing optional metadata must not block the reset.
      }
      // Clear preferences and local databases.
      await clearPreferences();

      try {
        await _downloadMetadata('hive.deleteBox', []);
      } catch (_) {}

      // The OS temp root can be shared with other apps (Windows).
      await clearImageVideoCache();
    } catch (e) {
      if (kDebugMode) debugPrint('Error deleting data: $e');
    }
  }

  // A successful store barrier establishes that the manager's own opening
  // future resolved. Retain only its identity, not any cache rows or sizes.
  final _readyCacheIndexes = Expando<({
    CacheInfoRepository repo,
    Object store,
    Completer<bool> ready,
  })>();

  @visibleForTesting
  void Function(String cacheKey, bool storeBarrier)? debugCacheIndexScan;

  static Completer<bool>? _cacheIndexReadiness(CacheInfoRepository repo) {
    // In flutter_cache_manager 3.5, these exact implementations complete
    // openCompleter only on successful open and replace it after close.
    if (repo is CacheObjectProvider && repo.runtimeType == CacheObjectProvider) {
      return repo.openConnections > 0 ? repo.openCompleter : null;
    }
    if (repo is JsonCacheInfoRepository &&
        repo.runtimeType == JsonCacheInfoRepository) {
      return repo.openConnections > 0 ? repo.openCompleter : null;
    }
    return null;
  }

  static Future<bool> _completedCacheIndexReady(Completer<bool>? ready) async {
    // Never await an unfinished repository completer: a failed open can
    // leave it incomplete. The original CacheStore future handles that.
    if (ready == null || !ready.isCompleted) return false;
    try {
      return await ready.future;
    } catch (_) {
      return false;
    }
  }

  // Check synchronously in the caller, after awaiting the completed future
  // and immediately before the indexed operation; close/reopen replaces it.
  static bool _sameCacheIndex(
    CacheManager manager,
    CacheInfoRepository repo,
    Object store,
    Completer<bool>? ready,
  ) => identical(manager.config.repo, repo) &&
      identical(manager.store, store) &&
      identical(_cacheIndexReadiness(repo), ready) &&
      (repo is! CacheObjectProvider || repo.db?.isOpen == true);

  Future<List<CacheObject>> _readIndexedCacheObjects(CacheManager manager) async {
    final repo = manager.config.repo;
    final store = manager.store;
    final ready = _cacheIndexReadiness(repo);
    final known = _readyCacheIndexes[manager];
    final reuse = known != null &&
        identical(known.repo, repo) &&
        identical(known.store, store) &&
        identical(known.ready, ready) &&
        await _completedCacheIndexReady(ready) &&
        _sameCacheIndex(manager, repo, store, ready);
    if (!reuse) {
      _readyCacheIndexes[manager] = null;
      // Cold, unknown or reopened repositories keep the existing manager
      // barrier. It also preserves failures of the store's initial open.
      assert(() {
        debugCacheIndexScan?.call(manager.config.cacheKey, true);
        return true;
      }());
      await store.getCacheSize();
    }
    final indexedRepo = manager.config.repo;
    try {
      assert(() {
        debugCacheIndexScan?.call(manager.config.cacheKey, false);
        return true;
      }());
      final indexed = await indexedRepo.getAllObjects();
      if (!reuse &&
          ready != null &&
          identical(indexedRepo, repo) &&
          await _completedCacheIndexReady(ready) &&
          _sameCacheIndex(manager, repo, store, ready)) {
        _readyCacheIndexes[manager] = (repo: repo, store: store, ready: ready);
      }
      return indexed;
    } catch (_) {
      _readyCacheIndexes[manager] = null;
      rethrow;
    }
  }

  @visibleForTesting
  Future<List<CacheObject>> debugReadIndexedCacheObjects(CacheManager manager) =>
      _readIndexedCacheObjects(manager);

  Future<ScopedCacheFiles> _imageVideoCacheFiles() async {
    final files = <File>[];
    final directories = <Directory>[];
    final temp = Directory(
      await (await getTemporaryDirectory()).resolveSymbolicLinks(),
    );
    for (final manager in [DefaultCacheManager(), posterCacheManager]) {
      final directory = Directory(p.join(temp.path, manager.config.cacheKey));
      directories.add(directory);
      // Read the currently indexed media, without opening another repository
      // connection or counting the shared generic cache directory.
      final indexed = await _readIndexedCacheObjects(manager);
      for (final entry in indexed) {
        final name = entry.relativePath;
        if (name.isEmpty ||
            p.isAbsolute(name) ||
            name == '.' ||
            name == '..' ||
            p.basename(name) != name ||
            name.contains('\\')) {
          throw FileSystemException('Invalid indexed cache filename', name);
        }
        files.add(File(p.join(directory.path, name)));
      }
    }
    return ScopedCacheFiles(
      trackedFiles: files,
      trackedDirectories: directories,
      ownedDirectories: [
        Directory(p.join(temp.path, 'manga_reader_chapter_cache')),
      ],
    );
  }

  Future<int> computeImageVideoCacheBytes() async {
    if (kIsWeb) return 0;
    return (await _imageVideoCacheFiles()).bytes();
  }

  Future<void> clearImageVideoCache() async {
    if (kIsWeb) return;
    final snapshot = await _imageVideoCacheFiles();
    // Delete only indexed media and the app-owned reader cache. Unrelated temp
    // files, downloads and ambiguous orphan files are deliberately untouched.
    await snapshot.clear();
    // Leave disk-index rows to the cache manager's missing-file/expiry cleanup.
    // Deleting snapshot IDs here could erase a refreshed row and orphan its new
    // file. Missing files contribute zero bytes to our counter.
    for (final manager in [DefaultCacheManager(), posterCacheManager]) {
      manager.store.emptyMemoryCache();
    }
    PaintingBinding.instance.imageCache.clear();
    // Preserve live-image tracking: removing it cannot release mounted images
    // and may cause duplicate decodes. New requests may refill the disk cache.
    // Clearing disk cache is not a promise to reduce the process RSS to zero.
  }
}
