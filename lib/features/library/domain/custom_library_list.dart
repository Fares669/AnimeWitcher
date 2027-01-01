import 'package:flutter/widgets.dart' show StringCharacters;

import '../../../core/account/animewitcher_comment_models.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/utils/safe_uri.dart';

const customListNameLimit = 80;
const customListDescriptionLimit = 500;

/// Metadata for one of the 24 built-in custom list cover presets, matching
/// AnimeWitcher Android v1.5.1 (`CustomListCover`).
final class CustomListCoverPreset {
  const CustomListCoverPreset({
    required this.style,
    required this.colorValue,
    required this.symbol,
    required this.englishLabel,
    required this.arabicLabel,
  });

  final int style;
  final int colorValue;
  final String symbol;
  final String englishLabel;
  final String arabicLabel;

  /// Presets 16..23 draw a top-left to bottom-right dark gradient over
  /// [colorValue], matching `CustomListCover.FIRST_GRADIENT_PRESET`.
  bool get isGradient => style >= CustomListCover.firstGradientPreset;
}

/// Cover artwork for a custom list: either one of the 24 official preset
/// styles (`{'style': 0..23}`) or an anime poster from the list
/// (`{'anime_id': id, 'poster_uri': url}`).
final class CustomListCover {
  const CustomListCover._({
    this.style,
    this.animeId,
    this.posterUrl,
  });

  factory CustomListCover.preset(int style) {
    final normalized = style >= 0 && style < presets.length ? style : 0;
    return CustomListCover._(style: normalized);
  }

  factory CustomListCover.poster({
    required String animeId,
    required String posterUrl,
  }) {
    final id = animeId.trim();
    final url = _sanitizedPosterUrl(posterUrl);
    if (id.isEmpty || url.isEmpty) {
      return defaultCover;
    }
    return CustomListCover._(animeId: id, posterUrl: url);
  }

  static const int firstGradientPreset = 16;

  static const CustomListCover defaultCover = CustomListCover._(style: 0);

  /// Display order in the cover picker dialog, matching `CustomListCover.PICKER_ORDER`.
  static const List<int> pickerOrder = <int>[
    0,
    3,
    4,
    2,
    14,
    13,
    10,
    8,
    17,
    16,
    15,
    18,
    5,
    7,
    1,
    23,
    20,
    22,
    9,
    21,
    11,
    19,
    6,
    12,
  ];

