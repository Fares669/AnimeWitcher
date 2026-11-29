import '../domain/entity/multimedia_item.dart';
import '../utils/episode_label.dart';
import '../utils/safe_uri.dart';
import 'animewitcher_model_fields.dart' as decode;
import 'firestore_rest_client.dart';

const String animeWitcherNativeProviderId = 'com.fares669.animewitcher.native';

enum AnimeWitcherCommentSort {
  // Declaration order matches the order in the sort menu.
  newest,
  oldest,
  mostLiked;

  static AnimeWitcherCommentSort fromNameOr(
    String name,
    AnimeWitcherCommentSort fallback,
  ) {
    for (final sort in values) {
      if (sort.name == name) return sort;
    }
    return fallback;
  }

  String get orderField =>
      this == AnimeWitcherCommentSort.mostLiked ? 'likes' : 'date';

  bool get descending => this != AnimeWitcherCommentSort.oldest;

  /// APK `getListingChoice` defaults comments to `POSTS_NEW`.
  static const AnimeWitcherCommentSort commentsDefault = newest;

  /// APK `getRepliesListingChoice` defaults to `REPLIES_OLD`.
  static const AnimeWitcherCommentSort repliesDefault = oldest;
}

/// Firestore create-map for a reply. Matches APK `RepliesActivity.postReply`:
/// `user_tag` is included only when a mention tag is set.
Map<String, dynamic> animeWitcherReplyWriteFields({
  required String comment,
  required String userId,
  String? userTagId,
}) {
  final tag = userTagId?.trim() ?? '';
  return <String, dynamic>{
    'comment': comment,
    'likes': 0,
    'user_id': userId,
    if (tag.isNotEmpty) 'user_tag': tag,
  };
}

/// Firestore create-map for APK `AddReviewActivity`. `date`, `published`, and
/// the nested `user` map are filled by server-side moderation, not the client.
Map<String, dynamic> animeWitcherReviewWriteFields({
  required String reviewText,
  required String userId,
  required String animeId,
}) {
  return <String, dynamic>{
    'review_text': reviewText,
    'likes': 0,
    'comments': 0,
    'user_id': userId,
    'anime_id': animeId,
  };
}

const int kAnimeWitcherReviewsPageSize = 10;

bool animeWitcherIsReviewPath(String path) {
  final segments = path.split('/');
  return segments.length >= 4 &&
      segments[0] == 'anime_list' &&
      segments[2] == 'reviews';
}

class AnimeWitcherCommentPage {
  const AnimeWitcherCommentPage({
    required this.items,
    required this.cursor,
    required this.hasMore,
  });

  final List<AnimeWitcherComment> items;
  final FirestoreDocument? cursor;
  final bool hasMore;
}

enum AnimeWitcherSocialKind { comments, reviews }

class AnimeWitcherCommentTarget {
  const AnimeWitcherCommentTarget({
    required this.collectionPath,
    required this.sourceDocumentPath,
    required this.title,
    this.kind = AnimeWitcherSocialKind.comments,
    this.animeId,
    this.mangaId,
    this.mangaName,
    this.episodeId,
    this.episodeName,
    this.newsId,
    this.characterId,
    this.characterName,
  });

  final String collectionPath;
  final String sourceDocumentPath;
  final String title;
  final AnimeWitcherSocialKind kind;
  final String? animeId;
  final String? mangaId;
  final String? mangaName;
  final String? episodeId;
  final String? episodeName;
  final String? newsId;
  final String? characterId;
  final String? characterName;

  bool get isReviews => kind == AnimeWitcherSocialKind.reviews;

