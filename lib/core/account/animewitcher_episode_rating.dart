import 'dart:convert';

import '../domain/entity/multimedia_item.dart';
import '../utils/safe_uri.dart';
import 'animewitcher_comment_models.dart';

/// Episode votes are scoped to a native episode document, never to a display
/// number, a MAL entry, a playback stream, or the whole title's rating.
final class EpisodeRatingTarget {
  const EpisodeRatingTarget._(this.path);

  final String path;

  static final _invalid = RegExp(r'[/\\\x00-\x1f\x7f]');

  static bool _valid(String id) =>
      id.isNotEmpty &&
      id != '.' &&
      id != '..' &&
      !_invalid.hasMatch(id) &&
      !(id.startsWith('__') && id.endsWith('__')) &&
      (id.length <= 500 || utf8.encode(id).length <= 1500);

  static EpisodeRatingTarget? from(MultimediaItem item, Episode episode) {
    if (!isAnimeWitcherAccountItem(item) ||
        item.contentType == MultimediaContentType.manga) {
      return null;
    }
    final uri = safeTryParseUri(item.url);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        (uri.host != 'animewitcher.com' &&
            uri.host != 'www.animewitcher.com')) {
      return null;
    }
    final split = episode.url.indexOf('|');
    if (split <= 0) return null;
    try {
      final parts = uri.pathSegments;
      if (!(parts.length == 2 || (parts.length == 3 && parts.last.isEmpty)) ||
          parts.first != 'watch') {
        return null;
      }
      final anime = parts[1];
      final parent = Uri.decodeComponent(episode.url.substring(0, split));
      final id = Uri.decodeComponent(episode.url.substring(split + 1));
      if (parent != anime || !_valid(anime) || !_valid(id)) return null;
      return EpisodeRatingTarget._('anime_list/$anime/episodes/$id');
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  String votePath(String profileId) {
    if (!_valid(profileId)) throw const FormatException('Invalid profile ID');
    return '$path/rates/$profileId';
  }

  @override
  bool operator ==(Object other) =>
      other is EpisodeRatingTarget && other.path == path;

  @override
  int get hashCode => path.hashCode;
}

/// Five mutually exclusive reactions, unlike the 10-point title rating.
final class EpisodeRating {
  const EpisodeRating._(this.selected, this._counts);

  final int? selected;
  final List<int> _counts;

  factory EpisodeRating.fromServer(Object? distribution, Object? ownVote) {
    if (distribution != null && distribution is! Map) {
      throw const FormatException('Invalid episode rating data');
    }
    final totals = distribution as Map<dynamic, dynamic>?;
    final counts = List<int>.generate(5, (i) {
      final value = totals?['star${i + 1}'];
      if (value == null) return 0;
      if (value is! num ||
          !value.isFinite ||
          value < 0 ||
          value != value.truncate()) {
        throw const FormatException('Invalid episode vote count');
      }
      return value.toInt();
    }, growable: false);
    if (ownVote == null) return EpisodeRating._(null, counts);
    if (ownVote is! num ||
        !ownVote.isFinite ||
        ownVote < 1 ||
        ownVote > 5 ||
        ownVote != ownVote.truncate()) {
      throw const FormatException('Invalid episode vote');
    }
    return EpisodeRating._(ownVote.toInt(), counts);
  }

  int percent(int star) {
    final total = _counts.fold<int>(0, (a, b) => a + b);
    // The Android poll displays integer shares without rounding up.
    return total == 0 ? 0 : _counts[star - 1] * 100 ~/ total;
  }

  /// Apply the user's change exactly once to the last server snapshot.
  /// The server owns the totals; these adjusted counts are never uploaded.
  EpisodeRating choose(int star) {
    RangeError.checkValueInInterval(star, 1, 5);
    final old = selected;
    final next = old == star ? null : star;
    final counts = _counts.toList(growable: false);
    if (old != null && counts[old - 1] > 0) counts[old - 1]--;
    if (next != null) counts[next - 1]++;
    return EpisodeRating._(next, counts);
  }
}
