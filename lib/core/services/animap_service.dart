import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../storage/application_support.dart';

/// The legacy AniMap export types TMDB identifiers, but its TVDB aliases are
/// untyped. Never infer movie/series identity from an untyped number.
enum AniMapMediaType { tv, movie }

final class AniMapTmdbTarget {
  const AniMapTmdbTarget({
    required this.id,
    required this.type,
    required this.sharedAcrossMal,
  });

  final int id;
  final AniMapMediaType type;

  /// Several MAL entries may be different seasons/specials of one TMDB work.
  /// A work ID alone then cannot prove the player's episode coordinates.
  final bool sharedAcrossMal;
}

final class AniMapMatch {
  AniMapMatch._(
    this.malId,
    List<int> aniListIds,
    List<AniMapTmdbTarget> tmdb,
    List<int> tvdbIds,
    this.imdbId,
    this.hasImdbAliases,
  ) : aniListIds = List<int>.unmodifiable(aniListIds),
      tmdb = List<AniMapTmdbTarget>.unmodifiable(tmdb),
      tvdbIds = List<int>.unmodifiable(tvdbIds);

  final int malId;
  final List<int> aniListIds;
  final List<AniMapTmdbTarget> tmdb;
  final List<int> tvdbIds;

  /// Only a single IMDb alias owned by this exact MAL row is eligible.
  /// Several seasons can share a series ID; never silently choose one.
  final String? imdbId;

  /// True even for an ambiguous/denied IMDb mapping. A caller with its own
  /// direct ID may distinguish absence from an explicit conflicting mapping.
  final bool hasImdbAliases;
}

const aniMapCacheFileName = 'animap-index-v1.bin';
const _endpoint = 'https://animap.id/api/map';
const _maximumBodyBytes = 24 * 1024 * 1024;
const _maxRows = 100000;
const _maxAliases = 128;
const _maxId = 0x7fffffff;
const _maxImdb = 0xffffffff;
final _imdbPattern = RegExp(r'^tt[0-9]{7,10}$');

/// IMDb IDs use at least 7 decimal digits; retain their canonical form.
int? _parsedImdb(Object? value) {
  if (value is! String || !_imdbPattern.hasMatch(value)) return null;
  final number = int.tryParse(value.substring(2));
  if (number == null ||
      number <= 0 ||
      number > _maxImdb ||
      _formattedImdb(number) != value)
    return null;
  return number;
}

String _formattedImdb(int number) => 'tt${number.toString().padLeft(7, '0')}';
const _maxWords = 2 * 1024 * 1024;
const _maxEtagBytes = 512;
const _magic = 0x41574d50; // AWMP
// Keep the app-owned file name so v1 remains usable during migration.
// The header governs the row layout and whether a conditional GET is safe.
const _legacyVersion = 1;
const _version = 2;
const _headerBytes = 16;
const _checksumBytes = 32;
const _maxSnapshotBytes =
    _headerBytes + _maxEtagBytes + _maxWords * 4 + _checksumBytes;

Never _invalid(String description) =>
    throw FormatException('Invalid AniMap catalogue: $description');

bool _positiveId(Object? value) => value is int && value > 0 && value <= _maxId;

String? _etag(String? raw) {
  if (raw == null || raw.isEmpty || raw.length > _maxEtagBytes) return null;
  // RFC entity-tag; reject newlines/control characters before replaying a
  // cached response header. Keep weak/strong validators exactly as received.
  final match = RegExp(r'^(?:W/)?"[\x21\x23-\x7e]*"$').firstMatch(raw);
  return match != null && match.end == raw.length ? raw : null;
}

