import 'package:flutter/widgets.dart' show StringCharacters;

import '../../../core/account/animewitcher_comment_models.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/utils/safe_uri.dart';

const customListNameLimit = 80;
const customListDescriptionLimit = 500;

/// A device-local list, independent of the built-in membership categories.
final class CustomLibraryList {
  CustomLibraryList({
    required this.id,
    required this.name,
    required this.description,
    Iterable<MultimediaItem> items = const [],
  }) : items = List.unmodifiable(items);

  final String id;
  final String name;
  final String description;
  final List<MultimediaItem> items;

  String? get coverUrl {
    for (final item in items) {
      if (item.posterUrl.isNotEmpty) return item.posterUrl;
    }
    return null;
  }

  bool containsTitle(MultimediaItem item) {
    final key = customListTitleKey(item);
    return key != null && items.any((stored) => stored.url == key);
  }

  CustomLibraryList copyWith({
    String? name,
    String? description,
    Iterable<MultimediaItem>? items,
  }) => CustomLibraryList(
    id: id,
    name: name ?? this.name,
    description: description ?? this.description,
    items: items ?? this.items,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'description': description,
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

    final seen = <String>{};
    final items = <MultimediaItem>[];
    for (final row in rows) {
      final item = _storedTitle(row);
      if (!seen.add(item.url)) {
        throw const FormatException('Duplicate custom list item');
      }
      items.add(item);
    }
    return CustomLibraryList(
      id: id,
      name: name.trim(),
      description: description.trim(),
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

/// Canonical native item identity. `/watch/X` and `/manga/X` are distinct.
/// Provider tags alone are not enough to consider an arbitrary URL native.
String? customListTitleKey(MultimediaItem item) {
  if (!isAnimeWitcherAccountItem(item)) return null;
  final type = item.contentType;
  if (type != MultimediaContentType.anime &&
      type != MultimediaContentType.movie &&
      type != MultimediaContentType.series &&
      type != MultimediaContentType.manga) {
    return null;
  }
  final uri = safeTryParseUri(item.url);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.userInfo.isNotEmpty ||
      (uri.host != 'animewitcher.com' && uri.host != 'www.animewitcher.com')) {
    return null;
  }
  final path = type == MultimediaContentType.manga ? 'manga' : 'watch';
  final segments = uri.pathSegments.where((value) => value.isNotEmpty).toList();
  if (segments.length != 2 || segments.first.toLowerCase() != path) return null;
  final id = segments.last.trim();
  if (id.isEmpty || id == '.' || id == '..' || _invalidNativeId.hasMatch(id)) {
    return null;
  }
  return Uri(
    scheme: 'https',
    host: 'animewitcher.com',
    pathSegments: [path, id],
  ).toString();
}

/// Persist only public card fields. Never retain the source object's streams,
/// headers, recommendations or other native/third-party account data.
MultimediaItem? customListTitleSnapshot(MultimediaItem item) {
  final key = customListTitleKey(item);
  final title = item.title.trim();
  if (key == null || title.isEmpty) return null;
  final image = safeTryParseUri(item.posterUrl);
  final poster =
      image != null &&
          image.host.isNotEmpty &&
          image.userInfo.isEmpty &&
          (image.scheme == 'https' || image.scheme == 'http')
      ? image.toString()
      : '';
  return MultimediaItem(
    title: title,
    url: key,
    posterUrl: poster,
    contentType: item.contentType,
    provider: animeWitcherNativeProviderId,
    year: item.year,
  );
}

MultimediaItem _storedTitle(Object? row) {
  if (row is! Map<String, Object?> ||
      row['title'] is! String ||
      row['url'] is! String ||
      row['posterUrl'] is! String ||
      row['type'] is! String ||
      (row['year'] != null && row['year'] is! int)) {
    throw const FormatException('Invalid custom list item');
  }
  final typeName = row['type'];
  final type = MultimediaContentType.values.asNameMap()[typeName];
  if (type == null) {
    throw const FormatException('Invalid custom list item type');
  }
  final value = customListTitleSnapshot(
    MultimediaItem(
      title: row['title']! as String,
      url: row['url']! as String,
      posterUrl: row['posterUrl']! as String,
      contentType: type,
      provider: animeWitcherNativeProviderId,
      year: row['year'] as int?,
    ),
  );
  if (value == null) throw const FormatException('Invalid native list item');
  return value;
}
