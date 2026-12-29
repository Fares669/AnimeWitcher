import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../../core/domain/entity/manga.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/services/download_v2/manga_chapter_manifest_v2.dart';
import '../../../core/services/download_v2/manga_chapter_transport_v2.dart';
import '../../../core/storage/manga_reading_repository.dart';
import '../../../core/utils/digit_normalization.dart';
import '../presentation/widgets/manga_chapter_browse.dart';
import 'manga_reader_offline_pages.dart';
import 'manga_reader_page_cache.dart';
import 'manga_reader_settings.dart';

export 'manga_reader_settings.dart' show MangaReaderMode;

typedef _PageListKey = (String, String, String);

// Only consumers of the very same remote request share its publication.
// Neither chapter keys nor provider page-list identity identify a refresh.
final class _RemoteChapterPages {
  _RemoteChapterPages(this.pages);

  final List<MangaPage> pages;
  Future<void>? cacheWrite;
}

/// A clamped display position that is not yet a reading checkpoint.
typedef MangaClampedResumeArtwork = ({
  MangaPage page,
  int pageIndex,
  int requestedPage,
  int loadGeneration,
});

class MangaReaderSourceUnavailable implements Exception {
  const MangaReaderSourceUnavailable();
}

class MangaReaderController extends ChangeNotifier {
  MangaReaderController({
    AnimeWitcherProvider? provider,
    AnimeWitcherProvider? Function()? providerForRequest,
    required this.progressRepository,
    required this.manga,
    required MangaChapter chapter,
    required List<MangaChapter> chapters,
    this.localChapterDirectory,
    this.localChapterDirectoryFor,
    this.localChapterDirectoryLookupPending,
    this.localChapterDirectoryStillOwned,
    this.guardClampedResumeArtwork = false,
    MangaReaderPageCache? pageCache,
    MangaReaderMode? initialMode,
  }) : _providerForRequest = providerForRequest ?? (() => provider),
       _chapter = chapter,
       _chapters = mangaChaptersForReader(chapters),
       _initialLocalChapter = chapter,
       _pageCache = pageCache ?? MangaReaderPageCache(),
       _mode = initialMode ?? preferredModeFor(manga);

  final AnimeWitcherProvider? Function() _providerForRequest;
  final MangaReadingRepository progressRepository;
  final MultimediaItem manga;

  /// The chapters in fixed reading order, lowest number first — whatever
  /// display order the caller handed over (the downloads page passes its
  /// descending sort), navigation and the chapter stream inside the
  /// reader always move from a chapter to the one after it in the story.
  List<MangaChapter> _chapters;
  List<MangaChapter> get chapters => _chapters;

  // Same-entry route metadata can refresh the chapter list without
  // restarting the live book. Recompute lookup lazily on the next action.
  void updateChapterCatalogue(List<MangaChapter> source) {
    _chapters = mangaChaptersForReader(source);
    _currentChapterLookup = null;
  }

  final String? localChapterDirectory;
  final MangaChapter _initialLocalChapter;
  final Future<String?> Function(MangaChapter chapter)?
  localChapterDirectoryFor;

  /// Whether the archive has not yet supplied its current local paths.
  /// A refresh may revalidate the original route's exact directory meanwhile.
  final bool Function()? localChapterDirectoryLookupPending;

  /// A path offered from a refreshing archive is provisional even on entry.
  /// Once its snapshot is superseded, only the up-to-date lookup may admit it.
  final bool Function()? localChapterDirectoryStillOwned;

  /// Only viewport-owning paged readers can confirm a displayed image.
  final bool guardClampedResumeArtwork;
  MangaClampedResumeArtwork? _clampedResumeArtwork;

  MangaClampedResumeArtwork? get clampedResumeArtwork => _clampedResumeArtwork;

  void confirmClampedResumeArtwork(MangaClampedResumeArtwork artwork) {
    if (_disposed ||
        artwork != _clampedResumeArtwork ||
        artwork.loadGeneration != _loadGeneration ||
        artwork.pageIndex != _pageIndex) {
      return;
    }
    _clampedResumeArtwork = null;
  }