  static const List<CustomListCoverPreset> presets = <CustomListCoverPreset>[
    CustomListCoverPreset(
      style: 0,
      colorValue: 0xFF494582,
      symbol: '✦',
      englishLabel: 'Stars',
      arabicLabel: 'النجوم',
    ),
    CustomListCoverPreset(
      style: 1,
      colorValue: 0xFF263456,
      symbol: '🌙',
      englishLabel: 'Night watch',
      arabicLabel: 'مشاهدة ليلية',
    ),
    CustomListCoverPreset(
      style: 2,
      colorValue: 0xFF8C3934,
      symbol: '⚡',
      englishLabel: 'Action',
      arabicLabel: 'الأكشن',
    ),
    CustomListCoverPreset(
      style: 3,
      colorValue: 0xFF32685F,
      symbol: '🔖',
      englishLabel: 'Watch later',
      arabicLabel: 'المشاهدة لاحقًا',
    ),
    CustomListCoverPreset(
      style: 4,
      colorValue: 0xFF755124,
      symbol: '🏆',
      englishLabel: 'Favorites',
      arabicLabel: 'المفضلة',
    ),
    CustomListCoverPreset(
      style: 5,
      colorValue: 0xFF445A86,
      symbol: '🎬',
      englishLabel: 'Movies',
      arabicLabel: 'الأفلام',
    ),
    CustomListCoverPreset(
      style: 6,
      colorValue: 0xFF773D5A,
      symbol: '📚',
      englishLabel: 'Manga',
      arabicLabel: 'المانجا',
    ),
    CustomListCoverPreset(
      style: 7,
      colorValue: 0xFF376447,
      symbol: '🧭',
      englishLabel: 'Discover',
      arabicLabel: 'الاستكشاف',
    ),
    CustomListCoverPreset(
      style: 8,
      colorValue: 0xFF483270,
      symbol: '🌌',
      englishLabel: 'Fantasy',
      arabicLabel: 'الفانتازيا',
    ),
    CustomListCoverPreset(
      style: 9,
      colorValue: 0xFF205877,
      symbol: '🚀',
      englishLabel: 'Science fiction',
      arabicLabel: 'الخيال العلمي',
    ),
    CustomListCoverPreset(
      style: 10,
      colorValue: 0xFF46724C,
      symbol: '🗺️',
      englishLabel: 'Adventure',
      arabicLabel: 'المغامرات',
    ),
    CustomListCoverPreset(
      style: 11,
      colorValue: 0xFF9A4C24,
      symbol: '🏀',
      englishLabel: 'Sports',
      arabicLabel: 'الرياضة',
    ),
    CustomListCoverPreset(
      style: 12,
      colorValue: 0xFF59517D,
      symbol: '🎧',
      englishLabel: 'Music',
      arabicLabel: 'الموسيقى',
    ),
    CustomListCoverPreset(
      style: 13,
      colorValue: 0xFF8B6330,
      symbol: '😄',
      englishLabel: 'Comedy',
      arabicLabel: 'الكوميديا',
    ),
    CustomListCoverPreset(
      style: 14,
      colorValue: 0xFF913F65,
      symbol: '💗',
      englishLabel: 'Romance',
      arabicLabel: 'الرومانسية',
    ),
    CustomListCoverPreset(
      style: 15,
      colorValue: 0xFF384B55,
      symbol: '🔍',
      englishLabel: 'Mystery',
      arabicLabel: 'الغموض',
    ),
    CustomListCoverPreset(
      style: 16,
      colorValue: 0xFF2A70AA,
      symbol: '🎒',
      englishLabel: 'School life',
      arabicLabel: 'الحياة المدرسية',
    ),
    CustomListCoverPreset(
      style: 17,
      colorValue: 0xFF51866A,
      symbol: '🍵',
      englishLabel: 'Slice of life',
      arabicLabel: 'الحياة اليومية',
    ),
    CustomListCoverPreset(
      style: 18,
      colorValue: 0xFFA13750,
      symbol: '👻',
      englishLabel: 'Horror',
      arabicLabel: 'الرعب',
    ),
    CustomListCoverPreset(
      style: 19,
      colorValue: 0xFF4D6588,
      symbol: '🤖',
      englishLabel: 'Mecha',
      arabicLabel: 'الروبوتات العملاقة',
    ),
    CustomListCoverPreset(
      style: 20,
      colorValue: 0xFF7349B2,
      symbol: '🔮',
      englishLabel: 'Supernatural',
      arabicLabel: 'الخوارق',
    ),
    CustomListCoverPreset(
      style: 21,
      colorValue: 0xFF9D513B,
      symbol: '🏯',
      englishLabel: 'Historical',
      arabicLabel: 'أعمال تاريخية',
    ),
    CustomListCoverPreset(
      style: 22,
      colorValue: 0xFF4761A4,
      symbol: '🚪',
      englishLabel: 'Another world',
      arabicLabel: 'عالم آخر',
    ),
    CustomListCoverPreset(
      style: 23,
      colorValue: 0xFFAE7540,
      symbol: '💿',
      englishLabel: 'Classics',
      arabicLabel: 'الكلاسيكيات',
    ),
  ];

  final int? style;
  final String? animeId;
  final String? posterUrl;

  bool get isPoster =>
      animeId != null &&
      animeId!.isNotEmpty &&
      posterUrl != null &&
      posterUrl!.isNotEmpty;

  CustomListCoverPreset get preset {
    final index = style ?? 0;
    return presets[index >= 0 && index < presets.length ? index : 0];
  }

  /// Firestore representation matching `CustomListCover.data()` in Android v1.5.1.
  Map<String, Object?> toFirestoreMap() => isPoster
      ? <String, Object?>{'anime_id': animeId!, 'poster_uri': posterUrl!}
      : <String, Object?>{'style': style ?? 0};

  Map<String, Object?> toJson() => isPoster
      ? <String, Object?>{'animeId': animeId!, 'posterUrl': posterUrl!}
      : <String, Object?>{'style': style ?? 0};

  factory CustomListCover.fromFirestore(Object? raw) {
    if (raw is! Map) return defaultCover;
    final rawPoster = raw['poster_uri']?.toString().trim() ?? '';
    final rawAnimeId = raw['anime_id']?.toString().trim() ?? '';
    if (rawPoster.isNotEmpty && rawAnimeId.isNotEmpty) {
      return CustomListCover.poster(animeId: rawAnimeId, posterUrl: rawPoster);
    }
    final rawStyle = raw['style'];
    final parsedStyle = rawStyle is num
        ? rawStyle.toInt()
        : int.tryParse(rawStyle?.toString() ?? '');
    if (parsedStyle != null && parsedStyle >= 0 && parsedStyle < presets.length) {
      return CustomListCover.preset(parsedStyle);
    }
    return defaultCover;
  }

