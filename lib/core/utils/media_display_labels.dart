import 'package:flutter/widgets.dart';

import '../domain/entity/manga.dart';
import 'catalog_episode_display.dart';
import 'episode_label.dart';
import 'localized_text.dart';

/// Localizes app-generated titles without translating creative/source names.
String localizedChapterLabel(BuildContext context, MangaChapter chapter) {
  if (!appUsesEnglish(context) || chapter.name.trim().isNotEmpty) {
    return chapter.displayName;
  }
  final number = chapter.number;
  if (number == null) return 'Chapter';
  final value = number == number.truncateToDouble() ? number.toInt() : number;
  return 'Chapter $value';
}

/// Localizes app-generated episode labels and known catalogue vocabulary.
/// Creative names and the source representation are not changed.
EpisodeLabel localizedEpisodeLabel(
  BuildContext context, {
  required int episode,
  String? title,
  String? serverName,
  bool isFinal = false,
}) {
  final resolved = resolveEpisodeLabel(
    episode: episode,
    title: title,
    serverName: serverName,
    isFinal: isFinal,
  );
  if (!appUsesEnglish(context)) return resolved;
  if (episode <= 0 ||
      (serverName?.trim().isNotEmpty ?? false) ||
      (title != null &&
          title.trim().isNotEmpty &&
          (isGenericEpisodeTitle(title) || isStandaloneEpisodeLabel(title)))) {
    final primary = englishCatalogEpisodeLabel(resolved.primary);
    return primary == resolved.primary
        ? resolved
        : EpisodeLabel(primary: primary, secondary: resolved.secondary);
  }
  return EpisodeLabel(
    primary: isFinal || hasFinalEpisodeSuffix(title)
        ? 'Episode $episode (Final)'
        : 'Episode $episode',
    secondary: resolved.secondary,
  );
}