  final MangaReaderPageCache _pageCache;

  // The concrete disk cache returns List.unmodifiable. Embedding callers
  // may inject a subclass whose results do not have immutable membership.
  bool get _frozenCachePages => _pageCache.runtimeType == MangaReaderPageCache;

  MangaChapter _chapter;
  MangaReaderMode _mode;
  List<MangaPage> _pages = const <MangaPage>[];
  int _pageIndex = 0;
  bool _loading = true;
  Object? _error;
  Timer? _progressTimer;
  final _preloadedChapterPages = <_PageListKey, List<MangaPage>>{};
  final _preloadingChapters = <_PageListKey>{};
  final _remotePageRequests = <_PageListKey, Future<_RemoteChapterPages>>{};
  final Set<Future<void>> _cacheOperations = <Future<void>>{};
  bool _disposed = false;
  Future<void>? _closing;
  bool _autoReadDuplicateChapters = false;
  int _streamAdoptionGeneration = 0;
  _PageListKey? _lastLoadChapter;
  int _loadGeneration = 0;
  int? _reloadPageIndex;
  int? _reloadPageCount;

  static MangaReaderMode preferredModeFor(MultimediaItem item) {
    final type = (item.catalogType ?? '').trim().toLowerCase();
    if (type.contains('مانهوا') || type.contains('manhwa')) {
      return MangaReaderMode.webtoon;
    }
    return MangaReaderMode.pagedRtl;
  }

  MangaChapter get currentChapter => _chapter;
  MangaReaderMode get mode => _mode;
  List<MangaPage> get pages => _pages;
  int get pageIndex => _pageIndex;
  bool get isLoading => _loading;
  Object? get error => _error;

  ({MangaChapter chapter, int index})? _currentChapterLookup;

  int get currentChapterIndex {
    final chapter = _chapter;
    final cached = _currentChapterLookup;
    if (cached != null && identical(cached.chapter, chapter)) {
      return cached.index;
    }
    final index = chapterIndexOf(chapter);
    _currentChapterLookup = (chapter: chapter, index: index);
    return index;
  }

  /// Finds the exact chapter ID, or the first matching non-empty URL when a
  /// refreshed catalogue no longer carries that ID.
  int chapterIndexOf(MangaChapter chapter) {
    final catalogue = chapters;
    var urlIndex = -1;
    for (var i = 0; i < catalogue.length; i++) {
      final candidate = catalogue[i];
      if (candidate.id == chapter.id) return i;
      if (urlIndex < 0 &&
          chapter.url.isNotEmpty &&
          candidate.url == chapter.url) {
        urlIndex = i;
      }
    }
    return urlIndex;
  }

  bool get canPrevious => currentChapterIndex > 0;
  String get mangaId => _mangaId;
  bool get isBookmarked =>
      progressRepository.get(_mangaId, _chapter.id)?.isBookmarked ?? false;
  bool get canNext {
    final index = currentChapterIndex;
    return index >= 0 && index + 1 < chapters.length;
  }

  String get _mangaId => _mangaIdFor(_chapter);

  String _mangaIdFor(MangaChapter chapter) {
    final chapterId = chapter.mangaId.trim();
    if (chapterId.isNotEmpty) return chapterId;
    final syncId = manga.syncData?['mangaId']?.trim() ?? '';
    return syncId.isNotEmpty ? syncId : manga.url;
  }

  _PageListKey _pageListKey(MangaChapter chapter) =>
      (_mangaIdFor(chapter), chapter.id, chapter.url);

  /// Reload a visible chapter without losing a recently scrubbed page whose
  /// debounced progress save has not fired. Repeated taps during a load are
  /// absorbed; an explicit chapter change still supersedes the request.
  Future<void> reload() async {
    if (_disposed || _loading) return;
    if (_pages.isNotEmpty && _clampedResumeArtwork == null) {
      _reloadPageIndex = _pageIndex;
      _reloadPageCount = _pages.length;
    }
    // A reload of a still-unseen clamped position should try the original
    // saved page if that artwork is available again.
    await _load(
      resumePageIndex: _clampedResumeArtwork?.requestedPage ?? _reloadPageIndex,
    );
  }

