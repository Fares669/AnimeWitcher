import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/account/account_providers.dart';
import '../../../../core/domain/entity/manga.dart';
import '../../../../core/providers/episode_sort_provider.dart';
import '../../../../core/services/download_v2/download_v2_identity.dart';
import '../../../../core/services/download_v2/download_v2_models.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/storage/manga_reading_repository.dart';
import '../../../../core/utils/download_progress_data.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/widgets/custom_widgets.dart';
import '../../../../shared/widgets/list_row_reveal.dart';
import '../../../details/presentation/widgets/details_hero_actions.dart';
import '../../../details/presentation/widgets/details_layout_widgets.dart'
    show buildDetailsSortToggle;
import '../../../details/presentation/widgets/download_progress_dialog.dart';
import '../../../details/presentation/widgets/episode_action_chip.dart';
import '../../../library/presentation/download_progress_v2_provider.dart';
import '../../../library/presentation/downloads_provider.dart';
import 'manga_chapter_browse.dart';
import 'manga_chapter_download_index.dart';
import 'manga_chapter_row.dart';

/// Keep only membership for the list filter, not every live byte tick.
final class _ChapterProgressMembership {
  const _ChapterProgressMembership(
    this.complete,
    this.incompleteLogical,
    this.hasLogicalMangaProgress,
  );

  const _ChapterProgressMembership.empty() : this(const {}, const {}, false);

  factory _ChapterProgressMembership.from(
    Map<String, DownloadProgressData> progress,
  ) {
    if (progress.isEmpty) return const _ChapterProgressMembership.empty();
    final complete = <String>{};
    final incompleteLogical = <String>{};
    var hasLogicalMangaProgress = false;
    for (final entry in progress.entries) {
      final logical = entry.key.startsWith('manga_');
      if (logical) hasLogicalMangaProgress = true;
      if (entry.value.status == TaskStatus.complete) {
        complete.add(entry.key);
      } else if (logical) {
        incompleteLogical.add(entry.key);
      }
    }
    if (complete.isEmpty) return const _ChapterProgressMembership.empty();
    return _ChapterProgressMembership(
      complete,
      incompleteLogical,
      hasLogicalMangaProgress,
    );
  }

  final Set<String> complete;
  final Set<String> incompleteLogical;
  final bool hasLogicalMangaProgress;

  bool contains(MangaChapter chapter) {
    if (complete.isEmpty) return false;
    if (hasLogicalMangaProgress &&
        chapter.mangaId.trim().isNotEmpty &&
        chapter.id.trim().isNotEmpty) {
      final id = logicalDownloadIdForMangaChapter(
        mangaId: chapter.mangaId,
        chapterId: chapter.id,
      ).value;
      if (complete.contains(id)) return true;
      // The logical record keeps authority over a legacy URL, even while
      // incomplete. Do not accidentally promote an ancient complete alias.
      if (incompleteLogical.contains(id)) return false;
    }
    return complete.contains(chapter.url);
  }

  static bool _sameKeys(Set<String> left, Set<String> right) =>
      left.length == right.length && left.every(right.contains);

  @override
  bool operator ==(Object other) =>
      other is _ChapterProgressMembership &&
      _sameKeys(complete, other.complete) &&
      _sameKeys(incompleteLogical, other.incompleteLogical);

  @override
  int get hashCode => Object.hash(
    Object.hashAllUnordered(complete),
    Object.hashAllUnordered(incompleteLogical),
  );
}

final _chapterActionProgressProvider = Provider.autoDispose(
  (ref) => _ChapterActionProgress(ref.watch(downloadProgressProvider)),
);

final class _ChapterActionProgress {
  _ChapterActionProgress(this.rows);

  final Map<String, DownloadProgressData> rows;

  // A small foreign-only map is common while downloading an episode. Check
  // its keys once for all mounted chapter actions. Avoid walking a big
  // download inventory just to prove the absence of one kind of key.
  late final mayHaveLogicalManga =
      rows.length > 16 || rows.keys.any((key) => key.startsWith('manga_'));
}

class MangaChapterSortButton extends ConsumerWidget {
  const MangaChapterSortButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ascending = ref.watch(episodeSortAscendingProvider);
    return buildDetailsSortToggle(
      context,
      ascending: ascending,
      inkWellKey: const ValueKey<String>('manga-chapter-sort-toggle'),
      onTap: () => ref
          .read(episodeSortAscendingProvider.notifier)
          .setAscending(!ascending),
    );
  }
}

class MangaChapterList extends ConsumerStatefulWidget {
  const MangaChapterList({
    super.key,
    required this.chapters,
    this.onOpen,
    this.onDownload,
    this.onDownloadSelected,
    this.downloads = const <DownloadItem>[],
    this.onDeleteDownload,
    this.embedded = false,
    this.onSelectionBarChanged,
    this.transition,
    this.revealKey,
  });

