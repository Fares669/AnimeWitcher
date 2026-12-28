import 'animewitcher_account_config.dart';
import 'animewitcher_profile_document_id.dart';
import 'firestore_rest_client.dart';

const animeWitcherNotificationPageSize = 20;

bool _safeSegment(String value) =>
    value.isNotEmpty &&
    value != '.' &&
    value != '..' &&
    !RegExp(r'[/\\%?#\s]').hasMatch(value);

bool animeWitcherOwnsNotificationPath(String path, String profileId) {
  final parts = path.split('/');
  return _safeSegment(profileId) &&
      parts.length == 4 &&
      parts[0] == 'users' &&
      parts[1] == profileId &&
      parts[2] == 'notifications' &&
      _safeSegment(parts[3]);
}

String? _targetPath(dynamic raw, {required bool review}) {
  if (raw is! String) return null;
  const resourcePrefix =
      'projects/${AnimeWitcherAccountConfig.projectId}/databases/(default)/documents/';
  var path = raw.startsWith(resourcePrefix)
      ? raw.substring(resourcePrefix.length)
      : raw;
  path = path.replaceFirst(RegExp(r'^/+'), '').replaceFirst(RegExp(r'/+$'), '');
  final parts = path.split('/');
  // IDs may contain spaces; REST encodes each segment before requesting it.
  if (!parts.every(
    (part) =>
        part.isNotEmpty &&
        part != '.' &&
        part != '..' &&
        !RegExp(r'[/\\\x00-\x1f\x7f]').hasMatch(part),
  )) {
    return null;
  }
  if (review) {
    return parts.length == 4 &&
            parts[0] == 'anime_list' &&
            parts[2] == 'reviews'
        ? path
        : null;
  }
  if (parts.length == 4 &&
      const {
        'anime_list',
        'characters_list',
        'news',
        'manga_list',
      }.contains(parts[0]) &&
      parts[2] == 'comments') {
    return path;
  }
  if (parts.length == 6 &&
      parts[0] == 'anime_list' &&
      parts[2] == 'episodes' &&
      parts[4] == 'comments') {
    return path;
  }
  return null;
}

String? animeWitcherNotificationTargetPath(String? path) =>
    _targetPath(path, review: true) ?? _targetPath(path, review: false);

class AnimeWitcherNotificationPage {
  const AnimeWitcherNotificationPage({
    required this.items,
    required this.cursor,
    required this.hasMore,
  });
  final List<AnimeWitcherNotification> items;
  final FirestoreDocument? cursor;
  final bool hasMore;
}

class AnimeWitcherNotification {
  const AnimeWitcherNotification({
    required this.path,
    required this.type,
    required this.clicked,
    required this.actorName,
    this.actorId,
    this.actorPhotoUrl,
    this.date,
    this.targetPath,
    this.contextName,
    this.actorNameIsFallback = false,
  });

  final String path;
  final String type;
  final bool clicked;
  final String actorName;
  final String? actorId;
  final bool actorNameIsFallback;
  final String? actorPhotoUrl;
  final DateTime? date;
  final String? targetPath;
  final String? contextName;

  /// Only known social events advertise a profile target. System messages and
  /// older payloads without an explicit sender should keep their old behavior.
  String? get actorProfileId => actionText == null ? null : actorId;

  String displayActorName({required bool english}) =>
      english && actorNameIsFallback ? 'Someone' : actorName;

  String? get actionText => displayAction(english: false);

  String? displayAction({required bool english}) {
    for (final prefix in const [
      'review',
      'anime_comment',
      'episode_comment',
      'character_comment',
      'news_comment',
      'manga_comment',
    ]) {
      if (!type.startsWith('${prefix}_')) continue;
      final action = type.substring(prefix.length + 1);
      if (english) {
        final subject = prefix == 'review' ? 'your review' : 'your comment';
        return switch (action) {
          'like' => 'liked $subject',
          'reply' => 'replied to $subject',
          'reply_like' => 'liked your reply',
          'reply_tag' => 'mentioned you in a reply',
          _ => null,
        };
      }
      final subject = prefix == 'review' ? 'مراجعتك' : 'تعليقك';
      return switch (action) {
        'like' =>
          prefix == 'manga_comment' ? 'أعجب بتعليقك' : 'أعجب بـ$subject',
        'reply' => 'رد على $subject',
        'reply_like' => 'أعجب بردك',
        'reply_tag' => 'أشار إليك في رد',
        _ => null,
      };
    }
    return null;
  }

  String get message => actionText == null
      ? 'إشعار جديد، يرجى تحديث التطبيق لعرضه'
      : '$actorName $actionText${contextName == null ? '' : ' • $contextName'}';

  AnimeWitcherNotification copyWith({required bool clicked}) =>
      AnimeWitcherNotification(
        path: path,
        type: type,
        clicked: clicked,
        actorName: actorName,
        actorId: actorId,
        actorNameIsFallback: actorNameIsFallback,
        actorPhotoUrl: actorPhotoUrl,
        date: date,
        targetPath: targetPath,
        contextName: contextName,
      );

  factory AnimeWitcherNotification.fromDocument(FirestoreDocument document) {
    final fields = document.fields;
    final actor = fields['user'] is Map
        ? fields['user'] as Map
        : const <dynamic, dynamic>{};
    String? text(dynamic raw) =>
        raw is String && raw.trim().isNotEmpty ? raw.trim() : null;
    final type = text(fields['type']) ?? '';
    final name = text(actor['name']);
    final photo = text(actor['pic']);
    // AnimeWitcher NotificationModel reads the actor's ID from this top-level
    // field, independently of the nested user display metadata.
    final actorId = fields['user_id'];
    final uri = photo == null ? null : Uri.tryParse(photo);
    return AnimeWitcherNotification(
      path: document.path,
      type: type,
      clicked: fields['clicked'] == true,
      actorName: name ?? 'مستخدم',
      actorId: actorId is String && isAnimeWitcherProfileDocumentId(actorId)
          ? actorId
          : null,
      actorNameIsFallback: name == null,
      actorPhotoUrl:
          uri != null &&
              uri.hasAuthority &&
              (uri.scheme == 'http' || uri.scheme == 'https')
          ? photo
          : null,
      date: fields['date'] is DateTime ? fields['date'] as DateTime : null,
      contextName: type.startsWith('manga_comment_')
          ? text(fields['manga_name'])
          : text(fields['character_name']) ?? text(fields['anime_name']),
      targetPath: fields['review_doc_ref'] != null
          ? _targetPath(fields['review_doc_ref'], review: true)
          : _targetPath(fields['comment_doc_ref'], review: false),
    );
  }
}
