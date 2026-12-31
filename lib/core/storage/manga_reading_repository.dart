import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../account/account_providers.dart';
import 'storage_service.dart';

typedef MangaCloudReadLookup = bool Function(String mangaId, String chapterId);
typedef MangaCloudReadSync = Future<void> Function(
  String mangaId,
  Iterable<String> chapterIds,
  bool read,
);

final class MangaReadingProgress {
  const MangaReadingProgress({
    required this.mangaId,
    required this.chapterId,
    required this.pageIndex,
    required this.pageCount,
    required this.updatedAt,
    this.isRead = false,
    this.isBookmarked = false,
  });

  final String mangaId;
  final String chapterId;
  final int pageIndex;
  final int pageCount;
  final int updatedAt;
  final bool isRead;
  final bool isBookmarked;

  int get pagesRead {
    if (pageCount <= 0) return 0;
    if (isRead) return pageCount;
    return (pageIndex + 1).clamp(0, pageCount).toInt();
  }

  MangaReadingProgress copyWith({
    int? pageIndex,
    int? pageCount,
    int? updatedAt,
    bool? isRead,
    bool? isBookmarked,
  }) {
    return MangaReadingProgress(
      mangaId: mangaId,
      chapterId: chapterId,
      pageIndex: pageIndex ?? this.pageIndex,
      pageCount: pageCount ?? this.pageCount,
      updatedAt: updatedAt ?? this.updatedAt,
      isRead: isRead ?? this.isRead,
      isBookmarked: isBookmarked ?? this.isBookmarked,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'mangaId': mangaId,
    'chapterId': chapterId,
    'pageIndex': pageIndex,
    'pageCount': pageCount,
    'updatedAt': updatedAt,
    'isRead': isRead,
    'isBookmarked': isBookmarked,
  };

  factory MangaReadingProgress.fromJson(Map<String, Object?> json) {
    int readInt(String key) {
      final raw = json[key];
      // Native integers already round-trip through their decimal string.
      // Keep legacy coercion (and web's numeric representation) unchanged.
      if (!kIsWeb && raw is int) return raw;
      return int.tryParse(raw?.toString() ?? '') ?? 0;
    }

    return MangaReadingProgress(
      mangaId: json['mangaId']?.toString().trim() ?? '',
      chapterId: json['chapterId']?.toString().trim() ?? '',
      pageIndex: readInt('pageIndex'),
      pageCount: readInt('pageCount'),
      updatedAt: readInt('updatedAt'),
      isRead: json['isRead'] == true,
      isBookmarked: json['isBookmarked'] == true,
    );
  }
}

class MangaReadingRepository {
  MangaReadingRepository(
    this._storage, {
    MangaCloudReadLookup? isCloudRead,
    MangaCloudReadSync? syncReadStates,
    MangaCloudReadSync? enqueueReadStates,
    void Function()? onChanged,
    JsonDecoder localDecoder = const JsonDecoder(),
  }) : _isCloudRead = isCloudRead,
       _syncReadStates = syncReadStates,
       _enqueueReadStates = enqueueReadStates,
       _onChanged = onChanged,
       _localDecoder = localDecoder;

  final StorageService _storage;
  final MangaCloudReadLookup? _isCloudRead;
  final MangaCloudReadSync? _syncReadStates;
  final MangaCloudReadSync? _enqueueReadStates;
  final void Function()? _onChanged;
  final JsonDecoder _localDecoder;

  // Only remember one normalized storage key. Saving another page of the
  // same chapter still reads and writes fresh storage as before.
  String? _lastMangaId;
  String _lastKeyPrefix = '';
  String? _lastChapterId;
  String _lastChapterKey = '';

  String _hash(String value) =>
      md5.convert(utf8.encode(value.trim())).toString();

  String _key(String mangaId, String chapterId) {
    if (_lastMangaId != mangaId) {
      _lastKeyPrefix = 'manga_progress:${_hash(mangaId)}:';
      _lastMangaId = mangaId;
      _lastChapterId = null;
    }
    if (chapterId == _lastChapterId) return _lastChapterKey;
    final key = '$_lastKeyPrefix${_hash(chapterId)}';
    _lastChapterId = chapterId;
    return _lastChapterKey = key;
  }

  // Chapter rows revisit a short viewport. Keep only a few successfully
  // decoded local values, never the storage keys or an account decision.
  static const _recentLocalLimit = 24;
  static const _recentLocalMaxRawLength = 2048;
  final _recentLocal = <String, MangaReadingProgress>{};