  Future<void> load() {
    _reloadPageIndex = null;
    _reloadPageCount = null;
    _clampedResumeArtwork = null;
    return _load();
  }

  Future<void> _load({int? resumePageIndex}) async {
    if (_disposed) return;
    _progressTimer?.cancel();
    final generation = ++_loadGeneration;
    _streamAdoptionGeneration++;
    bool stale() => _disposed || generation != _loadGeneration;
    final chapter = _chapter;
    final mangaId = _mangaIdFor(chapter);
    final target = _pageListKey(chapter);
    final firstLoad = _lastLoadChapter == null;
    final forceSourceReload = _lastLoadChapter == target;
    _lastLoadChapter = target;
    _loading = true;
    _error = null;
    _pages = const <MangaPage>[];
    notifyListeners();

    try {
      final localPages = await _loadLocalPages(
        chapter,
        superseded: stale,
        preferExplicit: firstLoad,
        preferExplicitWhile: resumePageIndex == null
            ? null
            : localChapterDirectoryLookupPending,
      );
      if (stale()) return;
      if (forceSourceReload && localPages.isEmpty) {
        _preloadedChapterPages.remove(target);
        await _trackCacheOperation(_pageCache.remove(mangaId, chapter));
        if (stale()) return;
      }
      final preloaded = localPages.isEmpty && !forceSourceReload
          ? _preloadedChapterPages.remove(target)
          : null;
      final cached =
          localPages.isEmpty && !forceSourceReload && preloaded == null
          ? await _trackCacheOperation(_pageCache.get(mangaId, chapter))
          : null;
      if (stale()) return;
      final remote =
          localPages.isEmpty &&
              (forceSourceReload || (preloaded == null && cached == null))
          ? await (forceSourceReload
                ? _requestRemotePages(chapter)
                : _fetchRemotePages(chapter))
          : null;
      if (stale()) return;
      final pages = localPages.isNotEmpty
          ? localPages
          : preloaded ?? cached ?? remote?.pages ?? const <MangaPage>[];
      if (remote != null && remote.pages.isNotEmpty) {
        await _publishRemotePages(mangaId, chapter, remote);
        if (stale()) return;
      }
      _pages = pages;
      final saved = progressRepository.get(mangaId, chapter.id);
      final maxPage = pages.isEmpty ? 0 : pages.length - 1;
      final requested = resumePageIndex ?? saved?.pageIndex ?? 0;
      _pageIndex = requested.clamp(0, maxPage).toInt();
      // Keep C834's useful display clamp. Do not turn a smaller chapter's
      // metadata into progress until its selected page is actually available
      // to the reader. A previously viewed page restored by Refresh keeps
      // its established checkpoint behavior.
      if (pages.isNotEmpty) {
        _clampedResumeArtwork =
            guardClampedResumeArtwork &&
                !_mode.isContinuous &&
                requested > maxPage &&
                (resumePageIndex == null || _clampedResumeArtwork != null)
            ? (
                page: pages[_pageIndex],
                pageIndex: _pageIndex,
                requestedPage: requested,
                loadGeneration: generation,
              )
            : null;
      }
      _loading = false;
      _error = null;
      notifyListeners();
      if (resumePageIndex != null && pages.isNotEmpty) {
        _reloadPageIndex = null;
        _reloadPageCount = null;
        _scheduleProgressSave();
      }
      unawaited(_preloadAdjacentChapters());
    } catch (error) {
      if (stale()) return;
      _loading = false;
      _error = error;
      notifyListeners();
    }
  }

