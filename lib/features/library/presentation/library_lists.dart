/// What the library's lists are called, what they hold and how the library
/// navigation is configured, shared by desktop and phone.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:collection/collection.dart' show mergeSort;
import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/material.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/storage/library_category.dart';
import '../../../core/storage/storage_service.dart';
import '../../../core/utils/localized_text.dart';
import '../../../shared/widgets/underline_segment_tabs.dart';
import 'history_provider.dart';
import 'library_media_kind.dart';
import 'library_title_sort.dart';

/// The brand gold is a fill in the light palette. Use the darker tone
/// of the same swatch when painting foreground text or glyphs on cream.
Color libraryForegroundAccent(ColorScheme colors) =>
    colors.brightness == Brightness.light
    ? colors.onPrimaryFixedVariant
    : colors.primary;

/// The native filter action used by the Library toolbar and sidebar.
IconButton buildLibraryFilterButton(
  BuildContext context, {
  required Key key,
  required ColorScheme colors,
  required VoidCallback onPressed,
}) => IconButton(
  key: key,
  tooltip: appText(context, english: 'Filter', arabic: 'تصفية'),
  icon: Icon(Icons.tune_rounded, color: libraryForegroundAccent(colors)),
  onPressed: onPressed,
);

/// Darken selected labels on cream, never the surrounding filled controls.
PreferredSizeWidget libraryTabStrip(
  BuildContext context,
  PreferredSizeWidget tabs,
) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  if (colors.brightness != Brightness.light) return tabs;
  return PreferredSize(
    preferredSize: tabs.preferredSize,
    child: Theme(
      data: theme.copyWith(
        colorScheme: colors.copyWith(primary: libraryForegroundAccent(colors)),
      ),
      child: tabs,
    ),
  );
}