int _search(Uint32List sorted, int key) {
  var lo = 0;
  var hi = sorted.length;
  while (lo < hi) {
    final mid = lo + ((hi - lo) ~/ 2);
    if (sorted[mid] < key) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo < sorted.length && sorted[lo] == key ? lo : -1;
}

/// Compact data shared by both lookup keys. One variable-length row:
/// v2: [mal, aniCount, tmdbCount, tvdbCount, imdbCount, aniIds...,
/// tmdbPacked..., tvdbIds..., imdbNumbers...]. v1 omits the IMDb count/IDs.
/// A typed TMDB target is stored as id*2 + (movie ? 1 : 0).
/// Rows and every alias array are sorted and unique. The persisted form has
/// only these words. Reverse/ownership indexes are rebuilt off the UI isolate.
final class _AniMapIndex {
  _AniMapIndex._(
    this.words,
    this.schemaVersion,
    this.rowCount,
    this.mappedRows,
    this._malOffsets,
    this._aniKeys,
    this._aniRowOffsets,
    this._sharedTmdb,
    this._imdbKeys,
    this._imdbRowOffsets,
    this._seriesLogoKeys,
    this._seriesLogoIds,
    this._tvdbLogoKeys,
    this._tvdbLogoIds,
  );

  final Uint32List words;
  final int schemaVersion;
  final int rowCount;
  final int mappedRows;
  final Uint32List _malOffsets;
  final Uint32List _aniKeys;
  // offset+1 (zero is an ambiguous AniList -> multiple distinct MAL rows).
  final Uint32List _aniRowOffsets;
  final Uint32List _sharedTmdb;
  final Uint32List _imdbKeys;
  // offset+1, 0 if the IMDb title is shared by distinct MAL rows.
  final Uint32List _imdbRowOffsets;
  // Compact consensus for shared, typed TMDB television identities only.
  final Uint32List _seriesLogoKeys;
  final Uint32List _seriesLogoIds;
  // TVDB aliases are untyped: retain only those anchored to exactly one
  // typed TMDB television identity, with no mapped sibling contradiction.
  final Uint32List _tvdbLogoKeys;
  final Uint32List _tvdbLogoIds;

  static _AniMapIndex validate(Uint32List words, int minimumRows, int version) {
    if (version != _legacyVersion && version != _version)
      _invalid('index version');
    final headerWords = version == _legacyVersion ? 4 : 5;
    if (words.isEmpty || words.length > _maxWords) _invalid('word count');
    final rows = words[0];
    if (rows < minimumRows ||
        rows > _maxRows ||
        rows > (words.length - 1) ~/ headerWords) {
      _invalid('row count');
    }
    final offsets = Uint32List(rows);
    final reverseAni = <int, int>{};
    final tmdbOwners = <int, int>{};
    final shared = <int>{};
    final imdbOwners = <int, int>{};
    var at = 1;
    var previousMal = 0;
    var mappedRows = 0;
    for (var i = 0; i < rows; i++) {
      if (at + headerWords > words.length) _invalid('truncated row');
      final offset = at;
      final mal = words[at++];
      final aniCount = words[at++];
      final tmdbCount = words[at++];
      final tvdbCount = words[at++];
      final imdbCount = version == _legacyVersion ? 0 : words[at++];
      if (!_positiveId(mal) ||
          mal <= previousMal ||
          aniCount > _maxAliases ||
          tmdbCount > _maxAliases ||
          tvdbCount > _maxAliases ||
          imdbCount > _maxAliases ||
          at + aniCount + tmdbCount + tvdbCount + imdbCount > words.length) {
        _invalid('row ordering or length');
      }
      offsets[i] = offset;
      previousMal = mal;
      if (aniCount + tmdbCount + tvdbCount > 0) mappedRows++;

      var previous = 0;
      for (var j = 0; j < aniCount; j++) {
        final id = words[at++];
        if (!_positiveId(id) || id <= previous) _invalid('AniList aliases');
        previous = id;
        final stored = reverseAni[id];
        reverseAni[id] = stored == null ? offset + 1 : 0;
      }
      previous = 0;
      for (var j = 0; j < tmdbCount; j++) {
        final packed = words[at++];
        if (!_positiveId(packed ~/ 2) || packed <= previous) {
          _invalid('TMDB aliases');
        }
        previous = packed;
        final owner = tmdbOwners[packed];
        if (owner != null && owner != mal) shared.add(packed);
        tmdbOwners[packed] = mal;
      }
      previous = 0;
      for (var j = 0; j < tvdbCount; j++) {
        final id = words[at++];
        if (!_positiveId(id) || id <= previous) _invalid('TVDB aliases');
        previous = id;
      }
      previous = 0;
      for (var j = 0; j < imdbCount; j++) {
        final id = words[at++];
        if (id <= previous || id > _maxImdb) _invalid('IMDb aliases');
        previous = id;
        final owner = imdbOwners[id];
        imdbOwners[id] = owner == null ? offset + 1 : 0;
      }
    }
    if (at != words.length ||
        mappedRows < (minimumRows ~/ 2).clamp(1, _maxRows)) {
      _invalid('missing or trailing catalogue data');
    }
    final keys = reverseAni.keys.toList()..sort();
    final sharedIds = shared.toList()..sort();
    final imdbKeys = imdbOwners.keys.toList()..sort();
    // A season's MAL IMDb alias can be absent while the exact series TMDB-TV
    // identity is shared with siblings. Require at least one unambiguous
    // sibling and corroboration from every mapped sibling; never infer via
    // title text, TMDB movies or a mixed/ambiguous TMDB target.
    final seriesLogos = <int, int>{};
    final tvdbLogos = <int, ({int series, int imdb})>{};
    if (version == _version) {
      for (final offset in offsets) {
        final count = words[offset + 2];
        if (count != 1 || words[offset + 4] != 1) continue;
        final tmdbAt = offset + 5 + words[offset + 1];
        final packed = words[tmdbAt];
        if (packed.isOdd) continue;
        final tvdbCount = words[offset + 3];
        final imdb = words[tmdbAt + count + tvdbCount];
        if (shared.contains(packed)) {
          final prior = seriesLogos[packed];
          seriesLogos[packed] = prior == null || prior == imdb ? imdb : 0;
        }
        if (tvdbCount == 1) {
          final tvdb = words[tmdbAt + count];
          final candidate = (series: packed, imdb: imdb);
          final prior = tvdbLogos[tvdb];
          tvdbLogos[tvdb] = prior == null || prior == candidate
              ? candidate
              : (series: 0, imdb: 0);
        }
      }
      for (final offset in offsets) {
        final count = words[offset + 2];
        final tvdbCount = words[offset + 3];
        final imdbCount = words[offset + 4];
        final tmdbAt = offset + 5 + words[offset + 1];
        final tvdbAt = tmdbAt + count;
        final imdbAt = tvdbAt + tvdbCount;
        bool agrees(int candidate) {
          if (imdbCount == 0) return true;
          for (var j = 0; j < imdbCount; j++) {
            if (words[imdbAt + j] == candidate) return true;
          }
          return false;
        }

        for (var i = 0; i < count; i++) {
          final packed = words[tmdbAt + i];
          final candidate = seriesLogos[packed];
          if (candidate != null && candidate != 0 && !agrees(candidate)) {
            seriesLogos[packed] = 0;
          }
        }
        for (var i = 0; i < tvdbCount; i++) {
          final tvdb = words[tvdbAt + i];
          final candidate = tvdbLogos[tvdb];
          if (candidate == null || candidate.imdb == 0) continue;
          if (tvdbCount != 1 ||
              (count != 0 &&
                  (count != 1 || words[tmdbAt] != candidate.series)) ||
              !agrees(candidate.imdb)) {
            tvdbLogos[tvdb] = (series: 0, imdb: 0);
          }
        }
      }
    }
    final seriesKeys = [
      for (final entry in seriesLogos.entries)
        if (entry.value != 0) entry.key,
    ]..sort();
    final tvdbKeys = [
      for (final entry in tvdbLogos.entries)
        if (entry.value.imdb != 0) entry.key,
    ]..sort();
    return _AniMapIndex._(
      words,
      version,
      rows,
      mappedRows,
      offsets,
      Uint32List.fromList(keys),
      Uint32List.fromList([for (final key in keys) reverseAni[key]!]),
      Uint32List.fromList(sharedIds),
      Uint32List.fromList(imdbKeys),
      Uint32List.fromList([for (final key in imdbKeys) imdbOwners[key]!]),
      Uint32List.fromList(seriesKeys),
      Uint32List.fromList([for (final key in seriesKeys) seriesLogos[key]!]),
      Uint32List.fromList(tvdbKeys),
      Uint32List.fromList([for (final key in tvdbKeys) tvdbLogos[key]!.imdb]),
    );
  }

  int? _byMal(int mal) {
    var lo = 0;
    var hi = _malOffsets.length;
    while (lo < hi) {
      final mid = lo + ((hi - lo) ~/ 2);
      if (words[_malOffsets[mid]] < mal) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo >= _malOffsets.length) return null;
    final offset = _malOffsets[lo];
    return words[offset] == mal ? offset : null;
  }

  AniMapMatch? lookup({int? malId, int? aniListId}) {
    if ((malId != null && !_positiveId(malId)) ||
        (aniListId != null && !_positiveId(aniListId)))
      return null;
    final int? offset;
    if (malId != null) {
      offset = _byMal(malId);
    } else if (aniListId != null) {
      final pos = _search(_aniKeys, aniListId);
      offset = pos < 0 || _aniRowOffsets[pos] == 0
          ? null
          : _aniRowOffsets[pos] - 1;
    } else {
      return null;
    }
    if (offset == null) return null;
    final mal = words[offset];
    final aniCount = words[offset + 1];
    final tmdbCount = words[offset + 2];
    final tvdbCount = words[offset + 3];
    final imdbCount = schemaVersion == _legacyVersion ? 0 : words[offset + 4];
    var at = offset + (schemaVersion == _legacyVersion ? 4 : 5);
    final ani = <int>[for (var i = 0; i < aniCount; i++) words[at++]];
    // If both IDs are known, they must agree on the exact MAL entry.
    if (aniListId != null && !ani.contains(aniListId)) return null;
    final tmdb = <AniMapTmdbTarget>[];
    for (var i = 0; i < tmdbCount; i++) {
      final packed = words[at++];
      tmdb.add(
        AniMapTmdbTarget(
          id: packed ~/ 2,
          type: packed.isOdd ? AniMapMediaType.movie : AniMapMediaType.tv,
          sharedAcrossMal: _search(_sharedTmdb, packed) >= 0,
        ),
      );
    }
    final tvdb = <int>[for (var i = 0; i < tvdbCount; i++) words[at++]];
    final imdbPosition = imdbCount == 1 ? _search(_imdbKeys, words[at]) : -1;
    final imdb = imdbPosition >= 0 && _imdbRowOffsets[imdbPosition] != 0
        ? _formattedImdb(words[at])
        : null;
    return AniMapMatch._(mal, ani, tmdb, tvdb, imdb, imdbCount != 0);
  }

  // A logo belongs to a show, not an episode coordinate. Keep the existing
  // strict resolveImdbId contract for consumers that need unique MAL ownership.
  String? resolveLogoImdbId({
    int? malId,
    int? aniListId,
    String? declared,
    bool verifiedNativeImdb = false,
    bool allowSeriesFallback = true,
  }) {
    final direct = _parsedImdb(declared);
    if (declared != null && direct == null) return null;
    if ((malId != null && !_positiveId(malId)) ||
        (aniListId != null && !_positiveId(aniListId)))
      return null;

    final aniPosition = aniListId == null ? -1 : _search(_aniKeys, aniListId);
    final int? offset;
    if (malId != null) {
      offset = _byMal(malId);
    } else {
      offset = aniPosition < 0 || _aniRowOffsets[aniPosition] == 0
          ? null
          : _aniRowOffsets[aniPosition] - 1;
    }
    if (offset == null) {
      // Preserve direct-ID fallback only when no known alias contradicts it.
      return resolveImdbId(
        malId: malId,
        aniListId: aniListId,
        declared: declared,
      );
    }
    final aniCount = words[offset + 1];
    final header = schemaVersion == _legacyVersion ? 4 : 5;
    if (aniListId != null) {
      var agrees = false;
      for (var i = 0; i < aniCount; i++) {
        if (words[offset + header + i] == aniListId) agrees = true;
      }
      // A wholly missing AniList alias is different from a known
      // contradiction; MAL is exact, but never override a mapped alias.
      if (!agrees && (aniCount != 0 || aniPosition >= 0)) return null;
    }
    final tmdbCount = words[offset + 2];
    final tvdbCount = words[offset + 3];
    final imdbCount = schemaVersion == _legacyVersion ? 0 : words[offset + 4];
    final tmdbAt = offset + header + aniCount;
    final imdbAt = tmdbAt + tmdbCount + tvdbCount;

    if (imdbCount == 1) {
      // Sharing the same exact IMDb between seasons is valid for title art.
      final id = words[imdbAt];
      return direct == null || direct == id ? _formattedImdb(id) : null;
    }

    int? series;
    if (allowSeriesFallback) {
      if (tmdbCount == 1 && words[tmdbAt].isEven) {
        final hit = _search(_seriesLogoKeys, words[tmdbAt]);
        if (hit >= 0) series = _seriesLogoIds[hit];
      }
      if (tvdbCount == 1 &&
          (tmdbCount == 0 || (tmdbCount == 1 && words[tmdbAt].isEven))) {
        final hit = _search(_tvdbLogoKeys, words[tmdbAt + tmdbCount]);
        if (hit >= 0) {
          final corroborated = _tvdbLogoIds[hit];
          if (series != null && series != corroborated) return null;
          series = corroborated;
        }
      }
    }
    if (imdbCount > 1) {
      // A native declaration must point at one of the row's exact aliases.
      // Without a declaration, use only a corroborated unique TV-series ID.
      final candidate = direct == null
          ? series
          : verifiedNativeImdb
          ? direct
          : null;
      if (candidate == null) return null;
      for (var i = 0; i < imdbCount; i++) {
        if (words[imdbAt + i] == candidate) return _formattedImdb(candidate);
      }
      return null;
    }
    if (series != null) {
      return direct == null || direct == series ? _formattedImdb(series) : null;
    }
    // A validated native declaration on this exact MAL/AniList record is
    // independent evidence. A sibling may own the series-level IMDb while
    // this row has no alias; that alone is not a logo contradiction.
    if (verifiedNativeImdb && direct != null) return _formattedImdb(direct);
    return resolveImdbId(
      malId: malId,
      aniListId: aniListId,
      declared: declared,
    );
  }

  String? resolveImdbId({int? malId, int? aniListId, String? declared}) {
    final direct = _parsedImdb(declared);
    if (declared != null && direct == null) return null;
    if ((malId != null && !_positiveId(malId)) ||
        (aniListId != null && !_positiveId(aniListId)))
      return null;

    final match = lookup(malId: malId, aniListId: aniListId);
    final aniPosition = aniListId == null ? -1 : _search(_aniKeys, aniListId);
    if (match == null &&
        ((malId != null && _byMal(malId) != null) || aniPosition >= 0)) {
      // Also catches an ambiguous ANI-only ID and a contradictory pair.
      return null;
    }
    if (match?.hasImdbAliases == true && match?.imdbId == null) return null;
    final local = match?.imdbId;
    if (local != null) {
      return declared == null || declared == local ? local : null;
    }
    if (direct == null) return null;
    final position = _search(_imdbKeys, direct);
    if (position >= 0) {
      final owner = _imdbRowOffsets[position] - 1;
      if (owner < 0 || words[owner + 4] != 1) return null;
      if (malId != null && words[owner] != malId) return null;
      if (aniListId != null) {
        final count = words[owner + 1];
        var agrees = false;
        for (var i = 0; i < count; i++) {
          if (words[owner + 5 + i] == aniListId) agrees = true;
        }
        if (!agrees) return null;
      }
    }
    return declared;
  }
}

typedef _Row = ({
  int mal,
  List<int> ani,
  List<int> tmdb,
  List<int> tvdb,
  List<int> imdb,
});

List<int> _aliases(Object? value, String name, {bool typed = false}) {
  if (value == null) return const <int>[];
  if (value is! List || value.length > _maxAliases) _invalid(name);
  final ids = <int>{};
  for (final raw in value) {
    if (typed) {
      if (raw is! Map || !_positiveId(raw['id'])) _invalid(name);
      final type = raw['type'];
      if (type != 'tv' && type != 'movie') _invalid('TMDB type');
      final id = raw['id'] as int;
      ids.add(id * 2 + (type == 'movie' ? 1 : 0));
    } else {
      if (!_positiveId(raw)) _invalid(name);
      ids.add(raw as int);
    }
  }
  return ids.toList()..sort();
}

List<int> _imdbAliases(Object? value) {
  if (value == null) return const [];
  if (value is! List || value.length > _maxAliases) _invalid('IMDb aliases');
  final ids = <int>{};
  for (final raw in value) {
    final id = _parsedImdb(raw);
    if (id == null) _invalid('IMDb id');
    ids.add(id);
  }
  return ids.toList()..sort();
}

_AniMapIndex _parseExport(Uint8List bytes, int minimumRows) {
  final decoded = jsonDecode(utf8.decode(bytes));
  if (decoded is! List ||
      decoded.length < minimumRows ||
      decoded.length > _maxRows)
    _invalid('export shape');
  final rows = <_Row>[];
  final seen = <int>{};
  var wordCount = 1;
  for (final raw in decoded) {
    if (raw is! Map || !_positiveId(raw['mal_id'])) _invalid('MAL id');
    final mal = raw['mal_id'] as int;
    if (!seen.add(mal)) _invalid('duplicate MAL id');
    final ani = _aliases(raw['anilist_id'], 'AniList');
    final tmdb = _aliases(raw['tmdb_id'], 'TMDB', typed: true);
    final tvdb = _aliases(raw['tvdb_id'], 'TVDB');
    final imdb = _imdbAliases(raw['imdb_id']);
    wordCount += 5 + ani.length + tmdb.length + tvdb.length + imdb.length;
    if (wordCount > _maxWords) _invalid('export too large');
    rows.add((mal: mal, ani: ani, tmdb: tmdb, tvdb: tvdb, imdb: imdb));
  }
  rows.sort((a, b) => a.mal.compareTo(b.mal));
  final words = Uint32List(wordCount);
  words[0] = rows.length;
  var at = 1;
  for (final row in rows) {
    words[at++] = row.mal;
    words[at++] = row.ani.length;
    words[at++] = row.tmdb.length;
    words[at++] = row.tvdb.length;
    words[at++] = row.imdb.length;
    for (final id in row.ani) {
      words[at++] = id;
    }
    for (final id in row.tmdb) {
      words[at++] = id;
    }
    for (final id in row.tvdb) {
      words[at++] = id;
    }
    for (final id in row.imdb) {
      words[at++] = id;
    }
  }
  return _AniMapIndex.validate(words, minimumRows, _version);
}

final class _Snapshot {
  const _Snapshot(this.index, this.etag);
  final _AniMapIndex index;
  final String? etag;
}

Uint8List _encodeSnapshot(_Snapshot snapshot) {
  final tag = utf8.encode(snapshot.etag ?? '');
  final words = snapshot.index.words;
  final bodyLength = _headerBytes + tag.length + words.length * 4;
  final bytes = Uint8List(bodyLength + _checksumBytes);
  final data = ByteData.sublistView(bytes);
  data.setUint32(0, _magic, Endian.little);
  data.setUint32(4, snapshot.index.schemaVersion, Endian.little);
  data.setUint32(8, tag.length, Endian.little);
  data.setUint32(12, words.length, Endian.little);
  bytes.setRange(_headerBytes, _headerBytes + tag.length, tag);
  var at = _headerBytes + tag.length;
  for (final word in words) {
    data.setUint32(at, word, Endian.little);
    at += 4;
  }
  final digest = sha256
      .convert(Uint8List.sublistView(bytes, 0, bodyLength))
      .bytes;
  bytes.setRange(bodyLength, bytes.length, digest);
  return bytes;
}

void _cleanupAniMapTempsSync(String path, {required bool staleOnly}) {
  // Only exact app-owned same-directory temp names. Never recurse or follow
  // links. On restore only collect old crash leftovers, not another live
  // process's freshly staged atomic replacement.
  final parent = File(path).parent;
  if (FileSystemEntity.typeSync(parent.path, followLinks: false) !=
      FileSystemEntityType.directory)
    return;
  final pattern = RegExp(RegExp.escape(p.basename(path)) + r'\.tmp\.\d+\.\d+$');
  final cutoff = DateTime.now().subtract(const Duration(days: 1));
  for (final entity in parent.listSync(followLinks: false)) {
    if (entity is! File) continue;
    final name = p.basename(entity.path);
    final match = pattern.firstMatch(name);
    if (match == null ||
        match.start != 0 ||
        match.end != name.length ||
        FileSystemEntity.typeSync(entity.path, followLinks: false) !=
            FileSystemEntityType.file)
      continue;
    try {
      if (staleOnly && !entity.lastModifiedSync().isBefore(cutoff)) continue;
      entity.deleteSync();
    } on PathNotFoundException {
      // Already removed by expiry or a concurrent reset.
    }
  }
}

_Snapshot? _readSnapshotSync(String path, int minimumRows) {
  try {
    _cleanupAniMapTempsSync(path, staleOnly: true);
  } catch (_) {
    // Optional orphan cleanup must not invalidate a good public snapshot.
  }
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.file)
    return null;
  final file = File(path);
  final opened = file.openSync();
  final Uint8List bytes;
  try {
    final length = opened.lengthSync();
    if (length < _headerBytes + _checksumBytes || length > _maxSnapshotBytes) {
      _invalid('file size');
    }
    bytes = opened.readSync(length);
    if (bytes.length != length || opened.lengthSync() != length) {
      _invalid('truncated snapshot');
    }
  } finally {
    opened.closeSync();
  }
  final data = ByteData.sublistView(bytes);
  final version = data.getUint32(4, Endian.little);
  if (data.getUint32(0, Endian.little) != _magic ||
      (version != _legacyVersion && version != _version))
    _invalid('file version');
  final tagLength = data.getUint32(8, Endian.little);
  final wordCount = data.getUint32(12, Endian.little);
  final end = _headerBytes + tagLength + wordCount * 4;
  if (tagLength > _maxEtagBytes ||
      wordCount == 0 ||
      wordCount > _maxWords ||
      end + _checksumBytes != bytes.length) {
    _invalid('file layout');
  }
  final digest = sha256.convert(Uint8List.sublistView(bytes, 0, end)).bytes;
  for (var i = 0; i < digest.length; i++) {
    if (digest[i] != bytes[end + i]) _invalid('file checksum');
  }
  final rawTag = utf8.decode(
    Uint8List.sublistView(bytes, _headerBytes, _headerBytes + tagLength),
  );
  final tag = _etag(rawTag);
  if (rawTag.isNotEmpty && tag == null) _invalid('file ETag');
  final words = Uint32List(wordCount);
  var at = _headerBytes + tagLength;
  for (var i = 0; i < wordCount; i++) {
    words[i] = data.getUint32(at, Endian.little);
    at += 4;
  }
  return _Snapshot(_AniMapIndex.validate(words, minimumRows, version), tag);
}