  /// A published chapter snapshot. Supply a new list when it changes.
  final List<MangaChapter> chapters;
  final ValueChanged<MangaChapter>? onOpen;
  final ValueChanged<MangaChapter>? onDownload;
  final Future<int> Function(List<MangaChapter>)? onDownloadSelected;
  final List<DownloadItem> downloads;
  final ValueChanged<DownloadItem>? onDeleteDownload;
  final ValueChanged<Widget?>? onSelectionBarChanged;
  final Animation<double>? transition;
  final Key? revealKey;

  /// Laid out as part of a longer page that does the scrolling — the wide
  /// details layout, where the chapters follow the synopsis the way the
  /// episodes do for an anime — rather than as a list of its own. The list
  /// is then a sliver, for that page's [CustomScrollView].
  final bool embedded;

  @override
  ConsumerState<MangaChapterList> createState() => _MangaChapterListState();
}

/// A mounted row observes only its own selection. The parent still rebuilds
/// on entering or leaving selection so the tools and layout can change.
class _EmbeddedChapterSelectionRow extends StatefulWidget {
  const _EmbeddedChapterSelectionRow({
    required this.changes,
    required this.selecting,
    required this.readSelected,
    required this.buildRow,
  });

  final Listenable changes;
  final bool selecting;
  final bool Function() readSelected;
  final Widget Function(bool selected) buildRow;

  @override
  State<_EmbeddedChapterSelectionRow> createState() =>
      _EmbeddedChapterSelectionRowState();
}

class _EmbeddedChapterSelectionRowState
    extends State<_EmbeddedChapterSelectionRow> {
  late bool _selected;

  @override
  void initState() {
    super.initState();
    _selected = widget.readSelected();
    if (widget.selecting) widget.changes.addListener(_selectionChanged);
  }

  @override
  void didUpdateWidget(covariant _EmbeddedChapterSelectionRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selecting != widget.selecting ||
        !identical(oldWidget.changes, widget.changes)) {
      if (oldWidget.selecting)
        oldWidget.changes.removeListener(_selectionChanged);
      if (widget.selecting) widget.changes.addListener(_selectionChanged);
    }
    _selected = widget.readSelected();
  }

  @override
  void dispose() {
    if (widget.selecting) widget.changes.removeListener(_selectionChanged);
    super.dispose();
  }

  void _selectionChanged() {
    final selected = widget.readSelected();
    if (_selected != selected) setState(() => _selected = selected);
  }

  @override
  Widget build(BuildContext context) => widget.buildRow(_selected);
}

enum _ChapterRangeAlignment { source, reversed, none }

class _MangaChapterListState extends ConsumerState<MangaChapterList> {
  final Set<String> _selectedChapterIds = <String>{};
  final _embeddedSelectionChanges = ValueNotifier<int>(0);
  List<DownloadItem>? _indexedDownloads;
  List<DownloadItem> _completedRows = const <DownloadItem>[];
  late MangaChapterDownloadIndex _completedIndex = MangaChapterDownloadIndex(
    _completedRows,
  );
  static const _publishedDaySlots = 24;
  List<(int, String)?>? _recentPublishedDays;

  String? _publishedDayLabel(DateTime? publishedAt) {
    if (publishedAt == null) return null;
    // Use the supplied civil fields, not the epoch or local time zone.
    final year = publishedAt.year;
    final month = publishedAt.month;
    final day = publishedAt.day;
    final key = year * 372 + (month - 1) * 31 + day - 1;
    // Direct slots avoid map churn when scrolling new days. A collision can
    // only replace a label, not give a different date's answer.
    final recent =
        _recentPublishedDays ??= List<(int, String)?>.filled(
          _publishedDaySlots,
          null,
        );
    final slot = key % _publishedDaySlots;
    final previous = recent[slot];
    if (previous != null && previous.$1 == key) return previous.$2;
    final label = '${year.toString().padLeft(4, '0')}-'
        '${month.toString().padLeft(2, '0')}-'
        '${day.toString().padLeft(2, '0')}';
    recent[slot] = (key, label);
    return label;
  }

  List<List<MangaChapter>>? _ranges;
  ({MangaReadingRepository repository, int revision, List<int> counts})?
  _rangeReadCache;
  // Small enough for low-memory devices while supporting switches between
  // adjacent ranges without rescanning the entire chapter catalog.
  final _rangeMembers = <int, List<MangaChapter>>{};
  ({
    int? range,
    String query,
    MangaChapterSearch search,
    List<MangaChapter> chapters,
  })?
  _narrowed;

  ({
    List<MangaChapter> source,
    MangaReadingRepository repository,
    int revision,
    List<MangaChapter> chapters,
  })?
  _unread;