  Map<String, dynamic> get publishFields => <String, dynamic>{
    if (animeId?.isNotEmpty == true) 'anime_id': animeId,
    if (mangaId?.isNotEmpty == true) 'manga_id': mangaId,
    if (mangaName?.isNotEmpty == true) 'manga_name': mangaName,
    if (episodeId?.isNotEmpty == true) 'episode_id': episodeId,
    if (episodeName?.isNotEmpty == true) 'episode_name': episodeName,
    if (newsId?.isNotEmpty == true) 'new_id': newsId,
    if (characterId?.isNotEmpty == true) 'character_id': characterId,
    if (characterName?.isNotEmpty == true) 'character_name': characterName,
  };
}

class AnimeWitcherComment {
  const AnimeWitcherComment({
    required this.id,
    required this.path,
    required this.text,
    required this.userId,
    required this.userName,
    required this.likes,
    required this.replies,
    required this.spoiler,
    this.userPhotoUrl,
    this.date,
    this.animeId,
    this.mangaId,
    this.mangaName,
    this.episodeId,
    this.episodeName,
    this.characterId,
    this.characterName,
    this.newsId,
    this.repliesClosed = false,
    this.likedByMe = false,
    this.published = true,
  });

  final String id;
  final String path;
  final String text;
  final String userId;
  final String userName;
  final String? userPhotoUrl;
  final int likes;
  final int replies;
  final bool spoiler;
  final DateTime? date;
  final String? animeId;
  final String? mangaId;
  final String? mangaName;
  final String? episodeId;
  final String? episodeName;
  final String? characterId;
  final String? characterName;
  final String? newsId;
  final bool repliesClosed;
  final bool likedByMe;
  final bool published;

  String get repliesCollectionPath => '$path/replies';

  bool get isReview => animeWitcherIsReviewPath(path);

  AnimeWitcherComment copyWith({
    String? text,
    int? likes,
    int? replies,
    bool? spoiler,
    bool? likedByMe,
    bool? repliesClosed,
    bool? published,
  }) {
    return AnimeWitcherComment(
      id: id,
      path: path,
      text: text ?? this.text,
      userId: userId,
      userName: userName,
      likes: likes ?? this.likes,
      replies: replies ?? this.replies,
      spoiler: spoiler ?? this.spoiler,
      userPhotoUrl: userPhotoUrl,
      date: date,
      animeId: animeId,
      mangaId: mangaId,
      mangaName: mangaName,
      episodeId: episodeId,
      episodeName: episodeName,
      characterId: characterId,
      characterName: characterName,
      newsId: newsId,
      repliesClosed: repliesClosed ?? this.repliesClosed,
      likedByMe: likedByMe ?? this.likedByMe,
      published: published ?? this.published,
    );
  }

  factory AnimeWitcherComment.fromDocument(
    FirestoreDocument document, {
    bool likedByMe = false,
    String? fallbackUserName,
    String? fallbackUserPhotoUrl,
  }) {
    final fields = document.fields;
    final user = decode.stringMap(fields['user']);
    final isReview = animeWitcherIsReviewPath(document.path);
    return AnimeWitcherComment(
      id: document.id,
      path: document.path,
      text: decode.text(
        isReview
            ? (fields['review_text'] ?? fields['comment'])
            : fields['comment'],
      ),
      userId: decode.text(fields['user_id']),
      userName: _firstNonEmpty(<dynamic>[
        user['name'],
        user['user_name'],
        fallbackUserName,
        'AnimeWitcher User',
      ]),
      userPhotoUrl:
          decode.optionalText(user['pic'] ?? user['pic_uri']) ??
          decode.optionalText(fallbackUserPhotoUrl),
      likes: _intValue(fields['likes']),
      replies: fields.containsKey('replies')
          ? _intValue(fields['replies'])
          : _intValue(fields['comments']),
      spoiler: isReview ? false : fields['spoiler'] == true,
      date: decode.localDate(fields['date']),
      animeId: decode.optionalText(fields['anime_id']),
      mangaId: _mangaDocumentId(fields['manga_id']),
      mangaName: fields['manga_name'] is String
          ? decode.optionalText(fields['manga_name'])
          : null,
      episodeId: decode.optionalText(fields['episode_id']),
      episodeName: decode.optionalText(fields['episode_name']),
      characterId: decode.optionalText(fields['character_id']),
      characterName: decode.optionalText(fields['character_name']),
      newsId: decode.optionalText(fields['new_id']),
      repliesClosed: fields['replies_closed'] == true,
      likedByMe: likedByMe,
      published: fields['published'] != false,
    );
  }
}

