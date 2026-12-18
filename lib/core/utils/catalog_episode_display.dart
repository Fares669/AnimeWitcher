import 'catalog_vocabulary.dart';
import 'episode_label.dart';

final _arabicNumberedEpisode = RegExp(r'^(?:ال)?حلق[ةه]');

/// A display-only translation for standardized catalogue episode labels.
/// Titles written by the source, identifiers and saved labels stay intact.
String englishCatalogEpisodeLabel(String raw) {
  final clean = raw.trim();
  if (clean == 'الفيلم' || clean == 'فيلم') return 'Movie';
  if (clean == 'الحلقة الخاصة') return 'Special episode';
  if (clean == 'الحلقة الأخيرة' || clean == 'الحلقة الاخيرة')
    return 'Final episode';
  final version = catalogEnglishLabel('versions', clean);
  if (version != clean) return version;
  if (!_arabicNumberedEpisode.hasMatch(clean)) return raw;
  final number = episodeNumberFromGenericLabel(clean);
  if (number == null) return raw;
  return 'Episode $number${hasFinalEpisodeSuffix(clean) ? ' (final)' : ''}';
}
