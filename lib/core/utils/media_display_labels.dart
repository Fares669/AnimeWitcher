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

String? _aniZipCreativeTitle(String? title) {
  if (title == null) return null;
  final creative = realEpisodeTitle(title.trim());
  return creative.isEmpty ? null : creative;
}

/// Uses AniZip's verified English heading only for the creative display line.
/// The source title and all numbered or special-episode labels stay intact.
String episodeCreativeDisplayTitle({
  required bool english,
  String? title,
  String? aniZipEnglishTitle,
}) =>
    (english ? _aniZipCreativeTitle(aniZipEnglishTitle) : null) ??
    realEpisodeTitle(title);

/// Localizes app-generated episode labels and known catalogue vocabulary.
/// AniZip can supply a verified alternate creative line only in English.
/// The source representation is not changed.
EpisodeLabel localizedEpisodeLabel(
  BuildContext context, {
  required int episode,
  String? title,
  String? aniZipEnglishTitle,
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
  final secondary =
      _aniZipCreativeTitle(aniZipEnglishTitle) ?? resolved.secondary;
  if (episode <= 0 ||
      (serverName?.trim().isNotEmpty ?? false) ||
      (title != null &&
          title.trim().isNotEmpty &&
          (isGenericEpisodeTitle(title) || isStandaloneEpisodeLabel(title)))) {
    final primary = englishCatalogEpisodeLabel(resolved.primary);
    return primary == resolved.primary && secondary == resolved.secondary
        ? resolved
        : EpisodeLabel(primary: primary, secondary: secondary);
  }
  return EpisodeLabel(
    primary: isFinal || hasFinalEpisodeSuffix(title)
        ? 'Episode $episode (Final)'
        : 'Episode $episode',
    secondary: secondary,
  );
}
