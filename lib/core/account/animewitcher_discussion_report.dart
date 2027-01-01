import 'animewitcher_comment_models.dart';
import 'animewitcher_notification_models.dart';

/// Reason strings accepted by the native Anime Witcher discussion report sheet.
enum AnimeWitcherDiscussionReportReason { spoiler, offense, spam }

/// A report ID is the authenticated viewer's account document ID, not their
/// Firebase UID and never the ID of the person whose content is reported.
bool animeWitcherValidDiscussionReportId(String id) =>
    id.trim().isNotEmpty &&
    id != '.' &&
    id != '..' &&
    !_invalidReportId.hasMatch(id);

final _invalidReportId = RegExp(r'[/\\\x00-\x1f\x7f]');

/// Limit report writes to canonical, published native discussion documents.
/// A reference normalized from a different or malformed path is not enough.
bool animeWitcherCanReportDiscussion(AnimeWitcherComment comment) {
  if (!comment.published ||
      !animeWitcherValidDiscussionReportId(comment.id) ||
      !animeWitcherValidDiscussionReportId(comment.userId) ||
      !comment.path.endsWith('/${comment.id}')) {
    return false;
  }
  final replySuffix = '/replies/${comment.id}';
  final target = comment.path.endsWith(replySuffix)
      ? comment.path.substring(0, comment.path.length - replySuffix.length)
      : comment.path;
  return animeWitcherNotificationTargetPath(target) == target;
}