/// Untagged (and historical Local/Remote) items keep the legacy routing.
/// An explicitly different provider must never resolve to Witcher account
/// documents, even if its URL or server-side ID happens to match.
bool isAnimeWitcherAccountItem(MultimediaItem item) {
  final provider = item.provider?.trim() ?? '';
  return provider.isEmpty ||
      provider == 'Local' ||
      provider == 'Remote' ||
      provider == 'AnimeWitcher' ||
      provider == animeWitcherNativeProviderId;
}

bool isAnimeWitcherCommentItem(MultimediaItem item) {
  return isAnimeWitcherAccountItem(item) &&
      (item.provider?.trim() == animeWitcherNativeProviderId ||
          item.provider?.trim() == 'AnimeWitcher' ||
          item.url.toLowerCase().contains('animewitcher.com/watch/'));
}

AnimeWitcherCommentTarget? animeWitcherAnimeCommentTarget(MultimediaItem item) {
  final animeId = animeWitcherAnimeIdFromItem(item);
  if (animeId.isEmpty) return null;
  final sourcePath = 'anime_list/$animeId';
  return AnimeWitcherCommentTarget(
    collectionPath: '$sourcePath/comments',
    sourceDocumentPath: sourcePath,
    title: item.title,
    animeId: animeId,
  );
}

// A Firestore document ID is one literal path segment; spaces and percent
// signs can be part of a title. Never interpolate arbitrary URLs or paths.
final _invalidMangaId = RegExp(r'[/\\\x00-\x1f\x7f]');

String? _mangaDocumentId(Object? raw) {
  if (raw is! String) return null;
  final id = raw.trim();
  if (id.isEmpty || id == '.' || id == '..' || _invalidMangaId.hasMatch(id)) {
    return null;
  }
  return id;
}

/// The 1.5.0 manga details action points at this work's comments. Its
/// AddCommentActivity writes both manga_id and manga_name for the work tag.
AnimeWitcherCommentTarget? animeWitcherMangaCommentTarget(MultimediaItem item) {
  if (item.contentType != MultimediaContentType.manga ||
      !isAnimeWitcherAccountItem(item)) {
    return null;
  }
  final uri = safeTryParseUri(item.url);
  if (uri == null ||
      !const {'https', 'http'}.contains(uri.scheme) ||
      !const {'animewitcher.com', 'www.animewitcher.com'}.contains(uri.host)) {
    return null;
  }
  // pathSegments decodes exactly once. E.g. %2520 is a literal %20.
  final List<String> parts;
  try {
    parts = uri.pathSegments;
  } on FormatException {
    return null;
  }
  if (parts.length != 2 || parts.first != 'manga') return null;
  final id = _mangaDocumentId(parts.last);
  final explicit = item.syncData?['mangaId']?.trim() ?? '';
  if (id == null || (explicit.isNotEmpty && explicit != id)) return null;
  final name = item.title.trim().isEmpty ? id : item.title.trim();
  final sourcePath = 'manga_list/$id';
  return AnimeWitcherCommentTarget(
    collectionPath: '$sourcePath/comments',
    sourceDocumentPath: sourcePath,
    title: name,
    mangaId: id,
    mangaName: name,
  );
}

AnimeWitcherCommentTarget? animeWitcherAnimeReviewTarget(MultimediaItem item) {
  final animeId = animeWitcherAnimeIdFromItem(item);
  if (animeId.isEmpty) return null;
  final sourcePath = 'anime_list/$animeId';
  return AnimeWitcherCommentTarget(
    collectionPath: '$sourcePath/reviews',
    sourceDocumentPath: sourcePath,
    title: item.title,
    kind: AnimeWitcherSocialKind.reviews,
    animeId: animeId,
  );
}

