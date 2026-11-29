import 'multimedia_item.dart';

final _genreSeparator = RegExp(r'[,،|/]');

/// Individual genres as shown on a manga, even for sources that return
/// several labels in one tag. Preserve the first spelling for display.
List<String> mangaGenreLabels(Iterable<String>? tags) {
  final seen = <String>{};
  return [
    for (final raw in tags ?? const <String>[])
      for (final label in raw.split(_genreSeparator).map((s) => s.trim()))
        if (label.isNotEmpty && seen.add(label.toLowerCase())) label,
  ];
}

/// One chapter in an AnimeWitcher Manga/Manhwa title.
///
/// [number] is optional and intentionally a [double]: AnimeWitcher can expose
/// decimal chapters (for example 12.5) and non-numeric specials.
final class MangaChapter {
  const MangaChapter({
    required this.id,
    required this.mangaId,
    required this.url,
    required this.name,
    this.number,
    this.publishedAt,
  });

  final String id;
  final String mangaId;
  final String url;
  final String name;
  final double? number;
  final DateTime? publishedAt;

  String get displayName {
    if (name.trim().isNotEmpty) return name;
    final value = number;
    if (value == null) return 'الفصل';
    return 'الفصل ${value == value.truncateToDouble() ? value.toInt() : value}';
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'mangaId': mangaId,
    'url': url,
    'name': name,
    if (number != null) 'number': number,
    if (publishedAt != null) 'publishedAt': publishedAt!.toIso8601String(),
  };

  static MangaChapter? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, Object?>.from(raw);
    final id = map['id']?.toString().trim() ?? '';
    final mangaId = map['mangaId']?.toString().trim() ?? '';
    final url = map['url']?.toString().trim() ?? '';
    final name = map['name']?.toString() ?? '';
    if (id.isEmpty || mangaId.isEmpty || url.isEmpty || name.trim().isEmpty) {
      return null;
    }
    return MangaChapter(
      id: id,
      mangaId: mangaId,
      url: url,
      name: name,
      number: map['number'] is num
          ? (map['number'] as num).toDouble()
          : double.tryParse(map['number']?.toString() ?? ''),
      publishedAt: DateTime.tryParse(map['publishedAt']?.toString() ?? ''),
    );
  }
}

/// One ordered image page in a Manga/Manhwa chapter.
final class MangaPage {
  const MangaPage({
    required this.index,
    required this.imageUrl,
    this.headers = const <String, String>{},
  });

  final int index;
  final String imageUrl;
  final Map<String, String> headers;
}

/// Home/search projection for a Manga title and its latest chapter.
final class MangaLatestChapter {
  const MangaLatestChapter({
    required this.manga,
    required this.chapter,
  });

  final MultimediaItem manga;
  final MangaChapter chapter;
}

/// Pagination wrapper for latest Manga/Manhwa chapter rows.
final class MangaLatestChapterPage {
  const MangaLatestChapterPage({
    required this.items,
    required this.nextOffset,
    required this.hasMore,
  });

  final List<MangaLatestChapter> items;
  final int nextOffset;
  final bool hasMore;
}
