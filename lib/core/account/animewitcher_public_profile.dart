part of 'animewitcher_account_service.dart';

/// The data the original profile screen shows to visitors. Never pass the
/// account snapshot, authentication identifiers, or raw settings to this UI.
@immutable
class AnimeWitcherPublicProfile {
  const AnimeWitcherPublicProfile({
    required this.documentId,
    this.userName,
    this.photoUrl,
    this.coverUrl,
    this.bio,
    this.country,
    this.birthYear,
    this.joinedAt,
    this.watchTime,
    this.watchedEpisodes,
    this.watchedMovies,
    this.commentCount,
    this.reviewCount,
    this.showFavorites = false,
    this.showComments = false,
    this.showReviews = false,
  });

  final String documentId;
  final String? userName;
  final String? photoUrl;
  final String? coverUrl;
  final String? bio;
  final String? country;
  final String? birthYear;
  final DateTime? joinedAt;
  final Duration? watchTime;
  final int? watchedEpisodes;
  final int? watchedMovies;
  final int? commentCount;
  final int? reviewCount;
  final bool showFavorites;
  final bool showComments;
  final bool showReviews;

  factory AnimeWitcherPublicProfile._fromFields(
    String documentId,
    Map<String, dynamic> fields, {
    required bool owner,
  }) {
    final visibility = _map(fields['settings']);
    final statistics = _map(fields['statistics']);
    final comments =
        owner || _publicProfileVisibility(visibility['show_comments_to_users']);
    final reviews =
        owner || _publicProfileVisibility(visibility['show_reviews_to_users']);
    final minutes = _publicProfileNonnegativeInt(statistics['total_time']);
    return AnimeWitcherPublicProfile(
      documentId: documentId,
      userName: _publicProfileName(fields['user_name']),
      photoUrl: _publicProfileImageUrl(fields['pic_uri']),
      coverUrl: _publicProfileImageUrl(fields['cover_uri']),
      bio: _publicProfileText(fields['bio']),
      country: _publicProfileText(fields['country']),
      birthYear: _publicProfileBirthYear(fields['birth_date']),
      joinedAt: _publicProfileDate(fields['registration_date']),
      // Android's profile divides this field by 43200 for 30-day months.
      watchTime: minutes == null ? null : Duration(minutes: minutes),
      watchedEpisodes: _publicProfileNonnegativeInt(
        statistics['episodes_views'],
      ),
      watchedMovies: _publicProfileNonnegativeInt(statistics['movies_views']),
      commentCount: comments
          ? _publicProfileNonnegativeInt(statistics['comments'])
          : null,
      reviewCount: reviews
          ? _publicProfileNonnegativeInt(statistics['reviews'])
          : null,
      showFavorites:
          owner || _publicProfileVisibility(visibility['show_fav_to_users']),
      showComments: comments,
      showReviews: reviews,
    );
  }

  /// Preview for the authenticated owner before the remote stats are loaded.
  factory AnimeWitcherPublicProfile.fromCachedOwner(
    AnimeWitcherProfile profile,
  ) => AnimeWitcherPublicProfile._fromFields(
    profile.documentId,
    <String, dynamic>{
      'user_name': profile.userName,
      'pic_uri': profile.photoUrl,
      'cover_uri': profile.coverUrl,
      'bio': profile.bio,
      'country': profile.country,
      'birth_date': profile.birthYear,
    },
    owner: true,
  );
}

@immutable
class AnimeWitcherPublicFavoritesPage {
  const AnimeWitcherPublicFavoritesPage({
    required this.items,
    required this.cursor,
    required this.hasMore,
  });

  final List<MultimediaItem> items;
  final FirestoreDocument? cursor;
  final bool hasMore;
}

/// Pagination can step over under-review rows without returning their dates,
/// IDs, or content to the presentation layer.
class AnimeWitcherPublicActivityCursor {
  const AnimeWitcherPublicActivityCursor._(
    this._target,
    this._kind,
    this._sort,
    this._boundary,
  );

  final String _target;
  final AnimeWitcherSocialKind _kind;
  final AnimeWitcherCommentSort _sort;
  final FirestoreDocument _boundary;
}

@immutable
class AnimeWitcherPublicActivityPage {
  const AnimeWitcherPublicActivityPage({
    required this.items,
    required this.cursor,
    required this.hasMore,
  });