  // The unread filter visits more chapters than the visible progress model
  // cache. Retain only validated local flags and their exact stored text,
  // bounded both by entry count and by the aggregate key/text length.
  static const _readFlagLimit = 256;
  static const _readFlagCodeUnitBudget = 64 * 1024;
  static final _plainJsonMapType = <String, dynamic>{}.runtimeType;
  final _readFlags = <String, ({String raw, bool isRead})>{};
  int _readFlagCodeUnits = 0;

  @visibleForTesting
  ({int rows, int codeUnits}) get debugLocalReadFlagCacheSize => (
    rows: _readFlags.length,
    codeUnits: _readFlags.entries.fold<int>(
      0,
      (sum, entry) => sum + entry.key.length + entry.value.raw.length,
    ),
  );

  void _forgetReadFlag(String key) {
    final previous = _readFlags.remove(key);
    if (previous != null) {
      _readFlagCodeUnits -= key.length + previous.raw.length;
    }
  }

  void _rememberReadFlag(String key, String raw, bool isRead) {
    final weight = key.length + raw.length;
    if (weight > _readFlagCodeUnitBudget) return;
    _forgetReadFlag(key);
    while (_readFlags.length >= _readFlagLimit ||
        _readFlagCodeUnits + weight > _readFlagCodeUnitBudget) {
      _forgetReadFlag(_readFlags.keys.first);
    }
    _readFlags[key] = (raw: raw, isRead: isRead);
    _readFlagCodeUnits += weight;
  }

  // Only this app's standard, normalized writer shape is eligible. Legacy
  // coercion, unusual decoder maps and failed validation keep the old path.
  bool _isTypedReadFlagRow(
    Map<dynamic, dynamic> row,
    String mangaId,
    String chapterId,
  ) {
    if (row.runtimeType != _plainJsonMapType || row.length != 7) return false;
    final storedMangaId = row['mangaId'];
    final storedChapterId = row['chapterId'];
    final pageIndex = row['pageIndex'];
    final pageCount = row['pageCount'];
    return storedMangaId is String &&
        storedMangaId.trim().isNotEmpty &&
        storedMangaId.trim() == mangaId.trim() &&
        storedChapterId is String &&
        storedChapterId.trim().isNotEmpty &&
        storedChapterId.trim() == chapterId.trim() &&
        pageIndex is int &&
        pageCount is int &&
        pageCount >= 0 &&
        pageIndex >= 0 &&
        pageIndex <= (pageCount == 0 ? 0 : pageCount - 1) &&
        row['updatedAt'] is int &&
        row['isRead'] is bool &&
        row['isBookmarked'] is bool;
  }

  MangaReadingProgress? _local(
    String mangaId,
    String chapterId, {
    bool reuseDecoded = false,
  }) {
    final raw = _storage.getString(_key(mangaId, chapterId));
    if (raw == null) return null;
    final cacheable = reuseDecoded && raw.length <= _recentLocalMaxRawLength;
    if (cacheable) {
      final cached = _recentLocal[raw];
      if (cached != null) return cached;
    }
    if (raw.trim().isEmpty) return null;
    try {
      final decoded = _localDecoder.convert(raw);
      if (decoded is! Map) return null;
      final progress = MangaReadingProgress.fromJson(
        // The default decoder owns these fresh JSON fields. Hydration only
        // reads scalars; a second map is unnecessary. Revivers and custom
        // decoders still need the original defensive snapshot.
        identical(_localDecoder, const JsonDecoder()) &&
                decoded is Map<String, dynamic>
            ? decoded
            : Map<String, Object?>.from(decoded),
      );
      if (progress.mangaId.isEmpty || progress.chapterId.isEmpty) return null;
      if (cacheable) {
        if (_recentLocal.length >= _recentLocalLimit) {
          _recentLocal.remove(_recentLocal.keys.first);
        }
        _recentLocal[raw] = progress;
      }
      return progress;
    } catch (_) {
      return null;
    }
  }

  /// Use the merged read flag without loading local progress when cloud
  /// membership already confirms completion.
  bool isChapterRead(String mangaId, String chapterId) =>
      (_isCloudRead?.call(mangaId, chapterId) ?? false) ||
      _localReadFlag(mangaId, chapterId);