AnimeWitcherCommentTarget? animeWitcherEpisodeCommentTarget(
  MultimediaItem parent,
  Episode episode,
) {
  // Episode URLs can embed a Witcher-looking ID even for another provider.
  if (!isAnimeWitcherAccountItem(parent)) return null;
  var animeId = animeWitcherAnimeIdFromItem(parent);
  var episodeId = '';
  final parts = episode.url.split('|');
  if (parts.length >= 2) {
    if (animeId.isEmpty) animeId = _decode(parts.first);
    episodeId = _decode(parts.sublist(1).join('|'));
  }
  if (animeId.isEmpty || episodeId.isEmpty) return null;
  final sourcePath = 'anime_list/$animeId/episodes/$episodeId';
  final episodeName = formatEpisodeLabel(
    episode: episode.episode,
    title: episode.name,
    isFinal: episode.isFinal,
    serverName: episode.serverName,
  );
  return AnimeWitcherCommentTarget(
    collectionPath: '$sourcePath/comments',
    sourceDocumentPath: sourcePath,
    title: '${parent.title} • $episodeName',
    animeId: animeId,
    episodeId: episodeId,
    episodeName: episodeName,
  );
}

AnimeWitcherCommentTarget animeWitcherNewsCommentTarget(NewsItem item) {
  final fallback = 'news/${item.id}';
  final sourcePath = _normalizeDocumentPath(item.docRef) ?? fallback;
  final newsId = sourcePath.split('/').isEmpty
      ? item.id
      : sourcePath.split('/').last;
  return AnimeWitcherCommentTarget(
    collectionPath: '$sourcePath/comments',
    sourceDocumentPath: sourcePath,
    title: item.title,
    newsId: newsId,
  );
}

String animeWitcherAnimeIdFromItem(MultimediaItem item) {
  if (!isAnimeWitcherAccountItem(item)) return '';
  final uri = safeTryParseUri(item.url);
  if (uri != null && uri.pathSegments.isNotEmpty) {
    final value = uri.pathSegments.last.trim();
    if (value.isNotEmpty) return value;
  }
  return '';
}

String animeWitcherAnimeRatingPath(String animeId, String userDocId) {
  return 'anime_list/$animeId/ratings/$userDocId';
}

String animeWitcherMangaIdFromItem(MultimediaItem item) {
  final explicit = item.syncData?['mangaId']?.trim() ?? '';
  if (explicit.isNotEmpty) return explicit;
  final uri = safeTryParseUri(item.url);
  if (uri == null || uri.pathSegments.isEmpty) return '';
  return uri.pathSegments.last.trim();
}

String animeWitcherMangaRatingPath(String mangaId, String userDocId) {
  return 'manga_list/$mangaId/ratings/$userDocId';
}

String? _normalizeDocumentPath(String? raw) {
  var value = raw?.trim() ?? '';
  if (value.isEmpty) return null;
  const marker = '/documents/';
  final markerIndex = value.indexOf(marker);
  if (markerIndex >= 0) value = value.substring(markerIndex + marker.length);
  value = value
      .replaceFirst(RegExp(r'^/+'), '')
      .replaceFirst(RegExp(r'/+$'), '');
  return value.isEmpty ? null : value;
}

String _decode(String value) {
  try {
    return safeDecodeUriComponent(value);
  } catch (_) {
    return value;
  }
}

String _firstNonEmpty(Iterable<dynamic> values) {
  for (final raw in values) {
    final value = decode.text(raw);
    if (value.isNotEmpty) return value;
  }
  return '';
}

int _intValue(dynamic raw) {
  if (raw is num) return raw.toInt();
  return int.tryParse(raw?.toString() ?? '') ?? 0;
}
