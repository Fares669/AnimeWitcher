import '../../../../core/services/download_v2/download_task_status.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../../../core/utils/localized_text.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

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
import '../../../details/presentation/widgets/details_layout_widgets.dart'
    show buildDetailsSortToggle;
import '../../../details/presentation/widgets/download_progress_dialog.dart';
import '../../../details/presentation/widgets/episode_action_chip.dart';
import '../../../details/presentation/widgets/episode_search.dart';
import '../../../library/presentation/download_progress_v2_provider.dart';
import '../../../library/presentation/downloads_provider.dart';
import 'manga_chapter_browse.dart';
import 'manga_chapter_download_index.dart';
import 'manga_chapter_loading_row.dart';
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
    this.loading = false,
    this.onOpen,
    this.onDownload,
    this.onDownloadSelected,
    this.downloads = const <DownloadItem>[],
    this.onDeleteDownload,
    this.embedded = false,
    this.onSelectionBarChanged,
    this.ownsSelection,
    this.transition,
    this.revealKey,
  });

  /// A published chapter snapshot. Supply a new list when it changes.
  final List<MangaChapter> chapters;

  /// Active initial catalogue request, not an empty or filtered result.
  final bool loading;

  final ValueChanged<MangaChapter>? onOpen;
  final ValueChanged<MangaChapter>? onDownload;
  final Future<int> Function(List<MangaChapter>)? onDownloadSelected;
  final List<DownloadItem> downloads;
  final ValueChanged<DownloadItem>? onDeleteDownload;
  final ValueChanged<Widget?>? onSelectionBarChanged;

  /// Whether this embedded catalogue can still accept selection actions.
  final bool Function()? ownsSelection;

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

  DateFormat? _englishPublishedDayFormat;

  String? _publishedDayLabel(DateTime? publishedAt, {required bool english}) {
    if (publishedAt == null) return null;
    // Use the supplied civil fields, not the epoch or local time zone.
    final year = publishedAt.year;
    final month = publishedAt.month;
    final day = publishedAt.day;
    final key =
        (year * 372 + (month - 1) * 31 + day - 1) * 2 + (english ? 1 : 0);
    // Direct slots avoid map churn when scrolling new days. A collision can
    // only replace a label, not give a different date's answer.
    final recent = _recentPublishedDays ??= List<(int, String)?>.filled(
      _publishedDaySlots,
      null,
    );
    final slot = key % _publishedDaySlots;
    final previous = recent[slot];
    if (previous != null && previous.$1 == key) return previous.$2;
    final label = english
        ? (_englishPublishedDayFormat ??= DateFormat.yMMMd(
            'en',
          )).format(publishedAt)
        : '${year.toString().padLeft(4, '0')}-'
              '${month.toString().padLeft(2, '0')}-'
              '${day.toString().padLeft(2, '0')}';
    recent[slot] = (key, label);
    return label;
  }

  ({String query, MangaChapterSearch search, List<MangaChapter> chapters})?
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

  List<MangaChapter> _chaptersForQuery() {
    final query = _query.value.trim();
    if (query.isEmpty) {
      _narrowed = null;
      return widget.chapters;
    }
    final previous = _narrowed;
    if (previous != null && previous.query == query) return previous.chapters;
    final search = MangaChapterSearch(query);
    final candidates = previous != null && search.refines(previous.search)
        ? previous.chapters
        : widget.chapters;
    final chapters = candidates.where(search.matches).toList(growable: false);
    _narrowed = (query: query, search: search, chapters: chapters);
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
  ({Animation<double> animation, ListRowRevealMotion motion})? _readyReveal;
  bool _hasReadyRevealRows = false;

  bool get _canShareReadyReveal =>
      widget.runtimeType == MangaChapterList &&
      widget.embedded &&
      !widget.loading;

  MangaChapterFilter _filter = MangaChapterFilter.all;
  final _query = ValueNotifier<String>('');
  final ScrollController _scrollController = ScrollController();
  Animation<double>? _routeSecondaryAnimation;
  AnimationStatusListener? _routeStatusListener;

  int _selectionSession = 0;
  bool get _selecting => _selectedChapterIds.isNotEmpty;
  bool get _canUseSelection =>
      mounted &&
      _selecting &&
      !widget.loading &&
      (widget.ownsSelection?.call() ?? true);

  @override
  void initState() {
    super.initState();
    _query.addListener(_searchChanged);
  }

  /// Update the published rows as the shared search field is edited.
  void _searchChanged() => setState(() {});

  @override
  void didUpdateWidget(covariant MangaChapterList oldWidget) {
    super.didUpdateWidget(oldWidget);
    final reveal = _readyReveal;
    if (reveal != null &&
        (!_canShareReadyReveal ||
            !identical(reveal.animation, widget.transition))) {
      _readyReveal = null;
      _hasReadyRevealRows = false;
    }
    if (!identical(oldWidget.chapters, widget.chapters)) {
      _hasReadyRevealRows = false;
      _selectedChapterIds.clear();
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
    _readyReveal = null;
    final listener = _routeStatusListener;
    if (listener != null) {
      _routeSecondaryAnimation?.removeStatusListener(listener);
    }
    _embeddedSelectionChanges.dispose();
    _query.dispose();
    _scrollController.dispose();
    super.dispose();
  }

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

  Widget _toolbar(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final labels = <MangaChapterFilter, String>{
      MangaChapterFilter.all: appText(context, english: 'All', arabic: 'الكل'),
      MangaChapterFilter.unread: appText(
        context,
        english: 'Unread',
        arabic: 'غير المقروءة',
      ),
      MangaChapterFilter.downloaded: appText(
        context,
        english: 'Downloaded',
        arabic: 'المنزّلة',
      ),
    };
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              EpisodeSearchButton.chapters(
                key: const ValueKey<String>('manga-chapter-search'),
                fieldKey: const ValueKey<String>('manga-chapter-go-to'),
                query: _query,
              ),
              for (final entry in labels.entries)
                ChoiceChip(
                  key: ValueKey<String>(
                    'manga-chapter-filter-${entry.key.name}',
                  ),
                  label: Text(entry.value),
                  selected: _filter == entry.key,
                  showCheckmark: false,
                  onSelected: (_) => setState(() => _filter = entry.key),
                  // RawChip's label style is independent of surrounding text.
                  // Keep the app's Arabic-capable family on these chips too.
                  labelStyle: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w600,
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

  void _syncSelectionSurface() {
    if (!widget.embedded || !mounted) return;
    // Resolve localized labels and responsive layout in the mounted dock,
    // where inherited changes rebuild it without a new selection event.
    widget.onSelectionBarChanged?.call(
      _canUseSelection
          ? Builder(
              builder: (context) => _canUseSelection
                  ? _selectionBar(context)
                  : const SizedBox.shrink(),
            )
          : null,
    );
  }

  void _toggleSelection(MangaChapter chapter) {
    if (!_canUseSelection) return;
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

  bool _beginSelection(MangaChapter chapter) {
    if (widget.loading ||
        !(widget.ownsSelection?.call() ?? true) ||
        _selectedChapterIds.contains(chapter.id)) {
      return false;
    }
    if (!_selecting) _selectionSession++;
    setState(() => _selectedChapterIds.add(chapter.id));
    _syncSelectionSurface();
    return true;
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
    final message = appText(
      context,
      english:
          'Added $added. Skipped $skipped.${failed > 0 ? ' Failed: $failed.' : ''}',
      arabic:
          'تمت إضافة $added فصل، وتم تجاوز $skipped'
          '${failed > 0 ? '، وفشل $failed' : ''}',
    );
    final notifications = ref.read(notificationServiceProvider);
    if (failed > 0) {
      notifications.showError(message);
    } else {
      notifications.showSuccess(message);
    }
  }

  Widget _selectionBar(BuildContext context) {
    // A queued action from a retired dock must not write or clear a more
    // recent selection, even if the embedded list retained its State.
    final session = _selectionSession;
    VoidCallback whileCurrent(VoidCallback action) => () {
      if (session == _selectionSession && _canUseSelection) action();
    };

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final scaledLabel = MediaQuery.textScalerOf(context).scale(14);
    final largeType = scaledLabel > 20;

    final count = _selectedChapterIds.length;
    final selectedLabel = appText(
      context,
      english: 'Selected: $count',
      arabic: 'تم تحديد $count',
    );

    final selectAll = buildBatchSelectionSelectAllButton(
      tooltip: appText(
        context,
        english: 'Select all chapters',
        arabic: 'تحديد جميع الفصول',
      ),
      onPressed: whileCurrent(_selectAll),
    );
    final summary = Row(
      children: <Widget>[
        if (!largeType) ...[
          Icon(Icons.checklist_rounded, color: colors.primary, size: 22),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: Text(
            selectedLabel,
            maxLines: largeType ? null : 1,
            overflow: largeType ? null : TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (largeType) selectAll,
        buildBatchSelectionCompactClearButton(
          context,
          onPressed: whileCurrent(_clearSelection),
        ),
      ],
    );
    final read = buildBatchSelectionStateActionButton(
      label: appText(context, english: 'Mark as read', arabic: 'تمت قراءته'),
      icon: Icons.visibility_rounded,
      outlined: false,
      onPressed: whileCurrent(() => _setSelectedRead(true)),
    );
    final unread = buildBatchSelectionStateActionButton(
      label: appText(context, english: 'Mark as unread', arabic: 'غير مقروء'),
      icon: Icons.visibility_off_rounded,
      outlined: true,
      onPressed: whileCurrent(() => _setSelectedRead(false)),
    );
    final download = widget.onDownloadSelected == null
        ? null
        : SizedBox(
            width: double.infinity,
            height: largeType ? null : 42,
            child: FilledButton.icon(
              key: const ValueKey('batch-download-chapters'),
              onPressed: whileCurrent(_downloadSelected),
              icon: const Icon(Icons.download_rounded),
              label: Text(
                appText(
                  context,
                  english:
                      'Download $count ${count == 1 ? 'chapter' : 'chapters'}',
                  arabic: 'تنزيل $count فصل',
                ),
              ),
            ),
          );

    Widget contents({bool stackReadActions = false}) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        summary,
        if (download != null) ...[const SizedBox(height: 6), download],
        const SizedBox(height: 4),
        if (stackReadActions) ...[
          read,
          const SizedBox(height: 4),
          unread,
        ] else
          Row(
            children: <Widget>[
              Expanded(child: read),
              const SizedBox(width: 8),
              Expanded(child: unread),
              if (!largeType) ...[const SizedBox(width: 8), selectAll],
            ],
          ),
      ],
    );

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: buildBatchSelectionDockFrame(
          colors: colors,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: largeType
                // Let labels wrap at the chosen size without covering all
                // chapters in a short window.
                ? ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * .75,
                    ),
                    child: SingleChildScrollView(
                      primary: false,
                      child: LayoutBuilder(
                        builder: (context, constraints) => contents(
                          stackReadActions:
                              constraints.maxWidth < 11 * scaledLabel,
                        ),
                      ),
                    ),
                  )
                // Retain the compact height when labels fit, but make room
                // for translated labels that wrap even at the default scale.
                : ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: download == null ? 104 : 152,
                    ),
                    child: contents(),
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
          tooltip: appText(
            context,
            english: 'Download paused',
            arabic: 'التنزيل متوقف مؤقتًا',
          ),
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
        tooltip: appText(
          context,
          english: 'Downloading chapter',
          arabic: 'جارٍ تنزيل الفصل',
        ),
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

  Widget _revealRow(Widget row) => widget.embedded
      ? ListRowReveal.wrap(
          animation: widget.transition,
          begin: _revealStart,
          child: row,
        )
      : row;

  Widget _revealReadyRow(Widget row) {
    if (!_hasReadyRevealRows || !_canShareReadyReveal) {
      _readyReveal = null;
      return _revealRow(row);
    }
    // Lazy delegates can outlive the build that supplied them. Sample the
    // current widget's animation at admission, as _revealRow always did.
    final animation = widget.transition;
    if (animation == null) {
      _readyReveal = null;
      return row;
    }
    var reveal = _readyReveal;
    if (reveal == null || !identical(reveal.animation, animation)) {
      reveal = (
        animation: animation,
        motion: ListRowRevealMotion(animation, _revealStart),
      );
      _readyReveal = reveal;
    }
    // The shared motion is only a projection. Each row keeps its original
    // fade, render object, listener and current animation-value resample.
    return reveal.motion.wrap(row);
  }

  Widget _loadingRows(BuildContext context) {
    final loadingLabel =
        AppLocalizations.of(context)?.loading ?? 'جارٍ التحميل...';
    return SliverList.separated(
      itemCount: 8,
      addAutomaticKeepAlives: false,
      addSemanticIndexes: false,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (_, index) {
        final row = _revealRow(
          MangaChapterLoadingRow(
            index: index,
            showDownload: widget.onDownload != null,
          ),
        );
        // Announce the initial fetch once, not eight fake chapter controls.
        return index == 0
            ? Semantics(
                container: true,
                liveRegion: true,
                label: loadingLabel,
                child: row,
              )
            : row;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.chapters.isEmpty) {
      _readyReveal = null;
      _hasReadyRevealRows = false;
      if (widget.loading) {
        return _layoutList(context, rows: _loadingRows(context));
      }
      final l10n = AppLocalizations.of(context);
      final note = Center(child: Text(l10n?.mangaNoChapters ?? 'لا توجد فصول'));
      return widget.embedded ? SliverToBoxAdapter(child: note) : note;
    }

    // Only Unread membership depends on the state of the full catalogue.
    // All/Downloaded keep their toolbar and sliver delegate still while
    // an individual reading row changes.
    final readingRevision = _filter == MangaChapterFilter.unread
        ? ref.watch(mangaReadingRevisionProvider)
        : 0;
    final repository = _filter == MangaChapterFilter.unread
        ? ref.watch(mangaReadingRepositoryProvider)
        : null;
    final downloadedProgress = _filter == MangaChapterFilter.downloaded
        ? ref.watch(
            downloadProgressProvider.select(_ChapterProgressMembership.from),
          )
        : const _ChapterProgressMembership.empty();
    final ascending = ref.watch(episodeSortAscendingProvider);

    final narrowed = _chaptersForQuery();
    if (_filter != MangaChapterFilter.unread) _unread = null;
    if (_filter != MangaChapterFilter.downloaded) _downloaded = null;
    final chapters = switch (_filter) {
      MangaChapterFilter.all => narrowed,
      MangaChapterFilter.unread => _unreadChapters(
        narrowed,
        repository!,
        readingRevision,
      ),
      MangaChapterFilter.downloaded => _downloadedChapters(
        narrowed,
        downloadedProgress,
      ),
    };
    final noChapters = chapters.isEmpty;
    _hasReadyRevealRows = !noChapters && _canShareReadyReveal;
    if (!_hasReadyRevealRows) _readyReveal = null;
    // Slivers need random access to individual displayed rows, not a
    // second list holding all the same references just to reverse them.
    MangaChapter chapterAt(int index) =>
        chapters[ascending ? index : chapters.length - 1 - index];
    Widget emptyNote() => Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Center(
        child: Text(
          appText(
            context,
            english: 'No chapters here',
            arabic: 'لا توجد فصول هنا',
          ),
          key: const ValueKey<String>('manga-chapter-filter-empty'),
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );

    Widget row(MangaChapter chapter) {
      final publishedLabel = _publishedDayLabel(
        chapter.publishedAt,
        english: appUsesEnglish(context),
      );
      final selecting = _selecting;
      final action = _chapterDownloadAction(context, chapter);
      bool readSelected() => _selectedChapterIds.contains(chapter.id);
      Widget buildRow(bool selected) => Consumer(
        key: ValueKey((chapter.mangaId, chapter.id, chapter.url)),
        builder: (_, rowRef, _) {
          final reading = rowRef.watch(
            mangaChapterRowReadingProvider((chapter.mangaId, chapter.id)),
          );
          return MangaChapterRow(
            key: ValueKey<String>('manga-chapter-row-${chapter.id}'),
            chapter: chapter,
            progress: reading.progress,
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

    return _layoutList(
      context,
      emptyNote: noChapters ? emptyNote() : null,
      rows: SliverList.separated(
        itemCount: chapters.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (_, index) => _revealReadyRow(row(chapterAt(index))),
      ),
    );
  }

  // Pending and loaded rows change underneath the same toolbar element.
  // Search focus, query and filter therefore survive catalogue completion.
  Widget _layoutList(
    BuildContext context, {
    required Widget rows,
    Widget? emptyNote,
  }) {
    final toolbar = _toolbar(context);
    final l10n = AppLocalizations.of(context);

    if (widget.embedded) {
      // The page above already names this section. The actual chapter rows
      // still build lazily as they scroll into view.
      return SliverMainAxisGroup(
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: buildListControlsReveal(
              animation: widget.transition,
              begin: _revealStart,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[toolbar, const SizedBox(height: 8)],
              ),
              key: widget.revealKey,
            ),
          ),
          if (emptyNote != null) SliverToBoxAdapter(child: emptyNote),
          rows,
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
            if (emptyNote != null) SliverToBoxAdapter(child: emptyNote),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              sliver: rows,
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