_Snapshot _commitExportSync(
  (
    String path,
    TransferableTypedData body,
    String? etag,
    int minimumRows,
    int oldRows,
    int oldMappedRows,
  )
  input,
) {
  final (path, body, etag, minimumRows, oldRows, oldMappedRows) = input;
  final index = _parseExport(body.materialize().asUint8List(), minimumRows);
  // An unexpectedly partial export must not evict a good offline catalogue.
  // The complete dataset may legitimately gain/lose rows; keep a generous
  // floor instead of requiring an exact historical count.
  if (index.rowCount * 2 < oldRows || index.mappedRows * 2 < oldMappedRows) {
    _invalid('incomplete replacement');
  }
  final snapshot = _Snapshot(index, etag);
  final target = File(path);
  final kind = FileSystemEntity.typeSync(path, followLinks: false);
  if (kind != FileSystemEntityType.notFound &&
      kind != FileSystemEntityType.file)
    _invalid('unsafe snapshot path');
  final temp = File('$path.tmp.$pid.${DateTime.now().microsecondsSinceEpoch}');
  var created = false;
  try {
    temp.createSync(exclusive: true);
    created = true;
    temp.writeAsBytesSync(_encodeSnapshot(snapshot), flush: true);
    // Like the app's manga checkpoint, publish only the complete flushed
    // same-directory replacement, never a partial JSON or separate ETag.
    temp.renameSync(target.path);
  } finally {
    if (created &&
        FileSystemEntity.typeSync(temp.path, followLinks: false) ==
            FileSystemEntityType.file)
      temp.deleteSync();
  }
  return snapshot;
}