  List<MangaChapter> _unreadChapters(
    List<MangaChapter> source,
    MangaReadingRepository repository,
    int revision,
  ) {
    final cached = _unread;
    if (cached != null &&
        identical(cached.source, source) &&
        identical(cached.repository, repository) &&
        cached.revision == revision) {
      return cached.chapters;
    }
    final chapters = source
        .where(
          (chapter) => !repository.isChapterRead(chapter.mangaId, chapter.id),
        )
        .toList(growable: false);
    _unread = (
      source: source,
      repository: repository,
      revision: revision,
      chapters: chapters,
    );
    return chapters;
  }

  List<List<MangaChapter>> get _chapterRanges =>
      _ranges ??= mangaChapterRanges(widget.chapters);

  int _newRangeRequests = 0;
  _ChapterRangeAlignment? _rangeAlignment;

  _ChapterRangeAlignment _proveRangeAlignment() {
    final source = widget.chapters;
    final groups = _chapterRanges;
    final firstOfRange = groups.first.first;
    final reversed = !identical(source.first, firstOfRange);
    if (reversed && !identical(source.last, firstOfRange)) {
      return _ChapterRangeAlignment.none;
    }

    // Only keep the proof. A duplicate anywhere in the catalog still
    // expands matching ranges exactly as the legacy membership scan did.
    final ids = <String>{};
    final count = source.length;
    for (var i = 0; i < count; i++) {
      final chapter = source[i];
      final flat = reversed ? count - 1 - i : i;
      if (!ids.add(chapter.id) ||
          !identical(
            chapter,
            groups[flat ~/ mangaChapterRangeSize][flat % mangaChapterRangeSize],
          )) {
        return _ChapterRangeAlignment.none;
      }
    }
    return reversed
        ? _ChapterRangeAlignment.reversed
        : _ChapterRangeAlignment.source;
  }

  List<MangaChapter> _membersForRange(int range) {
    final previous = _rangeMembers.remove(range);
    if (previous != null) {
      _rangeMembers[range] = previous;
      return previous;
    }
    final group = _chapterRanges[range];
    // One or two visits are already served by the small recent cache.
    // Prove the larger catalog only for more dispersed range navigation.
    if (_rangeAlignment == null && ++_newRangeRequests >= 3) {
      _rangeAlignment = _proveRangeAlignment();
    }
    final List<MangaChapter> chapters;
    switch (_rangeAlignment) {
      case _ChapterRangeAlignment.source:
        chapters = group;
      case _ChapterRangeAlignment.reversed:
        chapters = group.reversed.toList(growable: false);
      case _ChapterRangeAlignment.none:
      case null:
        final allowedIds = group.map((chapter) => chapter.id).toSet();
        // Groups use reading order but visible membership uses source order,
        // which also includes a duplicate ID from any other range.
        chapters = <MangaChapter>[
          for (final chapter in widget.chapters)
            if (allowedIds.contains(chapter.id)) chapter,
        ];
    }
    // Duplicate IDs can expand a nominal 50-row range. In that case
    // retain only one group, as before, rather than a second large list.
    if (chapters.length > mangaChapterRangeSize ||
        _rangeMembers.values.any(
          (entry) => entry.length > mangaChapterRangeSize,
        )) {
      _rangeMembers.clear();
    } else if (_rangeMembers.length >= 2) {
      _rangeMembers.remove(_rangeMembers.keys.first);
    }
    return _rangeMembers[range] = chapters;
  }

  List<MangaChapter> _chaptersForRangeAndQuery(int? range) {
    final query = _query.trim();
    if (range == null && query.isEmpty) {
      _narrowed = null;
      return widget.chapters;
    }
    final previous = _narrowed;
    if (previous != null &&
        previous.range == range &&
        previous.query == query) {
      return previous.chapters;
    }
    final search = MangaChapterSearch(query);
    final candidates =
        previous != null &&
            previous.range == range &&
            search.refines(previous.search)
        ? previous.chapters
        : range == null
        ? widget.chapters
        : _membersForRange(range);
    final chapters = query.isEmpty
        ? candidates
        : candidates.where(search.matches).toList(growable: false);
    _narrowed = (
      range: range,
      query: query,
      search: search,
      chapters: chapters,
    );
    return chapters;
  }

  MangaChapterDownloadIndex get _completedDownloads {
    final downloads = widget.downloads;
    if (identical(downloads, _indexedDownloads)) return _completedIndex;

    // Transport ticks publish a new list but reuse unchanged download rows.
    // Compare only the complete Manga rows in source order; that order
    // decides which record owns an alias. Don't allocate another list or
    // rebuild the alias tables when that subsequence hasn't changed.
    List<DownloadItem>? changed;
    var count = 0;
    for (final item in downloads) {
      if (item.mediaKind != DownloadMediaKind.mangaChapter ||
          item.status != TaskStatus.complete) {
        continue;
      }
      if (changed != null) {
        changed.add(item);
      } else if (count >= _completedRows.length ||
          !identical(_completedRows[count], item)) {
        changed = <DownloadItem>[..._completedRows.take(count), item];
      }
      count++;
    }
    if (changed != null || count != _completedRows.length) {
      _completedRows = changed ?? _completedRows.take(count).toList();
      _completedIndex = MangaChapterDownloadIndex(_completedRows);
    }
    _indexedDownloads = downloads;
    return _completedIndex;
  }