  Future<_RemoteChapterPages> _requestRemotePages(MangaChapter chapter) async {
    final provider = _providerForRequest();
    if (provider == null) throw const MangaReaderSourceUnavailable();
    return _RemoteChapterPages(
      await provider.getMangaChapterPages(manga.url, chapter),
    );
  }

  Future<_RemoteChapterPages> _fetchRemotePages(MangaChapter chapter) {
    final key = _pageListKey(chapter);
    return _remotePageRequests.putIfAbsent(key, () {
      // The visible request can arrive while a speculative preload is still
      // downloading. Share the fetch and its eventual cache publication,
      // not the reader state or any caller's decision that the load is stale.
      return _requestRemotePages(chapter).whenComplete(() {
        _remotePageRequests.remove(key);
      });
    });
  }

  Future<void> _publishRemotePages(
    String mangaId,
    MangaChapter chapter,
    _RemoteChapterPages remote,
  ) => remote.cacheWrite ??= _trackCacheOperation(
    _pageCache.put(mangaId, chapter, remote.pages),
  );

  /// Resolves a chapter's pages without opening it: downloaded pages
  /// first, then the preload this controller already fetched, then the
  /// page-list cache, then the source. Used by the scrolling readers'
  /// connected chapter stream, which shows neighbouring chapters in the
  /// same scroll instead of navigating to them. Failures return an empty
  /// list — a stream segment that cannot be resolved is simply skipped.
  Future<List<MangaPage>> fetchChapterPages(MangaChapter chapter) async {
    if (_disposed) return const <MangaPage>[];
    try {
      final local = await _loadLocalPages(chapter);
      if (_disposed) return const <MangaPage>[];
      if (local.isNotEmpty) return List<MangaPage>.unmodifiable(local);
      final preloaded = _preloadedChapterPages.remove(_pageListKey(chapter));
      if (preloaded != null && preloaded.isNotEmpty) return preloaded;
      final mangaId = _mangaIdFor(chapter);
      final cached = await _trackCacheOperation(
        _pageCache.get(mangaId, chapter),
      );
      if (_disposed) return const <MangaPage>[];
      if (cached != null && cached.isNotEmpty) {
        return _frozenCachePages
            ? cached
            : List<MangaPage>.unmodifiable(cached);
      }
      final remote = await _fetchRemotePages(chapter);
      if (_disposed) return const <MangaPage>[];
      if (remote.pages.isNotEmpty) {
        await _publishRemotePages(mangaId, chapter, remote);
      }
      return List<MangaPage>.unmodifiable(remote.pages);
    } catch (_) {
      return const <MangaPage>[];
    }
  }

  /// Moves the reading position into a chapter the stream already shows,
  /// without loading anything: progress for the chapter being left is
  /// flushed, and the current chapter, its pages and the page index now
  /// describe the segment on screen, so the bars, the page pill and
  /// progress saving keep following the reader across segment seams.
  /// Only set [retainPageSnapshot] for a list with immutable membership.
  Future<void> adoptStreamChapter(
    MangaChapter chapter,
    List<MangaPage> pages,
    int pageIndex, {
    bool autoReadDuplicateChapters = false,
    bool retainPageSnapshot = false,
  }) async {
    if (_disposed || pages.isEmpty) return;
    final adoption = ++_streamAdoptionGeneration;
    _autoReadDuplicateChapters = autoReadDuplicateChapters;
    final sameChapter =
        chapter.id == _chapter.id && chapter.url == _chapter.url;
    if (!sameChapter) {
      await flushProgress();
      if (_disposed || adoption != _streamAdoptionGeneration) return;
      _chapter = chapter;
    }
    _pages = retainPageSnapshot ? pages : List<MangaPage>.unmodifiable(pages);
    _pageIndex = pageIndex.clamp(0, pages.length - 1).toInt();
    notifyListeners();
    _scheduleProgressSave();
    if (!sameChapter) unawaited(_preloadAdjacentChapters());
  }