Future<_Snapshot?> _readSnapshot(String path, int minimumRows) =>
    Isolate.run(() => _readSnapshotSync(path, minimumRows));

Future<_Snapshot> _commitExport(
  (String, TransferableTypedData, String?, int, int, int) input,
) => Isolate.run(() => _commitExportSync(input));

/// One process's local public IDs. The refresh runs once on a cold launch,
/// separately from local reads. A lookup never waits for the network.
final class AniMapService {
  AniMapService({
    Dio? dio,
    Future<Directory> Function()? directory,
    int minimumRows = 10000,
    int maximumBodyBytes = _maximumBodyBytes,
    bool expectStartupRefresh = false,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 30),
               receiveTimeout: const Duration(seconds: 30),
             ),
           ),
       _ownsDio = dio == null,
       _directory = directory ?? localApplicationSupport,
       _minimumRows = minimumRows,
       _maximumBytes = maximumBodyBytes,
       _expectStartupRefresh = expectStartupRefresh {
    if (minimumRows < 1 ||
        minimumRows > _maxRows ||
        maximumBodyBytes < 1 ||
        maximumBodyBytes > _maximumBodyBytes) {
      throw ArgumentError('Invalid AniMap catalogue bounds');
    }
  }

  final Dio _dio;
  final bool _ownsDio;
  final Future<Directory> Function() _directory;
  final int _minimumRows;
  final int _maximumBytes;
  final bool _expectStartupRefresh;
  Completer<void>? _launchStarted;
  Future<void>? _restore;
  Future<void>? _launch;
  String? _path;
  _Snapshot? _snapshot;
  CancelToken? _cancel;
  bool _reset = false;
  bool _dioClosed = false;
  Set<void Function()>? _catalogueListeners;

  /// The optional season-logo resolver can use local graph identities only
  /// if there is a usable catalogue. This does not start or await refresh.
  bool get hasLocalCatalogue => !_reset && _snapshot != null;

  /// Optional artwork consumers may re-resolve against a newly published
  /// local snapshot without making startup await it. Subscribers own only
  /// their visible provider lifetime; never start a refresh from this hook.
  void Function() listenToCatalogueChanges(void Function() listener) {
    final listeners = _catalogueListeners ??= {};
    listeners.add(listener);
    return () {
      listeners.remove(listener);
      if (listeners.isEmpty && identical(_catalogueListeners, listeners)) {
        _catalogueListeners = null;
      }
    };
  }

  void _notifyCatalogueChanged() {
    final listeners = _catalogueListeners;
    if (listeners == null) return;
    for (final listener in listeners.toList(growable: false)) {
      if (!listeners.contains(listener)) continue;
      try {
        listener();
      } catch (_) {
        // A consumer callback cannot undo a complete cache publication.
      }
    }
  }

  void _closeOwnedDio() {
    if (_ownsDio && !_dioClosed) {
      _dioClosed = true;
      _dio.close(force: true);
    }
  }

  Future<void> _restoreOnce() => _restore ??= _restoreSaved();

  Future<void> _restoreSaved() async {
    if (kIsWeb || _reset) return;
    try {
      final dir = await _directory();
      _path = p.join(dir.path, aniMapCacheFileName);
      final restored = await _readSnapshot(_path!, _minimumRows);
      if (!_reset) _snapshot = restored;
    } catch (_) {
      // Missing/corrupt/inaccessible cache is not a failed app startup.
    }
  }

  /// Ordinary consumers (including episode/skip identity) stay cache-first.
  /// Only optional logo selection may wait for an already scheduled refresh
  /// instead of erroneously skipping the user's preferred provider at launch.
  Future<AniMapMatch?> lookup({
    int? malId,
    int? aniListId,
    bool waitForPendingRefresh = false,
  }) async {
    if (kIsWeb ||
        _reset ||
        (malId == null && aniListId == null) ||
        (malId != null && !_positiveId(malId)) ||
        (aniListId != null && !_positiveId(aniListId))) {
      return null;
    }
    await _restoreOnce();
    if (_reset) return null;
    AniMapMatch? local() =>
        _snapshot?.index.lookup(malId: malId, aniListId: aniListId);
    final first = local();
    if (first != null || !waitForPendingRefresh) return first;
    await _waitForLogoRefresh();
    return _reset ? null : local();
  }

  /// Resolves an exact work's unique IMDb title for optional logo artwork.
  /// A directly declared ID can cover absent local mappings, never known
  /// conflicting aliases or a title shared across multiple MAL works.
  Future<String?> resolveImdbId({
    int? malId,
    int? aniListId,
    String? declared,
  }) async {
    if (_reset) return null;
    if ((malId != null && !_positiveId(malId)) ||
        (aniListId != null && !_positiveId(aniListId)) ||
        (declared != null && _parsedImdb(declared) == null))
      return null;
    if (!kIsWeb) await _restoreOnce();
    if (_reset) return null;
    final index = _snapshot?.index;
    return index == null
        ? declared
        : index.resolveImdbId(
            malId: malId,
            aniListId: aniListId,
            declared: declared,
          );
  }

  /// Resolve show-level identity for title logos without weakening the
  /// unique-ownership rules used by the regular IMDb resolver.
  Future<String?> resolveLogoImdbId({
    int? malId,
    int? aniListId,
    String? declared,
    bool verifiedNativeImdb = false,
    bool allowSeriesFallback = true,
    bool waitForPendingRefresh = false,
  }) async {
    if (_reset) return null;
    if ((malId != null && !_positiveId(malId)) ||
        (aniListId != null && !_positiveId(aniListId)) ||
        (declared != null && _parsedImdb(declared) == null))
      return null;
    if (!kIsWeb) await _restoreOnce();
    if (_reset) return null;

    String? local() {
      final index = _snapshot?.index;
      return index == null
          ? declared
          : index.resolveLogoImdbId(
              malId: malId,
              aniListId: aniListId,
              declared: declared,
              verifiedNativeImdb: verifiedNativeImdb,
              allowSeriesFallback: allowSeriesFallback,
            );
    }

    final initial = local();
    if (initial != null ||
        !waitForPendingRefresh ||
        kIsWeb ||
        (malId == null && aniListId == null))
      return initial;
    await _waitForLogoRefresh();
    return _reset ? null : local();
  }

  /// Never start a download or delay any other app work. A missing
  /// connection cannot keep the optional title artwork hidden indefinitely.
  Future<void> _waitForLogoRefresh() async {
    if (_launch == null && _expectStartupRefresh) {
      final started = _launchStarted ??= Completer<void>();
      await started.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () {},
      );
    }
    final launching = _launch;
    if (launching != null) {
      await launching.timeout(const Duration(seconds: 10), onTimeout: () {});
    }
  }

  /// Coalesced and attempted at most once per service/process, even on error.
  Future<void> refreshOnLaunch() {
    final existing = _launch;
    if (existing != null) return existing;
    final launching = _refresh();
    _launch = launching;
    final signal = _launchStarted;
    if (signal != null && !signal.isCompleted) signal.complete();
    return launching;
  }

  Future<void> _refresh() async {
    if (kIsWeb || _reset) {
      _closeOwnedDio();
      return;
    }
    await _restoreOnce();
    final path = _path;
    if (_reset || path == null) {
      _closeOwnedDio();
      return;
    }
    final previous = _snapshot;
    final cancel = CancelToken();
    _cancel = cancel;
    final timer = Timer(const Duration(minutes: 2), () {
      if (!cancel.isCancelled) cancel.cancel('AniMap export timeout');
    });
    try {
      final response = await _dio.get<ResponseBody>(
        _endpoint,
        cancelToken: cancel,
        options: Options(
          responseType: ResponseType.stream,
          followRedirects: false,
          receiveTimeout: const Duration(seconds: 30),
          validateStatus: (status) => status == 200 || status == 304,
          receiveDataWhenStatusError: false,
          headers: {
            'Accept': 'application/json',
            'Accept-Encoding': 'gzip',
            // The v1 snapshot still resolves skip IDs but does not contain
            // IMDb. A 304 would silently prevent this schema migration.
            if (previous?.index.schemaVersion == _version &&
                previous?.etag != null)
              'If-None-Match': previous!.etag!,
          },
        ),
      );
      final body = response.data;
      if (response.statusCode == 304) {
        // A 304 never changes the local database. A valid prior validator
        // was sent only after the complete local snapshot passed checks.
        if (body != null) {
          await for (final chunk in body.stream.timeout(
            const Duration(seconds: 30),
          )) {
            if (chunk.isNotEmpty) _invalid('nonempty 304 body');
          }
        }
        return;
      }
      if (response.statusCode != 200 || body == null || _reset) return;
      final rawLength = response.headers.value('content-length');
      final contentLength = rawLength == null ? null : int.tryParse(rawLength);
      if (rawLength != null &&
          (contentLength == null ||
              contentLength < 0 ||
              contentLength > _maximumBytes))
        _invalid('response length');
      final encoding = response.headers
          .value('content-encoding')
          ?.toLowerCase();
      final data = BytesBuilder(copy: false);
      var received = 0;
      // Dio's native HTTP adapter decompresses gzip. Bound bytes after that,
      // not just a possibly compressed/lying Content-Length.
      await for (final chunk in body.stream.timeout(
        const Duration(seconds: 30),
      )) {
        if (_reset || cancel.isCancelled) return;
        if (chunk.length > _maximumBytes - received) {
          _invalid('decoded response size');
        }
        data.add(chunk);
        received += chunk.length;
      }
      if (received == 0 ||
          (contentLength != null &&
              (encoding == null || encoding == 'identity') &&
              received != contentLength))
        _invalid('incomplete response');
      if (_reset || cancel.isCancelled) return;
      final tag = _etag(response.headers.value('etag'));
      final transferred = TransferableTypedData.fromList([data.takeBytes()]);
      final committed = await _commitExport((
        path,
        transferred,
        tag,
        _minimumRows,
        previous?.index.rowCount ?? 0,
        previous?.index.mappedRows ?? 0,
      ));
      if (!_reset) {
        _snapshot = committed;
        _notifyCatalogueChanged();
      }
    } catch (_) {
      // Offline, denied, invalid/partial/oversized, or failed atomic write:
      // retain the last complete validated snapshot and its exact ETag.
      if (!cancel.isCancelled) cancel.cancel('AniMap export discarded');
    } finally {
      timer.cancel();
      if (identical(_cancel, cancel)) _cancel = null;
      _closeOwnedDio();
    }
  }

  /// Factory reset clears only this app-owned public metadata file. If the
  /// worker was already committing, wait before deleting so it cannot
  /// recreate the snapshot behind the reset.
  Future<void> clearForReset(Directory support) async {
    _reset = true;
    final signal = _launchStarted;
    if (signal != null && !signal.isCompleted) signal.complete();
    _snapshot = null;
    _cancel?.cancel('AniMap cache reset');
    try {
      final restoring = _restore;
      if (restoring != null) await restoring;
      final launching = _launch;
      if (launching != null) await launching;
    } finally {
      _snapshot = null;
      _closeOwnedDio();
      await _deleteAniMapFiles(p.join(support.path, aniMapCacheFileName));
    }
  }
}