  static const _revealStart = Offset(0, -0.045);

  Widget _withTransition(Widget child, {Key? key}) {
    final animation = widget.transition;
    if (animation == null) return child;
    return FadeTransition(
      key: key,
      opacity: animation,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: _revealStart,
          end: Offset.zero,
        ).animate(animation),
        child: child,
      ),
    );
  }

  /// The range menu's pick; null shows every chapter, which is the default.
  int? _rangeIndex;
  MangaChapterFilter _filter = MangaChapterFilter.all;
  String _query = '';
  final TextEditingController _goToController = TextEditingController();
  // The text field's horizontal scroll is transient. Do not have it read or
  // write the details page's vertical scroll slot through the inherited key.
  final ScrollController _goToScrollController = ScrollController(
    keepScrollOffset: false,
  );
  final ScrollController _scrollController = ScrollController();
  Animation<double>? _routeSecondaryAnimation;
  AnimationStatusListener? _routeStatusListener;

  bool get _selecting => _selectedChapterIds.isNotEmpty;

  @override
  void didUpdateWidget(covariant MangaChapterList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.chapters, widget.chapters)) {
      _ranges = null;
      _rangeReadCache = null;
      _rangeMembers.clear();
      _newRangeRequests = 0;
      _rangeAlignment = null;
      _narrowed = null;
      _unread = null;
      _downloaded = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.secondaryAnimation;
    if (identical(animation, _routeSecondaryAnimation)) return;

    final oldListener = _routeStatusListener;
    if (oldListener != null) {
      _routeSecondaryAnimation?.removeStatusListener(oldListener);
    }

    _routeSecondaryAnimation = animation;
    _routeStatusListener = (status) {
      if (status == AnimationStatus.forward && mounted && _selecting) {
        _clearSelection();
      }
    };
    final listener = _routeStatusListener;
    if (animation != null && listener != null) {
      animation.addStatusListener(listener);
    }
  }

  @override
  void dispose() {
    final listener = _routeStatusListener;
    if (listener != null) {
      _routeSecondaryAnimation?.removeStatusListener(listener);
    }
    _embeddedSelectionChanges.dispose();
    _goToController.dispose();
    _goToScrollController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// The search narrows the list as it is typed, as the anime episode
  /// search does, rather than jumping to one chapter.
  void _search(String raw) => setState(() => _query = raw);

  ({
    List<MangaChapter> source,
    MangaChapterDownloadIndex completed,
    _ChapterProgressMembership progress,
    List<MangaChapter> chapters,
  })?
  _downloaded;

  List<MangaChapter> _downloadedChapters(
    List<MangaChapter> source,
    _ChapterProgressMembership progress,
  ) {
    final completed = _completedDownloads;
    final cached = _downloaded;
    if (cached != null &&
        identical(cached.source, source) &&
        identical(cached.completed, completed) &&
        (identical(cached.progress, progress) || cached.progress == progress)) {
      return cached.chapters;
    }
    final chapters = _completedRows.isEmpty && progress.complete.isEmpty
        ? const <MangaChapter>[]
        : [
            for (final chapter in source)
              if (completed.completed(chapter) != null ||
                  progress.contains(chapter))
                chapter,
          ];
    _downloaded = (
      source: source,
      completed: completed,
      progress: progress,
      chapters: chapters,
    );
    return chapters;
  }

  List<int> _rangeReadCounts(
    List<List<MangaChapter>> ranges,
    MangaReadingRepository repository,
    int revision,
  ) {
    // A pending cloud mutation may change read flags before the account
    // revision reaches this widget. Guest flags are entirely local.
    var canReuse = false;
    try {
      canReuse = !ref
          .read(animeWitcherAccountServiceProvider)
          .hasRestorableSession;
    } catch (_) {
      // If the account owner can't be established, take a fresh snapshot.
    }
    if (!canReuse) _rangeReadCache = null;
    final existing = _rangeReadCache;
    if (existing != null &&
        identical(existing.repository, repository) &&
        existing.revision == revision) {
      return existing.counts;
    }
    final counts = <int>[
      for (final range in ranges)
        range.where((c) => repository.isChapterRead(c.mangaId, c.id)).length,
    ];
    if (canReuse) {
      _rangeReadCache = (
        repository: repository,
        revision: revision,
        counts: counts,
      );
    }
    return counts;
  }

  /// The range menu: every chapter, or one run of fifty, each with how many
  /// of it are read.
  Widget _rangeMenu(
    BuildContext context,
    int? range,
    MangaReadingRepository repository,
    int readingRevision,
  ) {
    final colors = Theme.of(context).colorScheme;
    const all = 'كل الفصول';
    String rangeTitle(List<MangaChapter> chapters, int index) =>
        'الفصول ${mangaChapterRangeLabel(chapters, index)}';
    return PopupMenuButton<int>(
      key: const ValueKey<String>('manga-chapter-range-menu'),
      tooltip: 'نطاق الفصول',
      initialValue: range ?? -1,
      onSelected: (value) =>
          setState(() => _rangeIndex = value < 0 ? null : value),
      itemBuilder: (_) {
        // Hundreds of off-screen rows may arrive at once. Build the
        // reading-order groups only when this menu or a selection needs them.
        final ranges = _chapterRanges;
        final counts = _rangeReadCounts(ranges, repository, readingRevision);
        return <PopupMenuEntry<int>>[
          const PopupMenuItem<int>(value: -1, child: Text(all)),
          for (var i = 0; i < ranges.length; i++)
            PopupMenuItem<int>(
              value: i,
              child: Row(
                children: <Widget>[
                  Expanded(child: Text(rangeTitle(ranges[i], i))),
                  const SizedBox(width: 16),
                  Text(
                    () {
                      final read = counts[i];
                      if (read == ranges[i].length) {
                        return 'مكتمل';
                      }
                      return '$read/${ranges[i].length}';
                    }(),
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
        ];
      },
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: colors.onSurfaceVariant.withValues(alpha: 0.16),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              range == null ? all : rangeTitle(_chapterRanges[range], range),
              style: TextStyle(color: colors.onSurface, fontSize: 13),
            ),
            const SizedBox(width: 6),
            Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 20,
              color: colors.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  Widget _goToField(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      width: 190,
      child: TextField(
        key: const ValueKey<String>('manga-chapter-go-to'),
        controller: _goToController,
        scrollController: _goToScrollController,
        // This search accepts chapter titles as well as (fractional) numbers.
        keyboardType: TextInputType.text,
        textInputAction: TextInputAction.search,
        onChanged: _search,
        onSubmitted: _search,
        style: TextStyle(color: colors.onSurface, fontSize: 13),
        decoration: InputDecoration(
          isDense: true,
          hintText: 'ابحث عن فصل…',
          hintStyle: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
          prefixIcon: Icon(
            Icons.search_rounded,
            size: 18,
            color: colors.onSurfaceVariant,
          ),
          prefixIconConstraints: const BoxConstraints(minWidth: 36),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  tooltip: 'مسح بحث الفصول',
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () {
                    _goToController.clear();
                    _search('');
                  },
                ),
          filled: true,
          fillColor: kDetailsHeroGlassFallback,
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(20),
            borderSide: BorderSide(
              color: colors.onSurfaceVariant.withValues(alpha: 0.16),
            ),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(20),
            borderSide: BorderSide(
              color: colors.onSurfaceVariant.withValues(alpha: 0.16),
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(20),
            borderSide: BorderSide(color: colors.primary),
          ),
        ),
      ),
    );
  }

  Widget _filterChips(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final labels = <MangaChapterFilter, String>{
      MangaChapterFilter.all: 'الكل',
      MangaChapterFilter.unread: 'غير المقروءة',
      MangaChapterFilter.downloaded: 'المنزّلة',
    };
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final entry in labels.entries)
                ChoiceChip(
                  key: ValueKey<String>(
                    'manga-chapter-filter-${entry.key.name}',
                  ),
                  label: Text(entry.value),
                  selected: _filter == entry.key,
                  showCheckmark: false,
                  onSelected: (_) => setState(() => _filter = entry.key),
                  labelStyle: TextStyle(
                    fontSize: 13,
                    color: _filter == entry.key
                        ? colors.primary
                        : colors.onSurface,
                  ),
                  side: BorderSide(
                    color: _filter == entry.key
                        ? colors.primary
                        : colors.onSurfaceVariant.withValues(alpha: 0.16),
                  ),
                  shape: const StadiumBorder(),
                ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        const MangaChapterSortButton(),
      ],
    );
  }

  /// Range and search tools, with reading-state filters below them.
  Widget _toolbar(
    BuildContext context, {
    required int rangeCount,
    required int? range,
    required MangaReadingRepository repository,
    required int readingRevision,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            if (rangeCount > 1)
              _rangeMenu(context, range, repository, readingRevision),
            _goToField(context),
          ],
        ),
        const SizedBox(height: 10),
        _filterChips(context),
      ],
    );
  }

  void _syncSelectionSurface() {
    if (!widget.embedded || !mounted) return;
    widget.onSelectionBarChanged?.call(
      _selecting ? _selectionBar(context) : null,
    );
  }

  void _toggleSelection(MangaChapter chapter) {
    final wasSelecting = _selecting;
    if (!_selectedChapterIds.add(chapter.id)) {
      _selectedChapterIds.remove(chapter.id);
    }
    if (widget.embedded && wasSelecting == _selecting) {
      _embeddedSelectionChanges.value++;
    } else {
      setState(() {});
    }
    _syncSelectionSurface();
  }

  void _beginSelection(MangaChapter chapter) {
    setState(() => _selectedChapterIds.add(chapter.id));
    _syncSelectionSurface();
  }

  void _clearSelection() {
    if (!_selecting) return;
    setState(_selectedChapterIds.clear);
    _syncSelectionSurface();
  }

  void _selectAll() {
    setState(() {
      _selectedChapterIds
        ..clear()
        ..addAll(widget.chapters.map((chapter) => chapter.id));
    });
    _syncSelectionSurface();
  }

  Future<void> _setSelectedRead(bool read) async {
    final repository = ref.read(mangaReadingRepositoryProvider);
    final byManga = <String, List<String>>{};
    String? lastRawManga;
    List<String>? lastGroup;
    for (final chapter in widget.chapters) {
      final id = chapter.id;
      if (!_selectedChapterIds.contains(id)) continue;
      final rawManga = chapter.mangaId;
      if (rawManga != lastRawManga) {
        lastRawManga = rawManga;
        final mangaId = rawManga.trim();
        lastGroup = mangaId.isEmpty
            ? null
            : byManga.putIfAbsent(mangaId, () => <String>[]);
      }
      lastGroup?.add(id);
    }

    // Match Anime selection UX: close the selection surface immediately.
    _clearSelection();

    for (final entry in byManga.entries) {
      await repository.setReadStates(entry.key, entry.value, read: read);
    }
  }

  static int _strictMangaBatchDirection(List<MangaChapter> chapters) {
    if (chapters.length < 2) return 1;
    final first = chapters[0].number;
    final second = chapters[1].number;
    if (first == null || second == null) return 0;
    final ascending = first < second;
    if (!ascending && !(first > second)) return 0;
    var previous = second;
    for (var i = 2; i < chapters.length; i++) {
      final number = chapters[i].number;
      if (number == null ||
          !(ascending ? previous < number : previous > number)) {
        return 0;
      }
      previous = number;
    }
    return ascending ? 1 : -1;
  }

  Future<void> _downloadSelected() async {
    final action = widget.onDownloadSelected;
    if (action == null) return;
    // Batch add also needs active and paused records, unlike row actions.
    // Use the current snapshot at the time of this user action.
    final existing = MangaChapterDownloadIndex(widget.downloads);
    final chapters = <MangaChapter>[];
    var skipped = 0;
    for (final chapter in widget.chapters) {
      if (!_selectedChapterIds.contains(chapter.id)) continue;
      if (existing.alreadyPresent(chapter)) {
        skipped++;
      } else {
        chapters.add(chapter);
      }
    }
    final direction = _strictMangaBatchDirection(chapters);
    if (direction < 0) {
      for (
        var left = 0, right = chapters.length - 1;
        left < right;
        left++, right--
      ) {
        final first = chapters[left];
        chapters[left] = chapters[right];
        chapters[right] = first;
      }
    } else if (direction == 0) {
      chapters.sort((a, b) {
        if (a.number != null && b.number == null) return -1;
        if (a.number == null && b.number != null) return 1;
        if (a.number != null && b.number != null) {
          final result = a.number!.compareTo(b.number!);
          if (result != 0) return result;
        }
        return a.displayName.compareTo(b.displayName);
      });
    }
    _clearSelection();
    var failed = 0;
    if (chapters.isNotEmpty) {
      try {
        failed = await action(chapters);
      } catch (_) {
        failed = chapters.length;
      }
    }
    if (!mounted) return;
    final added = chapters.length - failed;
    final message =
        'تمت إضافة $added فصل، وتم تجاوز $skipped'
        '${failed > 0 ? '، وفشل $failed' : ''}';
    final notifications = ref.read(notificationServiceProvider);
    if (failed > 0) {
      notifications.showError(message);
    } else {
      notifications.showSuccess(message);
    }
  }

  Widget _selectionBar(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    final count = _selectedChapterIds.length;
    final selectedLabel = 'تم تحديد $count';

    Widget actionButton({
      required String label,
      required IconData icon,
      required VoidCallback onPressed,
      required bool outlined,
    }) {
      if (outlined) {
        return OutlinedButton.icon(
          onPressed: onPressed,
          icon: Icon(icon, size: 21),
          label: Text(label),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(48),
            visualDensity: VisualDensity.compact,
          ),
        );
      }
      return FilledButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 21),
        label: Text(label),
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(48),
          visualDensity: VisualDensity.compact,
        ),
      );
    }

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: buildBatchSelectionDockFrame(
          colors: colors,
          child: SizedBox(
            height: widget.onDownloadSelected == null ? 120 : 168,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(
                        Icons.checklist_rounded,
                        color: colors.primary,
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          selectedLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'إلغاء التحديد',
                        visualDensity: VisualDensity.compact,
                        onPressed: _clearSelection,
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  if (widget.onDownloadSelected != null) ...[
                    const SizedBox(height: 6),
                    SizedBox(
                      width: double.infinity,
                      height: 42,
                      child: FilledButton.icon(
                        key: const ValueKey('batch-download-chapters'),
                        onPressed: _downloadSelected,
                        icon: const Icon(Icons.download_rounded),
                        label: Text('تنزيل $count فصل'),
                      ),
                    ),
                  ],
                  const SizedBox(height: 4),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: actionButton(
                          label: 'تمت قراءته',
                          icon: Icons.visibility_rounded,
                          outlined: false,
                          onPressed: () => _setSelectedRead(true),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: actionButton(
                          label: 'غير مقروء',
                          icon: Icons.visibility_off_rounded,
                          outlined: true,
                          onPressed: () => _setSelectedRead(false),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filledTonal(
                        tooltip: 'تحديد جميع الفصول',
                        onPressed: _selectAll,
                        icon: const Icon(Icons.select_all_rounded),
                        style: IconButton.styleFrom(
                          minimumSize: const Size(48, 48),
                          maximumSize: const Size(48, 48),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget? _chapterDownloadAction(BuildContext context, MangaChapter chapter) {
    if (widget.onDownload == null) return null;
    final completed = _completedDownloads.completed(chapter);
    if (completed != null) {
      return _downloadAction(context, chapter, completedDownload: completed);
    }

    late final String? logicalId =
        chapter.mangaId.trim().isNotEmpty && chapter.id.trim().isNotEmpty
        ? logicalDownloadIdForMangaChapter(
            mangaId: chapter.mangaId.trim(),
            chapterId: chapter.id,
          ).value
        : null;

    // Live progress affects this action, not the chapter row's reading state
    // or the other chapters. Ignore unrelated downloads and byte-only ticks.
    return Consumer(
      builder: (context, ref, _) {
        final action = ref.watch(
          _chapterActionProgressProvider.select((snapshot) {
            final map = snapshot.rows;
            if (map.isEmpty) return null;
            final id = snapshot.mayHaveLogicalManga ? logicalId : null;
            final logical = id == null ? null : map[id];
            final identity = logical != null ? id! : chapter.url;
            final data = logical ?? map[identity];
            return data == null
                ? null
                : (
                    identity: identity,
                    status: data.status,
                    progress: data.progress,
                  );
          }),
        );
        return _downloadAction(context, chapter, action: action);
      },
    );
  }

  Widget _downloadAction(
    BuildContext context,
    MangaChapter chapter, {
    DownloadItem? completedDownload,
    ({String identity, TaskStatus status, double progress})? action,
  }) {
    final status = action?.status;
    final active =
        status == TaskStatus.running ||
        status == TaskStatus.enqueued ||
        status == TaskStatus.waitingToRetry ||
        status == TaskStatus.paused;

    if (completedDownload != null || status == TaskStatus.complete) {
      return EpisodeActionChip(
        tooltip: AppLocalizations.of(context)?.deleteDownload ?? 'حذف الفصل',
        onPressed: completedDownload != null && widget.onDeleteDownload != null
            ? () => widget.onDeleteDownload!(completedDownload)
            : () {},
        icon: Icons.delete_outline_rounded,
        color: Theme.of(context).colorScheme.error,
      );
    }

    if (action != null && active) {
      void showProgress() => DownloadProgressDialog.show(
        context,
        chapter.displayName,
        action.identity,
      );

      if (status == TaskStatus.paused) {
        return EpisodeActionChip(
          tooltip: 'التنزيل متوقف مؤقتًا',
          onPressed: showProgress,
          child: Icon(
            Icons.pause_rounded,
            size: 18,
            color: Theme.of(context).colorScheme.primary,
          ),
        );
      }
      final value = action.progress.clamp(0.0, 1.0);
      return EpisodeActionChip(
        tooltip: 'جارٍ تنزيل الفصل',
        onPressed: showProgress,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              CircularProgressIndicator(
                value: value > 0 ? value : null,
                strokeWidth: 2,
              ),
              Text(
                '${(value * 100).floor()}%',
                style: const TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return EpisodeActionChip(
      tooltip:
          AppLocalizations.of(context)?.mangaDownloadChapter ?? 'تنزيل الفصل',
      onPressed: () => widget.onDownload!(chapter),
      icon: Icons.save_alt_rounded,
    );
  }

  @override
  Widget build(BuildContext context) {
    final readingRevision = ref.watch(mangaReadingRevisionProvider);
    final repository = ref.watch(mangaReadingRepositoryProvider);
    final rangeCache = _rangeReadCache;
    if (rangeCache != null &&
        (!identical(rangeCache.repository, repository) ||
            rangeCache.revision != readingRevision)) {
      _rangeReadCache = null;
    }
    final downloadedProgress = _filter == MangaChapterFilter.downloaded
        ? ref.watch(
            downloadProgressProvider.select(_ChapterProgressMembership.from),
          )
        : const _ChapterProgressMembership.empty();
    final l10n = AppLocalizations.of(context);

    final ascending = ref.watch(episodeSortAscendingProvider);

    if (widget.chapters.isEmpty) {
      final note = Center(child: Text(l10n?.mangaNoChapters ?? 'لا توجد فصول'));
      return widget.embedded ? SliverToBoxAdapter(child: note) : note;
    }

    final rangeCount =
        (widget.chapters.length + mangaChapterRangeSize - 1) ~/
        mangaChapterRangeSize;
    final range = _rangeIndex != null && _rangeIndex! < rangeCount
        ? _rangeIndex
        : null;
    final narrowed = _chaptersForRangeAndQuery(range);
    if (_filter != MangaChapterFilter.unread) _unread = null;
    if (_filter != MangaChapterFilter.downloaded) _downloaded = null;
    final chapters = switch (_filter) {
      MangaChapterFilter.all => narrowed,
      MangaChapterFilter.unread => _unreadChapters(
        narrowed,
        repository,
        readingRevision,
      ),
      MangaChapterFilter.downloaded => _downloadedChapters(
        narrowed,
        downloadedProgress,
      ),
    };
    // Slivers need random access to individual displayed rows, not a
    // second list holding all the same references just to reverse them.
    MangaChapter chapterAt(int index) =>
        chapters[ascending ? index : chapters.length - 1 - index];
    Widget emptyNote() => Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Center(
        child: Text(
          'لا توجد فصول هنا',
          key: const ValueKey<String>('manga-chapter-filter-empty'),
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );

    Widget row(MangaChapter chapter) {
      final publishedLabel = _publishedDayLabel(chapter.publishedAt);
      final progress = repository.get(chapter.mangaId, chapter.id);
      final selecting = _selecting;
      final action = _chapterDownloadAction(context, chapter);
      bool readSelected() => _selectedChapterIds.contains(chapter.id);
      Widget buildRow(bool selected) => MangaChapterRow(
        key: ValueKey<String>('manga-chapter-row-${chapter.id}'),
        chapter: chapter,
        progress: progress,
        publishedLabel: publishedLabel,
        selected: selected,
        selecting: selecting,
        action: action,
        onLongPress: () => _beginSelection(chapter),
        onTap: () {
          if (_selecting) {
            _toggleSelection(chapter);
          } else {
            widget.onOpen?.call(chapter);
          }
        },
      );
      return widget.embedded
          ? _EmbeddedChapterSelectionRow(
              changes: _embeddedSelectionChanges,
              selecting: selecting,
              readSelected: readSelected,
              buildRow: buildRow,
            )
          : buildRow(readSelected());
    }

    final toolbar = _toolbar(
      context,
      rangeCount: rangeCount,
      range: range,
      repository: repository,
      readingRevision: readingRevision,
    );

    if (widget.embedded) {
      // The page above already names this section, so the tools sit at its
      // head; the selection actions take their place while choosing. The
      // rows are built as they scroll into view: a long manga has well over
      // a thousand of them.
      return SliverMainAxisGroup(
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: _withTransition(
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[toolbar, const SizedBox(height: 8)],
              ),
              key: widget.revealKey,
            ),
          ),
          if (chapters.isEmpty) SliverToBoxAdapter(child: emptyNote()),
          SliverList.separated(
            itemCount: chapters.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (context, index) => ListRowReveal.wrap(
              animation: widget.transition,
              begin: _revealStart,
              child: row(chapterAt(index)),
            ),
          ),
        ],
      );
    }

    return Stack(
      children: <Widget>[
        CustomScrollView(
          key: const PageStorageKey<String>('manga-chapter-list'),
          controller: _scrollController,
          slivers: <Widget>[
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
              sliver: SliverToBoxAdapter(
                child: SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 12,
                    children: <Widget>[
                      Text(
                        l10n?.chapters ?? 'الفصول',
                        style: Theme.of(context).textTheme.titleLarge
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // Put away while choosing chapters: the selection bar's own
            // read and unread actions take over.
            if (!_selecting)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                sliver: SliverToBoxAdapter(child: toolbar),
              ),
            if (chapters.isEmpty) SliverToBoxAdapter(child: emptyNote()),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              sliver: SliverList.separated(
                itemCount: chapters.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) => row(chapterAt(index)),
              ),
            ),
            SliverToBoxAdapter(child: SizedBox(height: _selecting ? 148 : 96)),
          ],
        ),
        if (_selecting)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: _selectionBar(context),
          ),
      ],
    );
  }
}