  void _rememberPreloadedChapter(
    _PageListKey key,
    List<MangaPage> pages, {
    required bool frozen,
  }) {
    _preloadedChapterPages[key] = frozen
        ? pages
        : List<MangaPage>.unmodifiable(pages);
    // Keep room for recent neighbours without accumulating every chapter
    // encountered in a long read. Older speculative results still have
    // the same disk cache lifetime.
    const maxRetainedChapters = 4;
    if (_preloadedChapterPages.length > maxRetainedChapters) {
      _preloadedChapterPages.remove(_preloadedChapterPages.keys.first);
    }
  }

  Future<void> _preloadAdjacentChapters() async {
    if (_disposed) return;
    final index = currentChapterIndex;
    if (index < 0 || chapters.isEmpty) return;

    final adjacent = <MangaChapter>[
      if (index > 0) chapters[index - 1],
      if (index + 1 < chapters.length) chapters[index + 1],
    ];

    await Future.wait<void>(
      adjacent.map((chapter) async {
        final id = chapter.id;
        final key = _pageListKey(chapter);
        if (_disposed ||
            id.isEmpty ||
            id == _chapter.id ||
            _preloadedChapterPages.containsKey(key) ||
            !_preloadingChapters.add(key)) {
          return;
        }
        try {
          final local = await _loadLocalPages(chapter);
          if (_disposed) return;
          final mangaId = _mangaIdFor(chapter);
          final cached = local.isEmpty
              ? await _trackCacheOperation(_pageCache.get(mangaId, chapter))
              : null;
          if (_disposed) return;
          final remote = local.isEmpty && cached == null
              ? await _fetchRemotePages(chapter)
              : null;
          final pages = local.isNotEmpty ? local : cached ?? remote!.pages;
          if (_disposed) return;
          // Local pages must be validated again when actually navigating.
          if (pages.isNotEmpty && local.isEmpty) {
            _rememberPreloadedChapter(
              key,
              pages,
              frozen: cached != null && _frozenCachePages,
            );
            if (remote != null) {
              await _publishRemotePages(mangaId, chapter, remote);
            }
          }
        } catch (_) {
          // Preload failures must never interrupt the chapter currently open.
        } finally {
          _preloadingChapters.remove(key);
        }
      }),
    );
  }

  Future<List<MangaPage>> _loadLocalPages(
    MangaChapter chapter, {
    bool Function()? superseded,
    bool preferExplicit = false,
    bool Function()? preferExplicitWhile,
  }) async {
    bool shouldAbort() => _disposed || (superseded?.call() ?? false);
    if (shouldAbort()) return const <MangaPage>[];
    final initial =
        chapter.id == _initialLocalChapter.id &&
        _mangaIdFor(chapter) == _mangaIdFor(_initialLocalChapter);
    final explicit = initial ? localChapterDirectory?.trim() ?? '' : '';
    final explicitOwner = localChapterDirectoryStillOwned;
    final triedExplicit =
        explicitOwner == null && preferExplicit && explicit.isNotEmpty;
    final canUseUntil = explicitOwner ?? preferExplicitWhile;

    // A downloads-route already knows the exact directory. A complete
    // local chapter should not wait for the full library to hydrate.
    if (triedExplicit) {
      final pages = await _validateLocalPath(explicit, chapter, shouldAbort);
      if (shouldAbort() || pages.isNotEmpty) return pages;
    } else if (explicit.isNotEmpty && canUseUntil?.call() == true) {
      // Revalidate the exact route files during a pending archive refresh.
      // Stop if the authoritative path becomes available; it may have moved
      // or been repaired, so its normal validation below must still run.
      bool shouldYield() => shouldAbort() || canUseUntil?.call() != true;
      try {
        final pages = await _validateLocalPath(explicit, chapter, shouldYield);
        if (!shouldYield() && pages.isNotEmpty) return pages;
      } on FileSystemException {
        // The old folder may be retiring while the archive finds its new path.
      }
      if (shouldAbort()) return const <MangaPage>[];
    }

    String? resolvedDirectory;
    try {
      resolvedDirectory = (await localChapterDirectoryFor?.call(chapter))
          ?.trim();
    } catch (_) {
      // An unavailable downloads projection must not hide the initial directory.
    }
    if (shouldAbort()) return const <MangaPage>[];
    final resolved = resolvedDirectory ?? '';
    if (resolved.isNotEmpty && (!triedExplicit || resolved != explicit)) {
      final pages = await _validateLocalPath(resolved, chapter, shouldAbort);
      if (shouldAbort() || pages.isNotEmpty) return pages;
    }
    // A stale registry location is a hint, not proof the already opened
    // folder is invalid. Validate it independently, once, before going online.
    if (explicitOwner == null &&
        !triedExplicit &&
        explicit.isNotEmpty &&
        explicit != resolved) {
      return _validateLocalPath(explicit, chapter, shouldAbort);
    }
    return const <MangaPage>[];
  }