  bool _localReadFlag(String mangaId, String chapterId) {
    final key = _key(mangaId, chapterId);
    final raw = _storage.getString(key);
    var flag = _readFlags[key];
    if (flag != null && flag.raw != raw) {
      _forgetReadFlag(key);
      flag = null;
    }
    if (raw == null) return false;
    if (raw.length <= _recentLocalMaxRawLength) {
      final cached = _recentLocal[raw];
      if (cached != null) return cached.isRead;
      if (flag != null) return flag.isRead;
    }
    if (raw.trim().isEmpty) return false;
    try {
      final decoded = _localDecoder.convert(raw);
      if (decoded is! Map) return false;
      if (raw.length <= _recentLocalMaxRawLength &&
          _isTypedReadFlagRow(decoded, mangaId, chapterId)) {
        final isRead = decoded['isRead'] == true;
        _rememberReadFlag(key, raw, isRead);
        return isRead;
      }
      if (decoded['isRead'] != true) return false;

      // Range badges and the unread filter do not need a page position,
      // timestamp or bookmark. For our own stored shape, validate the ID
      // fields without copying the map or constructing a progress record.
      final storedMangaId = decoded['mangaId'];
      final storedChapterId = decoded['chapterId'];
      if (storedMangaId is String &&
          storedChapterId is String &&
          decoded['pageIndex'] is int &&
          decoded['pageCount'] is int &&
          decoded['updatedAt'] is int) {
        return storedMangaId.trim().isNotEmpty &&
            storedChapterId.trim().isNotEmpty;
      }

      // Legacy values still use the full decoder's coercion and validation.
      final progress = MangaReadingProgress.fromJson(
        Map<String, Object?>.from(decoded),
      );
      return progress.mangaId.isNotEmpty && progress.chapterId.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// The Details button only needs to know whether a chapter is done or
  /// part-read. A current cloud completion needs no local lookup or merge.
  ({bool isRead, bool partRead}) resumeState(String mangaId, String chapterId) {
    if (_isCloudRead?.call(mangaId, chapterId) ?? false) {
      return const (isRead: true, partRead: false);
    }
    final local = _local(mangaId, chapterId, reuseDecoded: true);
    if (local == null) return const (isRead: false, partRead: false);
    if (local.isRead) return const (isRead: true, partRead: false);
    final pagesRead = local.pagesRead;
    return (
      isRead: false,
      partRead: pagesRead > 0 && pagesRead < local.pageCount,
    );
  }

  MangaReadingProgress? get(String mangaId, String chapterId) {
    final local = _local(mangaId, chapterId, reuseDecoded: true);
    final cloudRead = _isCloudRead?.call(mangaId, chapterId) ?? false;
    if (!cloudRead) return local;

    if (local == null) {
      return MangaReadingProgress(
        mangaId: mangaId,
        chapterId: chapterId,
        pageIndex: 0,
        pageCount: 0,
        updatedAt: 0,
        isRead: true,
      );
    }
    if (local.isRead) return local;
    return local.copyWith(
      isRead: true,
      pageIndex: local.pageCount > 0 ? local.pageCount - 1 : local.pageIndex,
    );
  }

  MangaReadingProgress _normalize(MangaReadingProgress progress) {
    final pageCount = progress.pageCount < 0 ? 0 : progress.pageCount;
    final maxPage = pageCount <= 0 ? 0 : pageCount - 1;
    final pageIndex = progress.pageIndex.clamp(0, maxPage).toInt();
    // The final progress model is immutable and this private result is only
    // serialized or read for scalar sync fields. Normal native checkpoints
    // need no second model. Keep the old clamp/copy for changed values and
    // for the web's numeric representation.
    if (!kIsWeb &&
        pageIndex == progress.pageIndex &&
        pageCount == progress.pageCount) {
      return progress;
    }
    return progress.copyWith(pageIndex: pageIndex, pageCount: pageCount);
  }

  Future<void> _write(MangaReadingProgress progress) async {
    final key = _key(progress.mangaId, progress.chapterId);
    await _storage.setString(key, jsonEncode(progress.toJson()));
    _forgetReadFlag(key);
  }

  Future<void> _sync(
    String mangaId,
    Iterable<String> chapterIds,
    bool read, {
    bool enqueueOnly = false,
  }) async {
    final callback = enqueueOnly
        ? _enqueueReadStates ?? _syncReadStates
        : _syncReadStates;
    if (callback == null) return;
    try {
      await callback(mangaId, chapterIds, read);
    } catch (_) {
      // The AnimeWitcher account service keeps a durable pending mutation.
      // Local reading progress remains immediately usable while offline.
    }
  }

  Future<void> save(MangaReadingProgress progress) async {
    // The prior row is needed only for its local completion bit. Always
    // re-read its raw storage value; a previously decoded identical row
    // (for example markRead's current chapter) need not be parsed again.
    final previousRead = _localReadFlag(progress.mangaId, progress.chapterId);
    final cloudRead =
        _isCloudRead?.call(progress.mangaId, progress.chapterId) ?? false;
    final normalized = _normalize(progress);
    await _write(normalized);
    _onChanged?.call();

    if (normalized.isRead && !previousRead && !cloudRead) {
      await _sync(
        normalized.mangaId,
        <String>[normalized.chapterId],
        true,
        // Wait for the local progress and account outbox, not the network.
        // Explicit bulk edits retain their remote completion.
        enqueueOnly: true,
      );
    }
  }

  Future<bool> toggleBookmark(String mangaId, String chapterId) async {
    final current = get(mangaId, chapterId);
    final next = !(current?.isBookmarked ?? false);
    final now = DateTime.now().millisecondsSinceEpoch;
    await save(
      current?.copyWith(
            isBookmarked: next,
            updatedAt: now,
          ) ??
          MangaReadingProgress(
            mangaId: mangaId,
            chapterId: chapterId,
            pageIndex: 0,
            pageCount: 0,
            updatedAt: now,
            isBookmarked: next,
          ),
    );
    return next;
  }

  Future<bool> toggleRead(
    String mangaId,
    String chapterId, {
    int pageCount = 1,
  }) async {
    final current = get(mangaId, chapterId);
    final next = !(current?.isRead ?? false);
    if (next) {
      await markRead(mangaId, chapterId, pageCount: pageCount);
    } else {
      await setReadStates(mangaId, <String>[chapterId], read: false);
    }
    return next;
  }

  Future<void> markRead(
    String mangaId,
    String chapterId, {
    int pageCount = 1,
  }) async {
    final current = _local(mangaId, chapterId, reuseDecoded: true);
    final count = current == null || current.pageCount <= 0
        ? pageCount.clamp(1, 1 << 30).toInt()
        : current.pageCount;
    await save(
      current?.copyWith(
            pageIndex: count - 1,
            pageCount: count,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
            isRead: true,
          ) ??
          MangaReadingProgress(
            mangaId: mangaId,
            chapterId: chapterId,
            pageIndex: count - 1,
            pageCount: count,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
            isRead: true,
          ),
    );
  }

  Future<void> setReadStates(
    String mangaId,
    Iterable<String> chapterIds, {
    required bool read,
  }) async {
    final ids = chapterIds
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (mangaId.trim().isEmpty || ids.isEmpty) return;

    final now = DateTime.now().millisecondsSinceEpoch;
    for (final chapterId in ids) {
      final current = _local(mangaId, chapterId);
      final count = current?.pageCount ?? 0;
      final next = current?.copyWith(
            pageIndex: read && count > 0 ? count - 1 : 0,
            pageCount: read ? count : 0,
            updatedAt: now,
            isRead: read,
          ) ??
          MangaReadingProgress(
            mangaId: mangaId,
            chapterId: chapterId,
            pageIndex: 0,
            pageCount: 0,
            updatedAt: now,
            isRead: read,
          );
      await _write(_normalize(next));
    }
    _onChanged?.call();
    await _sync(mangaId, ids, read);
  }
}

final mangaReadingRevisionProvider =
    NotifierProvider<MangaReadingRevision, int>(MangaReadingRevision.new);

class MangaReadingRevision extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

final mangaReadingRepositoryProvider = Provider<MangaReadingRepository>((ref) {
  ref.watch(accountDataRevisionProvider);
  Future<void> writeCloudReadStates(
    String mangaId,
    Iterable<String> chapterIds,
    bool read, {
    bool waitForRemoteAck = true,
  }) async {
    final service = ref.read(animeWitcherAccountServiceProvider);
    if (!service.isSignedIn) return;
    await service.setMangaChaptersWatched(
      mangaId: mangaId,
      chapterIds: chapterIds,
      watched: read,
      waitForRemoteAck: waitForRemoteAck,
    );
  }

  return MangaReadingRepository(
    ref.watch(storageServiceProvider),
    isCloudRead: (mangaId, chapterId) {
      try {
        return ref
            .read(animeWitcherAccountServiceProvider)
            .isMangaChapterWatchedCached(mangaId, chapterId);
      } catch (_) {
        return false;
      }
    },
    syncReadStates: writeCloudReadStates,
    enqueueReadStates: (mangaId, chapterIds, read) => writeCloudReadStates(
      mangaId,
      chapterIds,
      read,
      waitForRemoteAck: false,
    ),
    onChanged: () => ref.read(mangaReadingRevisionProvider.notifier).bump(),
  );
});
