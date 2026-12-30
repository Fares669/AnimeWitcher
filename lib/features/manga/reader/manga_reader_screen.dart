import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../../core/utils/catalog_title.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/utils/media_display_labels.dart';
import '../../../core/utils/localized_text.dart';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderProxyBox, RenderStack, StackParentData;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../../core/domain/entity/manga.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/storage/manga_reading_repository.dart';
import '../../../core/utils/immersive_mode.dart';
import '../../../core/utils/window_controls_inset.dart';
import '../../../l10n/generated/app_localizations.dart';
import '../../../shared/widgets/apple_liquid_glass.dart';
import '../../../shared/widgets/app_back_button.dart';
import '../../../shared/widgets/loading_indicator.dart';
import 'manga_reader_controller.dart';
import 'manga_reader_stream_page_view.dart';
import '../../library/presentation/downloads_provider.dart';
import 'manga_reader_keyboard_handler.dart';
import 'manga_reader_image_actions.dart';
import 'manga_reader_cover_provider.dart';
import 'manga_reader_settings.dart';
import 'manga_reader_settings_provider.dart';
import 'manga_reader_settings_screen.dart';
import 'widgets/manga_continuous_reader.dart';
import 'widgets/manga_chapter_transition_page.dart';
import 'widgets/manga_reader_chapter_picker.dart';
import 'widgets/manga_reader_auto_scroll_button.dart';
import 'widgets/manga_reader_filter_layer.dart';
import 'widgets/manga_reader_image_actions_sheet.dart';
import 'widgets/manga_reader_navigation_overlay.dart';
import 'widgets/manga_reader_page_indicator.dart';
import 'widgets/manga_reader_page_scrubber.dart';
import 'widgets/manga_reader_settings_panel.dart';
import 'widgets/manga_paged_double_layout.dart';
import 'widgets/manga_paged_reader.dart';
import 'widgets/manga_webtoon_reader.dart';
import 'widgets/manga_zoomable_page.dart';

typedef _DockControlsKey = ({
  MangaReaderMode mode,
  bool vertical,
  bool canPrevious,
  bool canNext,
  MangaReaderOrientation? orientation,
  bool cropBorders,
  bool settingsOpen,
  bool english,
  Color chapterBackground,
  Color foreground,
  Color selectedForeground,
});
typedef _DockControls = ({Widget previous, Widget next, List<Widget> actions});

/// One chapter inside the connected stream of the vertical scrolling
/// readers: its pages follow the chapter before it in the same scroll,
/// so chapters read as one long chapter.
class _StreamSegment {
  const _StreamSegment(this.chapter, this.pages);

  final MangaChapter chapter;
  final List<MangaPage> pages;
}

class MangaReaderScreen extends ConsumerStatefulWidget {
  const MangaReaderScreen({
    super.key,
    required this.manga,
    required this.chapter,
    required this.chapters,
    this.localChapterDirectory,
    this.localChapterArchiveRefresh,
  });

  final MultimediaItem manga;
  final MangaChapter chapter;
  final List<MangaChapter> chapters;
  final String? localChapterDirectory;
  final WeakReference<Object>? localChapterArchiveRefresh;

  @override
  ConsumerState<MangaReaderScreen> createState() => _MangaReaderScreenState();
}

