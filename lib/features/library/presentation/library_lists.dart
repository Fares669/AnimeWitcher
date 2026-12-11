/// What the library's lists are called, what they hold and how the library
/// navigation is configured, shared by desktop and phone.
library;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/storage/library_category.dart';
import '../../../core/storage/storage_service.dart';
import 'history_provider.dart';
import 'library_media_kind.dart';
import 'library_title_sort.dart';

/// The name of [category] as the [kind] half of the library says it.
String libraryCategoryLabel(
  BuildContext context,
  LibraryCategory category,
  LibraryMediaKind kind,
) {
  if (kind == LibraryMediaKind.manga) {
    return switch (category) {
      LibraryCategory.favorite => 'المفضلة',
      LibraryCategory.watching => 'أقرأها حاليًا',
      LibraryCategory.continueLater => 'أكملها لاحقًا',
      LibraryCategory.planToWatch => 'أرغب بقراءتها',
      LibraryCategory.completed => 'تمت قراءتها',
      LibraryCategory.notInterested => 'لا أرغب بقراءتها',
    };
  }
  return switch (category) {
    LibraryCategory.favorite => 'المفضلة',
    LibraryCategory.watching => 'أشاهده حاليًا',
    LibraryCategory.continueLater => 'أكملها لاحقًا',
    LibraryCategory.planToWatch => 'أرغب بمشاهدته',
    LibraryCategory.completed => 'تمت مشاهدته',
    LibraryCategory.notInterested => 'لا أرغب بمشاهدته',
  };
}

IconData libraryCategoryIcon(LibraryCategory category) => switch (category) {
  LibraryCategory.favorite => Icons.favorite_rounded,
  LibraryCategory.watching => Icons.play_circle_fill_rounded,
  LibraryCategory.continueLater => Icons.pause_circle_filled_rounded,
  LibraryCategory.planToWatch => Icons.schedule_rounded,
  LibraryCategory.completed => Icons.check_circle_rounded,
  LibraryCategory.notInterested => Icons.block_rounded,
};

/// "آخر المشاهدات", the history that moved here from the More page.
String libraryRecentLabel(BuildContext context) => 'آخر المشاهدات';

const IconData libraryRecentIcon = Icons.history_rounded;

/// "الشخصيات المفضلة", the favourite characters that moved here from the
/// More page.
String libraryCharactersLabel(BuildContext context) => 'الشخصيات المفضلة';

String libraryKindLabel(BuildContext context, LibraryMediaKind kind) =>
    switch (kind) {
      LibraryMediaKind.anime => 'أنمي',
      LibraryMediaKind.manga => 'مانجا',
    };

/// Only anime has a watch history; the reader keeps its place per chapter,
/// not per title.
bool libraryKindHasRecent(LibraryMediaKind kind) =>
    kind == LibraryMediaKind.anime;

/// Matching watch history without copying or sorting it just to count a tab.
Iterable<HistoryItem> libraryRecentEntries(
  List<HistoryItem> history,
  LibraryMediaKind kind,
) => libraryKindHasRecent(kind)
    ? history.where((entry) => kind.accepts(entry.item))
    : const <HistoryItem>[];

/// Count the anime tab's history without constructing a filtered iterable
/// and a predicate for every published progress snapshot.
int animeLibraryRecentCount(Iterable<HistoryItem> history) {
  var count = 0;
  for (final entry in history) {
    if (LibraryMediaKind.anime.accepts(entry.item)) count++;
  }
  return count;
}

/// How a shelf orders its titles.
enum LibrarySort { added, name, year }

/// [items] in [sort] order. [items] come from the library newest-added
/// first already, so that order costs nothing; looking each title's date
/// up again scanned the whole library per comparison, and a few hundred
/// titles made every redraw of the library stall.
List<MultimediaItem> sortLibraryItems(
  List<MultimediaItem> items,
  LibrarySort sort,
) {
  return switch (sort) {
    LibrarySort.added => List<MultimediaItem>.of(items),
    LibrarySort.name => sortLibraryRowsByTitle(items, (item) => item.title),
    LibrarySort.year => List<MultimediaItem>.of(
      items,
    )..sort((a, b) => (b.year ?? 0).compareTo(a.year ?? 0)),
  };
}

/// [history] in [sort] order; "latest added" is latest watched.
List<HistoryItem> sortLibraryHistory(
  List<HistoryItem> history,
  LibrarySort sort,
) {
  return switch (sort) {
    LibrarySort.added => List<HistoryItem>.of(
      history,
    )..sort((a, b) => b.timestamp.compareTo(a.timestamp)),
    LibrarySort.name => sortLibraryRowsByTitle(
      history,
      (entry) => entry.item.title,
    ),
    LibrarySort.year => List<HistoryItem>.of(
      history,
    )..sort((a, b) => (b.item.year ?? 0).compareTo(a.item.year ?? 0)),
  };
}