  factory CustomListCover.fromJson(Object? raw) {
    if (raw == null) return defaultCover;
    if (raw is! Map) {
      throw const FormatException('Invalid custom list cover');
    }
    final animeId = (raw['animeId'] ?? raw['anime_id'])?.toString().trim() ?? '';
    final posterUrl =
        (raw['posterUrl'] ?? raw['poster_uri'])?.toString().trim() ?? '';
    if (animeId.isNotEmpty && posterUrl.isNotEmpty) {
      return CustomListCover.poster(animeId: animeId, posterUrl: posterUrl);
    }
    final rawStyle = raw['style'];
    if (rawStyle is int && rawStyle >= 0 && rawStyle < presets.length) {
      return CustomListCover.preset(rawStyle);
    }
    return defaultCover;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CustomListCover &&
          other.style == style &&
          other.animeId == animeId &&
          other.posterUrl == posterUrl;

  @override
  int get hashCode => Object.hash(style, animeId, posterUrl);
}

/// A custom anime list, synced with AnimeWitcher when signed in or cached
/// locally when browsing as a guest.
final class CustomLibraryList {
  CustomLibraryList({
    required this.id,
    required this.name,
    required this.description,
    this.cover = CustomListCover.defaultCover,
    Iterable<MultimediaItem> items = const [],
  }) : items = List.unmodifiable(items);

  final String id;
  final String name;
  final String description;
  final CustomListCover cover;
  final List<MultimediaItem> items;

  String? get coverUrl => cover.isPoster ? cover.posterUrl : null;

  bool containsTitle(MultimediaItem item) {
    final key = customListTitleKey(item);
    return key != null && items.any((stored) => stored.url == key);
  }

  CustomLibraryList copyWith({
    String? name,
    String? description,
    CustomListCover? cover,
    Iterable<MultimediaItem>? items,
  }) => CustomLibraryList(
    id: id,
    name: name ?? this.name,
    description: description ?? this.description,
    cover: cover ?? this.cover,
    items: items ?? this.items,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'description': description,
    'cover': cover.toJson(),
    'items': [
      for (final item in items)
        {
          'title': item.title,
          'url': item.url,
          'posterUrl': item.posterUrl,
          'type': item.contentType.name,
          if (item.year != null) 'year': item.year,
        },
    ],
  };

  factory CustomLibraryList.fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final name = json['name'];
    final description = json['description'];
    final rows = json['items'];
    if (id is! String ||
        !_storedListId.hasMatch(id) ||
        name is! String ||
        !isCustomListNameValid(name) ||
        description is! String ||
        !isCustomListDescriptionValid(description) ||
        rows is! List<Object?>) {
      throw const FormatException('Invalid custom list');
    }

    final cover = CustomListCover.fromJson(json['cover']);
    final seen = <String>{};
    final items = <MultimediaItem>[];
    for (final row in rows) {
      final item = _storedTitle(row);
      if (item == null) continue;
      if (!seen.add(item.url)) {
        throw const FormatException('Duplicate custom list item');
      }
      items.add(item);
    }
    return CustomLibraryList(
      id: id,
      name: name.trim(),
      description: description.trim(),
      cover: cover,
      items: items,
    );
  }
}

final _storedListId = RegExp(r'^[a-zA-Z0-9_-]{1,80}$');
final _invalidNativeId = RegExp(r'[/\\\x00-\x1F\x7F]');

bool isCustomListNameValid(String name) =>
    name.trim().isNotEmpty &&
    name.trim().characters.length <= customListNameLimit;

bool isCustomListDescriptionValid(String description) =>
    description.trim().characters.length <= customListDescriptionLimit;

String _sanitizedPosterUrl(String raw) {
  final image = safeTryParseUri(raw);
  return image != null &&
          image.host.isNotEmpty &&
          image.userInfo.isEmpty &&
          (image.scheme == 'https' || image.scheme == 'http')
      ? image.toString()
      : '';
}

/// Extracts the canonical AnimeWitcher anime document ID for custom lists.
/// Custom lists currently support anime only (`/watch/{id}`).
String? customListAnimeId(MultimediaItem item) {
  if (!isAnimeWitcherAccountItem(item)) return null;
  final type = item.contentType;
  if (!_isCustomListContentType(type)) return null;
  return _nativeCustomListAnimeId(item.url);
}