/// The handset shelves need an AppBar reservation as well as a taller tab
/// when enlarged text no longer fits. Other callers keep their own tab height.
PreferredSizeWidget libraryPhoneTabStrip(
  BuildContext context, {
  required TabController controller,
  required List<({String key, String label})> shelves,
  ValueChanged<int>? onTap,
}) {
  const normalHeight = 46.0;
  final theme = Theme.of(context);
  final defaultStyle = theme.useMaterial3
      ? theme.textTheme.titleSmall
      : theme.primaryTextTheme.bodyLarge;
  final tabTheme = TabBarTheme.of(context);
  final selectedStyle = (defaultStyle ?? const TextStyle(fontSize: 14)).merge(
    tabTheme.labelStyle,
  );
  final unselectedStyle = (defaultStyle ?? const TextStyle(fontSize: 14)).merge(
    tabTheme.unselectedLabelStyle,
  );
  final scaler = MediaQuery.textScalerOf(context);
  var height = normalHeight;
  if (shelves.isNotEmpty &&
      (scaler.scale(selectedStyle.fontSize ?? 14) > 20 ||
          scaler.scale(unselectedStyle.fontSize ?? 14) > 20)) {
    // Measure one line using the actual shelf glyphs, including mixed
    // direction counts, for the two styles used during selection.
    final sample = shelves.map((shelf) => shelf.label).join(' ');
    double lineHeight(TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(text: sample, style: style),
        textDirection: Directionality.of(context),
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final result = painter.height;
      painter.dispose();
      return result;
    }

    final selected = lineHeight(selectedStyle);
    final unselected = selectedStyle == unselectedStyle
        ? selected
        : lineHeight(unselectedStyle);
    height = math.max(
      normalHeight,
      (math.max(selected, unselected) + 8).ceilToDouble(),
    );
  }
  final normal = height == normalHeight;
  final strip = libraryTabStrip(
    context,
    FilterStyleTabBar(
      controller: controller,
      tabs: [
        for (final shelf in shelves)
          if (normal)
            FilterStyleTab(
              key: ValueKey<String>('library-list-tab-${shelf.key}'),
              label: shelf.label,
            )
          else
            Tab(
              key: ValueKey<String>('library-list-tab-${shelf.key}'),
              height: height,
              child: Text(
                shelf.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
            ),
      ],
      onTap: onTap,
    ),
  );
  if (normal) return strip;
  return PreferredSize(
    // Reserve room for the default TabBar underline, below the label.
    preferredSize: Size.fromHeight(height + 2),
    child: strip,
  );
}

/// A previous shelf can remain mounted under a dialog, shell branch or
/// replaced layout. Only its foreground controls may navigate or edit.
bool libraryControlsActive(BuildContext context) =>
    context.mounted &&
    (ModalRoute.isCurrentOf(context) ?? true) &&
    TickerMode.valuesOf(context).enabled;

/// The name of [category] as the [kind] half of the library says it.
String libraryCategoryLabel(
  BuildContext context,
  LibraryCategory category,
  LibraryMediaKind kind,
) {
  if (appUsesEnglish(context)) {
    final manga = kind == LibraryMediaKind.manga;
    return switch (category) {
      LibraryCategory.favorite => 'Favorites',
      LibraryCategory.watching => manga ? 'Reading now' : 'Watching',
      LibraryCategory.continueLater => 'Continue later',
      LibraryCategory.planToWatch => manga ? 'Plan to read' : 'Plan to watch',
      LibraryCategory.completed => manga ? 'Finished reading' : 'Watched',
      LibraryCategory.notInterested => 'Not interested',
    };
  }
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

/// "آخر المشاهدات" for anime and "آخر القراءة" for manga.
String libraryRecentLabel(
  BuildContext context, [
  LibraryMediaKind kind = LibraryMediaKind.anime,
]) => switch (kind) {
  LibraryMediaKind.anime => appText(
    context,
    english: 'Recently watched',
    arabic: 'آخر المشاهدات',
  ),
  LibraryMediaKind.manga => appText(
    context,
    english: 'Recently read',
    arabic: 'آخر القراءة',
  ),
};

const IconData libraryRecentIcon = Icons.history_rounded;

/// "الشخصيات المفضلة", the favourite characters that moved here from the
/// More page.
String libraryCharactersLabel(BuildContext context) => appText(
  context,
  english: 'Favorite characters',
  arabic: 'الشخصيات المفضلة',
);

String libraryKindLabel(
  BuildContext context,
  LibraryMediaKind kind,
) => switch (kind) {
  LibraryMediaKind.anime => appText(context, english: 'Anime', arabic: 'أنمي'),
  LibraryMediaKind.manga => appText(context, english: 'Manga', arabic: 'مانجا'),
};

/// Both anime ("آخر المشاهدات") and manga ("آخر القراءة") have synced recent
/// history in AnimeWitcher (`last_watched` and `last_watched_manga`).
bool libraryKindHasRecent(LibraryMediaKind kind) => true;

/// Matching watch/read history without copying or sorting it just to count a tab.
Iterable<HistoryItem> libraryRecentEntries(
  List<HistoryItem> history,
  LibraryMediaKind kind,
) => history.where((entry) => kind.accepts(entry.item));

/// Count one media kind's recent history without allocating a filtered iterable.
int libraryRecentCountFor(
  Iterable<HistoryItem> history,
  LibraryMediaKind kind,
) {
  var count = 0;
  for (final entry in history) {
    if (kind.accepts(entry.item)) count++;
  }
  return count;
}

/// Count both anime and manga recent history in a single pass.
({int anime, int manga}) libraryRecentCounts(Iterable<HistoryItem> history) {
  var anime = 0;
  var manga = 0;
  for (final entry in history) {
    if (LibraryMediaKind.manga.accepts(entry.item)) {
      manga++;
    } else {
      anime++;
    }
  }
  return (anime: anime, manga: manga);
}

/// Count the anime tab's history without constructing a filtered iterable
/// and a predicate for every published progress snapshot.
int animeLibraryRecentCount(Iterable<HistoryItem> history) =>
    libraryRecentCountFor(history, LibraryMediaKind.anime);

int mangaLibraryRecentCount(Iterable<HistoryItem> history) =>
    libraryRecentCountFor(history, LibraryMediaKind.manga);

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
    LibrarySort.year => _sortShelfItemsByYear(items),
  };
}