  final List<AnimeWitcherComment> items;
  final AnimeWitcherPublicActivityCursor? cursor;
  final bool hasMore;
}

// Unknown or missing remote visibility is not a grant. Own account settings
// keep their historical defaults and always render their owner's sections.
bool _publicProfileVisibility(Object? value) => switch (value) {
  true || 1 => true,
  String text => const {'true', '1'}.contains(text.trim().toLowerCase()),
  _ => false,
};

const _publicProfileSectionPrivate = AnimeWitcherAccountException(
  'profile-section-private',
  'The account owner does not share this section.',
);

String? _publicProfileText(Object? value) {
  if (value is! String) return null;
  final text = value.trim();
  return text.isEmpty ? null : text;
}

String? _publicProfileName(Object? raw) {
  final value = _publicProfileText(raw);
  // Legacy accounts can use the sign-in email as their display name. The
  // public query must not fetch the address just to compare the two fields.
  if (value == null || RegExp(r'[^\s@]+@[^\s@]+\.[^\s@]+').hasMatch(value)) {
    return null;
  }
  return value;
}

String? _publicProfileImageUrl(Object? raw) {
  final value = _publicProfileText(raw);
  final uri = value == null ? null : Uri.tryParse(value);
  if (uri == null ||
      !(uri.scheme == 'https' || uri.scheme == 'http') ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return value;
}

String? _publicProfileBirthYear(Object? raw) {
  final text = _publicProfileText(raw is int ? raw.toString() : raw);
  if (text == null) return null;
  final year = normalizeLocalizedDigits(text);
  if (!RegExp(r'^\d{4}$').hasMatch(year)) return null;
  final value = int.parse(year);
  return value >= 1900 && value <= DateTime.now().year ? year : null;
}

int? _publicProfileNonnegativeInt(Object? raw) {
  final value = switch (raw) {
    int number => number,
    String text => int.tryParse(text),
    _ => null,
  };
  // The original counters are integer values. Don't turn malformed or
  // negative fields into a displayed zero.
  return value != null && value >= 0 && value <= 0x7fffffff ? value : null;
}

DateTime? _publicProfileDate(Object? raw) => switch (raw) {
  DateTime time => time,
  String text => DateTime.tryParse(text),
  _ => null,
};

bool _publicProfileCatalogSegment(String id) =>
    id.isNotEmpty &&
    id != '.' &&
    id != '..' &&
    !RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(id) &&
    utf8.encode(id).length <= 1500;

String? _publicProfileFavoriteId(FirestoreDocument document) {
  final reference = _publicProfileText(document.fields['anime_doc_id']);
  if (reference == null) {
    return _publicProfileCatalogSegment(document.id) ? document.id : null;
  }
  const root =
      'projects/${AnimeWitcherAccountConfig.projectId}/databases/(default)/documents/';
  final path = reference.startsWith(root)
      ? reference.substring(root.length)
      : reference;
  final segments = path.split('/');
  if (segments.length == 1 && _publicProfileCatalogSegment(segments[0])) {
    return segments[0];
  }
  return segments.length == 2 &&
          segments.first == 'anime_list' &&
          _publicProfileCatalogSegment(segments[1])
      ? segments[1]
      : null;
}

bool _publicProfileActivityPath(
  FirestoreDocument document,
  AnimeWitcherSocialKind kind,
) {
  final path = document.path;
  final segments = path.split('/');
  // Only paths supported by our native comment and review routes. Exclude
  // arbitrary unrelated collections with the same collection-group name.
  return segments.length >= 4 &&
      segments.every(_publicProfileCatalogSegment) &&
      segments.last == document.id &&
      segments[segments.length - 2] == kind.name &&
      animeWitcherNotificationTargetPath(path) == path;
}

bool _publicProfileHasEcchiTag(Object? raw) {
  final tags = raw is Iterable
      ? raw.whereType<String>()
      : [if (raw is String) raw];
  for (final tag in tags) {
    for (final part in tag.split(RegExp(r'[,|/]+'))) {
      final normalized = part
          .trim()
          .toLowerCase()
          .replaceAll(RegExp(r'[\u064b-\u065f\u0670\s]'), '')
          .replaceAll(RegExp('[إأآ]'), 'ا')
          .replaceAll('ى', 'ي');
      if (normalized == 'ecchi' || normalized == 'ايتشي') return true;
    }
  }
  return false;
}