bool _isCustomListContentType(MultimediaContentType type) =>
    type == MultimediaContentType.anime ||
    type == MultimediaContentType.movie ||
    type == MultimediaContentType.series;

String? _nativeCustomListAnimeId(String url) {
  final uri = safeTryParseUri(url);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.userInfo.isNotEmpty ||
      (uri.host != 'animewitcher.com' && uri.host != 'www.animewitcher.com')) {
    return null;
  }
  // Preserve the legacy tolerance for empty separators. Read every decoded
  // segment as before, but only keep the two endpoints and the count.
  var count = 0;
  var first = '';
  var last = '';
  for (final value in uri.pathSegments) {
    if (value.isEmpty) continue;
    if (count == 0) first = value;
    last = value;
    count++;
  }
  if (count != 2 || first.toLowerCase() != 'watch') {
    return null;
  }
  final id = last.trim();
  if (id.isEmpty || id == '.' || id == '..' || _invalidNativeId.hasMatch(id)) {
    return null;
  }
  return id;
}

/// Canonical native anime item identity (`/watch/{id}`). Manga items are not
/// supported by AnimeWitcher custom lists and return null.
String? customListTitleKey(MultimediaItem item) {
  final id = customListAnimeId(item);
  if (id == null) return null;
  return _nativeCustomListTitleKey(id);
}

String _nativeCustomListTitleKey(String id) => Uri(
      scheme: 'https',
      host: 'animewitcher.com',
      pathSegments: ['watch', id],
    ).toString();

/// Persist only public card fields. Never retain the source object's streams,
/// headers, recommendations or other native/third-party account data.
MultimediaItem? customListTitleSnapshot(MultimediaItem item) {
  final key = customListTitleKey(item);
  final title = item.title.trim();
  if (key == null || title.isEmpty) return null;
  return MultimediaItem(
    title: title,
    url: key,
    posterUrl: _sanitizedPosterUrl(item.posterUrl),
    contentType: item.contentType,
    provider: animeWitcherNativeProviderId,
    year: item.year,
  );
}

/// Projects a remote native anime list row whose fields were already decoded.
/// The caller supplies the native watch URL, not an arbitrary provider item.
/// Keep the same route and artwork validation without building a throwaway
/// multimedia card before constructing the persisted snapshot.
MultimediaItem? customListNativeAnimeCardSnapshot({
  required String title,
  required String url,
  required String posterUrl,
  required int? year,
}) {
  final id = _nativeCustomListAnimeId(url);
  final key = id == null ? null : _nativeCustomListTitleKey(id);
  final trimmed = title.trim();
  if (key == null || trimmed.isEmpty) return null;
  return MultimediaItem(
    title: trimmed,
    url: key,
    posterUrl: _sanitizedPosterUrl(posterUrl),
    contentType: MultimediaContentType.anime,
    provider: animeWitcherNativeProviderId,
    year: year,
  );
}

final _storedContentTypes = MultimediaContentType.values.asNameMap();

MultimediaItem? _storedTitle(Object? row) {
  if (row is! Map<String, Object?> ||
      row['title'] is! String ||
      row['url'] is! String ||
      row['posterUrl'] is! String ||
      row['type'] is! String ||
      (row['year'] != null && row['year'] is! int)) {
    throw const FormatException('Invalid custom list item');
  }
  final typeName = row['type'];
  final type = _storedContentTypes[typeName];
  if (type == null) {
    throw const FormatException('Invalid custom list item type');
  }
  // Gracefully drop legacy device-local manga entries from earlier versions
  // because AnimeWitcher custom lists support anime only.
  if (type == MultimediaContentType.manga) return null;
  // Extract the same fields in the same order as the previous input model.
  // Stored rows are always native; apply the shared identity and sanitizing
  // rules directly rather than constructing a temporary full multimedia card.
  final title = row['title']! as String;
  final url = row['url']! as String;
  final posterUrl = row['posterUrl']! as String;
  final year = row['year'] as int?;
  final id = _isCustomListContentType(type)
      ? _nativeCustomListAnimeId(url)
      : null;
  final key = id == null ? null : _nativeCustomListTitleKey(id);
  final trimmedTitle = title.trim();
  if (key == null || trimmedTitle.isEmpty) {
    throw const FormatException('Invalid native list item');
  }
  return MultimediaItem(
    title: trimmedTitle,
    url: key,
    posterUrl: _sanitizedPosterUrl(posterUrl),
    contentType: type,
    provider: animeWitcherNativeProviderId,
    year: year,
  );
}