List<MultimediaItem> _sortShelfItemsByYear(List<MultimediaItem> items) {
  final rows = List<MultimediaItem>.of(items);
  int compare(MultimediaItem a, MultimediaItem b) =>
      (b.year ?? 0).compareTo(a.year ?? 0);

  // Keep the shelf's newest-added order within a year when more rows
  // arrive. Already ordered shelves (including all ties) need no sort.
  for (var index = 1; index < rows.length; index++) {
    if (compare(rows[index - 1], rows[index]) > 0) {
      mergeSort(rows, compare: compare);
      break;
    }
  }
  return rows;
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
final _arabicSearchVariants = RegExp(
  r'([وي])[\u064b-\u0652]*\u0654|[أإآٱىیـً-ٰٟ٠-٩۰-۹]',
);
final _libraryTitleDirectionMarks = RegExp(
  r'[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]',
);
final _libraryTitleSeparators = RegExp(r'[-‐‑‒–—−:/]+');

String _librarySearchKey(String value) => value
    .toLowerCase()
    .replaceAll(_libraryTitleDirectionMarks, '')
    .replaceAll(_libraryTitleSeparators, ' ')
    .replaceAllMapped(_arabicSearchVariants, (match) {
      // Compose hamza on waw/yeh before dropping short vowels. Keeping the
      // letter distinguishes it from plain waw/yeh, even when copied as NFD.
      final carrier = match[1];
      if (carrier != null) return carrier == 'و' ? 'ؤ' : 'ئ';
      final character = match[0]!;
      final code = character.codeUnitAt(0);
      if (code >= 0x660 && code <= 0x669) return '${code - 0x660}';
      if (code >= 0x6f0 && code <= 0x6f9) return '${code - 0x6f0}';
      return switch (character) {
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

enum LibraryFilterStatus { idle, saving, failed }

/// One independently persisted filter key. A second choice made while saving
/// replaces only the desired value, not the last acknowledged value.
class _ShelfOption<T> {
  _ShelfOption(this.key, this.value, this.encode) : saved = value;
  final String key;
  final String Function(T) encode;
  T value;
  T saved;
  bool pending = false;
  bool failed = false;
}

/// The filter is shared by the phone sheet and the wide Library dialog.
class LibraryShelfPrefs extends ChangeNotifier {
  LibraryShelfPrefs(this._storage) {
    final hidden = _read(_hiddenKey);
    _hidden = _ShelfOption<Set<String>>(
      _hiddenKey,
      hidden
              ?.split(',')
              .map((item) => item.trim())
              .where((item) => item.isNotEmpty)
              .toSet() ??
          <String>{},
      (keys) => keys.join(','),
    );
    final storedSort = _read(_sortKey);
    _sort = _ShelfOption<LibrarySort>(
      _sortKey,
      LibrarySort.values.firstWhere(
        (value) => value.name == storedSort,
        orElse: () => LibrarySort.added,
      ),
      (order) => order.name,
    );
    _hideEmpty = _ShelfOption<bool>(
      _hideEmptyKey,
      _read(_hideEmptyKey) == 'true',
      (hide) => hide.toString(),
    );
  }

  static const String recentKey = 'recent';
  static const String _hiddenKey = 'library_shelves_hidden';
  static const String _sortKey = 'library_shelves_sort';
  static const String _hideEmptyKey = 'library_shelves_hide_empty';

  final StorageService _storage;
  late final _ShelfOption<Set<String>> _hidden;
  late final _ShelfOption<LibrarySort> _sort;
  late final _ShelfOption<bool> _hideEmpty;
  final _status = ValueNotifier(LibraryFilterStatus.idle);
  bool _disposed = false;

  // A malformed restored key must not hide the rest of the library, overwrite
  // the box, or reset the other two valid preferences.
  String? _read(String key) {
    try {
      return _storage.getString(key);
    } on TypeError {
      return null;
    }
  }

  ValueListenable<LibraryFilterStatus> get status => _status;
  LibrarySort get sort => _sort.value;
  bool get hideEmpty => _hideEmpty.value;
  bool showsRecent() => !_hidden.value.contains(recentKey);
  bool shows(LibraryCategory category) =>
      !_hidden.value.contains(category.storageKey);

  void setShown(String key, bool shown) {
    final isShown = !_hidden.value.contains(key);
    if (shown == isShown) return;
    final next = Set<String>.of(_hidden.value);
    shown ? next.remove(key) : next.add(key);
    _change(_hidden, next);
  }

  set sort(LibrarySort value) => _change(_sort, value);
  set hideEmpty(bool value) => _change(_hideEmpty, value);

  void _report() {
    if (_disposed) return;
    _status.value = _hidden.failed || _sort.failed || _hideEmpty.failed
        ? LibraryFilterStatus.failed
        : _hidden.pending || _sort.pending || _hideEmpty.pending
        ? LibraryFilterStatus.saving
        : LibraryFilterStatus.idle;
  }

  void _change<T>(_ShelfOption<T> option, T value) {
    if (_disposed || option.value == value) return;
    final writing = option.pending;
    option
      ..value = value
      ..failed = false
      ..pending = true;
    _report();
    notifyListeners();
    if (!writing) unawaited(_flush(option));
  }

  // Keep the UI instant while serializing each key separately. Only the
  // feedback changes on success, so no search/index rebuild is needed.
  Future<void> _flush<T>(_ShelfOption<T> option) async {
    while (option.value != option.saved) {
      final submitted = option.value;
      try {
        await _storage.setString(option.key, option.encode(submitted));
        option.saved = submitted;
      } catch (_) {
        if (option.value != submitted) continue;
        option
          ..value = option.saved
          ..failed = true;
        if (!_disposed) notifyListeners();
      }
    }
    option.pending = false;
    _report();
  }

  @override
  void dispose() {
    _disposed = true;
    _status.dispose();
    super.dispose();
  }
}