  Future<List<MangaPage>> _validateLocalPath(
    String rawDirectory,
    MangaChapter chapter,
    bool Function() shouldAbort,
  ) async {
    final directory = await resolveMangaChapterDirectoryV2(rawDirectory);
    if (shouldAbort() || !await directory.exists()) return const <MangaPage>[];
    if (shouldAbort()) return const <MangaPage>[];
    final manifest = await MangaChapterManifestV2.readFrom(directory);
    if (shouldAbort() ||
        manifest == null ||
        !manifest.isComplete ||
        manifest.mangaId != _mangaIdFor(chapter) ||
        manifest.chapterId != chapter.id ||
        manifest.pageCount <= 0) {
      return const <MangaPage>[];
    }

    return validateOfflineMangaReaderPages(
      directory,
      manifest,
      shouldAbort: shouldAbort,
    );
  }

  void setMode(MangaReaderMode value) {
    if (_mode == value) return;
    _mode = value;
    if (value.isContinuous) _clampedResumeArtwork = null;
    notifyListeners();
  }

  void setPageIndex(int value, {bool autoReadDuplicateChapters = false}) {
    _autoReadDuplicateChapters = autoReadDuplicateChapters;
    if (_pages.isEmpty) return;
    final next = value.clamp(0, _pages.length - 1).toInt();
    if (_pageIndex == next) return;
    // An actual page turn or deliberate seek supersedes the resume clamp.
    _clampedResumeArtwork = null;
    _pageIndex = next;
    notifyListeners();
    _scheduleProgressSave();
  }

  void _scheduleProgressSave() {
    _progressTimer?.cancel();
    _progressTimer = Timer(
      const Duration(seconds: 1),
      () => unawaited(flushProgress()),
    );
  }

  static final _bareDuplicateChapterLabel = RegExp(r'^\d+(?:[.,٫]\d+)?$');
  static final _namedDuplicateChapterLabel = RegExp(
    r'^(?:(?:volume|vol\.?|المجلد|مجلد)\s*[:#]?\s*\d+\s*(?:[,،:–—-]\s*)?)?'
    r'(?:chapter|ch\.?|الفصل|فصل)\s*[:#]?\s*(\d+(?:[.,٫]\d+)?)'
    r'(?:\s*(?::|[-–—]\s+)\s*\P{Nd}+)?$',
    caseSensitive: false,
    unicode: true,
  );

  // Unlike browsing/search, this lookup can mark another chapter as read.
  // With no structured number, require a whole numeric label or an explicit
  // chapter label (optionally after a volume), not a year, range or first digit.
  static double? _duplicateReadChapterNumber(MangaChapter chapter) {
    final structured = chapter.number;
    if (structured != null) return structured.isFinite ? structured : null;

    final label = normalizeLocalizedDigits(chapter.name.trim());
    final number =
        _namedDuplicateChapterLabel.firstMatch(label)?.group(1) ??
        (_bareDuplicateChapterLabel.hasMatch(label) ? label : null);
    if (number == null) return null;
    final parsed = double.tryParse(
      number.replaceAll(',', '.').replaceAll('٫', '.'),
    );
    return parsed != null && parsed.isFinite ? parsed : null;
  }