class _MangaReaderScreenState extends ConsumerState<MangaReaderScreen>
    with WidgetsBindingObserver {
  late final MangaReaderController _controller;
  final MangaZoomNavigationController _zoomNavigationController =
      MangaZoomNavigationController();
  final _splitNavigator = MangaPagedSplitNavigator();
  final ScrollController _continuousController = ScrollController();
  // Dragging the page scrubber updates only the dock; the artwork follows
  // once at gesture end instead of decoding every interpolated position.
  final _scrubPreview = ValueNotifier<({MangaChapter chapter, int index})?>(
    null,
  );
  final FocusNode _keyboardFocusNode = FocusNode();
  final FocusNode _navigationGuideFocusNode = FocusNode();

  /// Keeps the pages as they are when a filter is switched on or off: the
  /// filters wrap the pages in more or fewer layers, and without this the
  /// reader under them would start again and load every page anew.
  final GlobalKey _readerBodyKey = GlobalKey();

  Timer? _autoScrollTimer;
  double? _activeAutoScrollSpeed;
  bool _autoScrollRouteVisible = false;
  late bool _autoScrollAppVisible;
  Timer? _flashTimer;
  bool _controlsVisible = true;
  ({
    ({
      String mangaTitle,
      String chapterName,
      bool loading,
      bool english,
      Color background,
      Color foreground,
      Color secondaryForeground,
    })
    key,
    Widget contents,
  })?
  _topChromeProjection;
  ({
    SliderThemeData source,
    Color accent,
    Color foreground,
    Color inactive,
    SliderThemeData resolved,
  })?
  _pageSliderTheme;

  ({_DockControlsKey key, _DockControls controls})? _dockControlsProjection;

  bool _readerScrolling = false;
  int _scrollStateGeneration = 0;
  bool _tapBeganWhileScrolling = false;
  int _pagePointers = 0;
  bool _autoScrollRunning = false;
  bool _showNavigationOverlay = false;
  bool _flashVisible = false;
  int _readerEpoch = 0;
  int _pageChangeCount = 0;
  bool? _keepAwakeApplied;
  bool? _fullScreenApplied;
  ({Object owner, bool? next, (String, String, String) target})?
  _chapterNavigation;

  /// The connected chapter stream (vertical continuous + webtoon modes):
  /// the opened chapter, with next chapters appended below as reading
  /// reaches them — no chapter jumps, and nothing connected above.
  List<_StreamSegment> _streamSegments = const <_StreamSegment>[];
  ({(String, String, String) chapter, int flatStart})?
  _streamActiveChapterStart;
  List<int> _streamSegmentEnds = const <int>[];
  List<MangaPage>? _streamPageProjection;
  ({String mangaName, int segmentCount, Map<int, Widget> dividers})?
  _streamDividerProjection;
  ({
    MangaChapter chapter,
    MangaChapter? next,
    MangaReaderMode? mode,
    String mangaName,
    MangaReaderChapterHandoffState handoff,
    Widget page,
  })?
  _trailingProjection;
  MangaWebtoonReader? _webtoonBodyProjection;
  MangaContinuousReader? _verticalContinuousBodyProjection;
  MangaChapter? _streamNextProjection;
  bool _streamNextResolved = false;
  bool _streamReady = false;
  String? _streamAnchorChapterId;
  (String, String, String)? _streamAppendFailed;
  ({(String, String, String) chapter, Object token})? _streamAppendAttempt;
  bool _streamAdopting = false;
  int _streamAdoptionRequest = 0;
  int _streamGeneration = 0;
  bool _settingsPanelOpen = false;
  bool _readerSheetOpen = false;
  MangaReaderPanelTab _panelTab = MangaReaderPanelTab.mode;

  /// A short note in the middle of the page — the reading mode as a chapter
  /// opens, or the screen's new turning — gone after a moment.
  String? _toast;
  Timer? _toastTimer;
  List<DeviceOrientation>? _orientationApplied;

  /// Phones and tablets turn; a computer's window does not.
  bool get _canRotate =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  /// Android hands the volume keys to the app; iOS keeps them.
  bool get _hasVolumeKeys => defaultTargetPlatform == TargetPlatform.android;

  String get _readerMangaId {
    final chapterId = widget.chapter.mangaId.trim();
    if (chapterId.isNotEmpty) return chapterId;
    final syncId = widget.manga.syncData?['mangaId']?.trim() ?? '';
    return syncId.isNotEmpty ? syncId : widget.manga.url;
  }

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _autoScrollAppVisible = _isAutoScrollLifecycleVisible(
      binding.lifecycleState,
    );
    binding.addObserver(this);
    final settings = ref.read(mangaReaderSettingsProvider);
    final autoScroll = settings.autoScrollForManga(_readerMangaId);
    _autoScrollRunning = autoScroll.enabled;
    _showNavigationOverlay = settings.showNavigationOverlayOnStart;
    final archiveRefresh = widget.localChapterArchiveRefresh;
    _controller = MangaReaderController(
      providerForRequest: _resolveProvider,
      progressRepository: ref.read(mangaReadingRepositoryProvider),
      manga: widget.manga,
      chapter: widget.chapter,
      chapters: widget.chapters,
      localChapterDirectory: widget.localChapterDirectory,
      guardClampedResumeArtwork: true,
      localChapterDirectoryStillOwned: archiveRefresh == null
          ? null
          : () =>
                mounted &&
                identical(archiveRefresh.target, ref.read(downloadsProvider)),
      localChapterDirectoryFor: (chapter) async {
        final downloads = await ref.read(downloadsProvider.future);
        return completedMangaChapterDownload(
          downloads,
          chapter,
          preferExactIdentity: true,
        )?.destinationPath;
      },
      localChapterDirectoryLookupPending: () =>
          ref.read(downloadsProvider).isLoading,
      initialMode: settings.modeForManga(_readerMangaId),
    );
    ref.listenManual(
      mangaReaderSettingsProvider.select(
        (value) => value.autoScrollForManga(_readerMangaId).enabled,
      ),
      (_, enabled) {
        if (!mounted || _autoScrollRunning == enabled) return;
        // A changed preference can enable the current book too, including
        // after visiting the full settings route. Speed changes alone must
        // not resume an auto-scroll session that the reader paused.
        setState(() => _autoScrollRunning = enabled);
        _syncAutoScroll(ref.read(mangaReaderSettingsProvider));
      },
    );
    ref.listenManual(
      mangaReaderSettingsProvider.select(
        (value) => value.modeForManga(_readerMangaId),
      ),
      (_, mode) {
        if (mounted) _applyReaderMode(mode);
      },
    );
    _controller.addListener(_handleControllerChanged);
    _controller.load();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncDeviceState(settings);
      _syncAutoScroll(settings);
      (_showNavigationOverlay ? _navigationGuideFocusNode : _keyboardFocusNode)
          .requestFocus();
      if (settings.showReadingMode) {
        _showToast(_readerModeLabel(context, _controller.mode));
      }
    });
  }

  void _showToast(String text) {
    _toastTimer?.cancel();
    setState(() => _toast = text);
    _toastTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  AnimeWitcherProvider? _resolveProvider() {
    final manager = ref.read(extensionManagerProvider.notifier);
    final requested = widget.manga.provider?.trim() ?? '';
    // A named but unavailable source must not send its chapters to an
    // unrelated provider. Untagged legacy entries keep their old fallback.
    if (requested.isNotEmpty) return manager.getProvider(requested);
    for (final provider in manager.getAllProviders()) {
      if (provider.supportedTypes.contains(ProviderType.manga)) return provider;
    }
    return null;
  }

  void _handleControllerChanged() {
    if (!mounted) return;
    // An inactive reader does not need a second list of its streamed pages.
    if (!_streamModeActive ||
        _controller.isLoading ||
        _controller.error != null) {
      _streamPageProjection = null;
      _streamDividerProjection = null;
    }
    setState(() {});
    _maybeAssembleStream();
  }

  bool get _streamModeActive =>
      _controller.mode == MangaReaderMode.verticalContinuous ||
      _controller.mode == MangaReaderMode.webtoon;

  (String, String, String) _streamIdentity(MangaChapter value) =>
      (value.mangaId, value.id, value.url);

  bool get _streamCoversCurrentChapter {
    final current = _streamIdentity(_controller.currentChapter);
    return _streamSegments.any(
      (segment) => _streamIdentity(segment.chapter) == current,
    );
  }

  /// (Re)builds the stream whenever the opened chapter is not part of it:
  /// the first load, an explicit chapter pick, the chapter buttons. A
  /// stream adoption moves the current chapter inside the existing
  /// stream and must not trigger a rebuild.
  void _maybeAssembleStream() {
    if (!_streamModeActive ||
        _streamAdopting ||
        _controller.isLoading ||
        _controller.error != null ||
        _controller.pages.isEmpty ||
        _streamCoversCurrentChapter) {
      return;
    }
    _streamReady = false;
    unawaited(_assembleStream());
  }

  Future<void> _assembleStream() async {
    final generation = ++_streamGeneration;
    _streamAppendAttempt = null;
    _streamAppendFailed = null;
    final anchor = _controller.currentChapter;
    final anchorPages = _controller.pages;
    if (!mounted || generation != _streamGeneration) return;
    // The stream starts at the opened chapter and grows forward only:
    // the previous chapter is never connected above it.
    setState(() {
      // Loading may have adopted a provider-owned list. Freeze membership
      // once so the stream and its projection cannot diverge later.
      _replaceStreamSegments([
        _StreamSegment(anchor, List<MangaPage>.unmodifiable(anchorPages)),
      ]);
      _streamAnchorChapterId = anchor.id;
      _streamReady = true;
    });
  }

  int _streamSegmentStart(int segmentIndex) =>
      segmentIndex == 0 ? 0 : _streamSegmentEnds[segmentIndex - 1];

  ({int segmentIndex, int localPage}) _translateStreamPage(int flatIndex) {
    // Each boundary is exclusive. Use the first end greater than the
    // requested page; repeated ends also handle an empty segment.
    final ends = _streamSegmentEnds;
    var lo = 0;
    var hi = ends.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (ends[mid] <= flatIndex) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo == _streamSegmentEnds.length) {
      return (
        segmentIndex: lo - 1,
        localPage: _streamSegments.last.pages.length - 1,
      );
    }
    return (segmentIndex: lo, localPage: flatIndex - _streamSegmentStart(lo));
  }

  // New segment membership is committed only here. Segment page lists
  // have already been snapshotted by the anchor or fetchChapterPages.
  void _replaceStreamSegments(
    List<_StreamSegment> segments, {
    bool appending = false,
  }) {
    _streamSegments = segments;
    _streamActiveChapterStart = null;
    if (appending) {
      final previous = _streamSegmentEnds;
      // Keep previous projections read-only. Their end indexes do not
      // change when a new chapter is added after them.
      _streamSegmentEnds = [
        ...previous,
        previous.last + segments.last.pages.length,
      ];
    } else {
      var offset = 0;
      _streamSegmentEnds = [
        for (final segment in segments) offset += segment.pages.length,
      ];
    }
    _streamPageProjection = null;
    if (!appending) _streamDividerProjection = null;
    _streamNextResolved = false;
    _streamNextProjection = null;
  }

  List<MangaPage> get _streamFlatPages =>
      _streamPageProjection ??= _buildStreamFlatPages();

  List<MangaPage> _buildStreamFlatPages() {
    final segments = _streamSegments;
    if (segments.length == 1) return segments.single.pages;
    if (segments.isEmpty || _streamSegmentEnds.last == 0) {
      return const <MangaPage>[];
    }
    return mangaReaderStreamPageView([
      for (final segment in segments) segment.pages,
    ], _streamSegmentEnds);
  }

  /// The flattened page index reading should start from: the controller's
  /// page inside its own segment of the stream.
  int get _streamInitialFlatPage {
    final chapter = _streamIdentity(_controller.currentChapter);
    final page = _controller.pageIndex;
    final previous = _streamActiveChapterStart;
    if (previous != null && previous.chapter == chapter) {
      return previous.flatStart + page;
    }
    var start = 0;
    for (var i = 0; i < _streamSegments.length; i++) {
      if (_streamIdentity(_streamSegments[i].chapter) == chapter) {
        start = _streamSegmentStart(i);
        break;
      }
    }
    // Progress tends to stay inside one chapter. Cache only that chapter's
    // starting offset; appending or replacing the stream invalidates it.
    if (_streamSegments.length > 8) {
      _streamActiveChapterStart = (chapter: chapter, flatStart: start);
    }
    return start + page;
  }

  Map<int, Widget> _streamDividers() {
    final segmentCount = _streamSegments.length;
    if (segmentCount < 2) return const <int, Widget>{};
    final mangaName = catalogDisplayTitle(context, widget.manga);
    final cached = _streamDividerProjection;
    final reusable = cached?.mangaName == mangaName ? cached : null;
    if (reusable != null && reusable.segmentCount == segmentCount) {
      return reusable.dividers;
    }

    // Appending adds only a new seam. Copy the map, not its existing
    // widgets: older sliver delegates can still own their exact snapshot.
    final dividers = reusable == null
        ? <int, Widget>{}
        : Map.of(reusable.dividers);
    for (var i = reusable?.segmentCount ?? 1; i < segmentCount; i++) {
      dividers[_streamSegmentStart(i)] = MangaReaderChapterDivider(
        currentChapter: _streamSegments[i - 1].chapter,
        nextChapter: _streamSegments[i].chapter,
        mangaName: mangaName,
      );
    }
    final snapshot = UnmodifiableMapView(dividers);
    _streamDividerProjection = (
      mangaName: mangaName,
      segmentCount: segmentCount,
      dividers: snapshot,
    );
    return snapshot;
  }

  MangaChapter? get _streamNextChapter {
    if (_streamSegments.isEmpty) return null;
    if (_streamNextResolved) return _streamNextProjection;

    final last = _streamSegments.last.chapter;
    final chapters = _controller.chapters;
    final index = _controller.chapterIndexOf(last);
    _streamNextProjection = index >= 0 && index + 1 < chapters.length
        ? chapters[index + 1]
        : null;
    _streamNextResolved = true;
    return _streamNextProjection;
  }

  bool get _streamCanAppend {
    final next = _streamNextChapter;
    return next != null && _streamIdentity(next) != _streamAppendFailed;
  }

  bool get _streamPreparingNext {
    final next = _streamNextChapter;
    return next != null &&
        _streamAppendAttempt?.chapter == _streamIdentity(next);
  }

  Widget _streamTrailingPage() =>
      _trailingPage(_streamSegments.last.chapter, _streamNextChapter, null);

  /// The next chapter joins the mounted stream rather than restarting it.
  Future<void> _appendNextStreamSegment({bool explicitRetry = false}) async {
    final next = _streamNextChapter;
    if (next == null) return;
    final chapter = _streamIdentity(next);
    if (_streamAppendAttempt?.chapter == chapter ||
        (!explicitRetry && _streamAppendFailed == chapter) ||
        _streamSegments.any(
          (segment) => _streamIdentity(segment.chapter) == chapter,
        )) {
      return;
    }

    final generation = _streamGeneration;
    final token = Object();
    _streamAppendAttempt = (chapter: chapter, token: token);
    bool ownsAttempt() =>
        mounted &&
        generation == _streamGeneration &&
        identical(_streamAppendAttempt?.token, token);

    // Scroll notifications can arrive during layout. Defer visual feedback.
    scheduleMicrotask(() {
      if (ownsAttempt()) setState(() {});
    });
    try {
      final pages = await _controller.fetchChapterPages(next);
      final current = _streamNextChapter;
      if (!ownsAttempt() ||
          current == null ||
          _streamIdentity(current) != chapter)
        return;
      if (pages.isEmpty) {
        _stopAutoScrollTimer();
        setState(() {
          _streamAppendFailed = chapter;
          _autoScrollRunning = false;
        });
      } else {
        setState(() {
          _streamAppendFailed = null;
          _replaceStreamSegments([
            ..._streamSegments,
            _StreamSegment(current, pages),
          ], appending: true);
        });
      }
    } finally {
      if (ownsAttempt()) setState(() => _streamAppendAttempt = null);
    }
  }

  /// A page report from a stream reader carries a flattened index across
  /// segments; translate it back to the chapter and page on screen and
  /// let the controller follow, so the chrome and progress stay truthful
  /// without any navigation taking place.
  void _onStreamPageChanged(int flatIndex, MangaReaderSettings settings) {
    if (_streamSegments.isEmpty) return;
    var segment = _streamSegments.last;
    var local = segment.pages.length - 1;
    if (_streamSegments.length <= 8) {
      // Preserve the short-stream path: lower-bound bookkeeping only pays
      // off once the connected session contains more than a few chapters.
      var start = 0;
      for (final candidate in _streamSegments) {
        if (flatIndex < start + candidate.pages.length) {
          segment = candidate;
          local = flatIndex - start;
          break;
        }
        start += candidate.pages.length;
      }
    } else {
      final (segmentIndex: index, localPage: page) = _translateStreamPage(
        flatIndex,
      );
      segment = _streamSegments[index];
      local = page;
    }

    if (_streamIdentity(segment.chapter) !=
            _streamIdentity(_controller.currentChapter) ||
        local != _controller.pageIndex) {
      _streamAdopting = true;
      final request = ++_streamAdoptionRequest;
      unawaited(
        _controller
            .adoptStreamChapter(
              segment.chapter,
              segment.pages,
              local,
              autoReadDuplicateChapters: settings.autoReadDuplicateChapters,
              retainPageSnapshot: true,
            )
            .whenComplete(() {
              if (request == _streamAdoptionRequest) _streamAdopting = false;
            }),
      );
    }
    _maybeFlashOnPageChange(settings);
  }

  @override
  void didUpdateWidget(covariant MangaReaderScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.chapters, widget.chapters)) {
      _controller.updateChapterCatalogue(widget.chapters);
      _streamNextResolved = false;
      _streamNextProjection = null;
      final next = _streamNextChapter;
      final identity = next == null ? null : _streamIdentity(next);
      if (_streamAppendAttempt?.chapter != identity)
        _streamAppendAttempt = null;
      if (_streamAppendFailed != identity) _streamAppendFailed = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Flutter disables tickers for retained Overlay entries behind fully
    // opaque routes. Its ticker mode leaves translucent controls visible.
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible == _autoScrollRouteVisible) return;
    _autoScrollRouteVisible = visible;
    if (!visible) {
      _stopAutoScrollTimer();
    } else if (_continuousController.hasClients) {
      _syncAutoScroll(ref.read(mangaReaderSettingsProvider));
    }
  }

  static bool _isAutoScrollLifecycleVisible(AppLifecycleState? state) =>
      switch (state) {
        AppLifecycleState.hidden ||
        AppLifecycleState.paused ||
        AppLifecycleState.detached => false,
        _ => true,
      };

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final settings = ref.read(mangaReaderSettingsProvider);
    final visible = _isAutoScrollLifecycleVisible(state);
    if (visible != _autoScrollAppVisible) {
      _autoScrollAppVisible = visible;
      _syncAutoScroll(settings);
      // Desktop may be hidden without ever entering Paused. Flush only
      // when entering the hidden state, not for each following notification.
      if (!visible) unawaited(_controller.flushProgress());
    }
    if (!visible || state == AppLifecycleState.resumed) {
      _syncDeviceState(settings);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _streamGeneration++;
    _stopAutoScrollTimer();
    _flashTimer?.cancel();
    _toastTimer?.cancel();
    if (_orientationApplied?.isNotEmpty == true) {
      // Back to turning with the device, as the rest of the app does.
      unawaited(
        SystemChrome.setPreferredOrientations(const <DeviceOrientation>[])
            .catchError((_) {}),
      );
    }
    _continuousController.dispose();
    _scrubPreview.dispose();
    _keyboardFocusNode.dispose();
    _navigationGuideFocusNode.dispose();
    _controller.removeListener(_handleControllerChanged);
    _controller.dispose();
    unawaited(WakelockPlus.disable().catchError((_) {}));
    // The phone's bars come back on the way out, whatever state reading
    // left them in.
    applyImmersiveFullScreen(false);
    _fullScreenApplied = false;
    super.dispose();
  }

  void _syncDeviceState(MangaReaderSettings settings) {
    final keepAwake = settings.keepScreenOn && _autoScrollAppVisible;
    if (_keepAwakeApplied != keepAwake) {
      _keepAwakeApplied = keepAwake;
      unawaited(
        (keepAwake ? WakelockPlus.enable() : WakelockPlus.disable()).catchError(
          (_) {},
        ),
      );
    }
    // The phone's own bars follow the reader's bars: with full screen on
    // they are gone while reading and come back with the top and bottom
    // bars, so the clock and battery are there when the reader's are.
    // Through the shared helper — iOS answers only its manual plan, and
    // asking it for Android's sticky mode or edge-to-edge did nothing,
    // which left a hidden bar hidden after leaving the reader.
    final barsHidden = settings.fullScreen && !_controlsVisible;
    if (_fullScreenApplied != barsHidden) {
      _fullScreenApplied = barsHidden;
      applyImmersiveFullScreen(barsHidden);
    }
    if (_canRotate) {
      final wanted = mangaReaderOrientations(
        settings.orientationForManga(_readerMangaId),
      );
      if (_orientationApplied == null ||
          !listEquals(_orientationApplied, wanted)) {
        _orientationApplied = wanted;
        unawaited(
          SystemChrome.setPreferredOrientations(wanted).catchError((_) {}),
        );
      }
    }
  }

  /// This manga's own turning, or back to the default with null.
  void _setOrientation(MangaReaderOrientation? orientation) {
    final current = ref.read(mangaReaderSettingsProvider);
    final next = orientation == null
        ? current.withoutMangaOrientation(_readerMangaId)
        : current.withMangaOrientation(_readerMangaId, orientation);
    unawaited(ref.read(mangaReaderSettingsProvider.notifier).setSettings(next));
    _syncDeviceState(next);
  }

  /// The bar's rotate button: with the device, then upright, then on its
  /// side, for this manga.
  void _cycleOrientation(MangaReaderSettings settings) {
    final current = settings.orientationForManga(_readerMangaId);
    final next = MangaReaderOrientation
        .values[(current.index + 1) % MangaReaderOrientation.values.length];
    _setOrientation(next);
    _showToast(_orientationLabel(context, next));
  }

  String _orientationLabel(
    BuildContext context,
    MangaReaderOrientation orientation,
  ) {
    return switch (orientation) {
      MangaReaderOrientation.free => appText(
        context,
        english: 'Rotate with device',
        arabic: 'الشاشة تدور مع الجهاز',
      ),
      MangaReaderOrientation.portrait => appText(
        context,
        english: 'Portrait',
        arabic: 'الشاشة طولية',
      ),
      MangaReaderOrientation.landscape => appText(
        context,
        english: 'Landscape',
        arabic: 'الشاشة عرضية',
      ),
      MangaReaderOrientation.lockedPortrait => appText(
        context,
        english: 'Locked portrait',
        arabic: 'طولية مقفلة',
      ),
      MangaReaderOrientation.lockedLandscape => appText(
        context,
        english: 'Locked landscape',
        arabic: 'عرضية مقفلة',
      ),
      MangaReaderOrientation.reversePortrait => appText(
        context,
        english: 'Upside-down portrait',
        arabic: 'طولية مقلوبة',
      ),
    };
  }

  IconData _orientationIcon(MangaReaderOrientation orientation) =>
      switch (orientation) {
        MangaReaderOrientation.free => Icons.screen_rotation_rounded,
        MangaReaderOrientation.portrait ||
        MangaReaderOrientation.lockedPortrait ||
        MangaReaderOrientation.reversePortrait =>
          Icons.stay_current_portrait_rounded,
        MangaReaderOrientation.landscape ||
        MangaReaderOrientation.lockedLandscape =>
          Icons.stay_current_landscape_rounded,
      };

  void _stopAutoScrollTimer() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    _activeAutoScrollSpeed = null;
  }

  void _syncAutoScroll(MangaReaderSettings settings) {
    final autoScroll = settings.autoScrollForManga(_readerMangaId);
    final shouldRun =
        _autoScrollRouteVisible &&
        _autoScrollAppVisible &&
        !_readerOverlayOpen &&
        !_readerSheetOpen &&
        !(_streamModeActive && _streamPreparingNext) &&
        _autoScrollRunning &&
        autoScroll.enabled &&
        _controller.mode.isContinuous &&
        _continuousController.positions.length == 1 &&
        _continuousController.position.hasContentDimensions;
    if (!shouldRun) {
      _stopAutoScrollTimer();
      return;
    }
    if (_autoScrollTimer?.isActive == true &&
        _activeAutoScrollSpeed == autoScroll.speed) {
      return;
    }
    _stopAutoScrollTimer();
    _activeAutoScrollSpeed = autoScroll.speed;
    _autoScrollTimer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (!mounted || !_continuousController.hasClients) return;
      final position = _continuousController.position;
      final delta = autoScroll.speed * 0.15;
      final target = (position.pixels + delta).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((target - position.pixels).abs() < 0.1) {
        if (_chapterNavigation != null) return;
        _stopAutoScrollTimer();
        if (_streamModeActive && _streamReady) {
          // A stream boundary never replaces the mounted strip. Failure
          // needs a deliberate Retry and parks this auto-scroll session.
          if (_streamCanAppend) {
            unawaited(_appendNextStreamSegment());
            return;
          }
        } else if (_controller.canNext) {
          unawaited(
            _navigateChapter(next: true).then((_) {
              if (!mounted || !_autoScrollRunning) return;
              _syncAutoScroll(ref.read(mangaReaderSettingsProvider));
            }),
          );
          return;
        }
        _autoScrollRunning = false;
        if (mounted) setState(() {});
        return;
      }
      _continuousController.jumpTo(target.toDouble());
    });
  }

  void _setAutoScroll({required bool enabled, required double speed}) {
    final settings = ref.read(mangaReaderSettingsProvider);
    final previous = settings.autoScrollForManga(_readerMangaId);
    final next = settings.withMangaAutoScroll(
      _readerMangaId,
      enabled: enabled,
      speed: speed,
    );
    if (previous.enabled != enabled) {
      setState(() => _autoScrollRunning = enabled);
    }
    unawaited(ref.read(mangaReaderSettingsProvider.notifier).setSettings(next));
    _syncAutoScroll(next);
  }

  void _useGlobalAutoScroll() {
    final current = ref.read(mangaReaderSettingsProvider);
    final next = current.withoutMangaAutoScroll(_readerMangaId);
    if (identical(current, next)) return;
    unawaited(ref.read(mangaReaderSettingsProvider.notifier).setSettings(next));
    _syncAutoScroll(next);
  }

  void _toggleAutoScroll() {
    // Pause just this reading session. Switching off the saved preference
    // would also remove the only way to resume from the page.
    setState(() => _autoScrollRunning = !_autoScrollRunning);
    _syncAutoScroll(ref.read(mangaReaderSettingsProvider));
  }

  void _applyReaderMode(MangaReaderMode mode) {
    if (mode == _controller.mode) return;
    _controller.setMode(mode);
    final settings = ref.read(mangaReaderSettingsProvider);
    // Paged modes stop auto-scroll through the mode guard, without losing
    // whether the reader deliberately paused the current session.
    _syncAutoScroll(settings);
    if (settings.showReadingMode) _showToast(_readerModeLabel(context, mode));
  }

  void _setMode(MangaReaderMode mode) {
    unawaited(
      ref
          .read(mangaReaderSettingsProvider.notifier)
          .update((settings) => settings.withMangaMode(_readerMangaId, mode)),
    );
  }

  void _useGlobalDoublePage() {
    unawaited(
      ref
          .read(mangaReaderSettingsProvider.notifier)
          .update(
            (settings) => settings.withoutMangaDoublePage(_readerMangaId),
          ),
    );
  }

  void _setDoublePage(bool enabled) {
    unawaited(
      ref
          .read(mangaReaderSettingsProvider.notifier)
          .update(
            (settings) => settings.withMangaDoublePage(_readerMangaId, enabled),
          ),
    );
  }

  void _onPageChanged(int index, MangaReaderSettings settings) {
    _controller.setPageIndex(
      index,
      autoReadDuplicateChapters: settings.autoReadDuplicateChapters,
    );
    _maybeFlashOnPageChange(settings);
  }

  void _maybeFlashOnPageChange(MangaReaderSettings settings) {
    _pageChangeCount++;
    if (MediaQuery.disableAnimationsOf(context) ||
        !settings.flashOnPageChange ||
        _pageChangeCount % settings.flashInterval != 0) {
      return;
    }
    _flashTimer?.cancel();
    setState(() => _flashVisible = true);
    _flashTimer = Timer(Duration(milliseconds: settings.flashDurationMs), () {
      if (mounted) setState(() => _flashVisible = false);
    });
  }

  void _jumpToPage(int index, {bool turn = false}) {
    if (_controller.pages.isEmpty) return;
    final page = index.clamp(0, _controller.pages.length - 1).toInt();
    // The scrubber and a tap at a book boundary can target the current
    // page. Recreating it would discard zoom, pan and already decoded tiles.
    final from = _controller.pageIndex;
    if (page == from) return;
    _controller.setPageIndex(
      page,
      autoReadDuplicateChapters: ref
          .read(mangaReaderSettingsProvider)
          .autoReadDuplicateChapters,
    );
    // A key press during a pinch must dispose the old gesture recognizer:
    // its remaining pointer updates could otherwise zoom a hidden page.
    if (turn &&
        _pagePointers == 0 &&
        _splitNavigator.jumpIfReady(_controller.pages, from, page)) {
      return;
    }
    setState(() => _readerEpoch++);
  }

  void _previousPage() => _jumpToPage(_controller.pageIndex - 1, turn: true);
  void _nextPage() => _jumpToPage(_controller.pageIndex + 1, turn: true);

  void _navigateReaderPage({
    required bool forward,
    required MangaReaderSettings settings,
  }) {
    if (_controller.mode.isContinuous && _continuousController.hasClients) {
      final position = _continuousController.position;
      if (forward && position.extentAfter <= 0.5 && _controller.canNext) {
        _openNextChapter();
        return;
      }
      if (!forward && position.extentBefore <= 0.5 && _controller.canPrevious) {
        _openPreviousChapter();
        return;
      }

      final viewport = MediaQuery.sizeOf(context);
      final horizontal =
          _controller.mode == MangaReaderMode.horizontalContinuous ||
          _controller.mode == MangaReaderMode.horizontalContinuousRtl;
      final dimension = horizontal ? viewport.width : viewport.height;
      final offset = dimension * 0.60 * (forward ? 1 : -1);
      final target = (position.pixels + offset)
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      unawaited(
        _continuousController
            .animateTo(
              target,
              duration: settings.animatePageTransitions
                  ? const Duration(milliseconds: 160)
                  : const Duration(milliseconds: 10),
              curve: Curves.easeInOut,
            )
            .catchError((_) {}),
      );
      return;
    }
    if (settings.navigateToPan &&
        _zoomNavigationController.tryPan(
          forward: forward,
          rtl: _controller.mode.isRtl,
        )) {
      return;
    }
    if (!_controller.mode.isContinuous &&
        settings.splitWidePages &&
        _splitNavigator.turn(forward)) {
      return;
    }
    if (!_controller.mode.isContinuous &&
        _controller.pages.isNotEmpty &&
        _usesDoublePage(context, settings)) {
      final layout = MangaPagedDoubleLayout(
        pageCount: _controller.pages.length,
        singleFirst: settings.doublePageSingleFirstPage,
      );
      final spread = layout.spreadForPage(_controller.pageIndex);
      final target = spread + (forward ? 1 : -1);
      if (target >= 0 && target < layout.length) {
        final firstPage = layout.firstPage(target);
        // Reaching the final spread by a deliberate turn exposes the final
        // physical page too; retain the normal chapter-completion rule.
        _jumpToPage(
          forward && target == layout.length - 1
              ? layout.pageCount - 1
              : firstPage,
        );
      } else if (forward) {
        _controller.setPageIndex(
          layout.pageCount - 1,
          autoReadDuplicateChapters: settings.autoReadDuplicateChapters,
        );
        if (_controller.canNext) _openNextChapter();
      } else if (_controller.canPrevious) {
        _openPreviousChapter();
      }
      return;
    }
    if (forward &&
        _controller.pageIndex >= _controller.pages.length - 1 &&
        _controller.canNext) {
      _openNextChapter();
      return;
    }
    if (!forward && _controller.pageIndex <= 0 && _controller.canPrevious) {
      _openPreviousChapter();
      return;
    }
    forward ? _nextPage() : _previousPage();
  }

  VoidCallback _horizontalPrevious(MangaReaderSettings settings) {
    final invert =
        settings.tappingInversion == 1 || settings.tappingInversion == 3;
    final rtl = _controller.mode.isRtl;
    final previous = rtl
        ? () => _navigateReaderPage(forward: true, settings: settings)
        : () => _navigateReaderPage(forward: false, settings: settings);
    final next = rtl
        ? () => _navigateReaderPage(forward: false, settings: settings)
        : () => _navigateReaderPage(forward: true, settings: settings);
    return invert ? next : previous;
  }

  VoidCallback _horizontalNext(MangaReaderSettings settings) {
    final invert =
        settings.tappingInversion == 1 || settings.tappingInversion == 3;
    final rtl = _controller.mode.isRtl;
    final previous = rtl
        ? () => _navigateReaderPage(forward: true, settings: settings)
        : () => _navigateReaderPage(forward: false, settings: settings);
    final next = rtl
        ? () => _navigateReaderPage(forward: false, settings: settings)
        : () => _navigateReaderPage(forward: true, settings: settings);
    return invert ? previous : next;
  }

  void _toggleControls() {
    setState(() {
      _controlsVisible = !_controlsVisible;
      // The panel belongs to the bars: it goes when they do.
      if (!_controlsVisible) _settingsPanelOpen = false;
    });
    _syncDeviceState(ref.read(mangaReaderSettingsProvider));
  }

  void _handleTapZone(
    TapUpDetails details,
    Size size,
    MangaReaderSettings settings,
  ) {
    // Catching an in-motion page is always a stop, regardless of which
    // zone happens to be under the finger. A later tap acts normally.
    if (_tapBeganWhileScrolling) {
      _tapBeganWhileScrolling = false;
      return;
    }
    if (!settings.usePageTapZones || settings.navigationLayout == 5) {
      _toggleControls();
      return;
    }

    final x = size.width <= 0 ? 0.5 : details.localPosition.dx / size.width;
    final y = size.height <= 0 ? 0.5 : details.localPosition.dy / size.height;
    final previous = _horizontalPrevious(settings);
    final next = _horizontalNext(settings);
    final verticalInvert =
        settings.tappingInversion == 2 || settings.tappingInversion == 3;
    final top = verticalInvert
        ? () => _navigateReaderPage(forward: true, settings: settings)
        : () => _navigateReaderPage(forward: false, settings: settings);
    final bottom = verticalInvert
        ? () => _navigateReaderPage(forward: false, settings: settings)
        : () => _navigateReaderPage(forward: true, settings: settings);

    switch (settings.navigationLayout) {
      case 1:
        if (y < .25 && x < 1 / 3) {
          previous();
        } else if (y > .75 && x > 2 / 3) {
          next();
        } else {
          _toggleControls();
        }
      case 2:
        if (y >= .25) {
          x < .5 ? previous() : next();
        } else {
          _toggleControls();
        }
      case 3:
        if (x < 1 / 7) {
          previous();
        } else if (x > 6 / 7) {
          next();
        } else {
          _toggleControls();
        }
      case 4:
        if (x < 1 / 3) {
          previous();
        } else if (x > 2 / 3) {
          next();
        } else {
          _toggleControls();
        }
      default:
        if (y < 2 / 9) {
          top();
        } else if (y > 7 / 9) {
          bottom();
        } else if (x < 1 / 3) {
          previous();
        } else if (x > 2 / 3) {
          next();
        } else {
          _toggleControls();
        }
    }
  }

  bool _handleReaderScrollNotification(
    ScrollNotification notification,
    MangaReaderSettings settings,
  ) {
    if (notification is ScrollStartNotification) {
      _scrollStateGeneration++;
      _readerScrolling = true;
    } else if (notification is ScrollEndNotification) {
      // Cleared next frame, not now: the tap that stops a moving page ends
      // its scroll from inside its own pointer-down, and that tap must still
      // count as landing on a moving page.
      final generation = ++_scrollStateGeneration;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollStateGeneration == generation) _readerScrolling = false;
      });
    }
    if (notification is ScrollUpdateNotification &&
        _controlsVisible &&
        (notification.scrollDelta ?? 0).abs() >
            mangaReaderHideThresholdPixels(settings.readerHideThreshold)) {
      setState(() {
        _controlsVisible = false;
        _settingsPanelOpen = false;
      });
      _syncDeviceState(ref.read(mangaReaderSettingsProvider));
    }
    return true;
  }

  Future<void> _navigateChapter({required bool next}) async {
    final active = _chapterNavigation;
    // Once the requested chapter is on screen, allow an intentional reversal
    // while it loads. Repeated taps still must not skip over that chapter.
    if (active != null &&
        (active.next == next ||
            active.target != _streamIdentity(_controller.currentChapter))) {
      return;
    }
    final index = _controller.currentChapterIndex;
    final chapters = _controller.chapters;
    final target = index + (next ? 1 : -1);
    if (index < 0 || target < 0 || target >= chapters.length) return;
    await _openReaderChapter(chapters[target], next: next);
  }

  Future<void> _openReaderChapter(MangaChapter chapter, {bool? next}) async {
    final current = _controller.currentChapter;
    // Selecting the current chapter must not discard its zoom or pan.
    if (chapter.id == current.id && chapter.url == current.url) return;
    final owner = Object();
    final target = _streamIdentity(chapter);
    _chapterNavigation = (owner: owner, next: next, target: target);
    bool ownsNavigation() => identical(_chapterNavigation?.owner, owner);
    try {
      await _controller.openChapter(chapter);
      if (mounted &&
          ownsNavigation() &&
          _streamIdentity(_controller.currentChapter) == target) {
        setState(() => _readerEpoch++);
      }
    } finally {
      if (ownsNavigation()) _chapterNavigation = null;
    }
  }

  void _openPreviousChapter() {
    unawaited(_navigateChapter(next: false));
  }

  void _openNextChapter() {
    unawaited(_navigateChapter(next: true));
  }

  void _toggleFullScreen(MangaReaderSettings settings) {
    unawaited(
      ref
          .read(mangaReaderSettingsProvider.notifier)
          .update((value) => value.copyWith(fullScreen: !settings.fullScreen)),
    );
  }

  String _readerModeLabel(BuildContext context, MangaReaderMode mode) =>
      mangaReaderModeName(mode, english: appUsesEnglish(context));

  /// This manga back on the default reading mode.
  void _useDefaultMode() {
    unawaited(
      ref
          .read(mangaReaderSettingsProvider.notifier)
          .update((settings) => settings.withoutMangaMode(_readerMangaId)),
    );
  }

  Color _backgroundColor(BuildContext context, MangaReaderSettings settings) =>
      switch (settings.background) {
        MangaReaderBackground.black => Colors.black,
        MangaReaderBackground.grey => const Color(0xFF5A5A5A),
        MangaReaderBackground.white => Colors.white,
        MangaReaderBackground.automatic =>
          Theme.of(context).brightness == Brightness.dark
              ? Colors.black
              : const Color(0xFF202020),
      };

  void _refreshReader() {
    if (_controller.isLoading) return;
    if (_streamModeActive) {
      // A reload must install the fresh pages, not revive the old flattened
      // Webtoon snapshot because it happens to contain this chapter ID.
      _streamGeneration++;
      _streamAdoptionRequest++;
      _streamAppendAttempt = null;
      _streamAppendFailed = null;
      _streamAdopting = false;
      _streamReady = false;
      _streamAnchorChapterId = null;
      _replaceStreamSegments(const <_StreamSegment>[]);
    }
    unawaited(_controller.reload());
  }

  Future<void> _withReaderSheet(Future<void> Function() body) async {
    if (_readerSheetOpen) return;
    _readerSheetOpen = true;
    _syncAutoScroll(ref.read(mangaReaderSettingsProvider));
    try {
      await body();
    } finally {
      _readerSheetOpen = false;
      if (mounted) _syncAutoScroll(ref.read(mangaReaderSettingsProvider));
    }
  }

  Future<void> _showChapterList() => _withReaderSheet(() async {
    final chapter = await showModalBottomSheet<MangaChapter>(
      context: context,
      showDragHandle: true,
      builder: (_) => MangaReaderChapterPicker(
        chapters: _controller.chapters,
        currentIndex: _controller.currentChapterIndex,
      ),
    );
    if (chapter == null || !mounted) return;
    await _openReaderChapter(chapter);
  });

  bool get _readerOverlayOpen => _settingsPanelOpen || _showNavigationOverlay;

  void _closeReaderOverlay() {
    if (!_readerOverlayOpen) return;
    setState(() {
      if (_showNavigationOverlay) {
        _showNavigationOverlay = false;
      } else {
        _settingsPanelOpen = false;
      }
    });
    if (!_readerOverlayOpen) _keyboardFocusNode.requestFocus();
  }

  void _toggleSettingsPanel({
    MangaReaderPanelTab tab = MangaReaderPanelTab.mode,
  }) => setState(() {
    _panelTab = tab;
    _settingsPanelOpen = !_settingsPanelOpen;
  });

  /// The panel the settings button opens, floating above the bottom bar,
  /// with a scrim to close it by clicking anywhere else.
  List<Widget> _settingsPanel(
    BuildContext context,
    MangaReaderSettings settings,
  ) {
    if (!_settingsPanelOpen || !_controlsVisible) return const <Widget>[];
    final doublePage = _usesDoublePage(context, settings);
    return <Widget>[
      Positioned.fill(
        child: BlockSemantics(
          child: Semantics(
            container: true,
            button: true,
            label: appText(
              context,
              english: 'Close reader settings',
              arabic: 'إغلاق إعدادات القارئ',
            ),
            onTap: _closeReaderOverlay,
            onDismiss: _closeReaderOverlay,
            child: GestureDetector(
              key: const ValueKey<String>('manga-reader-settings-scrim'),
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: _closeReaderOverlay,
            ),
          ),
        ),
      ),
      // Mihon's sheet: up from the foot of the screen, over the bars.
      Positioned(
        left: MediaQuery.paddingOf(context).left + 12,
        right: MediaQuery.paddingOf(context).right + 12,
        bottom: 12 + MediaQuery.paddingOf(context).bottom,
        child: Align(
          alignment: Alignment.bottomCenter,
          // The sheet's own scrolling stays with it: the reader hides its
          // bars, and the sheet with them, when the pages scroll.
          child: NotificationListener<ScrollNotification>(
            onNotification: (_) => true,
            child: MangaReaderSettingsPanel(
              settings: settings,
              mode: _controller.mode,
              doublePage: doublePage,
              initialTab: _panelTab,
              modeIsDefault: !settings.hasOwnMode(_readerMangaId),
              onDefaultMode: _useDefaultMode,
              orientation: settings.hasOwnOrientation(_readerMangaId)
                  ? settings.orientationForManga(_readerMangaId)
                  : null,
              onOrientation: _canRotate ? _setOrientation : null,
              showVolumeKeys: _hasVolumeKeys,
              autoScroll: settings.autoScrollForManga(_readerMangaId),
              onUseDefaultAutoScroll:
                  settings.hasMangaAutoScroll(_readerMangaId)
                  ? _useGlobalAutoScroll
                  : null,
              onAutoScrollChanged: (enabled, speed) =>
                  _setAutoScroll(enabled: enabled, speed: speed),
              touchDevice: _canRotate,
              onMode: _setMode,
              onDoublePage: _setDoublePage,
              onUseDefaultDoublePage:
                  settings.personalDoublePage.containsKey(_readerMangaId.trim())
                  ? _useGlobalDoublePage
                  : null,
              onUpdate: (change) =>
                  ref.read(mangaReaderSettingsProvider.notifier).update(change),
              onOpenAllSettings: () {
                setState(() => _settingsPanelOpen = false);
                Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => const MangaReaderSettingsScreen(),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ];
  }

  Future<void> _showImageActions() => _withReaderSheet(() async {
    if (_controller.pages.isEmpty) return;
    final index = _controller.pageIndex
        .clamp(0, _controller.pages.length - 1)
        .toInt();
    final page = _controller.pages[index];
    final render = _readerBodyKey.currentContext?.findRenderObject();
    final box = render is RenderBox && render.attached && render.hasSize
        ? render
        : null;
    final shareOrigin = box == null || box.size.isEmpty
        ? null
        : Rect.fromCenter(
            center: box.localToGlobal(box.size.center(Offset.zero)),
            width: 1,
            height: 1,
          );

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => MangaReaderImageActionsSheet(
        onSetCover: () {
          Navigator.of(sheetContext).pop();
          unawaited(_setReaderCover(page));
        },
        onShare: () {
          Navigator.of(sheetContext).pop();
          unawaited(_shareReaderPage(page, shareOrigin));
        },
        onSave: () {
          Navigator.of(sheetContext).pop();
          unawaited(_saveReaderPage(page));
        },
      ),
    );
  });

  Future<void> _setReaderCover(MangaPage page) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        content: Text(
          appText(
            dialogContext,
            english: 'Use this image as the cover?',
            arabic: 'استخدام هذه الصورة كغلاف؟',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(
              appText(dialogContext, english: 'Cancel', arabic: 'إلغاء'),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(appText(dialogContext, english: 'OK', arabic: 'موافق')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      // Resolve the explicitly chosen book and its app-scoped settings before
      // I/O. Leaving the reader after confirmation must not abandon the cover
      // or accidentally apply it to a different route.
      final manga = widget.manga;
      final covers = ref.read(mangaReaderCustomCoversProvider.notifier);
      final file = await ref
          .read(mangaReaderImageActionsProvider)
          .saveCover(
            page: page,
            mangaTitle: manga.title,
            mangaIdentity: manga.url,
          );
      await covers.setCover(manga.url, file.uri.toString());
      if (!mounted) return;
      ref
          .read(notificationServiceProvider)
          .showSuccess(
            appText(
              context,
              english: 'Cover updated',
              arabic: 'تم تحديث الغلاف',
            ),
            duration: const Duration(seconds: 4),
          );
    } catch (_) {
      if (!mounted) return;
      ref
          .read(notificationServiceProvider)
          .showError(
            appText(
              context,
              english: 'Could not update the cover',
              arabic: 'تعذر تحديث الغلاف',
            ),
            duration: const Duration(seconds: 4),
          );
    }
  }

  Future<void> _shareReaderPage(MangaPage page, Rect? shareOrigin) async {
    try {
      await ref
          .read(mangaReaderImageActionsProvider)
          .sharePage(
            page: page,
            mangaTitle: widget.manga.title,
            chapterName: _controller.currentChapter.name,
            sharePositionOrigin: shareOrigin,
          );
    } catch (_) {
      if (!mounted) return;
      ref
          .read(notificationServiceProvider)
          .showError(
            appText(
              context,
              english: 'Could not share the image',
              arabic: 'تعذرت مشاركة الصورة',
            ),
            duration: const Duration(seconds: 4),
          );
    }
  }

  Future<void> _saveReaderPage(MangaPage page) async {
    try {
      final file = await ref
          .read(mangaReaderImageActionsProvider)
          .savePage(
            page: page,
            mangaTitle: widget.manga.title,
            chapterName: _controller.currentChapter.name,
          );
      if (!mounted) return;
      ref
          .read(notificationServiceProvider)
          .showSuccess(
            appText(
              context,
              english: 'Image saved: ${file.path}',
              arabic: 'تم حفظ الصورة: ${file.path}',
            ),
            duration: const Duration(seconds: 4),
          );
    } catch (_) {
      if (!mounted) return;
      ref
          .read(notificationServiceProvider)
          .showError(
            appText(
              context,
              english: 'Could not save the image',
              arabic: 'تعذر حفظ الصورة',
            ),
            duration: const Duration(seconds: 4),
          );
    }
  }

  MangaChapter? get _nextChapter {
    final index = _controller.currentChapterIndex;
    if (index < 0 || index + 1 >= _controller.chapters.length) return null;
    return _controller.chapters[index + 1];
  }

  Widget _chapterTransitionPage() =>
      _trailingPage(_controller.currentChapter, _nextChapter, _controller.mode);

  Widget _trailingPage(
    MangaChapter chapter,
    MangaChapter? next,
    MangaReaderMode? mode,
  ) {
    final mangaName = catalogDisplayTitle(context, widget.manga);
    final handoff = mode == null && next != null
        ? _streamPreparingNext
              ? MangaReaderChapterHandoffState.loading
              : !_streamCanAppend
              ? MangaReaderChapterHandoffState.failed
              : MangaReaderChapterHandoffState.ready
        : MangaReaderChapterHandoffState.ready;
    final cached = _trailingProjection;
    if (cached != null &&
        identical(cached.chapter, chapter) &&
        identical(cached.next, next) &&
        cached.mode == mode &&
        cached.mangaName == mangaName &&
        cached.handoff == handoff) {
      return cached.page;
    }

    // Only the chapter/seam or mode changes the tail. Reading progress and
    // reader settings can rebuild the screen without replacing this widget.
    final continueReading =
        next == null || handoff == MangaReaderChapterHandoffState.loading
        ? null
        : mode == null
        ? () => _appendNextStreamSegment(explicitRetry: true)
        : _openNextChapter;
    final Widget page;
    if (mode == null ||
        mode == MangaReaderMode.verticalContinuous ||
        mode == MangaReaderMode.webtoon) {
      page = MangaReaderChapterDivider(
        currentChapter: chapter,
        nextChapter: next,
        mangaName: mangaName,
        onContinue: continueReading,
        handoff: handoff,
      );
    } else {
      page = MangaReaderChapterTransitionPage(
        currentChapter: chapter,
        nextChapter: next,
        mangaName: mangaName,
        readerMode: mode,
        onContinue: continueReading,
      );
    }
    _trailingProjection = (
      chapter: chapter,
      next: next,
      mode: mode,
      mangaName: mangaName,
      handoff: handoff,
      page: page,
    );
    return page;
  }

  Widget _webtoonBody(Key key, MangaReaderSettings settings, bool doublePage) {
    final pages = _streamFlatPages;
    final initialPage = _streamInitialFlatPage;
    final trailingPage = _streamTrailingPage();
    final canAppend = _streamCanAppend;
    final dividers = _streamDividers();
    final cached = _webtoonBodyProjection;
    // Changes to the overlay can rebuild this screen without changing the
    // scrollable or any of its rows. Preserve the existing sliver delegates.
    if (cached != null &&
        cached.key == key &&
        identical(cached.pages, pages) &&
        cached.initialPage == initialPage &&
        identical(cached.settings, settings) &&
        cached.doublePage == doublePage &&
        identical(cached.trailingPage, trailingPage) &&
        (cached.onTrailingAdvance != null) == canAppend &&
        identical(cached.sectionDividers, dividers)) {
      return cached;
    }
    return _webtoonBodyProjection = MangaWebtoonReader(
      key: key,
      pages: pages,
      initialPage: initialPage,
      settings: settings,
      doublePage: doublePage,
      controller: _continuousController,
      trailingPage: trailingPage,
      onTrailingAdvance: canAppend ? _appendNextStreamSegment : null,
      onPageChanged: (value) => _onStreamPageChanged(value, settings),
      sectionDividers: dividers,
    );
  }

  Widget _verticalContinuousBody(
    Key key,
    MangaReaderSettings settings,
    bool doublePage,
  ) {
    final pages = _streamFlatPages;
    final initialPage = _streamInitialFlatPage;
    final trailingPage = _streamTrailingPage();
    final canAppend = _streamCanAppend;
    final dividers = _streamDividers();
    final cached = _verticalContinuousBodyProjection;
    // The connected stream owns immutable page/divider snapshots. A chrome
    // update needn't rebuild its retained native image rows or probe the
    // same local files again. The scrollable still owns its viewport/state.
    if (cached != null &&
        cached.key == key &&
        identical(cached.pages, pages) &&
        cached.initialPage == initialPage &&
        identical(cached.settings, settings) &&
        cached.doublePage == doublePage &&
        identical(cached.trailingPage, trailingPage) &&
        (cached.onTrailingAdvance != null) == canAppend &&
        identical(cached.sectionDividers, dividers)) {
      return cached;
    }
    return _verticalContinuousBodyProjection = MangaContinuousReader(
      key: key,
      pages: pages,
      initialPage: initialPage,
      scrollDirection: Axis.vertical,
      reverse: false,
      doublePage: doublePage,
      settings: settings,
      controller: _continuousController,
      trailingPage: trailingPage,
      onTrailingAdvance: canAppend ? _appendNextStreamSegment : null,
      onPageChanged: (value) => _onStreamPageChanged(value, settings),
      sectionDividers: dividers,
    );
  }

  bool _usesCompactRecoveryDock(MediaQueryData media) =>
      media.size.width - media.padding.horizontal >= 450 &&
      media.size.height - media.padding.vertical < 320;

  Widget _readerFeedback(
    BuildContext context, {
    required String title,
    bool offsetRetry = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    final retry = FilledButton.tonalIcon(
      onPressed: _refreshReader,
      icon: const Icon(Icons.refresh_rounded),
      label: Text(AppLocalizations.of(context)?.retry ?? 'إعادة المحاولة'),
    );
    final heading = Semantics(
      header: true,
      liveRegion: true,
      child: Text(
        title,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.titleMedium
            ?.copyWith(color: colors.onSurface),
      ),
    );
    final media = MediaQuery.of(context);
    if (_controlsVisible && _usesCompactRecoveryDock(media)) {
      // Keep Retry outside the independently scrollable heading so very
      // large text cannot push it behind the bottom controls.
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 54, 20, 64),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 580),
              child: Material(
                color: colors.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(20),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    children: [
                      Expanded(child: SingleChildScrollView(child: heading)),
                      const SizedBox(width: 8),
                      Expanded(child: retry),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Material(
              borderRadius: BorderRadius.circular(20),
              color: colors.surfaceContainerHigh,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 16,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    heading,
                    const SizedBox(height: 8),
                    if (offsetRetry)
                      Transform.translate(
                        offset: const Offset(20, 0),
                        child: retry,
                      )
                    else
                      retry,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _readerLoading() => Center(
    child: Semantics(
      container: true,
      liveRegion: true,
      label: appText(
        context,
        english: 'Loading chapter pages',
        arabic: 'جارٍ تحميل صفحات الفصل',
      ),
      child: const AppLoadingIndicator(),
    ),
  );

  Widget _readerBody(BuildContext context, MangaReaderSettings settings) {
    if (_controller.mode != MangaReaderMode.webtoon ||
        !_streamReady ||
        _controller.isLoading ||
        _controller.error != null ||
        _controller.pages.isEmpty) {
      _webtoonBodyProjection = null;
    }
    if (_controller.mode != MangaReaderMode.verticalContinuous ||
        !_streamReady ||
        _controller.isLoading ||
        _controller.error != null ||
        _controller.pages.isEmpty) {
      _verticalContinuousBodyProjection = null;
    }
    if (_controller.isLoading) {
      return _readerLoading();
    }
    if (_controller.error != null) {
      return _readerFeedback(
        context,
        title: _controller.error is MangaReaderSourceUnavailable
            ? appText(
                context,
                english: 'Manga source unavailable',
                arabic: 'مصدر المانجا غير متاح',
              )
            : appText(
                context,
                english: 'Could not load chapter pages',
                arabic: 'تعذر تحميل صفحات الفصل',
              ),
        offsetRetry: true,
      );
    }
    if (_controller.pages.isEmpty) {
      return _readerFeedback(
        context,
        title: AppLocalizations.of(context)?.mangaNoPages ?? 'لا توجد صفحات',
      );
    }

    // In stream modes the reader must survive the current chapter moving
    // inside the stream (adoptions change it constantly), so its key is
    // anchored to the chapter the stream was built around, not the one
    // currently on screen.
    final doublePage = _usesDoublePage(context, settings);
    // Single pages and cover-first/regular spreads give the same physical
    // offset different meanings. Re-anchor to the active chapter page when
    // that mapping changes (including automatic spreads during rotation),
    // not on unrelated viewport resizes that leave the mapping intact.
    final grouping = doublePage
        ? (settings.doublePageSingleFirstPage ? 'cover' : 'paired')
        : !_controller.mode.isContinuous && settings.splitWidePages
        ? 'split'
        : 'single';
    final key = ValueKey<String>(
      '${_streamModeActive && _streamAnchorChapterId != null ? _streamAnchorChapterId : _controller.currentChapter.id}-${_controller.mode.name}-'
      '$_readerEpoch-$grouping-${_streamModeActive ? _streamGeneration : 0}',
    );

    final clamped = _controller.clampedResumeArtwork;
    final resumeArtwork = clamped == null
        ? null
        : (
            page: clamped.page,
            pageIndex: clamped.pageIndex,
            generation: clamped.loadGeneration,
            onVisible: () => _controller.confirmClampedResumeArtwork(clamped),
          );
    final mode = _controller.mode;
    return switch (mode) {
      MangaReaderMode.vertical ||
      MangaReaderMode.pagedLtr ||
      MangaReaderMode.pagedRtl => MangaPagedReader(
        key: key,
        pages: _controller.pages,
        initialPage: _controller.pageIndex,
        rtl: mode == MangaReaderMode.pagedRtl,
        scrollDirection: mode == MangaReaderMode.vertical
            ? Axis.vertical
            : Axis.horizontal,
        doublePage: doublePage,
        settings: settings,
        navigationController: _zoomNavigationController,
        splitNavigator: _splitNavigator,
        resumeArtwork: resumeArtwork,
        trailingPage: _chapterTransitionPage(),
        onTrailingAdvance: _controller.canNext ? _openNextChapter : null,
        onPageChanged: (value) => _onPageChanged(value, settings),
      ),
      MangaReaderMode.verticalContinuous =>
        !_streamReady
            ? _readerLoading()
            : _verticalContinuousBody(key, settings, doublePage),
      MangaReaderMode.webtoon =>
        !_streamReady
            ? _readerLoading()
            : _webtoonBody(key, settings, doublePage),
      MangaReaderMode.horizontalContinuous ||
      MangaReaderMode.horizontalContinuousRtl => MangaContinuousReader(
        key: key,
        pages: _controller.pages,
        initialPage: _controller.pageIndex,
        scrollDirection: Axis.horizontal,
        reverse: mode == MangaReaderMode.horizontalContinuousRtl,
        settings: settings,
        controller: _continuousController,
        trailingPage: _chapterTransitionPage(),
        onTrailingAdvance: _controller.canNext ? _openNextChapter : null,
        onPageChanged: (value) => _onPageChanged(value, settings),
      ),
    };
  }

  /// A floating piece of the reader's chrome: rounded, in the bars' colour.
  Widget _pill(BuildContext context, {Key? key, required Widget child}) =>
      Material(
        key: key,
        color: _barColor(context),
        elevation: 3,
        shadowColor: Colors.black54,
        borderRadius: BorderRadius.circular(99),
        clipBehavior: Clip.antiAlias,
        child: child,
      );

  Widget _visibleReaderChrome(Widget child) {
    final interactive = _controlsVisible && !_readerOverlayOpen;
    return ExcludeFocus(
      excluding: !interactive,
      child: ExcludeSemantics(
        excluding: !interactive,
        child: IgnorePointer(ignoring: !interactive, child: child),
      ),
    );
  }

  Duration _chromeDuration(BuildContext context, int milliseconds) =>
      MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : Duration(milliseconds: milliseconds);

  /// The top of the floating layout: the manga and chapter in one pill,
  /// the chapter list and refresh in another, clear of the window's own
  /// buttons in whichever corner they are.
  Widget _topBar(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final top = padding.top + 8;
    return _BarPosition(
      duration: _chromeDuration(context, 300),
      left: 8 + math.max(padding.left, windowControlsLeadingInset),
      right: 8 + math.max(padding.right, windowControlsTrailingInset),
      top: _controlsVisible ? top : -120,
      onEnd: () => context
          .findAncestorRenderObjectOfType<_RenderReaderBarLayer>()
          ?.finish(),
      child: AnimatedOpacity(
        duration: _chromeDuration(context, 200),
        opacity: _controlsVisible ? 1 : 0,
        child: _visibleReaderChrome(_topChrome(context)),
      ),
    );
  }

  /// Page-number ticks update the slider and fade/position above, but do
  /// not change this subtree. Its buttons still read the live controller.
  Widget _topChrome(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final key = (
      mangaTitle: catalogDisplayTitle(context, widget.manga),
      chapterName: localizedChapterLabel(context, _controller.currentChapter),
      english: appUsesEnglish(context),
      loading: _controller.isLoading,
      background: colors.surfaceContainerLow,
      foreground: colors.onSurface,
      secondaryForeground: colors.onSurfaceVariant,
    );
    final cached = _topChromeProjection;
    if (cached != null && cached.key == key) return cached.contents;
    final contents = IconTheme(
      data: IconThemeData(color: colors.onSurface),
      child: Row(
        key: const ValueKey<String>('manga-reader-top-bar'),
        // The title on the left with its back arrow, the tools on the
        // right, in every language: the arrow points the way it leads.
        textDirection: TextDirection.ltr,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          Flexible(
            child: Row(
              textDirection: TextDirection.ltr,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                AppBackButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  color: colors.onSurface,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: _pill(
                    context,
                    key: const ValueKey<String>('manga-reader-top-chrome'),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 7,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            key.mangaTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.onSurface,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            key.chapterName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          _pill(
            context,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _ReaderMenuTrigger(
                  (style) => IconButton(
                    style: style,
                    tooltip: appText(
                      context,
                      english: 'Chapters',
                      arabic: 'الفصول',
                    ),
                    onPressed: _showChapterList,
                    icon: const Icon(Icons.format_list_numbered_rounded),
                  ),
                ),
                IconButton(
                  tooltip: key.loading
                      ? appText(
                          context,
                          english: 'Loading pages',
                          arabic: 'جارٍ تحميل الصفحات',
                        )
                      : appText(
                          context,
                          english: 'Refresh pages',
                          arabic: 'تحديث الصفحات',
                        ),
                  onPressed: key.loading ? null : _refreshReader,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    _topChromeProjection = (key: key, contents: contents);
    return contents;
  }

  /// The bars' colours, from the theme rather than a fixed black, so they
  /// match the rest of the app in every theme.
  Color _barColor(BuildContext context) =>
      Theme.of(context).colorScheme.surfaceContainerLow.withValues(alpha: 0.94);

  /// The page slider in the theme's accent, whichever way it runs.
  Widget _themedSlider(BuildContext context, Widget slider) {
    final colors = Theme.of(context).colorScheme;
    final source = SliderTheme.of(context);
    final accent = colors.primary;
    final foreground = colors.onPrimary;
    final inactive = colors.onSurfaceVariant;
    final previous = _pageSliderTheme;
    if (previous != null &&
        identical(source, previous.source) &&
        previous.accent == accent &&
        previous.foreground == foreground &&
        previous.inactive == inactive) {
      return SliderTheme(data: previous.resolved, child: slider);
    }
    // The value and its label still update on every page; resolving these
    // style objects depends only on the inherited slider theme and colors.
    final resolved = source.copyWith(
      activeTrackColor: accent,
      inactiveTrackColor: inactive,
      thumbColor: accent,
      overlayColor: accent.withValues(alpha: 0.12),
      valueIndicatorColor: accent,
      valueIndicatorTextStyle: TextStyle(color: foreground),
      activeTickMarkColor: foreground.withValues(alpha: 0.5),
      inactiveTickMarkColor: accent.withValues(alpha: 0.4),
    );
    _pageSliderTheme = (
      source: source,
      accent: accent,
      foreground: foreground,
      inactive: inactive,
      resolved: resolved,
    );
    return SliderTheme(data: resolved, child: slider);
  }

  /// Keep progress and the slider live without rebuilding the chapter and
  /// settings buttons on every reported page. A changed action input still
  /// invalidates the dock controls; its callbacks read live reader state.
  _DockControls _dockControls(BuildContext context, _DockControlsKey key) {
    final cached = _dockControlsProjection;
    if (cached != null && cached.key == key) return cached.controls;

    // Mihon's chapter buttons are round, at either end of the slider.
    final round = IconButton.styleFrom(
      backgroundColor: key.chapterBackground,
      foregroundColor: key.foreground,
    );

    // Side navigation stays top to bottom; only the bottom dock mirrors.
    final (previousIcon, nextIcon) = key.vertical
        ? (
            Icons.keyboard_double_arrow_up_rounded,
            Icons.keyboard_double_arrow_down_rounded,
          )
        : key.mode.isRtl
        ? (Icons.skip_next_rounded, Icons.skip_previous_rounded)
        : (Icons.skip_previous_rounded, Icons.skip_next_rounded);

    IconButton chapterButton({
      required Key buttonKey,
      required String english,
      required String arabic,
      required IconData glyph,
      required VoidCallback? onPressed,
    }) => IconButton(
      key: buttonKey,
      style: round,
      tooltip: appText(context, english: english, arabic: arabic),
      onPressed: onPressed,
      icon: Icon(glyph),
    );

    final previous = chapterButton(
      buttonKey: const ValueKey<String>('manga-reader-previous-chapter'),
      english: 'Previous chapter',
      arabic: 'الفصل السابق',
      glyph: previousIcon,
      onPressed: key.canPrevious ? _openPreviousChapter : null,
    );
    final next = chapterButton(
      buttonKey: const ValueKey<String>('manga-reader-next-chapter'),
      english: 'Next chapter',
      arabic: 'الفصل التالي',
      glyph: nextIcon,
      onPressed: key.canNext ? _openNextChapter : null,
    );
    // One button for every reader setting, as Harbor has it: the mode,
    // direction, fit and background are in the panel it opens rather than in
    // a row of icons of their own.
    final settingsButton = IconButton(
      key: const ValueKey<String>('manga-reader-settings-button'),
      tooltip: appText(
        context,
        english: 'Reader settings',
        arabic: 'إعدادات القارئ',
      ),
      isSelected: key.settingsOpen,
      onPressed: () => _toggleSettingsPanel(),
      icon: const Icon(Icons.settings_outlined),
      selectedIcon: Icon(Icons.settings_rounded, color: key.selectedForeground),
    );

    final orientation = key.orientation;
    // Mihon's row under the slider: the mode, the screen's turning, borders
    // cropped or not, and the rest of the settings.
    final actions = <Widget>[
      _ReaderMenuTrigger(
        (style) => PopupMenuButton<MangaReaderMode>(
          style: style,
          key: const ValueKey<String>('manga-reader-bar-mode'),
          tooltip: appText(
            context,
            english: 'Reading mode',
            arabic: 'وضع القراءة',
          ),
          icon: const Icon(Icons.auto_stories_outlined),
          initialValue: key.mode,
          onSelected: (mode) {
            if (mode != _controller.mode) {
              _setMode(mode);
            }
          },
          itemBuilder: (context) => <PopupMenuEntry<MangaReaderMode>>[
            for (final mode in MangaReaderMode.values)
              CheckedPopupMenuItem<MangaReaderMode>(
                key: ValueKey<String>('manga-reader-bar-mode-${mode.name}'),
                value: mode,
                checked: mode == _controller.mode,
                child: Text(_readerModeLabel(context, mode)),
              ),
          ],
        ),
      ),
      if (orientation != null)
        IconButton(
          key: const ValueKey<String>('manga-reader-bar-rotate'),
          tooltip: _orientationLabel(context, orientation),
          onPressed: () =>
              _cycleOrientation(ref.read(mangaReaderSettingsProvider)),
          icon: Icon(_orientationIcon(orientation)),
        ),
      IconButton(
        key: const ValueKey<String>('manga-reader-bar-crop'),
        tooltip: appText(context, english: 'Crop borders', arabic: 'قص الحواف'),
        isSelected: key.cropBorders,
        onPressed: () => ref
            .read(mangaReaderSettingsProvider.notifier)
            .update((s) => s.copyWith(cropBorders: !s.cropBorders)),
        icon: const Icon(Icons.crop_rounded),
        selectedIcon: Icon(Icons.crop_rounded, color: key.selectedForeground),
      ),
      settingsButton,
    ];

    final _DockControls controls = (
      previous: previous,
      next: next,
      actions: actions,
    );
    _dockControlsProjection = (key: key, controls: controls);
    return controls;
  }

  bool _usesDoublePage(BuildContext context, MangaReaderSettings settings) =>
      shouldUseMangaDoublePage(
        settings: settings,
        viewport: MediaQuery.sizeOf(context),
        mode: _controller.mode,
        titleOverride: settings.personalDoublePage[_readerMangaId.trim()],
      );

  String _pageLabel(int page, bool paired, MangaReaderSettings settings) =>
      mangaReaderPageLabel(
        pageIndex: page,
        pageCount: _controller.pages.length,
        doublePage: paired,
        singleFirst: settings.doublePageSingleFirstPage,
      );

  /// The bars at the foot, and Mihon's vertical navigator down the side in
  /// the modes that use it.
  List<Widget> _bottomBars(BuildContext context, MangaReaderSettings settings) {
    final max = (_controller.pages.length - 1).clamp(0, 1 << 30).toInt();
    final doublePage = _usesDoublePage(context, settings);
    final scrub = _scrubPreview.value;
    final pageIndex = identical(scrub?.chapter, _controller.currentChapter)
        ? scrub!.index
        : _controller.pageIndex;
    final currentLabel = _pageLabel(pageIndex, doublePage, settings);
    final totalLabel = _controller.pages.length.toString();
    final readerDirection = _controller.mode.isRtl
        ? TextDirection.rtl
        : TextDirection.ltr;
    final colors = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);
    final top = media.padding.top + 72;
    final foot = media.padding.bottom + 12;
    final room = media.size.height - top - foot;
    // Keep an actual scrubbing track and readable labels between the chapter
    // and tool buttons. Short windows use the regular dock without changing
    // the user's saved per-mode side navigator preference.
    final minimumSideHeight =
        48.0 * (_canRotate ? 6 : 5) + 2 * media.textScaler.scale(13) * 1.8 + 80;
    // Size for the longest label in this chapter, so moving between pages
    // doesn't shift the track. Reserve a place for the full spread range.
    final digitWidth = media.textScaler.scale(13) * .75;
    final currentWidth = math.max(
      40.0,
      (doublePage ? totalLabel.length * 2 + 1 : totalLabel.length) *
              digitWidth +
          8,
    );
    final totalWidth = math.max(40.0, totalLabel.length * digitWidth + 8);
    final sideWidth = math.max(56.0, math.max(currentWidth, totalWidth));
    final availableWidth = media.size.width - media.padding.horizontal;
    final vertical =
        settings.usesVerticalBar(_controller.mode) &&
        room >= minimumSideHeight &&
        sideWidth <= availableWidth / 4;
    final (previous: previous, next: next, actions: actions) = _dockControls(
      context,
      (
        mode: _controller.mode,
        vertical: vertical,
        canPrevious: _controller.canPrevious,
        canNext: _controller.canNext,
        orientation: _canRotate
            ? settings.orientationForManga(_readerMangaId)
            : null,
        cropBorders: settings.cropBorders,
        settingsOpen: _settingsPanelOpen,
        english: appUsesEnglish(context),
        chapterBackground: colors.surfaceContainerHighest,
        foreground: colors.onSurface,
        selectedForeground: colors.primary,
      ),
    );
    final labelStyle = TextStyle(color: colors.onSurface, fontSize: 13);
    final slider = _themedSlider(
      context,
      MangaReaderPageScrubber(
        index: pageIndex,
        lastIndex: max,
        vertical: vertical,
        label: currentLabel,
        semanticFormatterCallback: (v) => mangaReaderPageSemantics(
          _pageLabel(v.round(), doublePage, settings),
          _controller.pages.length,
          english: appUsesEnglish(context),
        ),
        onChangeStart: max <= 0
            ? null
            : (_) {
                _scrubPreview.value = (
                  chapter: _controller.currentChapter,
                  index: _controller.pageIndex,
                );
              },
        onChanged: max <= 0
            ? null
            : (value) {
                final preview = _scrubPreview.value;
                if (preview == null ||
                    !identical(preview.chapter, _controller.currentChapter)) {
                  return;
                }
                _scrubPreview.value = (
                  chapter: preview.chapter,
                  index: value.round(),
                );
              },
        onChangeEnd: max <= 0
            ? null
            : (value) {
                final chapter = _scrubPreview.value?.chapter;
                _scrubPreview.value = null;
                if (identical(chapter, _controller.currentChapter)) {
                  _jumpToPage(value.round());
                }
              },
      ),
    );
    final pageSlider = Directionality(
      key: const ValueKey<String>('manga-reader-page-pill'),
      textDirection: readerDirection,
      child: MangaReaderHorizontalScrubberLayout(
        currentLabel: currentLabel,
        totalLabel: totalLabel,
        currentWidth: currentWidth,
        totalWidth: totalWidth,
        labelStyle: labelStyle,
        slider: slider,
      ),
    );
    // The dock slides as a single unit. Reuse its contents between
    // offsets; actual changes (scrubbing, chapter, theme) still repaint.
    Widget dockChrome(Widget child) =>
        RepaintBoundary(child: _visibleReaderChrome(child));

    Widget divider({required bool vertical}) => Container(
      width: vertical ? 28 : 1,
      height: vertical ? 1 : 28,
      margin: const EdgeInsets.all(6),
      color: colors.outlineVariant,
    );

    if (vertical) {
      // The dock down the side, in the modes picked for it: the chapter
      // buttons at its ends of the slider, then the tools.
      final minimum = math.min(room, math.max(minimumSideHeight, 420.0));
      final height = (room * settings.verticalBarHeight / 100)
          .clamp(minimum, room)
          .toDouble();
      final left = settings.verticalBarLeft;
      final offset = _controlsVisible
          ? 10.0 + (left ? media.padding.left : media.padding.right)
          : -sideWidth - 8;
      return <Widget>[
        _BarPosition(
          duration: _chromeDuration(context, 300),
          top: top + (room - height) / 2,
          height: height,
          width: sideWidth,
          left: left ? offset : null,
          right: left ? null : offset,
          child: dockChrome(
            IconTheme(
              data: IconThemeData(color: colors.onSurface),
              child: Material(
                key: const ValueKey<String>('manga-reader-page-bar-vertical'),
                color: _barColor(context),
                elevation: 3,
                shadowColor: Colors.black54,
                borderRadius: BorderRadius.circular(99),
                child: Column(
                  children: <Widget>[
                    const SizedBox(height: 6),
                    previous,
                    Text(currentLabel, style: labelStyle),
                    // Top to bottom in every language: page one at the top.
                    Expanded(child: slider),
                    Text(
                      _controller.pages.length.toString(),
                      style: labelStyle,
                    ),
                    next,
                    divider(vertical: true),
                    ...actions,
                    const SizedBox(height: 6),
                  ],
                ),
              ),
            ),
          ),
        ),
      ];
    }

    // The dock at the foot: one capsule on a wide window, two rows in a
    // rounded card on a narrow one.
    final safeWidth = media.size.width - media.padding.horizontal;
    // Leave room to tap Retry in a short desktop/windowed landscape view.
    // With no pages the controls don't need two full-width rows.
    final wide =
        safeWidth >= 720 ||
        (_controller.pages.isEmpty && _usesCompactRecoveryDock(media));
    final chapterScrubberRow = Row(
      textDirection: readerDirection,
      children: <Widget>[
        previous,
        Expanded(child: pageSlider),
        next,
      ],
    );
    final dock = wide
        ? Row(
            children: <Widget>[
              Expanded(child: chapterScrubberRow),
              divider(vertical: false),
              ...actions,
            ],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              chapterScrubberRow,
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: actions,
              ),
            ],
          );
    return <Widget>[
      _BarPosition(
        duration: _chromeDuration(context, 300),
        left: media.padding.left + 12,
        right: media.padding.right + 12,
        bottom: _controlsVisible ? media.padding.bottom + 12 : -220,
        child: dockChrome(
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: IconTheme(
                data: IconThemeData(color: colors.onSurface),
                child: Material(
                  key: const ValueKey<String>('manga-reader-page-bar'),
                  color: _barColor(context),
                  elevation: 3,
                  shadowColor: Colors.black54,
                  borderRadius: BorderRadius.circular(wide ? 99 : 28),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 4,
                    ),
                    child: dock,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(mangaReaderSettingsProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncDeviceState(settings);
      _syncAutoScroll(settings);
    });

    final background = _backgroundColor(context, settings);
    final scaffold = Scaffold(
      backgroundColor: background,
      body:
          MangaReaderKeyboardHandler(
            onEscape: _readerOverlayOpen
                ? _closeReaderOverlay
                : () => Navigator.of(context).maybePop(),
            onFullScreen: () => _toggleFullScreen(settings),
            onPreviousPage: () =>
                _navigateReaderPage(forward: false, settings: settings),
            onNextPage: () =>
                _navigateReaderPage(forward: true, settings: settings),
            onPreviousChapter: _openPreviousChapter,
            onNextChapter: _openNextChapter,
          ).wrapWithKeyboardListener(
            focusNode: _keyboardFocusNode,
            readingShortcutsEnabled: !_readerOverlayOpen,
            isReverseHorizontal: _controller.mode.isRtl,
            volumeKeys: _hasVolumeKeys && settings.readWithVolumeKeys,
            volumeKeysInverted: settings.readWithVolumeKeysInverted,
            child: NotificationListener<ScrollNotification>(
              onNotification: (notification) =>
                  _handleReaderScrollNotification(notification, settings),
              child: LayoutBuilder(
                builder: (context, constraints) => Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    ColoredBox(
                      color: background,
                      child: Listener(
                        onPointerDown: (_) {
                          // Judged at pointer-down: touching a moving page
                          // stops it, so by tap-up it is no longer moving.
                          _pagePointers++;
                          _tapBeganWhileScrolling = _readerScrolling;
                        },
                        onPointerUp: (_) => _pagePointers--,
                        onPointerCancel: (_) => _pagePointers--,
                        child: GestureDetector(
                          key: const ValueKey<String>(
                            'manga-reader-image-actions-gesture',
                          ),
                          behavior: HitTestBehavior.translucent,
                          onTapUp: (details) => _handleTapZone(
                            details,
                            Size(constraints.maxWidth, constraints.maxHeight),
                            settings,
                          ),
                          // The page owns double-tap zoom. Absorb double taps
                          // outside it (or with zoom disabled) and holds so they
                          // cannot become single taps when released.
                          onDoubleTap: () {},
                          onLongPress: () {},
                          onSecondaryTap: _showImageActions,
                          child: ExcludeFocus(
                            excluding: _readerOverlayOpen,
                            child: MangaReaderFilterLayer(
                              settings: settings,
                              child: KeyedSubtree(
                                key: _readerBodyKey,
                                child: _readerBody(context, settings),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    IgnorePointer(
                      child: AnimatedOpacity(
                        opacity: _flashVisible ? 1 : 0,
                        duration: const Duration(milliseconds: 80),
                        child: ColoredBox(
                          color: settings.flashColor == 1
                              ? Colors.white
                              : settings.flashColor == 2
                              ? Colors.white.withValues(alpha: 0.55)
                              : Colors.black,
                        ),
                      ),
                    ),
                    Positioned.fill(
                      // Keep focus and scrub updates inside the bar layout.
                      // The moving controls must not repaint the page below.
                      child: _ReaderBarLayer(
                        visible: _controlsVisible,
                        animate: !MediaQuery.disableAnimationsOf(context),
                        child: LayoutBuilder(
                          builder: (context, _) => _BarStack(
                            children: [
                              _topBar(context),
                              ValueListenableBuilder(
                                valueListenable: _scrubPreview,
                                builder: (context, _, _) =>
                                    _bottomBars(context, settings).single,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    ..._settingsPanel(context, settings),
                    MangaReaderPageIndicator(
                      visible: !_controlsVisible && settings.showPageNumber,
                      currentPage: _controller.pageIndex + 1,
                      totalPages: _controller.pages.length,
                      currentLabel: _pageLabel(
                        _controller.pageIndex,
                        _usesDoublePage(context, settings),
                        settings,
                      ),
                    ),
                    SafeArea(
                      child: MangaReaderAutoScrollButton(
                        isContinuousMode: _controller.mode.isContinuous,
                        isUiVisible: _controlsVisible,
                        enabled: settings
                            .autoScrollForManga(_readerMangaId)
                            .enabled,
                        isPlaying: _autoScrollRunning,
                        onToggle: _toggleAutoScroll,
                      ),
                    ),
                    IgnorePointer(
                      child: AnimatedOpacity(
                        opacity: _toast == null ? 0 : 1,
                        duration: const Duration(milliseconds: 200),
                        child: Center(
                          child: _toast == null
                              ? const SizedBox.shrink()
                              : Container(
                                  key: const ValueKey<String>(
                                    'manga-reader-toast',
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 18,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.75),
                                    borderRadius: BorderRadius.circular(99),
                                  ),
                                  child: Text(
                                    _toast!,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    ),
                    if (_showNavigationOverlay)
                      Positioned.fill(
                        child: MangaReaderNavigationOverlay(
                          focusNode: _navigationGuideFocusNode,
                          navigationLayout: settings.usePageTapZones
                              ? settings.navigationLayout
                              : 5,
                          tappingInversion: settings.tappingInversion,
                          isRtl: _controller.mode.isRtl,
                          onClose: _closeReaderOverlay,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
    );

    final route = PopScope<Object?>(
      canPop: !_readerOverlayOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _closeReaderOverlay();
      },
      child: scaffold,
    );
    if (!appleUsesPersistentLiquidGlassHeader) return route;
    final colors = Theme.of(context).colorScheme;
    return ApplePersistentGlassHeaderScope(
      onBack: _controlsVisible ? () => Navigator.of(context).maybePop() : null,
      backForegroundColor: colors.onSurface,
      backFallbackColor: colors.surfaceContainerHigh,
      // Keep the reader's route registered even while its chrome is hidden so
      // Details favorite/list actions never reappear over the reader.
      trailing: const SizedBox.shrink(),
      trailingButtons: const <AppleLiquidGlassToolbarButton>[],
      child: route,
    );
  }
}

// Preserve the independent implicit timelines (including interrupted resizes)
// but write their offsets directly to the stack. A tick should not rebuild two
// Positioned widgets or lay out an enclosing LayoutBuilder.
class _BarPosition extends ImplicitlyAnimatedWidget {
  const _BarPosition({
    required super.duration,
    required this.child,
    this.top,
    this.bottom,
    this.left,
    this.right,
    this.width,
    this.height,
    super.onEnd,
  }) : super(curve: Curves.ease);

  final double? top, bottom, left, right, width, height;
  final Widget child;

  @override
  _BarPositionState createState() => _BarPositionState();
}

class _BarPositionState extends ImplicitlyAnimatedWidgetState<_BarPosition> {
  Tween<double>? _top, _bottom, _left, _right, _width, _height;

  @override
  void forEachTween(TweenVisitor<dynamic> visitor) {
    Tween<double>? update(Tween<double>? tween, double? target) => visitor(
      tween,
      target,
      (dynamic value) => Tween<double>(begin: value as double),
    ) as Tween<double>?;

    _top = update(_top, widget.top);
    _bottom = update(_bottom, widget.bottom);
    _left = update(_left, widget.left);
    _right = update(_right, widget.right);
    _width = update(_width, widget.width);
    _height = update(_height, widget.height);
  }

  @override
  Widget build(BuildContext context) => _BarSlot(this, child: widget.child);
}

class _BarSlot extends ParentDataWidget<_BarParentData> {
  const _BarSlot(this.motion, {required super.child});
  final _BarPositionState motion;

  @override
  Type get debugTypicalAncestorWidgetClass => _BarStack;

  @override
  void applyParentData(RenderObject renderObject) {
    (renderObject.parentData! as _BarParentData).bind(motion);
  }
}

class _BarParentData extends StackParentData {
  _BarParentData(this.stack);
  final RenderStack stack;
  _BarPositionState? _motion;

  void bind(_BarPositionState motion) {
    if (!identical(_motion, motion)) {
      _motion?.animation.removeListener(_update);
      _motion = motion;
      motion.animation.addListener(_update);
    }
    // Changing anchors (side to bottom, or left to right) can swap a
    // null inset without starting a new animation.
    _update();
  }

  void _update() {
    final motion = _motion!;
    final t = motion.animation.value;
    final x = motion._left?.transform(t);
    final y = motion._top?.transform(t);
    final r = motion._right?.transform(t);
    final b = motion._bottom?.transform(t);
    final w = motion._width?.transform(t);
    final h = motion._height?.transform(t);
    if (x == left &&
        y == top &&
        r == right &&
        b == bottom &&
        w == width &&
        h == height) {
      return;
    }
    left = x;
    top = y;
    right = r;
    bottom = b;
    width = w;
    height = h;
    stack.markNeedsLayout();
  }

  @override
  void detach() {
    _motion?.animation.removeListener(_update);
    _motion = null;
    super.detach();
  }
}

class _BarStack extends Stack {
  const _BarStack({required super.children}) : super(fit: StackFit.expand);

  @override
  RenderStack createRenderObject(BuildContext context) =>
      _RenderBarStack(textDirection: Directionality.of(context));
}

class _RenderBarStack extends RenderStack {
  _RenderBarStack({required super.textDirection}) : super(fit: StackFit.expand);

  @override
  void setupParentData(RenderBox child) {
    child.parentData = _BarParentData(this);
  }
}

// The two bars move together. Isolate their paint only from the visibility
// change until the header settles, without keeping a screen-sized layer
// while reading or replacing a focused button on reversal.
class _ReaderBarLayer extends SingleChildRenderObjectWidget {
  const _ReaderBarLayer({
    required this.visible,
    required this.animate,
    required super.child,
  });

  final bool visible;
  final bool animate;

  @override
  _RenderReaderBarLayer createRenderObject(BuildContext context) =>
      _RenderReaderBarLayer(visible);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderReaderBarLayer renderObject,
  ) => renderObject.update(visible, animate: animate);
}

class _RenderReaderBarLayer extends RenderProxyBox {
  _RenderReaderBarLayer(this._visible);
  bool _visible;
  bool _moving = false;

  @override
  bool get isRepaintBoundary => _moving;

  void update(bool visible, {required bool animate}) {
    if (!animate || visible != _visible) _setMoving(animate);
    _visible = visible;
  }

  void finish() => _setMoving(false);

  void _setMoving(bool value) {
    if (_moving == value) return;
    _moving = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }
}

// Keep the launcher's ink from repainting the title or page scrubber under
// the menu. There is no timer or route observer: the last actual splash
// removes the boundary even if the menu is still open.
class _ReaderMenuTrigger extends SingleChildRenderObjectWidget {
  _ReaderMenuTrigger(Widget Function(ButtonStyle? style) button)
    : super(
        child: Builder(
          builder: (context) {
            final splash =
                IconButtonTheme.of(context).style?.splashFactory ??
                Theme.of(context).splashFactory;
            // Only isolate timed SDK splashes with a known removal lifecycle.
            if (MediaQuery.disableAnimationsOf(context) ||
                (splash != InkRipple.splashFactory &&
                    splash != InkSplash.splashFactory &&
                    splash != InkSparkle.splashFactory)) {
              return button(null);
            }
            return button(
              ButtonStyle(splashFactory: _ReaderMenuSplash(context, splash)),
            );
          },
        ),
      );

  @override
  _RenderMenuTrigger createRenderObject(BuildContext context) =>
      _RenderMenuTrigger();
}

class _RenderMenuTrigger extends RenderProxyBox {
  int _splashes = 0;

  @override
  bool get isRepaintBoundary => _splashes > 0;

  void changeSplashes(int delta) {
    final before = isRepaintBoundary;
    _splashes += delta;
    assert(_splashes >= 0);
    if (isRepaintBoundary == before) return;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }
}

// Look up just the enclosing trigger at activation, not on each tick. Let
// Material keep its clip, timing and cancellation even for overlapping taps.
class _ReaderMenuSplash extends InteractiveInkFeatureFactory {
  const _ReaderMenuSplash(this.context, this.delegate);

  final BuildContext context;
  final InteractiveInkFeatureFactory delegate;

  @override
  InteractiveInkFeature create({
    required MaterialInkController controller,
    required RenderBox referenceBox,
    required Offset position,
    required Color color,
    required TextDirection textDirection,
    bool containedInkWell = false,
    RectCallback? rectCallback,
    BorderRadius? borderRadius,
    ShapeBorder? customBorder,
    double? radius,
    VoidCallback? onRemoved,
  }) {
    final trigger = context
        .findAncestorRenderObjectOfType<_RenderMenuTrigger>()!;
    final splash = delegate.create(
      controller: controller,
      referenceBox: referenceBox,
      position: position,
      color: color,
      textDirection: textDirection,
      containedInkWell: containedInkWell,
      rectCallback: rectCallback,
      borderRadius: borderRadius,
      customBorder: customBorder,
      radius: radius,
      onRemoved: () {
        trigger.changeSplashes(-1);
        onRemoved?.call();
      },
    );
    trigger.changeSplashes(1);
    return splash;
  }
}