/// Search groups the latest-watched entries before applying the shelf sort.
List<HistoryItem> sortLibrarySearchHistory(
  Iterable<HistoryItem> entries,
  LibrarySort sort,
) {
  final rows = entries.toList();
  var strictlyLatestFirst = true;
  for (var index = 1; index < rows.length; index++) {
    // List.sort need not preserve equal keys. Keep the existing sort path
    // when timestamps are tied so search order stays unchanged in that case.
    if (rows[index - 1].timestamp <= rows[index].timestamp) {
      strictlyLatestFirst = false;
      break;
    }
  }
  if (strictlyLatestFirst && sort == LibrarySort.added) return rows;
  if (!strictlyLatestFirst) {
    rows.sort((a, b) => b.timestamp.compareTo(a.timestamp));
  }
  // The search owns this list. Keep the two default sorts on tied input
  // (the sort is not stable), but avoid copying it for the second pass.
  return switch (sort) {
    LibrarySort.added =>
      rows..sort((a, b) => b.timestamp.compareTo(a.timestamp)),
    LibrarySort.name => sortLibraryHistory(rows, sort),
    LibrarySort.year =>
      rows..sort((a, b) => (b.item.year ?? 0).compareTo(a.item.year ?? 0)),
  };
}

// Search keys only. Keep the actual titles, their spelling and sort order.
final _arabicSearchVariants = RegExp(r'[أإآٱىیـً-ٰٟ٠-٩۰-۹]');
final _libraryTitleDirectionMarks = RegExp(
  r'[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]',
);
final _libraryTitleSeparators = RegExp(r'[-‐‑‒–—−:/]+');

String _librarySearchKey(String value) => value
    .toLowerCase()
    .replaceAll(_libraryTitleDirectionMarks, '')
    .replaceAll(_libraryTitleSeparators, ' ')
    .replaceAllMapped(_arabicSearchVariants, (match) {
      final code = match[0]!.codeUnitAt(0);
      if (code >= 0x660 && code <= 0x669) return '${code - 0x660}';
      if (code >= 0x6f0 && code <= 0x6f9) return '${code - 0x6f0}';
      return switch (match[0]!) {
        'أ' || 'إ' || 'آ' || 'ٱ' => 'ا',
        'ى' || 'ی' => 'ي',
        _ => '',
      };
    });

/// Search all shelf titles with the same case-insensitive query words.
List<MultimediaItem> filterLibraryTitles(
  Iterable<MultimediaItem> items,
  String query,
) => LibraryTitleQuery(query).filter(items);

class LibraryTitleQuery {
  LibraryTitleQuery(String query)
    : _words = _librarySearchKey(query).split(_wordSeparator)
        ..removeWhere((word) => word.isEmpty);

  static final _wordSeparator = RegExp(r'\s+');
  final List<String> _words;

  bool get isEmpty => _words.isEmpty;

  bool sameWordsAs(LibraryTitleQuery other) => listEquals(_words, other._words);

  bool matchesTitle(String title) {
    if (_words.isEmpty) return true;
    final key = _librarySearchKey(title);
    return _words.every(key.contains);
  }

  /// If each old word occurs inside a new word, every new match must have
  /// been an old match. Widening or replacing a term may restore other titles.
  bool narrows(LibraryTitleQuery previous) {
    final words = _words;
    oldTerms:
    for (final old in previous._words) {
      for (final word in words) {
        if (word.contains(old)) continue oldTerms;
      }
      return false;
    }
    return true;
  }

  List<MultimediaItem> filter(
    Iterable<MultimediaItem> items, {
    Expando<String>? titleKeys,
  }) {
    if (_words.isEmpty) return items.toList();
    String key(MultimediaItem item) => titleKeys == null
        ? _librarySearchKey(item.title)
        : titleKeys[item] ??= _librarySearchKey(item.title);
    final matches = <MultimediaItem>[];
    if (_words.length == 1) {
      final word = _words.single;
      for (final item in items) {
        if (key(item).contains(word)) matches.add(item);
      }
      return matches;
    }
    candidate:
    for (final item in items) {
      final title = key(item);
      for (final word in _words) {
        if (!title.contains(word)) continue candidate;
      }
      matches.add(item);
    }
    return matches;
  }
}

/// The phone shelves' settings from the filter sheet, kept between visits.
class LibraryShelfPrefs extends ChangeNotifier {
  LibraryShelfPrefs(this._storage) {
    final hidden = _storage.getString(_hiddenKey);
    _hidden = hidden == null
        ? <String>{}
        : hidden.split(',').where((key) => key.isNotEmpty).toSet();
    final storedSort = _storage.getString(_sortKey);
    _sort = LibrarySort.values.firstWhere(
      (value) => value.name == storedSort,
      orElse: () => LibrarySort.added,
    );
    _hideEmpty = _storage.getString(_hideEmptyKey) == 'true';
  }

  static const String recentKey = 'recent';
  static const String _hiddenKey = 'library_shelves_hidden';
  static const String _sortKey = 'library_shelves_sort';
  static const String _hideEmptyKey = 'library_shelves_hide_empty';

  final StorageService _storage;
  late Set<String> _hidden;
  late LibrarySort _sort;
  late bool _hideEmpty;

  LibrarySort get sort => _sort;
  bool get hideEmpty => _hideEmpty;

  bool showsRecent() => !_hidden.contains(recentKey);
  bool shows(LibraryCategory category) =>
      !_hidden.contains(category.storageKey);

  void setShown(String key, bool shown) {
    shown ? _hidden.remove(key) : _hidden.add(key);
    _storage.setString(_hiddenKey, _hidden.join(','));
    notifyListeners();
  }

  set sort(LibrarySort value) {
    _sort = value;
    _storage.setString(_sortKey, value.name);
    notifyListeners();
  }

  set hideEmpty(bool value) {
    _hideEmpty = value;
    _storage.setString(_hideEmptyKey, '$value');
    notifyListeners();
  }
}