  Future<void> _markDuplicateChaptersRead(
    String mangaId,
    MangaChapter chapter,
  ) async {
    final currentNumber = _duplicateReadChapterNumber(chapter);
    if (currentNumber == null) return;
    for (final sibling in chapters) {
      if (sibling.id == chapter.id ||
          _duplicateReadChapterNumber(sibling) != currentNumber) {
        continue;
      }
      final current = progressRepository.get(mangaId, sibling.id);
      if (current?.isRead == true) continue;
      await progressRepository.markRead(
        mangaId,
        sibling.id,
        pageCount: current?.pageCount ?? 1,
      );
    }
  }

  Future<void> flushProgress() async {
    _progressTimer?.cancel();
    _progressTimer = null;
    if (_clampedResumeArtwork != null) return;
    // An explicit refresh hides the old pages while the source works. A
    // close, background or chapter switch must still save the last page
    // the reader actually saw, not that transient empty/loading list.
    final pageCount = _pages.isNotEmpty ? _pages.length : _reloadPageCount ?? 0;
    if (pageCount == 0) return;
    final pageIndex = _pages.isNotEmpty ? _pageIndex : _reloadPageIndex!;
    final chapter = _chapter;
    final mangaId = _mangaIdFor(chapter);
    final markDuplicates = _autoReadDuplicateChapters;
    final previous = progressRepository.get(mangaId, chapter.id);
    final isRead = (previous?.isRead ?? false) || pageIndex >= pageCount - 1;
    await progressRepository.save(
      MangaReadingProgress(
        mangaId: mangaId,
        chapterId: chapter.id,
        pageIndex: pageIndex,
        pageCount: pageCount,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        isRead: isRead,
        isBookmarked: previous?.isBookmarked ?? false,
      ),
    );
    // A persistence/cloud await may complete after a different chapter
    // has opened. Mark only editions of the chapter that was flushed.
    if (isRead && markDuplicates) {
      await _markDuplicateChaptersRead(mangaId, chapter);
    }
  }

  Future<void> toggleBookmark() async {
    if (_disposed || _pages.isEmpty) return;
    final chapter = _chapter;
    final mangaId = _mangaIdFor(chapter);
    await flushProgress();
    await progressRepository.toggleBookmark(mangaId, chapter.id);
    if (!_disposed && identical(_chapter, chapter)) notifyListeners();
  }

  Future<void> openChapter(MangaChapter value) async {
    if (_disposed) return;
    if (value.id == _chapter.id && value.url == _chapter.url) return;
    final adoption = ++_streamAdoptionGeneration;
    await flushProgress();
    if (_disposed || adoption != _streamAdoptionGeneration) return;
    _chapter = value;
    _pageIndex = 0;
    await load();
  }

  Future<void> previousChapter() async {
    final index = currentChapterIndex;
    if (index <= 0) return;
    await openChapter(chapters[index - 1]);
  }

  Future<void> nextChapter() async {
    final index = currentChapterIndex;
    if (index < 0 || index + 1 >= chapters.length) return;
    await openChapter(chapters[index + 1]);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _progressTimer?.cancel();
    _preloadedChapterPages.clear();
    _preloadingChapters.clear();
    _closing = Future.wait<void>([..._cacheOperations, flushProgress()])
        .whenComplete(_pageCache.waitForMaintenance);
    // Widgets dispose synchronously; close() still exposes a flush failure to
    // callers that explicitly await shutdown.
    _closing!.ignore();
    super.dispose();
  }

  /// Stops loading/preloading and drains accepted cache I/O and the final
  /// progress flush. Closing never waits for an extension page request.
  Future<void> close() {
    dispose();
    return _closing!;
  }

  Future<T> _trackCacheOperation<T>(Future<T> operation) {
    final settled = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _cacheOperations.add(settled);
    unawaited(settled.whenComplete(() => _cacheOperations.remove(settled)));
    return operation;
  }
}