Future<void> _deleteAniMapFiles(String path) => Isolate.run(() {
  if (FileSystemEntity.typeSync(path, followLinks: false) ==
      FileSystemEntityType.file) {
    File(path).deleteSync();
  }
  _cleanupAniMapTempsSync(path, staleOnly: false);
});

/// Kept across Riverpod container/widget recreation within one process.
/// The factory is injectable to verify cold launch/reset ordering without
/// the real network or application directory.
final class AniMapProcess {
  AniMapProcess(this._create);
  final AniMapService Function() _create;
  AniMapService? _service;

  AniMapService get service => _service ??= _create();

  // Instantiate and latch the reset before the first await even if startup
  // has not used the service yet. A queued first-frame launch cannot recreate
  // the file behind a reset.
  Future<void> clearForReset(Directory support) =>
      service.clearForReset(support);
}

final _processAniMap = AniMapProcess(
  () => AniMapService(expectStartupRefresh: true),
);
AniMapService get processAniMapService => _processAniMap.service;

final aniMapServiceProvider = Provider<AniMapService>(
  (_) => processAniMapService,
);

Future<void> refreshProcessAniMapOnLaunch() =>
    processAniMapService.refreshOnLaunch();

Future<void> clearProcessAniMapCache(Directory support) =>
    _processAniMap.clearForReset(support);
