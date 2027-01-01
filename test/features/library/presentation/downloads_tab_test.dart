import 'package:animewitcher/core/domain/entity/manga.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/episode_sort_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/services/download_concurrency.dart';
import 'package:animewitcher/core/services/download_v2/download_session_summary_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_transport_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/core/utils/download_progress_data.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/details/presentation/playback_launcher.dart';
import 'package:animewitcher/features/library/presentation/download_episode_artwork.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/utils/download_cleanup.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/features/library/presentation/download_unit_count_label.dart';
import 'package:animewitcher/features/library/presentation/downloads_screen.dart';
import 'package:animewitcher/features/library/presentation/widgets/completed_download_episode_card.dart';
import 'package:animewitcher/features/library/presentation/widgets/completed_download_chapter_card.dart';
import 'package:animewitcher/features/library/presentation/widgets/downloads_tab.dart';
import 'package:animewitcher/features/library/presentation/widgets/segmented_download_progress.dart';
import 'package:animewitcher/shared/widgets/underline_segment_tabs.dart';
import 'package:animewitcher/shared/widgets/thumbnail_error_placeholder.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:animewitcher/core/network/queued_poster_image_provider.dart';
import 'package:file/file.dart' as artwork_fs;
import 'package:flutter/foundation.dart' show debugPrintSynchronously, listEquals;
import 'package:image/image.dart' as artwork_image;
import 'package:octo_image/octo_image.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:path/path.dart' as p;

import '../../../core/services/download_v2/download_v2_test_support.dart';
import '../../../support/test_fonts.dart';
import '../../../support/memory_storage_service.dart';
import '../../../support/debug_shots.dart';
import '../../../support/widget_completion.dart';

part 'downloads_interaction_cases.dart';
part 'downloads_job_guard_cases.dart';
part 'downloads_identity_guard_cases.dart';
part 'downloads_poster_native_copy_cases.dart';
part 'downloads_completed_episode_native_copy_cases.dart';

String? _downloadPosterLeafUrl(Widget widget) {
  if (widget is! OctoImage) return null;
  final image = widget.image;
  final source = image is ResizeImage ? image.imageProvider : image;
  return source is CachedNetworkImageProvider ? source.url : null;
}


class _ArtworkPaths extends PathProviderPlatform {
  _ArtworkPaths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
}

class _GatedEpisodeArtworkPaths extends _ArtworkPaths {
  _GatedEpisodeArtworkPaths(super.root);

  Completer<void>? hold;

  @override
  Future<String?> getApplicationSupportPath() async {
    await hold?.future;
    return root;
  }
}

Future<Uint8List> _episodeArtworkPng(Color color) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(color, ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(320, 180);
  picture.dispose();
  final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
  image.dispose();
  return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
}

Future<void> _pumpEpisodeArtRealTime(
  WidgetTester tester,
  bool Function() settled,
) async {
  for (var i = 0; i < 400; i++) {
    await tester.pump();
    if (settled()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  fail('completed episode artwork did not settle');
}

late Directory _artworkFixtureRoot;

Future<void> _prepareArtworkStorage(WidgetTester tester) async {
  final original = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _ArtworkPaths(_artworkFixtureRoot.path);
  addTearDown(() {
    PathProviderPlatform.instance = original;
  });
}

Future<void> _awaitArtworkLookups(WidgetTester tester) async {
  final builders = tester
      .widgetList<FutureBuilder<File?>>(
        find.byWidgetPredicate((widget) => widget is FutureBuilder<File?>),
      )
      .toList();
  for (final builder in builders) {
    final future = builder.future;
    if (future != null) {
      await pumpUntilFuture(
        tester,
        future,
        'completed downloads artwork lookup',
      );
    }
  }
  await tester.pump();
}

Future<void> _captureSelectionPreview(WidgetTester tester, String name) async {
  final directory = debugShotDirectory();
  if (directory == null) return;
  await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('downloads-tab-root')),
    );
    final preview = await boundary.toImage(pixelRatio: 2);
    final data = await preview.toByteData(format: ui.ImageByteFormat.png);
    File('${directory.path}/$name.png')
        .writeAsBytesSync(data!.buffer.asUint8List());
  });
}

MultimediaItem _blackTorch() {
  return MultimediaItem(
    title: 'Black Torch',
    url: 'https://animewitcher.test/black-torch',
    posterUrl: '',
    contentType: MultimediaContentType.anime,
  );
}

Episode _episode9() {
  return Episode(
    name: 'الحلقة 9',
    url: 'https://animewitcher.test/black-torch/9',
    episode: 9,
    serverName: 'الحلقة 9',
  );
}

DownloadTaskPresentation _task({
  required String taskId,
  required String filename,
  String directory = 'AnimeWitcher/Downloads/Black Torch',
  String metaData = 'https://animewitcher.test/black-torch/9',
}) {
  return DownloadTaskPresentation(
    taskId: taskId,
    url: 'https://cdn.test/black-torch-9.mp4',
    filename: filename,
    directory: directory,
    metaData: metaData,
  );
}

DownloadItem _item({
  required String taskId,
  required int timestamp,
  String filename = 'الحلقة 9.mp4',
  TaskStatus status = TaskStatus.complete,
  String metaData = 'https://animewitcher.test/black-torch/9',
  Episode? episode,
  MultimediaItem? media,
  String? logicalId,
  int activeConnections = 0,
  int parallelChunks = 16,
  int? totalBytes,
}) {
  return DownloadItem(
    task: _task(taskId: taskId, filename: filename, metaData: metaData),
    status: status,
    progress: status == TaskStatus.complete ? 1.0 : 0.4,
    item: media ?? _blackTorch(),
    episode: episode ?? _episode9(),
    timestamp: timestamp,
    logicalId: logicalId,
    activeConnections: activeConnections,
    parallelChunks: parallelChunks,
    totalBytes: totalBytes,
  );
}

DownloadItem _itemTen({
  required String taskId,
  required int timestamp,
  required TaskStatus status,
}) => _item(
  taskId: taskId,
  timestamp: timestamp,
  status: status,
  metaData: 'https://animewitcher.test/black-torch/10',
  episode: Episode(
    name: 'الحلقة 10',
    url: 'https://animewitcher.test/black-torch/10',
    episode: 10,
    serverName: 'الحلقة 10',
  ),
);

class _StubDownloadsNotifier extends DownloadsNotifier {
  _StubDownloadsNotifier(
    this._items, {
    this.resumeError,
    this.retryError,
    this.pauseAction,
    this.removeAction,
    this.removeResult = true,
    this.remainingIdsAfterRemove,
  });

  final List<DownloadItem> _items;
  final Object? resumeError;
  final Object? retryError;
  final Future<void> Function()? pauseAction;
  final Future<void> Function()? removeAction;
  final bool removeResult;
  final Set<String>? remainingIdsAfterRemove;
  int pauseCalls = 0;
  int removeCalls = 0;
  final List<String> pausedIds = [];
  final List<String> resumedIds = [];
  final List<String> retriedIds = [];
  final List<List<String>> removedBatches = [];

  @override
  Future<List<DownloadItem>> build() async => _items;

  void publish(List<DownloadItem> items) => state = AsyncData(items);

  @override
  Future<void> pauseDownload(String taskId) async {
    pauseCalls++;
    pausedIds.add(taskId);
    await pauseAction?.call();
  }

  @override
  Future<void> removeDownload(DownloadItem item) async {
    removeCalls++;
    await removeAction?.call();
  }

  @override
  Future<bool> removeDownloads(List<DownloadItem> items) async {
    removeCalls++;
    removedBatches.add(items.map((item) => item.id).toList());
    await removeAction?.call();
    final remainingIds = remainingIdsAfterRemove;
    if (remainingIds != null) {
      state = AsyncData(
        _items.where((item) => remainingIds.contains(item.id)).toList(),
      );
    }
    return removeResult;
  }

  @override
  Future<void> retryDownload(String taskId) async {
    retriedIds.add(taskId);
    final error = retryError;
    if (error != null) throw error;
  }

  @override
  Future<void> resumeDownload(String taskId) async {
    resumedIds.add(taskId);
    final error = resumeError;
    if (error != null) throw error;
  }
}

// The fixture mounts the real progress projection, but never starts transport.
class _UnusedDownloader extends Fake implements BackgroundDownloaderGateway {}

/// A short-lived fallback is still a cache read even if the widget has gone
/// by the time the retained poster is visible. This scenario needs no remote
/// artwork; record every attempt rather than starting actual network I/O.
class _NoRemoteArtwork extends Fake
    implements BaseCacheManager, ImageCacheManager {
  final urls = <String>[];

  @override
  Stream<FileResponse> getImageFile(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
    int? maxHeight,
    int? maxWidth,
  }) {
    urls.add(url);
    return const Stream<FileResponse>.empty();
  }
}

class _BrowseReads {
  int logical = 0;
  int mediaUrl = 0;

  void clear() {
    logical = 0;
    mediaUrl = 0;
  }
}

class _MeasuredDownload extends DownloadItem {
  _MeasuredDownload({
    required super.task,
    required super.status,
    required super.progress,
    required super.item,
    required super.timestamp,
    required super.logicalId,
    required this.reads,
  });

  final _BrowseReads reads;

  @override
  String? get logicalId {
    reads.logical++;
    return super.logicalId;
  }
}

class _MeasuredSeries extends MultimediaItem {
  _MeasuredSeries(this.reads, String poster, {String title = 'Archived series'})
    : super(
        title: title,
        url: 'https://animewitcher.test/archive',
        posterUrl: poster,
        contentType: MultimediaContentType.anime,
      );

  final _BrowseReads reads;

  @override
  String get url {
    reads.mediaUrl++;
    return super.url;
  }
}

class _ActiveTileSeries extends MultimediaItem {
  _ActiveTileSeries(String id, this.onTileBuild)
    : super(
        title: 'Fixture $id',
        url: 'https://animewitcher.test/active/$id',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
      );

  final VoidCallback onTileBuild;

  // The active tile reads its artwork input once on each build.
  @override
  String get posterUrl {
    onTileBuild();
    return super.posterUrl;
  }
}

class _OrderProbeEpisode extends Episode {
  _OrderProbeEpisode(int ordinal, this.onOrderRead)
    : super(
        name: 'الحلقة $ordinal',
        url: 'https://animewitcher.test/complete-sort/$ordinal',
        season: 1,
        episode: ordinal,
        serverName: 'الحلقة $ordinal',
      );

  final void Function() onOrderRead;

  @override
  int get season {
    onOrderRead();
    return super.season;
  }
}

class _StubEpisodeSortAscendingNotifier extends EpisodeSortAscendingNotifier {
  _StubEpisodeSortAscendingNotifier(this._value, this._onRead);

  final bool _value;
  final void Function()? _onRead;

  @override
  bool build() {
    _onRead?.call();
    return _value;
  }

  @override
  void setAscending(bool value) => state = value;
}

Widget _downloadsApp(
  List<DownloadItem> items, {
  bool previewTheme = false,
  ThemeData? theme,
  bool withTaskbar = false,
  TextDirection? shellDirection,
  bool episodeSortAscending = true,
  void Function()? onReadEpisodeSort,
  Object? resumeError,
  Object? retryError,
  NotificationService? notificationService,
  _StubDownloadsNotifier? notifier,
  Map<String, DownloadProgressData>? progressData,
  DownloadManagerV2? manager,
  bool openDownloadsScreen = false,
  double? artworkDpr,
}) {
  Widget home = openDownloadsScreen
      ? const DownloadsScreen()
      : Scaffold(
          bottomNavigationBar: withTaskbar
              ? const SizedBox(
                  height: 80,
                  child: ColoredBox(color: Colors.purple),
                )
              : null,
          body: RepaintBoundary(
            key: ValueKey('downloads-tab-root'),
            child: DownloadsTab(),
          ),
        );
  if (shellDirection != null) {
    home = Directionality(textDirection: shellDirection, child: home);
  }
  return ProviderScope(
    overrides: [
      downloadsProvider.overrideWith(
        () =>
            notifier ??
            _StubDownloadsNotifier(
              items,
              resumeError: resumeError,
              retryError: retryError,
            ),
      ),
      if (progressData != null)
        downloadProgressProvider.overrideWith((ref) => progressData),
      if (manager != null) downloadManagerV2Provider.overrideWithValue(manager),
      if (notificationService != null)
        notificationServiceProvider.overrideWithValue(notificationService),
      episodeSortAscendingProvider.overrideWith(
        () => _StubEpisodeSortAscendingNotifier(
          episodeSortAscending,
          onReadEpisodeSort,
        ),
      ),
    ],
    child: MaterialApp(
      debugShowCheckedModeBanner: theme == null,
      builder: artworkDpr == null ? null : (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(devicePixelRatio: artworkDpr),
        child: child!,
      ),
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme:
          theme ??
          (previewTheme
              ? ThemeData(
                  useMaterial3: true,
                  colorScheme: ColorScheme.fromSeed(
                    seedColor: const Color(0xFF52C6F5),
                    brightness: Brightness.dark,
                  ),
                  scaffoldBackgroundColor: const Color(0xFF0B1422),
                )
              : null),
      home: home,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    if (debugShotDirectory() != null) {
      await TestFonts.loadFamily('Roboto', [
        '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
        '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf',
      ]);
      await TestFonts.loadFamily('MaterialIcons', [
        TestFonts.materialFont('MaterialIcons-Regular.otf'),
      ]);
    }
    _artworkFixtureRoot = await Directory.systemTemp.createTemp(
      'aw-downloads-tab-artwork-',
    );
    final original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _ArtworkPaths(_artworkFixtureRoot.path);
    try {
      // Initialize the singleton before any widget fake zone can own its I/O.
      await DefaultCacheManager()
          .getFileFromCache('downloads-tab-artwork-fixture')
          .timeout(const Duration(seconds: 5));
    } finally {
      PathProviderPlatform.instance = original;
    }
  });
  tearDownAll(() => _artworkFixtureRoot.delete(recursive: true));

  downloadsInteractionCases();
  downloadsJobGuardCases();
  downloadsIdentityGuardCases();

  test(
    'logical singleton guard keeps row identity, aliases and legacy forks',
    () {
      final running = _item(
        taskId: 'shared-running',
        timestamp: 100,
        status: TaskStatus.running,
        logicalId: 'variant-1',
      );
      final paused = _item(
        taskId: 'shared-paused',
        timestamp: 100,
        status: TaskStatus.paused,
        logicalId: ' variant-2 ',
      );
      final input = <DownloadItem>[paused, running];
      final singles = collapseDuplicateDownloads(input);
      expect(singles.visible, orderedEquals(input));
      expect(identical(singles.visible, input), isFalse);
      expect(singles.extraCompleteRecords, isEmpty);

      final complete = _item(
        taskId: 'completed-duplicate',
        timestamp: 200,
        logicalId: ' variant-1 ',
      );
      final legacy = _item(taskId: 'legacy-row', timestamp: 50);
      final ranked = collapseDuplicateDownloads([
        paused,
        complete,
        legacy,
        running,
      ]);
      expect(ranked.visible, orderedEquals([paused, legacy, running]));
      expect(ranked.extraCompleteRecords, orderedEquals([complete]));
    },
  );

  // Download UI audit: use the routed page and local-only download fixtures.
  Future<void> activeFixture(
    WidgetTester tester,
    _StubDownloadsNotifier notifier, {
    Size size = const Size(390, 844),
    double scale = 1,
    ThemeData? theme,
    Map<String, DownloadProgressData> progressData = const {},
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    if (theme != null && debugShotDirectory() != null) {
      await tester.runAsync(
        () => TestFonts.loadFamily(AppTheme.appFontFamily, [
          for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
            'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
        ]),
      );
    }
    await _prepareArtworkStorage(tester);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('downloads-tab-root'),
        child: _downloadsApp(
          [],
          notifier: notifier,
          progressData: progressData,
          openDownloadsScreen: true,
          theme: theme,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'UI043 active download actions have touch targets of at least 48',
    (tester) async {
      await activeFixture(
        tester,
        _StubDownloadsNotifier([
          _item(taskId: 'a', timestamp: 1, status: TaskStatus.running),
        ]),
      );
      for (final icon in [Icons.pause_rounded, Icons.delete_outline_rounded]) {
        final btn = find.widgetWithIcon(IconButton, icon);
        expect(
          tester.getSize(btn).width,
          greaterThanOrEqualTo(48),
          reason: '$icon width',
        );
        expect(
          tester.getSize(btn).height,
          greaterThanOrEqualTo(48),
          reason: '$icon height',
        );
      }
    },
  );
  testWidgets('UI044 controls name the operation, not the current status', (
    tester,
  ) async {
    final running = _item(
      taskId: 'a',
      timestamp: 1,
      status: TaskStatus.running,
    );
    final notifier = _StubDownloadsNotifier([running]);
    await activeFixture(tester, notifier);
    final l10n = AppLocalizations.of(
      tester.element(find.byType(DownloadsTab)),
    )!;
    await tester.tap(find.byTooltip(l10n.pause));
    await tester.pumpAndSettle();
    expect(notifier.pausedIds, ['a']);
    notifier.publish([
      _item(taskId: 'a', timestamp: 1, status: TaskStatus.paused),
    ]);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(l10n.resume));
    await tester.pumpAndSettle();
    expect(notifier.resumedIds, ['a']);
    await tester.tap(find.byTooltip(l10n.deleteDownload));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, l10n.cancel));
    await tester.pumpAndSettle();
    expect(notifier.removeCalls, 0);
  });
  testWidgets(
    'UI045 Select All advertises its reverse action when all are chosen',
    (tester) async {
      await activeFixture(
        tester,
        _StubDownloadsNotifier([
          _item(taskId: 'a', timestamp: 1, status: TaskStatus.running),
          _itemTen(taskId: 'b', timestamp: 2, status: TaskStatus.paused),
        ]),
      );
      await tester.longPress(find.byKey(const ValueKey('a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('تحديد الكل'));
      await tester.pumpAndSettle();
      expect(find.text('2 محدد'), findsOneWidget);
      await tester.tap(find.byTooltip('إلغاء تحديد الكل'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('downloads-selection-bar')),
        findsNothing,
      );
    },
  );
  testWidgets(
    'UI046 selected and unselected queue rows expose separate selection states',
    (tester) async {
      await activeFixture(
        tester,
        _StubDownloadsNotifier([
          _item(taskId: 'a', timestamp: 1, status: TaskStatus.running),
          _itemTen(taskId: 'b', timestamp: 2, status: TaskStatus.paused),
        ]),
      );
      final a = find.byKey(const ValueKey('a')),
          b = find.byKey(const ValueKey('b'));
      await tester.longPress(a);
      await tester.pumpAndSettle();
      Finder tapTarget(Finder row) =>
          find.descendant(of: row, matching: find.byType(InkWell)).first;
      expect(
        tester.getSemantics(tapTarget(a)).flagsCollection.isSelected,
        ui.Tristate.isTrue,
      );
      expect(
        tester.getSemantics(tapTarget(b)).flagsCollection.isSelected,
        ui.Tristate.isFalse,
      );
      await tester.tap(tapTarget(b));
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(tapTarget(b)).flagsCollection.isSelected,
        ui.Tristate.isTrue,
      );
    },
  );
  testWidgets(
    'UI047 completed group count stays inside a narrow large-type row',
    (tester) async {
      await activeFixture(
        tester,
        _StubDownloadsNotifier([
          for (int i = 1; i <= 11; i++)
            _item(
              taskId: 'ep-$i',
              timestamp: i,
              metaData: 'urn:ep:$i',
              episode: Episode(name: 'الحلقة $i', url: 'urn:ep:$i', episode: i),
            ),
        ]),
        size: const Size(320, 680),
        scale: 2,
      );
      await tester.tap(find.text('المكتملة'));
      await tester.pumpAndSettle();
      await _awaitArtworkLookups(tester);
      expect(find.byType(ExpansionTile), findsOneWidget);
      final count = find.text(
        completedDownloadUnitCountLabel(
          kind: DownloadMediaKind.videoEpisode,
          count: 11,
        ),
      );
      expect(count, findsOneWidget);
      expect(tester.takeException(), isNull);
      final countRect = tester.getRect(count);
      final groupRect = tester.getRect(find.byType(ExpansionTile));
      final deleteRect = tester.getRect(
        find.widgetWithIcon(IconButton, Icons.delete_outline_rounded),
      );
      // Large text reflows into a full-width metadata row above the actions.
      expect(countRect.left, greaterThanOrEqualTo(groupRect.left));
      expect(countRect.right, lessThanOrEqualTo(groupRect.right));
      expect(countRect.top, greaterThanOrEqualTo(groupRect.top));
      expect(countRect.bottom, lessThanOrEqualTo(deleteRect.top));
      expect(countRect.overlaps(deleteRect), isFalse);
    },
  );
  testWidgets('UI048 session strip is removed and active card metrics stay legible', (
    tester,
  ) async {
    const logicalId = 'ui048-logical';
    final notifier = _StubDownloadsNotifier([
      _item(
        taskId: 'a',
        timestamp: 1,
        status: TaskStatus.running,
        logicalId: logicalId,
      ),
    ]);
    await activeFixture(
      tester,
      notifier,
      size: const Size(360, 780),
      scale: 1.75,
      theme: AppTheme.createDarkTheme(null),
      progressData: const {
        logicalId: DownloadProgressData(
          taskId: 'a',
          progress: 0.4,
          status: TaskStatus.running,
          totalSize: 436500000,
          networkSpeedMBps: 1.8,
          timeRemaining: Duration(minutes: 3, seconds: 52),
        ),
      },
    );
    addTearDown(
      () => downloadSessionSummaryNotifier.value =
          const DownloadSessionSummaryV2.inactive(),
    );
    downloadSessionSummaryNotifier.value = const DownloadSessionSummaryV2(
      currentIndex: 120,
      batchTotal: 150,
      totalSpeedBytesPerSecond: 12400000,
    );
    await tester.pump();
    await _captureSelectionPreview(tester, 'download-batch-speed');
    expect(find.text('يتم تنزيل 120 من 150'), findsNothing);
    expect(find.text('12.4 MB/s'), findsNothing);
    expect(find.text('12.4MB/s'), findsNothing);
    final speed = find.byKey(const ValueKey('download-card-speed'));
    final eta = find.byKey(const ValueKey('download-card-eta'));
    expect(speed, findsOneWidget);
    expect(eta, findsOneWidget);
    expect(
      tester.renderObject<RenderParagraph>(speed).didExceedMaxLines,
      isFalse,
    );
    expect(
      tester.renderObject<RenderParagraph>(eta).didExceedMaxLines,
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'UI049 an offline episode delete target stays separated from play',
    (tester) async {
      final notifier = _StubDownloadsNotifier([
        _item(taskId: 'save9', timestamp: 1),
      ]);
      await activeFixture(tester, notifier);
      await tester.tap(find.text('المكتملة'));
      await tester.pumpAndSettle();
      await _awaitArtworkLookups(tester);
      await tester.tap(find.text('Black Torch'));
      await tester.pumpAndSettle();
      await _awaitArtworkLookups(tester);
      final target = find.byTooltip('حذف الحلقة');
      final rect = tester.getRect(target);
      expect(rect.width, greaterThanOrEqualTo(48));
      expect(rect.height, greaterThanOrEqualTo(48));
      await tester.tapAt(rect.center + const Offset(20, 0));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(notifier.removeCalls, 0);
    },
  );
  testWidgets('UI050 aggregate progress has a single Arabic accessible value', (
    tester,
  ) async {
    await activeFixture(
      tester,
      _StubDownloadsNotifier([
        _item(taskId: 'a', timestamp: 1, status: TaskStatus.running),
      ]),
    );
    final node = tester.getSemantics(find.byType(LinearProgressIndicator));
    expect(node.getSemanticsData().label, contains('تقدم التنزيل'));
    expect(node.getSemanticsData().value, '40%');
  });
  testWidgets(
    'UI051 the queue does not subscribe to unused per-part progress',
    (tester) async {
      final notifier = _StubDownloadsNotifier([
        _item(taskId: 'a', timestamp: 1, status: TaskStatus.running),
      ]);
      await activeFixture(tester, notifier);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(DownloadsTab)),
      );
      expect(container.exists(downloadChunkProgressProvider), isFalse);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        .4,
      );
    },
  );

  testWidgets('retained series poster does not start the URL image', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 1800);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await _prepareArtworkStorage(tester);
    final id = 'retained-group-poster';
    const url = 'https://example.invalid/artwork-should-not-load.png';
    final folder = Directory(
      p.join(
        _artworkFixtureRoot.path,
        'download_artwork_v2',
        sha256.convert(utf8.encode(id)).toString(),
      ),
    );
    final poster = File(p.join(folder.path, 'poster.img'));
    await tester.runAsync(() async {
      await folder.create(recursive: true);
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(const Color(0xff2581bc), ui.BlendMode.src);
      final picture = recorder.endRecording();
      final img = await picture.toImage(200, 300);
      picture.dispose();
      final png = (await img.toByteData(format: ui.ImageByteFormat.png))!;
      img.dispose();
      await poster.writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
    });
    final item = _item(
      taskId: id,
      timestamp: 1,
      media: _blackTorch().copyWith(posterUrl: url),
    );
    final remote = find.byWidgetPredicate(
      (widget) => _downloadPosterLeafUrl(widget) == url,
    );
    await tester.pumpWidget(
      _downloadsApp([
        item,
        _itemTen(
          taskId: 'other-active',
          timestamp: 2,
          status: TaskStatus.running,
        ),
      ]),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('المكتملة'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(FutureBuilder<File?>), findsOneWidget);
    expect(
      remote,
      findsNothing,
      reason: 'do not start a second image on the first frame',
    );
    await _awaitArtworkLookups(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(remote, findsNothing);
    final image = find.byWidgetPredicate(
      (widget) =>
          widget is Image &&
          widget.image is ResizeImage &&
          (widget.image as ResizeImage).imageProvider is FileImage,
    );
    expect(image, findsOneWidget);
    final file =
        (tester.widget<Image>(image).image as ResizeImage).imageProvider
            as FileImage;
    expect(file.file.path, poster.path);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'completed poster subtree ignores transfer and selection updates',
    (tester) async {
      const rootKey = ValueKey('c21-download-art-frame');
      const title = 'أرشيف محلي';
      const originalUrl = 'https://artwork.invalid/original-poster';
      const replacementUrl = 'https://artwork.invalid/replacement-poster';
      const originalId = 'c21-owned-group-original';
      const replacementId = 'c21-owned-group-replacement';
      const originalColor = Color(0xff186a9e);
      const replacementColor = Color(0xffab4765);
      final quality = highQualityArtwork.value;
      highQualityArtwork.value = true;
      tester.view.physicalSize = const Size(850, 1688);
      tester.view.devicePixelRatio = 2;
      addTearDown(() {
        highQualityArtwork.value = quality;
        tester.view.reset();
      });
      await tester.runAsync(TestFonts.loadWalkthroughFonts);
      await _prepareArtworkStorage(tester);

      Future<File> savePoster(String id, Color color) async {
        final folder = Directory(
          p.join(
            _artworkFixtureRoot.path,
            'download_artwork_v2',
            sha256.convert(utf8.encode(id)).toString(),
          ),
        );
        return (await tester.runAsync(() async {
          await folder.create(recursive: true);
          final file = File(p.join(folder.path, 'poster.img'));
          await file.writeAsBytes(await _episodeArtworkPng(color), flush: true);
          return file;
        }))!;
      }

      final original = await savePoster(originalId, originalColor);
      final replacement = await savePoster(replacementId, replacementColor);
      MultimediaItem media(String url) =>
          _blackTorch().copyWith(title: title, posterUrl: url);
      DownloadItem first(String logicalId, String url) => _item(
        taskId: 'c21-archive-nine',
        timestamp: 8,
        media: media(url),
        logicalId: logicalId,
      );
      final originalRow = first(originalId, originalUrl);
      final second = _item(
        taskId: 'c21-archive-ten',
        timestamp: 7,
        metaData: 'https://animewitcher.test/black-torch/10',
        episode: Episode(
          name: 'الحلقة 10',
          url: 'https://animewitcher.test/black-torch/10',
          episode: 10,
          serverName: 'الحلقة 10',
        ),
        media: media(''),
        logicalId: 'c21-archive-ten',
      );
      DownloadItem active(double progress) => DownloadItem(
        task: _task(taskId: 'c21-live', filename: 'active.mp4'),
        status: TaskStatus.running,
        progress: progress,
        item: _blackTorch(),
        episode: _episode9(),
        timestamp: 9,
        logicalId: 'c21-art-live',
      );
      final notifier = _StubDownloadsNotifier([
        active(.23),
        originalRow,
        second,
      ]);
      await tester.pumpWidget(
        RepaintBoundary(
          key: rootKey,
          child: _downloadsApp(
            [],
            notifier: notifier,
            openDownloadsScreen: true,
            progressData: const {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final live = find.byKey(const ValueKey('c21-live'));
      expect(live, findsOneWidget);
      expect(find.byType(DownloadsScreen), findsOneWidget);
      await tester.tap(find.text('المكتملة'));
      await tester.pumpAndSettle();

      final headerDecode = find.byWidgetPredicate(
        (w) => w is ArtworkDecode && w.paintedWidth == 80,
      );
      final remote = find.descendant(
        of: headerDecode,
        matching: find.byWidgetPredicate(
          (w) => _downloadPosterLeafUrl(w) == originalUrl || _downloadPosterLeafUrl(w) == replacementUrl,
        ),
      );
      final posterImage = find.descendant(
        of: headerDecode,
        matching: find.byWidgetPredicate((w) {
          if (w is! Image || w.width != 80 || w.height != 120) return false;
          final provider = w.image;
          return provider is ResizeImage && provider.imageProvider is FileImage;
        }),
      );
      final posterRaw = find.descendant(
        of: posterImage,
        matching: find.byWidgetPredicate(
          (w) => w is RawImage && w.image != null,
        ),
      );
      Future<void> checkPoster(File source, int rgba, int decodedWidth) async {
        await _awaitArtworkLookups(tester);
        await _pumpEpisodeArtRealTime(tester, () {
          return posterRaw.evaluate().any(
            (element) =>
                (element.widget as RawImage).image?.width == decodedWidth,
          );
        });
        expect(posterImage, findsOneWidget);
        expect(posterRaw, findsOneWidget);
        expect(tester.getSize(posterRaw), const Size(80, 120));
        final file =
            (tester.widget<Image>(posterImage).image as ResizeImage)
                    .imageProvider
                as FileImage;
        expect(file.file.path, source.path);
        final image = tester.widget<RawImage>(posterRaw).image!;
        expect(image.width, decodedWidth);
        final pixels = (await tester.runAsync(image.toByteData))!;
        expect(pixels.getUint32(0), rgba);
        expect(remote, findsNothing);
      }

      final frames = <String>[];
      Future<void> captureFrame() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(rootKey),
        );
        frames.add(
          (await tester.runAsync(() async {
            final image = await boundary.toImage();
            final data = (await image.toByteData())!;
            image.dispose();
            return sha256
                .convert(
                  data.buffer.asUint8List(
                    data.offsetInBytes,
                    data.lengthInBytes,
                  ),
                )
                .toString();
          }))!,
        );
      }

      await checkPoster(original, 0x186a9eff, 256);
      expect(
        Directionality.of(tester.element(find.byType(DownloadsScreen))),
        TextDirection.rtl,
      );
      await captureFrame();
      final otherEpisode = find.descendant(
        of: find.byKey(const ValueKey('c21-archive-ten')),
        matching: find.text('الحلقة 10'),
      );
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      await _awaitArtworkLookups(tester);
      expect(otherEpisode, findsOneWidget);
      await captureFrame();

      (ArtworkDecode, Image) snapshot() => (
        tester.widget<ArtworkDecode>(headerDecode),
        tester.widget<Image>(posterImage),
      );
      var decodeChanges = 0;
      var fileImageChanges = 0;
      void countChanges((ArtworkDecode, Image) before) {
        final after = snapshot();
        if (!identical(before.$1, after.$1)) decodeChanges++;
        if (!identical(before.$2, after.$2)) fileImageChanges++;
        expect(remote, findsNothing);
      }

      final originalRect = tester.getRect(posterRaw);
      for (var i = 0; i < 3; i++) {
        var before = snapshot();
        await tester.longPress(otherEpisode);
        await tester.pumpAndSettle();
        countChanges(before);
        expect(
          find.byKey(const ValueKey('downloads-selection-bar')),
          findsOneWidget,
        );
        final selectedRect = tester.getRect(posterRaw);
        expect(selectedRect.size, originalRect.size);
        expect(
          (selectedRect.topLeft - originalRect.topLeft).distance,
          lessThanOrEqualTo(2),
        );
        if (i == 0) await captureFrame();

        before = snapshot();
        await tester.tap(
          find.byKey(const ValueKey('downloads-clear-selection')),
        );
        await tester.pumpAndSettle();
        countChanges(before);
        expect(
          find.byKey(const ValueKey('downloads-selection-bar')),
          findsNothing,
        );
        expect(tester.getRect(posterRaw), originalRect);
      }
      final selectionChanges = (decodeChanges, fileImageChanges);
      final rowFocus = Focus.of(tester.element(otherEpisode));
      rowFocus.requestFocus();
      await tester.pumpAndSettle();
      expect(rowFocus.hasFocus, isTrue);
      decodeChanges = fileImageChanges = 0;
      for (var i = 0; i < 6; i++) {
        final before = snapshot();
        notifier.publish([active(.30 + i * .09), originalRow, second]);
        await tester.pumpAndSettle();
        countChanges(before);
        expect(otherEpisode, findsOneWidget);
        expect(Focus.of(tester.element(otherEpisode)), same(rowFocus));
        expect(rowFocus.hasFocus, isTrue);
        expect(tester.getRect(posterRaw), originalRect);
      }
      final transferChanges = (decodeChanges, fileImageChanges);

      highQualityArtwork.value = false;
      await tester.pumpAndSettle();
      await checkPoster(original, 0x186a9eff, 160);
      highQualityArtwork.value = true;
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(1275, 2532);
      await tester.pumpAndSettle();
      await checkPoster(original, 0x186a9eff, 320);
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(850, 1688);
      await tester.pumpAndSettle();
      await checkPoster(original, 0x186a9eff, 256);

      notifier.publish([
        active(.89),
        first(replacementId, replacementUrl),
        second,
      ]);
      await tester.pumpAndSettle();
      expect(otherEpisode, findsOneWidget);
      await checkPoster(replacement, 0xab4765ff, 256);
      await captureFrame();
      await tester.tap(
        find.descendant(
          of: find.byType(FilterStyleTabBar),
          matching: find.text('التنزيلات'),
        ),
      );
      await tester.pumpAndSettle();
      expect(live, findsOneWidget);
      await tester.tap(find.text('المكتملة'));
      await tester.pumpAndSettle();
      await checkPoster(replacement, 0xab4765ff, 256);
      await captureFrame();

      debugPrint(
        'C21_DOWNLOAD_ART selection=$selectionChanges '
        'transfer=$transferChanges rgba=$frames',
      );
      const expected = (0, 0);
      expect(selectionChanges, expected);
      expect(transferChanges, expected);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      // The global cache can still have a cleanup timer after an episode
      // fallback reads metadata. Let that housekeeping finish only after
      // checking poster identity, pixels, focus, and every live-build counter.
      await tester.pump(const Duration(seconds: 10));
    },
  );

  testWidgets('completed route gives retained episode art priority', (
    tester,
  ) async {
    const retained = 6;
    final paths = _GatedEpisodeArtworkPaths(_artworkFixtureRoot.path);
    final original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = paths;
    tester.view.physicalSize = const Size(430, 1000);
    tester.view.devicePixelRatio = 1;
    final previousQuality = highQualityArtwork.value;
    highQualityArtwork.value = true;
    final cache = PaintingBinding.instance.imageCache;
    void clearCache() {
      cache.clear();
      cache.clearLiveImages();
    }

    clearCache();
    addTearDown(() {
      PathProviderPlatform.instance = original;
      tester.view.reset();
      highQualityArtwork.value = previousQuality;
      clearCache();
    });

    String id(int index) => 'c11-artwork-$index';
    String url(int index) => 'https://cached.invalid/c11-artwork/$index.png';
    const localColor = Color(0xffae233d);
    const fallbackColor = Color(0xff285ad5);
    final rows = [
      for (var i = 0; i < retained + 2; i++)
        _item(
          taskId: id(i),
          timestamp: i,
          filename: 'artwork-$i.mp4',
          metaData: 'artwork-tracking-$i',
          episode: Episode(
            name: 'Artwork row $i',
            url: 'artwork-episode-$i',
            episode: i + 1,
            posterUrl: url(i),
          ),
        ),
    ];
    await tester.runAsync(() async {
      final local = await _episodeArtworkPng(localColor);
      final fallback = await _episodeArtworkPng(fallbackColor);
      for (var i = 0; i < rows.length; i++) {
        await DefaultCacheManager().putFile(
          url(i),
          fallback,
          fileExtension: 'png',
        );
        if (i == retained) continue; // Missing owned thumbnail.
        final saved = (await downloadedEpisodeArtworkFile(id(i)))!;
        await saved.parent.create(recursive: true);
        // An accepted signature but invalid frame exercises the Image.file
        // decode-error fallback, not the ownership check's miss branch.
        await saved.writeAsBytes(i < retained ? local : local.take(8).toList());
      }
    });

    await tester.pumpWidget(_downloadsApp(rows, openDownloadsScreen: true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('المكتملة'));
    await tester.pumpAndSettle();
    await _awaitArtworkLookups(tester);

    final hold = paths.hold = Completer<void>();
    addTearDown(() {
      if (!hold.isCompleted) hold.complete();
    });
    await tester.tap(find.text('Black Torch'));
    await tester.pump();
    await tester.pump();
    final rowCards = find.byType(CompletedDownloadEpisodeCard);
    expect(rowCards, findsNWidgets(rows.length));
    final fallbacks = find.descendant(
      of: rowCards,
      matching: find.byWidgetPredicate((w) => _downloadPosterLeafUrl(w) != null),
    );
    expect(fallbacks, findsNothing);
    hold.complete();

    Finder rendered(int index) => find.descendant(
      of: find.byKey(ValueKey(id(index))),
      matching: find.byType(RawImage),
    );
    ui.Image? decoded(int index) => rendered(index).evaluate().length == 1
        ? tester.widget<RawImage>(rendered(index)).image
        : null;
    // Wait on real file-backed image decodes without advancing the fake
    // grace deadline. The known miss and corrupt local file still fall back.
    await _pumpEpisodeArtRealTime(
      tester,
      () =>
          fallbacks.evaluate().length == 2 &&
          List.generate(rows.length, decoded).every((image) => image != null),
    );
    final actualUrls = tester
        .widgetList<OctoImage>(fallbacks)
        .map(_downloadPosterLeafUrl);
    expect(actualUrls, unorderedEquals([url(retained), url(retained + 1)]));
    for (var i = 0; i < rows.length; i++) {
      final image = decoded(i)!;
      expect((image.width, image.height), (192, 108));
      final bytes = (await tester.runAsync(image.toByteData))!;
      expect(bytes.getUint32(0), i < retained ? 0xae233dff : 0x285ad5ff);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('slow retained art does not stall completed route fallback', (
    tester,
  ) async {
    final paths = _GatedEpisodeArtworkPaths(_artworkFixtureRoot.path);
    final original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = paths;
    final hold = Completer<void>();
    addTearDown(() {
      if (!hold.isCompleted) hold.complete();
      PathProviderPlatform.instance = original;
    });
    const url = 'https://cached.invalid/c11-artwork/slow.png';
    await tester.runAsync(() async {
      await DefaultCacheManager().putFile(
        url,
        await _episodeArtworkPng(const Color(0xff3567a8)),
        fileExtension: 'png',
      );
    });
    await tester.pumpWidget(
      _downloadsApp([
        _item(
          taskId: 'c11-artwork-slow',
          timestamp: 1,
          episode: Episode(
            name: 'Slow artwork',
            url: 'artwork-episode-slow',
            episode: 1,
            posterUrl: url,
          ),
        ),
      ], openDownloadsScreen: true),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('المكتملة'));
    await tester.pumpAndSettle();
    await _awaitArtworkLookups(tester);

    paths.hold = hold;
    await tester.tap(find.text('Black Torch'));
    await tester.pump();
    await tester.pump();
    final fallback = find.byWidgetPredicate(
      (widget) => _downloadPosterLeafUrl(widget) == url,
    );
    await tester.pump(const Duration(milliseconds: 59));
    expect(fallback, findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(fallback, findsOneWidget);
    expect(hold.isCompleted, isFalse);
    await _pumpEpisodeArtRealTime(
      tester,
      () => tester
          .widgetList<RawImage>(find.byType(RawImage))
          .any((widget) => widget.image != null),
    );
    hold.complete();
    await _awaitArtworkLookups(tester);
    expect(fallback, findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'high-quality active and grouped artwork share a display-sized poster',
    (tester) async {
      final previousQuality = highQualityArtwork.value;
      highQualityArtwork.value = true;
      tester.view.physicalSize = const Size(1600, 1800);
      tester.view.devicePixelRatio = 2;
      final cache = PaintingBinding.instance.imageCache;
      addTearDown(() {
        cache
          ..clear()
          ..clearLiveImages();
        highQualityArtwork.value = previousQuality;
        tester.view.reset();
      });
      await _prepareArtworkStorage(tester);
      const url = 'https://animewitcher.test/large-cached-poster.png';
      await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder)
            .drawColor(const Color(0xff2468ac), ui.BlendMode.src);
        final picture = recorder.endRecording();
        final image = await picture.toImage(1920, 2880);
        picture.dispose();
        final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        image.dispose();
        await DefaultCacheManager().putFile(
          url,
          png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
          fileExtension: 'png',
        );
      });
      cache.clear();
      final media = _blackTorch().copyWith(posterUrl: url);
      await tester.pumpWidget(
        _downloadsApp([
          _item(
            taskId: 'active-poster',
            timestamp: 3,
            status: TaskStatus.running,
            media: media,
          ),
          _item(taskId: 'done-poster-1', timestamp: 2, media: media),
          _item(
            taskId: 'done-poster-2',
            timestamp: 1,
            media: media,
            metaData: 'https://animewitcher.test/black-torch/10',
            episode: Episode(
              name: 'الحلقة 10',
              url: 'https://animewitcher.test/black-torch/10',
              episode: 10,
            ),
          ),
        ]),
      );

      Future<(int, int, int)> readPoster() async {
        final raw = find.byWidgetPredicate(
          (w) =>
              w is RawImage &&
              w.height == 120 &&
              w.width == 80 &&
              w.image != null,
        );
        for (var i = 0; i < 80 && raw.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        final picture = tester.widget<RawImage>(raw.first).image!;
        expect(tester.getSize(raw.first), const Size(80, 120));
        final pixels = (await tester.runAsync(picture.toByteData))!;
        expect(pixels.getUint32(0), 0x2468acff);
        return (picture.width, picture.height, cache.currentSizeBytes);
      }

      final active = await readPoster();
      await tester.tap(find.text('المكتملة'));
      await tester.pump(const Duration(milliseconds: 400));
      await _awaitArtworkLookups(tester);
      final grouped = await readPoster();
      debugPrint('Downloads posters: active=$active grouped=$grouped');
      await tester.pumpWidget(const SizedBox.shrink());
      expect(active, (256, 384, 393216));
      expect(grouped, active);
    },
  );

  testWidgets(
    'Downloads route keeps unchanged active tiles out of transfer ticks',
    (tester) async {
      tester.view.physicalSize = const Size(430, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _prepareArtworkStorage(tester);
      final manager = DownloadManagerV2(
        store: InMemoryLogicalDownloadStoreV2(),
        gateway: _UnusedDownloader(),
        sourceResolver: StaticSourceResolverV2(),
      );
      addTearDown(manager.dispose);
      const ids = ['c24-hot', 'c24-peer1', 'c24-peer2', 'c24-peer3'];
      final reads = List<int>.filled(ids.length, 0);
      final series = [
        for (var i = 0; i < ids.length; i++)
          _ActiveTileSeries(ids[i], () => reads[i]++),
      ];
      DownloadItem row(
        int index,
        double progress, {
        TaskStatus status = TaskStatus.running,
        MultimediaItem? media,
        int connections = 2,
      }) {
        final id = ids[index];
        return DownloadItem(
          task: _task(
            taskId: id,
            filename: '$id.mp4',
            metaData: 'https://animewitcher.test/active/$id',
          ),
          status: status,
          progress: progress,
          item: media ?? series[index],
          episode: _episode9(),
          timestamp: 24 - index,
          logicalId: 'logical-$id',
          activeConnections: connections,
        );
      }

      final peers = [for (var i = 1; i < ids.length; i++) row(i, .25)];
      final notifier = _StubDownloadsNotifier([row(0, .20), ...peers]);
      const rootKey = ValueKey('active-route-raster');
      await tester.pumpWidget(
        RepaintBoundary(
          key: rootKey,
          child: _downloadsApp(
            [],
            notifier: notifier,
            manager: manager,
            openDownloadsScreen: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        Directionality.of(tester.element(find.byType(DownloadsScreen))),
        TextDirection.rtl,
      );
      Finder tile(int index) => find.byKey(ValueKey(ids[index]));
      Finder within(int index, Finder child) =>
          find.descendant(of: tile(index), matching: child);
      Finder button(int index, IconData icon) =>
          within(index, find.widgetWithIcon(IconButton, icon));
      for (var i = 0; i < ids.length; i++) {
        expect(tile(i), findsOneWidget);
        expect(Directionality.of(tester.element(tile(i))), TextDirection.ltr);
        expect(tester.getRect(tile(i)).bottom, lessThan(1000));
      }
      final focus = Focus.of(
        tester.element(within(1, find.byIcon(Icons.pause_rounded))),
      );
      focus.requestFocus();
      await tester.pumpAndSettle();
      expect(focus.hasPrimaryFocus, isTrue);

      final frames = <String>[];
      Future<void> capture() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(rootKey),
        );
        frames.add(
          (await tester.runAsync(() async {
            final image = await boundary.toImage();
            final data = (await image.toByteData())!;
            image.dispose();
            return sha256
                .convert(
                  data.buffer.asUint8List(
                    data.offsetInBytes,
                    data.lengthInBytes,
                  ),
                )
                .toString();
          }))!,
        );
      }

      await capture();
      final geometry = [
        for (var i = 0; i < ids.length; i++) tester.getRect(tile(i)),
      ];
      reads.fillRange(0, reads.length, 0);
      // Count the actual mounted metric widgets, not simulated operations.
      // The first OverflowBar holds the byte count and percentage.
      final amountTexts = find.descendant(
        of: within(0, find.byType(OverflowBar)).first,
        matching: find.byType(Text),
      );
      expect(amountTexts, findsNWidgets(2));
      final metricElements = [
        ...amountTexts.evaluate(),
        tester.element(within(0, find.byType(SegmentedDownloadProgress))),
        tester.element(within(0, find.byKey(const ValueKey('download-card-speed')))),
        tester.element(within(0, find.byKey(const ValueKey('download-card-eta')))),
      ];
      final metricBuilds = List<int>.filled(metricElements.length, 0);
      final previousBuildHook = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previousBuildHook?.call(element, builtOnce);
        final index = metricElements.indexOf(element);
        if (index >= 0) metricBuilds[index]++;
      };
      late final List<int> heldBuilds;
      late final List<int> elapsedBuilds;
      try {
        for (var tick = 0; tick < 8; tick++) {
          notifier.publish([row(0, (25 + (tick + 1) * 5) / 100), ...peers]);
          await tester.pump(const Duration(milliseconds: 16));
        }
        heldBuilds = List<int>.of(metricBuilds);
        debugPrint(
          'C24_ACTIVE_TILE_BUILDS hot=${reads[0]} peers=${reads.sublist(1).join(",")}',
        );
        expect(reads, [8, 0, 0, 0]);
        // Rapid progress ticks stay throttled until the 1-second card tick
        // fires, including both localized metric labels.
        expect(within(0, find.text('2×  20%')), findsOneWidget);
        await capture();
        metricBuilds.fillRange(0, metricBuilds.length, 0);
        await tester.pump(const Duration(seconds: 1));
        elapsedBuilds = List<int>.of(metricBuilds);
      } finally {
        debugOnRebuildDirtyWidget = previousBuildHook;
      }
      // Keep the established C24 frame sequence, with a separate held hash
      // for the new paired render measurement.
      final heldFrame = frames.removeLast();
      debugPrint(
        'DOWNLOAD_METRIC_CHILD_BUILDS held=$heldBuilds elapsed=$elapsedBuilds',
      );
      expect(within(0, find.text('2×  65%')), findsOneWidget);
      for (var i = 1; i < ids.length; i++) {
        expect(within(i, find.text('2×  25%')), findsOneWidget);
      }
      expect([
        for (var i = 0; i < ids.length; i++) tester.getRect(tile(i)),
      ], geometry);
      expect(FocusManager.instance.primaryFocus, same(focus));
      await capture();
      debugPrint(
        'DOWNLOAD_METRIC_CHILD_FRAMES=${frames.first},$heldFrame,${frames.last}',
      );
      const baseline = bool.fromEnvironment('DOWNLOAD_METRIC_CHILD_BASELINE');
      expect(
        heldBuilds,
        List<int>.filled(metricElements.length, baseline ? 8 : 0),
      );
      expect(elapsedBuilds, List<int>.filled(metricElements.length, 1));
      expect(heldFrame, frames.first);
      expect(frames.last, isNot(heldFrame));

      // A current connection-count change is not a sampled metric, and
      // must appear immediately without waiting for the next timer tick.
      notifier.publish([row(0, .70, connections: 3), ...peers]);
      await tester.pump();
      expect(within(0, find.text('3×  65%')), findsOneWidget);
      notifier.publish([row(0, .65), ...peers]);
      await tester.pump();
      expect(within(0, find.text('2×  65%')), findsOneWidget);
      expect(FocusManager.instance.primaryFocus, same(focus));

      await tester.tap(button(1, Icons.pause_rounded));
      await tester.pumpAndSettle();
      expect(notifier.pausedIds, [ids[1]]);
      notifier.publish([
        row(0, .65),
        row(1, .75, status: TaskStatus.paused, media: _blackTorch()),
        ...peers.skip(1),
      ]);
      await tester.pumpAndSettle();
      expect(within(1, find.text('Black Torch')), findsOneWidget);
      expect(within(1, find.text('2×  75%')), findsOneWidget);
      await tester.tap(button(1, Icons.play_arrow_rounded));
      await tester.pumpAndSettle();
      expect(notifier.resumedIds, [ids[1]]);
      await capture();

      await tester.longPressAt(
        tester.getTopLeft(tile(1)) + const Offset(36, 36),
      );
      await tester.pumpAndSettle();
      expect(
        within(1, find.byIcon(Icons.check_circle_rounded)),
        findsOneWidget,
      );
      expect(
        within(2, find.byIcon(Icons.radio_button_unchecked_rounded)),
        findsOneWidget,
      );
      expect(button(2, Icons.pause_rounded), findsNothing);
      await capture();
      tester.view.physicalSize = const Size(360, 1000);
      await tester.pumpAndSettle();
      expect(tester.getSize(tile(1)).width, lessThan(geometry[1].width));
      expect(
        within(1, find.byIcon(Icons.check_circle_rounded)),
        findsOneWidget,
      );
      await tester.tapAt(tester.getTopLeft(tile(1)) + const Offset(36, 36));
      await tester.pumpAndSettle();
      expect(button(2, Icons.pause_rounded), findsOneWidget);
      await capture();
      expect(tester.takeException(), isNull);
      debugPrint('C24_ACTIVE_TILE_FRAMES=${frames.join(",")}');
    },
  );

  testWidgets('Downloads route keeps v2 variants and live controls in order', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _prepareArtworkStorage(tester);
    DownloadItem row(String id, TaskStatus status, double progress) =>
        DownloadItem(
          task: _task(taskId: id, filename: 'fixture-$id.mp4'),
          status: status,
          progress: progress,
          item: _blackTorch(),
          episode: _episode9(),
          timestamp: 17,
          logicalId: 'logical-$id',
          activeConnections: 2,
        );
    final first = row('first-v2', TaskStatus.running, .40);
    final second = row('second-v2', TaskStatus.enqueued, .20);
    final archived = row('completed-v2', TaskStatus.complete, 1);
    final notifier = _StubDownloadsNotifier([first, second, archived]);
    await tester.pumpWidget(
      _downloadsApp(
        [],
        notifier: notifier,
        progressData: const {},
        openDownloadsScreen: true,
      ),
    );
    await tester.pumpAndSettle();
    final firstCard = find.byKey(const ValueKey('first-v2'));
    final secondCard = find.byKey(const ValueKey('second-v2'));
    expect(firstCard, findsOneWidget);
    expect(secondCard, findsOneWidget);
    expect(
      tester.getCenter(firstCard).dy,
      lessThan(tester.getCenter(secondCard).dy),
    );
    await tester.tap(find.byKey(const ValueKey('downloads-pause-resume-all')));
    await tester.pumpAndSettle();
    expect(notifier.pausedIds, ['first-v2', 'second-v2']);

    final paused = row('first-v2', TaskStatus.paused, .75);
    notifier.publish([
      paused,
      row('second-v2', TaskStatus.running, .50),
      archived,
    ]);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: firstCard, matching: find.text('2×  75%')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: secondCard, matching: find.text('2×  50%')),
      findsOneWidget,
    );
    final resume = find.descendant(
      of: firstCard,
      matching: find.widgetWithIcon(IconButton, Icons.play_arrow_rounded),
    );
    expect(resume, findsOneWidget);
    await tester.tap(resume);
    await tester.pumpAndSettle();
    expect(notifier.resumedIds, ['first-v2']);

    notifier.publish([
      paused,
      row('second-v2', TaskStatus.complete, 1),
      archived,
    ]);
    await tester.pumpAndSettle();
    expect(firstCard, findsOneWidget);
    expect(secondCard, findsNothing);
    await tester.tap(find.text('المكتملة'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Black Torch'));
    await tester.pumpAndSettle();
    await _awaitArtworkLookups(tester);
    expect(secondCard, findsOneWidget);
    expect(find.byKey(const ValueKey('completed-v2')), findsOneWidget);
    expect(firstCard, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Downloads default progress ticks preserve grouped artwork and avoid rebuilding history',
    (tester) async {
      tester.view.physicalSize = const Size(430, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _prepareArtworkStorage(tester);

      final previousCache = CachedNetworkImageProvider.defaultCacheManager;
      final remoteArt = _NoRemoteArtwork();
      CachedNetworkImageProvider.defaultCacheManager = remoteArt;
      addTearDown(() {
        CachedNetworkImageProvider.defaultCacheManager = previousCache;
      });

      const logical = 'browse-progress';
      const posterUrl = 'https://example.invalid/archived-poster.png';
      const savedId = 'browse-archive-0';
      final folder = Directory(
        p.join(
          _artworkFixtureRoot.path,
          'download_artwork_v2',
          sha256.convert(utf8.encode(savedId)).toString(),
        ),
      );
      final saved = File(p.join(folder.path, 'poster.img'));
      await tester.runAsync(() async {
        await folder.create(recursive: true);
        final pictureRecorder = ui.PictureRecorder();
        ui.Canvas(pictureRecorder)
            .drawColor(const Color(0xff146c9a), ui.BlendMode.src);
        final picture = pictureRecorder.endRecording();
        final image = await picture.toImage(160, 240);
        picture.dispose();
        final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        image.dispose();
        await saved.writeAsBytes(
          png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
        );
      });

      final reads = _BrowseReads();
      final manager = DownloadManagerV2(
        store: InMemoryLogicalDownloadStoreV2(),
        gateway: _UnusedDownloader(),
        sourceResolver: StaticSourceResolverV2(),
      );
      addTearDown(manager.dispose);
      final series = _MeasuredSeries(reads, posterUrl);
      _MeasuredDownload active(
        double progress, {
        TaskStatus status = TaskStatus.running,
      }) => _MeasuredDownload(
        task: _task(taskId: 'browse-live', filename: 'live.mp4'),
        status: status,
        progress: progress,
        item: _blackTorch(),
        timestamp: 1500,
        logicalId: logical,
        reads: reads,
      );
      final archive = List<_MeasuredDownload>.generate(
        1200,
        (i) => _MeasuredDownload(
          task: _task(taskId: 'browse-done-$i', filename: 'archive-$i.mp4'),
          status: TaskStatus.complete,
          progress: 1,
          item: series,
          timestamp: 1400 - i,
          logicalId: 'browse-archive-$i',
          reads: reads,
        ),
      );
      final notifier = _StubDownloadsNotifier([active(.02), ...archive]);
      await tester.pumpWidget(
        _downloadsApp(
          [],
          notifier: notifier,
          manager: manager,
          openDownloadsScreen: true,
        ),
      );
      await tester.pumpAndSettle();
      final live = find.byKey(const ValueKey('browse-live'));
      final retainedNetwork = find.byWidgetPredicate(
        (widget) => _downloadPosterLeafUrl(widget) == posterUrl,
      );

      expect(
        find.descendant(of: live, matching: find.byType(OctoImage)),
        findsNothing,
        reason: 'a download without a poster must not query an empty URL',
      );
      expect(
        find.descendant(of: live, matching: find.byIcon(Icons.movie_outlined)),
        findsOneWidget,
      );
      reads.clear();
      for (var i = 0; i < 16; i++) {
        notifier.publish([
          active(
            (i + 1) / 20,
            status: i == 15 ? TaskStatus.paused : TaskStatus.running,
          ),
          ...archive,
        ]);
        await tester.pump(const Duration(milliseconds: 16));
      }
      final activeReads = reads.logical;
      expect(
        find.descendant(of: live, matching: find.text('0×  80%')),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(
          of: live,
          matching: find.widgetWithIcon(IconButton, Icons.play_arrow_rounded),
        ),
      );
      await tester.pumpAndSettle();
      expect(notifier.resumedIds, ['browse-live']);

      // The live row's status comes from the actual progress projection.
      notifier.publish([active(.8, status: TaskStatus.failed), ...archive]);
      await tester.pumpAndSettle();
      final retry = find.descendant(
        of: live,
        matching: find.widgetWithIcon(IconButton, Icons.refresh_rounded),
      );
      expect(retry, findsOneWidget);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(notifier.retriedIds, ['browse-live']);

      final findArtwork = find.byWidgetPredicate((widget) {
        if (widget is! Image) return false;
        final provider = widget.image;
        final source = provider is ResizeImage
            ? provider.imageProvider
            : provider;
        return source is FileImage && source.file.path == saved.path;
      }, skipOffstage: false);
      await tester.tap(find.text('المكتملة'));
      // Enter the adjacent page, then let its real disk lookup complete
      // before advancing the synthetic clock past the 60ms slow-I/O fallback.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await _pumpEpisodeArtRealTime(
        tester,
        () => findArtwork.evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      expect(findArtwork, findsOneWidget);
      for (
        var i = 0;
        i < 60 &&
            find
                .descendant(
                  of: findArtwork,
                  matching: find.byWidgetPredicate(
                    (w) => w is RawImage && w.image != null,
                  ),
                )
                .evaluate()
                .isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      final raw = find.descendant(
        of: findArtwork,
        matching: find.byWidgetPredicate(
          (w) => w is RawImage && w.image != null,
        ),
      );
      final before = tester.widget<RawImage>(raw).image!;
      final pixels = (await tester.runAsync(before.toByteData))!;
      expect(pixels.getUint32(0), 0x146c9aff);
      expect(retainedNetwork, findsNothing);

      reads.clear();
      for (var i = 0; i < 16; i++) {
        notifier.publish([active((i + 1) / 20), ...archive]);
        await tester.pump(const Duration(milliseconds: 16));
      }
      final completedLogicalReads = reads.logical;
      final groupedUrlReads = reads.mediaUrl;
      expect(find.text('Archived series'), findsOneWidget);
      expect(tester.widget<RawImage>(raw).image, same(before));
      expect(retainedNetwork, findsNothing);
      expect(tester.takeException(), isNull);
      // Active tiles still use the shared progress projection. The ordinary
      // Completed frame does not touch that full map or regroup visible rows.
      expect(activeReads, lessThan(30000));
      expect(completedLogicalReads, lessThan(80));
      expect(groupedUrlReads, 0);
      // A genuinely changed completed row with the same IDs must not keep
      // stale metadata. Keep all rows on the same group identity, but update
      // the first (cover) record used to represent it on screen.
      notifier.publish([
        active(.8),
        _MeasuredDownload(
          task: archive.first.task,
          status: TaskStatus.complete,
          progress: 1,
          item: _MeasuredSeries(
            reads,
            posterUrl,
            title: 'Updated archive title',
          ),
          timestamp: archive.first.timestamp,
          logicalId: savedId,
          reads: reads,
        ),
        ...archive.skip(1),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('Updated archive title'), findsOneWidget);
      expect(find.text('Archived series'), findsNothing);
      expect(tester.widget<RawImage>(raw).image, same(before));
      expect(retainedNetwork, findsNothing);
      expect(
        remoteArt.urls,
        isEmpty,
        reason: 'fast retained artwork must never start a remote cache read',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('Downloads resets structural reuse for duplicates and legacy', (
    tester,
  ) async {
    final a = _item(
      taskId: 'cache-first',
      timestamp: 1,
      logicalId: 'cache-one',
      status: TaskStatus.running,
    );
    DownloadItem sibling(String? logical, TaskStatus status) => _item(
      taskId: 'cache-second',
      timestamp: 2,
      logicalId: logical,
      status: status,
    );
    final notifier = _StubDownloadsNotifier([
      a,
      sibling('cache-two', TaskStatus.paused),
    ]);
    await tester.pumpWidget(
      _downloadsApp(
        [],
        notifier: notifier,
        progressData: const {},
        openDownloadsScreen: true,
      ),
    );
    await tester.pumpAndSettle();
    final first = find.byKey(const ValueKey('cache-first'));
    final second = find.byKey(const ValueKey('cache-second'));
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    notifier.publish([a, sibling('cache-one', TaskStatus.paused)]);
    await tester.pumpAndSettle();
    expect(first, findsOneWidget);
    expect(second, findsNothing);
    notifier.publish([a, sibling(null, TaskStatus.paused)]);
    await tester.pumpAndSettle();
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    // Legacy rows without logical IDs use the original URL/file graph.
    final legacyFirst = _item(
      taskId: 'cache-first',
      timestamp: 1,
      status: TaskStatus.paused,
    );
    notifier.publish([legacyFirst, sibling(null, TaskStatus.failed)]);
    await tester.pumpAndSettle();
    expect(first, findsOneWidget);
    expect(second, findsNothing);
    notifier.publish([legacyFirst, sibling(null, TaskStatus.running)]);
    await tester.pumpAndSettle();
    expect(first, findsNothing);
    expect(second, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Downloads route cancels only the selected same-URL variant', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final first = _item(
      taskId: 'selected-v2',
      timestamp: 7,
      status: TaskStatus.running,
      logicalId: 'variant-one',
    );
    final sibling = _item(
      taskId: 'sibling-v2',
      timestamp: 9,
      status: TaskStatus.running,
      logicalId: 'variant-two',
    );
    final notifier = _StubDownloadsNotifier(
      [first, sibling],
      remainingIdsAfterRemove: {'sibling-v2'},
    );
    await tester.pumpWidget(
      _downloadsApp(
        [],
        notifier: notifier,
        progressData: const {},
        openDownloadsScreen: true,
      ),
    );
    await tester.pumpAndSettle();
    final selected = find.byKey(const ValueKey('selected-v2'));
    final other = find.byKey(const ValueKey('sibling-v2'));
    expect(selected, findsOneWidget);
    expect(other, findsOneWidget);
    await tester.longPress(selected);
    await tester.pumpAndSettle();
    expect(find.text('1 محدد'), findsOneWidget);
    final l10n = AppLocalizations.of(
      tester.element(find.byType(DownloadsScreen)),
    )!;
    await tester.tap(find.widgetWithText(FilledButton, l10n.delete));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, l10n.delete).last);
    await tester.pumpAndSettle();
    expect(notifier.removedBatches, [
      <String>['selected-v2'],
    ]);
    expect(selected, findsNothing);
    expect(other, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'connection badge follows active count instead of selected ceiling',
    (tester) async {
      DownloadItem row(int count) => _item(
        taskId: 'live-count',
        timestamp: 1,
        status: TaskStatus.running,
        activeConnections: count,
        parallelChunks: 16,
      );
      final notifier = _StubDownloadsNotifier([row(8)]);
      await tester.pumpWidget(_downloadsApp([], notifier: notifier));
      await tester.pumpAndSettle();
      expect(find.text('8×  40%'), findsOneWidget);
      expect(find.text('16×  40%'), findsNothing);
      for (final count in [4, 1, 0]) {
        notifier.publish([row(count)]);
        await tester.pump(const Duration(seconds: 2));
        expect(find.text('$count×  40%'), findsOneWidget);
      }
    },
  );

  testWidgets('global pause controls all active rows in queue order', (
    tester,
  ) async {
    final notifier = _StubDownloadsNotifier([
      _item(taskId: 'first', timestamp: 1, status: TaskStatus.running),
      _itemTen(taskId: 'second', timestamp: 2, status: TaskStatus.enqueued),
    ]);
    await tester.pumpWidget(_downloadsApp([], notifier: notifier));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('downloads-pause-resume-all')));
    await tester.pumpAndSettle();
    expect(notifier.pausedIds, ['first', 'second']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('global resume is shown when every active download is paused', (
    tester,
  ) async {
    final notifier = _StubDownloadsNotifier([
      _item(taskId: 'a', timestamp: 1, status: TaskStatus.paused),
      _itemTen(taskId: 'b', timestamp: 2, status: TaskStatus.paused),
    ]);
    await tester.pumpWidget(_downloadsApp([], notifier: notifier));
    await tester.pumpAndSettle();

    expect(find.text('إكمال الكل'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('downloads-pause-resume-all')));
    await tester.pumpAndSettle();
    expect(notifier.resumedIds, ['a', 'b']);
  });

  testWidgets('global resume ignores failed rows when paused rows remain', (
    tester,
  ) async {
    final notifier = _StubDownloadsNotifier([
      _item(taskId: 'paused', timestamp: 1, status: TaskStatus.paused),
      _itemTen(taskId: 'failed', timestamp: 2, status: TaskStatus.failed),
    ]);
    await tester.pumpWidget(_downloadsApp([], notifier: notifier));
    await tester.pumpAndSettle();

    expect(find.text('إكمال الكل'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('downloads-pause-resume-all')));
    await tester.pumpAndSettle();

    expect(notifier.resumedIds, ['paused']);
    expect(notifier.retriedIds, isEmpty);
  });

  testWidgets(
    'long press selects active rows and bulk delete targets only those rows',
    (tester) async {
      final notifier = _StubDownloadsNotifier([
        _item(taskId: 'a', timestamp: 1, status: TaskStatus.running),
        _itemTen(taskId: 'b', timestamp: 2, status: TaskStatus.running),
      ]);
      await tester.pumpWidget(_downloadsApp([], notifier: notifier));
      await tester.pumpAndSettle();

      await tester.longPress(find.text('الحلقة 9').first);
      await tester.pumpAndSettle();
      expect(find.text('1 محدد'), findsOneWidget);
      expect(find.byType(Checkbox), findsNothing);
      expect(find.byIcon(Icons.check_circle_rounded), findsWidgets);
      await tester.tap(find.widgetWithText(FilledButton, 'حذف'));
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byType(DownloadsTab)),
      )!;
      await tester.tap(find.widgetWithText(FilledButton, l10n.delete).last);
      await tester.pumpAndSettle();
      expect(notifier.removedBatches, [
        <String>['a'],
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('partial bulk delete drops selection for rows already deleted', (
    tester,
  ) async {
    final first = _item(
      taskId: 'deleted',
      timestamp: 1,
      status: TaskStatus.running,
    );
    final second = _itemTen(
      taskId: 'failed-delete',
      timestamp: 2,
      status: TaskStatus.running,
    );
    final notifier = _StubDownloadsNotifier(
      [first, second],
      removeResult: false,
      remainingIdsAfterRemove: {'failed-delete'},
    );
    await tester.pumpWidget(_downloadsApp([], notifier: notifier));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('الحلقة 9').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('الحلقة 10'));
    await tester.pumpAndSettle();
    expect(find.text('2 محدد'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'حذف'));
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(
      tester.element(find.byType(DownloadsTab)),
    )!;
    await tester.tap(find.widgetWithText(FilledButton, l10n.delete).last);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('deleted')), findsNothing);
    expect(find.byKey(const ValueKey('failed-delete')), findsOneWidget);
    expect(find.text('1 محدد'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('failed-delete')),
        matching: find.byIcon(Icons.check_circle_rounded),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('failed-delete')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('downloads-selection-bar')), findsNothing);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('selection bar can select every row in the active tab', (
    tester,
  ) async {
    final notifier = _StubDownloadsNotifier([
      _item(taskId: 'a', timestamp: 1, status: TaskStatus.running),
      _itemTen(taskId: 'b', timestamp: 2, status: TaskStatus.paused),
      _item(taskId: 'done', timestamp: 3, status: TaskStatus.complete),
    ]);
    await tester.pumpWidget(_downloadsApp([], notifier: notifier));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('الحلقة 9').first);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('downloads-selection-bar')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('downloads-select-all')));
    await tester.pumpAndSettle();

    expect(find.text('2 محدد'), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    for (final id in ['a', 'b']) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey(id)),
          matching: find.byIcon(Icons.check_circle_rounded),
        ),
        findsOneWidget,
      );
    }
  });

  testWidgets(
    'active selection keeps card and poster aligned and tints the card',
    (tester) async {
      final notifier = _StubDownloadsNotifier([
        _item(taskId: 'a', timestamp: 1, status: TaskStatus.running),
        _itemTen(taskId: 'b', timestamp: 2, status: TaskStatus.paused),
      ]);
      await tester.pumpWidget(
        _downloadsApp([], notifier: notifier, previewTheme: true),
      );
      await tester.pumpAndSettle();

      final first = find.byKey(const ValueKey('a'));
      final poster = find.descendant(
        of: first,
        matching: find.widgetWithIcon(ClipRRect, Icons.movie_outlined),
      );
      expect(poster, findsOneWidget);
      final cardBefore = tester.getRect(first);
      final posterBefore = tester.getRect(poster);
      expect(posterBefore.size, const Size(80, 120));
      final deleteAll = tester.widget<FilledButton>(
        find.byKey(const ValueKey('downloads-delete-all')),
      );
      expect(
        deleteAll.style!.backgroundColor!.resolve({}),
        Colors.red.shade700,
      );
      expect(
        deleteAll.style!.backgroundColor!.resolve({WidgetState.disabled}),
        Colors.red.shade700,
      );

      await tester.longPress(first);
      await tester.pumpAndSettle();
      expect(tester.getRect(first).left, cardBefore.left);
      expect(tester.getRect(first).width, cardBefore.width);
      expect(tester.getRect(poster).left, posterBefore.left);
      expect(find.byType(Checkbox), findsNothing);
      expect(
        find.descendant(
          of: first,
          matching: find.byIcon(Icons.check_circle_rounded),
        ),
        findsOneWidget,
      );
      final card = tester.widget<Card>(
        find.descendant(of: first, matching: find.byType(Card)),
      );
      final border = (card.shape! as RoundedRectangleBorder).side;
      final primary = Theme.of(tester.element(first)).colorScheme.primary;
      expect(border.color, primary);
      expect(border.width, 2);
      expect(card.color, primary.withValues(alpha: 0.24));
      final deleteSelected = tester.widget<FilledButton>(
        find.descendant(
          of: find.byKey(const ValueKey('downloads-selection-bar')),
          matching: find.widgetWithText(FilledButton, 'حذف'),
        ),
      );
      expect(
        deleteSelected.style!.backgroundColor!.resolve({}),
        Colors.red.shade700,
      );
      expect(
        deleteSelected.style!.backgroundColor!.resolve({WidgetState.disabled}),
        Colors.red.shade700,
      );
    },
  );

  testWidgets(
    'completed Downloads keeps long Arabic episode labels clear of delete',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.4;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _prepareArtworkStorage(tester);

      await tester.runAsync(() async {
        await TestFonts.loadFamily(AppTheme.appFontFamily, [
          for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
            'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
        ]);
      });
      final media = MultimediaItem(
        title: 'رحلة إلى البحر',
        url: 'https://animewitcher.test/sea',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
      );
      final items = [
        for (final (number, title) in [
          (12, 'رحيل السفينة'),
          (13, 'إلى الشاطئ'),
          (14, 'العودة إلى الوطن'),
        ])
          _item(
            taskId: 'sea-$number',
            timestamp: number,
            filename: '$number.mp4',
            metaData: '${media.url}/$number',
            media: media,
            episode: Episode(
              name: title,
              url: '${media.url}/$number',
              episode: number,
              serverName: number == 14
                  ? 'الحلقة 14 والأخيرة'
                  : 'الحلقة $number',
              isFiller: number == 13,
            ),
          ),
      ];
      if (debugShotDirectory() != null) {
        // Only for the optional walkthrough: stand in for retained episode art
        // with the app's own image assets. No provider or network is consulted.
        await tester.runAsync(() async {
          for (final (index, item) in items.indexed) {
            final art = File(
              index.isEven
                  ? 'assets/images/anime4k_sample.jpg'
                  : 'assets/images/subtitles_preview_background.jpg',
            );
            final dest = (await downloadedEpisodeArtworkFile(item.id))!;
            await dest.parent.create(recursive: true);
            await art.copy(dest.path);
            final folder = Directory(
              p.join(
                _artworkFixtureRoot.path,
                'download_artwork_v2',
                sha256.convert(utf8.encode(item.id)).toString(),
              ),
            );
            await folder.create(recursive: true);
            await art.copy(p.join(folder.path, 'poster.img'));
          }
        });
      }
      // Use the ordinary Downloads route and open the saved series; no online
      // service, media permission, or playback engine is needed for this layout.
      await tester.pumpWidget(
        RepaintBoundary(
          key: const ValueKey('downloads-tab-root'),
          child: _downloadsApp(
            items,
            openDownloadsScreen: true,
            theme: AppTheme.createDarkTheme(null),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('المكتملة'));
      await tester.pumpAndSettle();
      await _awaitArtworkLookups(tester);
      await tester.tap(find.text(media.title));
      await tester.pumpAndSettle();
      await _awaitArtworkLookups(tester);
      if (debugShotDirectory() != null) {
        final thumbnails = find.descendant(
          of: find.byType(CompletedDownloadEpisodeCard),
          matching: find.byType(RawImage),
        );
        await _pumpEpisodeArtRealTime(tester, () {
          final visible = tester.widgetList<RawImage>(thumbnails);
          return visible.length == items.length &&
              visible.every((image) => image.image != null);
        });
      }
      await _captureSelectionPreview(tester, 'downloads-readable-ar');
      expect(find.byTooltip('حذف تنزيلات ${media.title}'), findsOneWidget);
      final title = tester.renderObject<RenderParagraph>(
        find.text(media.title),
      );
      expect(title.didExceedMaxLines, isFalse);
      expect(tester.takeException(), isNull);
      for (final (id, label) in [
        ('sea-13', 'فلر'),
        ('sea-14', 'الحلقة 14 والأخيرة'),
      ]) {
        final card = find.byKey(ValueKey(id));
        final text = find.descendant(of: card, matching: find.text(label));
        final delete = find.descendant(
          of: card,
          matching: find.byTooltip('حذف الحلقة'),
        );
        expect(
          tester.getRect(text).left,
          greaterThan(tester.getRect(delete).right),
        );
        final thumbnail = find.descendant(
          of: card,
          matching: find.byType(AspectRatio),
        );
        expect(
          tester.getRect(text).right,
          lessThan(tester.getRect(thumbnail).left),
        );
      }
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('sea-14')),
          matching: find.byTooltip('حذف الحلقة'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
    },
  );

  testWidgets('completed episode selection keeps its width and highlights it', (
    tester,
  ) async {
    await _prepareArtworkStorage(tester);
    final notifier = _StubDownloadsNotifier([
      _item(taskId: 'ep9', timestamp: 1, status: TaskStatus.complete),
      _itemTen(taskId: 'ep10', timestamp: 2, status: TaskStatus.complete),
    ]);
    await tester.pumpWidget(
      _downloadsApp([], notifier: notifier, previewTheme: true),
    );
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(
      tester.element(find.byType(DownloadsTab)),
    )!;
    await tester.tap(find.text(l10n.downloadsTabCompleted));
    await tester.pumpAndSettle();
    await _awaitArtworkLookups(tester);
    await tester.tap(find.text('Black Torch'));
    await tester.pumpAndSettle();

    final episode = find.byKey(const ValueKey('ep9'));
    final episodeBefore = tester.getRect(episode);
    await tester.longPress(find.text('الحلقة 9'));
    await tester.pumpAndSettle();
    expect(tester.getRect(episode).left, episodeBefore.left);
    expect(tester.getRect(episode).width, episodeBefore.width);
    expect(find.byType(Checkbox), findsNothing);
    expect(
      find.descendant(
        of: episode,
        matching: find.byIcon(Icons.check_circle_rounded),
      ),
      findsOneWidget,
    );
    final decoration =
        tester
                .widget<AnimatedContainer>(
                  find
                      .descendant(
                        of: episode,
                        matching: find.byType(AnimatedContainer),
                      )
                      .first,
                )
                .decoration!
            as BoxDecoration;
    final primary = Theme.of(tester.element(episode)).colorScheme.primary;
    expect(decoration.color, primary.withValues(alpha: 0.24));
    expect(decoration.border!.top.color, primary);
  });

  testWidgets('selection ends when the selected row leaves the current tab', (
    tester,
  ) async {
    final notifier = _StubDownloadsNotifier([
      _item(taskId: 'moving', timestamp: 1, status: TaskStatus.running),
      _itemTen(taskId: 'remaining', timestamp: 2, status: TaskStatus.running),
    ]);
    await tester.pumpWidget(_downloadsApp([], notifier: notifier));
    await tester.pumpAndSettle();

    await tester.longPress(find.byKey(const ValueKey('moving')));
    await tester.pumpAndSettle();
    expect(find.text('1 محدد'), findsOneWidget);

    notifier.publish([
      _item(taskId: 'moving', timestamp: 1, status: TaskStatus.complete),
      _itemTen(taskId: 'remaining', timestamp: 2, status: TaskStatus.running),
    ]);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('downloads-selection-bar')), findsNothing);
    expect(find.byKey(const ValueKey('remaining')), findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.byKey(const ValueKey('downloads-delete-all')), findsOneWidget);
  });

  testWidgets('mixed selection pauses running and resumes paused only', (
    tester,
  ) async {
    final notifier = _StubDownloadsNotifier([
      _item(taskId: 'running', timestamp: 1, status: TaskStatus.running),
      _itemTen(taskId: 'paused', timestamp: 2, status: TaskStatus.paused),
      _item(
        taskId: 'failed',
        timestamp: 3,
        status: TaskStatus.failed,
        metaData: 'https://animewitcher.test/black-torch/11',
        episode: Episode(
          name: 'الحلقة 11',
          url: 'https://animewitcher.test/black-torch/11',
          episode: 11,
          serverName: 'الحلقة 11',
        ),
      ),
    ]);
    await tester.pumpWidget(_downloadsApp([], notifier: notifier));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('الحلقة 9').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('الحلقة 10'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('الحلقة 11'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('الحلقة 11'));
    await tester.pumpAndSettle();
    expect(find.text('3 محدد'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'إكمال'));
    await tester.pumpAndSettle();
    expect(notifier.resumedIds, ['paused']);
    expect(notifier.retriedIds, isEmpty);

    await tester.tap(find.widgetWithText(FilledButton, 'إيقاف'));
    await tester.pumpAndSettle();
    expect(notifier.pausedIds, ['running']);
  });

  testWidgets('completed group allows selecting one episode only', (
    tester,
  ) async {
    await _prepareArtworkStorage(tester);
    final notifier = _StubDownloadsNotifier([
      _item(taskId: 'ep9', timestamp: 1, status: TaskStatus.complete),
      _itemTen(taskId: 'ep10', timestamp: 2, status: TaskStatus.complete),
    ]);
    await tester.pumpWidget(_downloadsApp([], notifier: notifier));
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(
      tester.element(find.byType(DownloadsTab)),
    )!;
    await tester.tap(find.text(l10n.downloadsTabCompleted));
    await tester.pumpAndSettle();
    await _awaitArtworkLookups(tester);
    await tester.tap(find.text('Black Torch'));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('الحلقة 9'));
    await tester.pumpAndSettle();
    expect(find.text('1 محدد'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'حذف'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, l10n.delete).last);
    await tester.pumpAndSettle();
    expect(notifier.removedBatches, [
      <String>['ep9'],
    ]);
  });

  for (final completed in [false, true]) {
    testWidgets('selection covers taskbar (completed: $completed)', (
      tester,
    ) async {
      await _prepareArtworkStorage(tester);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _downloadsApp([
          _item(
            taskId: 'selected',
            timestamp: 1,
            status: completed ? TaskStatus.complete : TaskStatus.running,
          ),
        ], withTaskbar: true),
      );
      await tester.pumpAndSettle();
      if (completed) {
        final l10n = AppLocalizations.of(
          tester.element(find.byType(DownloadsTab)),
        )!;
        await tester.tap(find.text(l10n.downloadsTabCompleted));
        await tester.pumpAndSettle();
      }
      await _awaitArtworkLookups(tester);
      await tester.longPress(find.text('Black Torch'));
      await tester.pumpAndSettle();
      final bar = find.byKey(const ValueKey('downloads-selection-bar'));
      expect(tester.getBottomRight(bar).dy, greaterThan(830));
      expect(tester.getTopLeft(bar).dy, lessThan(764));
      await tester.tap(find.byKey(const ValueKey('downloads-clear-selection')));
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
    });
  }

  testWidgets('completed selection bar is bottom aligned and delete only', (
    tester,
  ) async {
    await _prepareArtworkStorage(tester);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final notifier = _StubDownloadsNotifier([
      _item(taskId: 'a', timestamp: 1, status: TaskStatus.complete),
      _itemTen(taskId: 'b', timestamp: 2, status: TaskStatus.complete),
    ]);
    await tester.pumpWidget(
      _downloadsApp([], notifier: notifier, previewTheme: true),
    );
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(
      tester.element(find.byType(DownloadsTab)),
    )!;
    await tester.tap(find.text(l10n.downloadsTabCompleted));
    await tester.pumpAndSettle();
    await _awaitArtworkLookups(tester);

    await tester.longPress(find.text('Black Torch'));
    await tester.pumpAndSettle();
    final bar = find.byKey(const ValueKey('downloads-selection-bar'));
    expect(bar, findsOneWidget);
    expect(tester.getBottomRight(bar).dy, greaterThan(760));
    expect(
      find.descendant(of: bar, matching: find.byIcon(Icons.pause_rounded)),
      findsNothing,
    );
    expect(
      find.descendant(of: bar, matching: find.byIcon(Icons.play_arrow_rounded)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: bar,
        matching: find.byKey(const ValueKey('downloads-select-all')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: bar,
        matching: find.byIcon(Icons.delete_outline_rounded),
      ),
      findsOneWidget,
    );
    final deleteButton = find.descendant(
      of: bar,
      matching: find.widgetWithText(FilledButton, l10n.delete),
    );
    final selectAll = find.byKey(const ValueKey('downloads-select-all'));
    expect(tester.getSize(deleteButton).width, greaterThan(200));
    final completedDelete = tester.widget<FilledButton>(deleteButton);
    expect(
      completedDelete.style!.backgroundColor!.resolve({}),
      Colors.red.shade700,
    );
    expect(
      tester.getCenter(selectAll).dx,
      lessThan(tester.getCenter(deleteButton).dx),
    );
    await _captureSelectionPreview(tester, 'completed_selection_new');
  });

  testWidgets('wrapped selection bar never covers the final active row', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    DownloadItem activeItem(
      String id,
      int episodeNumber, {
      TaskStatus status = TaskStatus.running,
    }) => _item(
      taskId: id,
      timestamp: episodeNumber,
      status: status,
      metaData: 'https://animewitcher.test/black-torch/$episodeNumber',
      episode: Episode(
        name: 'الحلقة $episodeNumber',
        url: 'https://animewitcher.test/black-torch/$episodeNumber',
        episode: episodeNumber,
        serverName: 'الحلقة $episodeNumber',
      ),
    );
    final notifier = _StubDownloadsNotifier([
      activeItem('first', 1),
      activeItem('paused', 2, status: TaskStatus.paused),
      activeItem('three', 3),
      activeItem('four', 4),
      activeItem('five', 5),
      activeItem('last', 6),
    ]);
    await tester.pumpWidget(
      _downloadsApp([], notifier: notifier, previewTheme: true),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.byKey(const ValueKey('first')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('downloads-select-all')));
    await tester.pumpAndSettle();

    final bar = find.byKey(const ValueKey('downloads-selection-bar'));
    expect(bar, findsOneWidget);
    expect(
      find.descendant(of: bar, matching: find.byIcon(Icons.pause_rounded)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: bar, matching: find.byIcon(Icons.play_arrow_rounded)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: bar,
        matching: find.byIcon(Icons.delete_outline_rounded),
      ),
      findsOneWidget,
    );
    final delete = tester.getRect(
      find.descendant(
        of: bar,
        matching: find.widgetWithText(FilledButton, 'حذف'),
      ),
    );
    final pause = tester.getRect(
      find.descendant(
        of: bar,
        matching: find.widgetWithText(FilledButton, 'إيقاف'),
      ),
    );
    final resume = tester.getRect(
      find.descendant(
        of: bar,
        matching: find.widgetWithText(FilledButton, 'إكمال'),
      ),
    );
    final selectAll = tester.getRect(
      find.byKey(const ValueKey('downloads-select-all')),
    );
    expect(delete.center.dy, closeTo(pause.center.dy, 1));
    expect(pause.center.dy, closeTo(resume.center.dy, 1));
    expect(delete.width, closeTo(pause.width, 1));
    expect(pause.width, closeTo(resume.width, 1));
    expect(selectAll.right, lessThan(resume.left));
    await _captureSelectionPreview(tester, 'active_selection_new');

    await tester.drag(find.byType(ListView).first, const Offset(0, -2000));
    await tester.pumpAndSettle();

    final last = find.byKey(const ValueKey('last'));
    expect(last, findsOneWidget);
    expect(
      tester.getBottomRight(last).dy,
      lessThanOrEqualTo(tester.getTopLeft(bar).dy),
    );
  });

  testWidgets('delete all only targets the active tab', (tester) async {
    final notifier = _StubDownloadsNotifier([
      _item(taskId: 'a', timestamp: 1, status: TaskStatus.running),
      _itemTen(taskId: 'b', timestamp: 2, status: TaskStatus.complete),
    ]);
    await tester.pumpWidget(_downloadsApp([], notifier: notifier));
    await tester.pumpAndSettle();
    for (final key in ['downloads-delete-all', 'downloads-pause-resume-all']) {
      expect(
        find.ancestor(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(TabBarView),
        ),
        findsOneWidget,
      );
    }
    await tester.tap(find.byKey(const ValueKey('downloads-delete-all')));
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(
      tester.element(find.byType(DownloadsTab)),
    )!;
    await tester.tap(find.widgetWithText(FilledButton, l10n.delete));
    await tester.pumpAndSettle();
    expect(notifier.removedBatches.single, ['a']);
  });

  testWidgets('completed tab has no delete all and selection deletes items', (
    tester,
  ) async {
    await _prepareArtworkStorage(tester);
    final notifier = _StubDownloadsNotifier([
      _item(taskId: 'a', timestamp: 1, status: TaskStatus.running),
      _itemTen(taskId: 'b', timestamp: 2, status: TaskStatus.complete),
    ]);
    await tester.pumpWidget(_downloadsApp([], notifier: notifier));
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(
      tester.element(find.byType(DownloadsTab)),
    )!;

    await tester.tap(find.text(l10n.downloadsTabCompleted));
    await tester.pumpAndSettle();
    await _awaitArtworkLookups(tester);
    expect(find.byKey(const ValueKey('downloads-delete-all')), findsNothing);
    await tester.longPress(find.text('Black Torch'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('downloads-selection-bar')),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(FilledButton, l10n.delete));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, l10n.delete).last);
    await tester.pumpAndSettle();
    expect(notifier.removedBatches.single, ['b']);
  });

  testWidgets('pause failure is shown and the button is usable again', (
    tester,
  ) async {
    final notifications = NotificationService();
    addTearDown(notifications.dispose);
    final notifier = _StubDownloadsNotifier(
      [_item(taskId: 'running-v2', timestamp: 1, status: TaskStatus.running)],
      pauseAction: () async =>
          throw StateError('pause acknowledgement timed out'),
    );
    await tester.pumpWidget(
      _downloadsApp([], notifier: notifier, notificationService: notifications),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithIcon(IconButton, Icons.pause_rounded));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(
      notifications.toasts.single.message,
      'pause acknowledgement timed out',
    );
    expect(
      tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.pause_rounded),
          )
          .onPressed,
      isNotNull,
    );
    await tester.tap(find.widgetWithIcon(IconButton, Icons.pause_rounded));
    await tester.pump();
    expect(notifier.pauseCalls, 2);
    notifications.clearToasts();
  });

  testWidgets('pending pause blocks duplicate taps but still allows deletion', (
    tester,
  ) async {
    final pause = Completer<void>();
    final deletion = Completer<void>();
    final notifier = _StubDownloadsNotifier(
      [_item(taskId: 'running-v2', timestamp: 1, status: TaskStatus.running)],
      pauseAction: () => pause.future,
      removeAction: () => deletion.future,
    );
    await tester.pumpWidget(_downloadsApp([], notifier: notifier));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithIcon(IconButton, Icons.pause_rounded));
    await tester.pump();
    expect(notifier.pauseCalls, 1);
    expect(
      tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.pause_rounded),
          )
          .onPressed,
      isNull,
    );
    final deleteButton = find.widgetWithIcon(
      IconButton,
      Icons.delete_outline_rounded,
    );
    expect(tester.widget<IconButton>(deleteButton).onPressed, isNotNull);

    await tester.tap(deleteButton);
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(
      tester.element(find.byType(DownloadsTab)),
    )!;
    await tester.tap(find.widgetWithText(FilledButton, l10n.delete));
    await tester.pumpAndSettle();
    expect(notifier.removeCalls, 1);
    expect(tester.widget<IconButton>(deleteButton).onPressed, isNull);

    pause.complete();
    deletion.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(deleteButton).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });

  for (final completed in [false, true]) {
    testWidgets(
      '${completed ? 'completed group' : 'active row'} deletion failure is shown and can be retried',
      (tester) async {
        final notifications = NotificationService();
        addTearDown(notifications.dispose);
        if (completed) await _prepareArtworkStorage(tester);
        final notifier = _StubDownloadsNotifier(
          [
            _item(
              taskId: 'delete-v2',
              timestamp: 1,
              status: completed ? TaskStatus.complete : TaskStatus.running,
            ),
          ],
          removeAction: () async =>
              throw StateError('download still has a native writer'),
        );
        await tester.pumpWidget(
          _downloadsApp(
            [],
            notifier: notifier,
            notificationService: notifications,
          ),
        );
        await tester.pumpAndSettle();
        final l10n = AppLocalizations.of(
          tester.element(find.byType(DownloadsTab)),
        )!;
        if (completed) {
          await tester.tap(find.text(l10n.downloadsTabCompleted));
          await tester.pumpAndSettle();
          await _awaitArtworkLookups(tester);
        }
        for (var attempt = 0; attempt < 2; attempt++) {
          await tester.tap(
            find.widgetWithIcon(IconButton, Icons.delete_outline_rounded),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.widgetWithText(
              FilledButton,
              completed ? l10n.deleteAll : l10n.delete,
            ),
          );
          // Keep the one-second error toast visible while the dialog closes.
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(
            notifications.toasts.single.message,
            'download still has a native writer',
          );
          notifications.clearToasts();
          await tester.pumpAndSettle();
        }
        expect(notifier.removeCalls, 2);
      },
    );
  }

  testWidgets('resume failure is caught and surfaced as an error toast', (
    tester,
  ) async {
    final notifications = NotificationService();
    addTearDown(() {
      notifications.clearToasts();
      notifications.dispose();
    });

    await tester.pumpWidget(
      _downloadsApp(
        <DownloadItem>[
          _item(taskId: 'paused-v2', timestamp: 1, status: TaskStatus.paused),
        ],
        resumeError: StateError('source re-selection required'),
        notificationService: notifications,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithIcon(IconButton, Icons.play_arrow_rounded));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(notifications.toasts, hasLength(1));
    expect(notifications.toasts.single.type, ToastType.error);
    expect(
      notifications.toasts.single.message,
      contains('source re-selection required'),
    );

    notifications.clearToasts();
    await tester.pump();
  });

  testWidgets('failed downloads offer retry instead of paused resume', (
    tester,
  ) async {
    final notifications = NotificationService();
    addTearDown(() {
      notifications.clearToasts();
      notifications.dispose();
    });
    await tester.pumpWidget(
      _downloadsApp(
        <DownloadItem>[
          _item(taskId: 'failed-v2', timestamp: 1, status: TaskStatus.failed),
        ],
        resumeError: StateError('incorrect paused-resume command'),
        retryError: StateError('retry could not resolve source'),
        notificationService: notifications,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('فشل التنزيل'), findsOneWidget);
    expect(find.text('متوقف مؤقتاً'), findsNothing);
    expect(
      find.widgetWithIcon(IconButton, Icons.play_arrow_rounded),
      findsNothing,
    );
    await tester.tap(find.byTooltip('إعادة المحاولة'));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(
      notifications.toasts.single.message,
      contains('retry could not resolve source'),
    );
    notifications.clearToasts();
    await tester.pump();
  });

  testWidgets('delete preserves label lookalikes', (tester) async {
    await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('aw_dl_path_');
      addTearDown(() => root.delete(recursive: true));

      final series = Directory(
        p.join(root.path, 'AnimeWitcher', 'Downloads', 'Black Torch'),
      );
      final season = Directory(p.join(series.path, 'Season 1'));
      await season.create(recursive: true);

      final taskFile = File(p.join(season.path, 'الحلقة 9 (1080p).mp4'));
      await taskFile.writeAsBytes(List<int>.filled(32, 1));
      final reconstructed = File(p.join(series.path, 'الحلقة 9.mp4'));
      await reconstructed.writeAsBytes(List<int>.filled(32, 2));

      await deleteDownloadedVideo(
        taskFile,

        appDownloadRoots: [p.join(root.path, 'AnimeWitcher', 'Downloads')],
      );

      expect(await taskFile.exists(), isFalse);
      expect(await reconstructed.exists(), isTrue);
      expect(await series.exists(), isTrue);
    });
  });

  testWidgets(
    'deleting the last episode preserves unknown series-folder evidence',
    (tester) async {
      await tester.runAsync(() async {
        final root = await Directory.systemTemp.createTemp('aw_dl_folder_');
        addTearDown(() => root.delete(recursive: true));

        final downloadsRoot = Directory(
          p.join(root.path, 'AnimeWitcher', 'Downloads'),
        );
        final series = Directory(p.join(downloadsRoot.path, 'Black Torch'));
        final season = Directory(p.join(series.path, 'Season 1'));
        await season.create(recursive: true);

        final video = File(p.join(season.path, 'الحلقة 9.mp4'));
        await video.writeAsBytes(List<int>.filled(32, 1));
        await File(p.join(season.path, '${p.basename(video.path)}.part'))
            .writeAsBytes([1]);
        await File(p.join(season.path, '${p.basename(video.path)}.tmp'))
            .writeAsBytes([1]);
        await File(p.join(season.path, '${p.basename(video.path)}.download'))
            .writeAsBytes([1]);
        await File(p.join(season.path, 'thumb.jpg')).writeAsBytes([1]);
        await Directory(p.join(series.path, 'Season 2')).create();

        final otherSeries = Directory(p.join(downloadsRoot.path, 'Bleach'));
        await otherSeries.create();
        final otherVideo = File(p.join(otherSeries.path, 'الحلقة 1.mp4'));
        await otherVideo.writeAsBytes(List<int>.filled(32, 3));

        await deleteDownloadedVideo(
          video,

          appDownloadRoots: [p.join(root.path, 'AnimeWitcher', 'Downloads')],
        );

        expect(await video.exists(), isFalse);
        expect(await File('${video.path}.part').exists(), isFalse);
        expect(await File('${video.path}.tmp').exists(), isFalse);
        expect(await File('${video.path}.download').exists(), isFalse);
        // DM-14: recursive cleanup may not infer ownership of unrelated files
        // or empty user directories merely because the selected video is gone.
        expect(await series.exists(), isTrue);
        expect(await File(p.join(season.path, 'thumb.jpg')).exists(), isTrue);
        expect(
          await Directory(p.join(series.path, 'Season 2')).exists(),
          isTrue,
        );
        expect(await downloadsRoot.exists(), isTrue);
        expect(await otherSeries.exists(), isTrue);
        expect(await otherVideo.exists(), isTrue);
      });
    },
  );

  testWidgets('delete also removes sibling .part .tmp .download temps', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('aw_dl_temps_');
      addTearDown(() => root.delete(recursive: true));
      final series = Directory(
        p.join(root.path, 'AnimeWitcher', 'Downloads', 'Keep Me'),
      );
      await series.create(recursive: true);
      final video = File(p.join(series.path, 'keep.mp4'));
      await video.writeAsBytes(List<int>.filled(32, 1));
      final other = File(p.join(series.path, 'other.mp4'));
      await other.writeAsBytes(List<int>.filled(32, 2));
      final part = File(p.join(series.path, 'keep.mp4.part'));
      final tmp = File(p.join(series.path, 'keep.mp4.tmp'));
      final download = File(p.join(series.path, 'keep.mp4.download'));
      await part.writeAsBytes([1]);
      await tmp.writeAsBytes([1]);
      await download.writeAsBytes([1]);

      await deleteDownloadedVideo(
        video,

        appDownloadRoots: [p.join(root.path, 'AnimeWitcher', 'Downloads')],
      );

      expect(await video.exists(), isFalse);
      expect(await part.exists(), isFalse);
      expect(await tmp.exists(), isFalse);
      expect(await download.exists(), isFalse);
      expect(await other.exists(), isTrue);
      expect(await series.exists(), isTrue);
    });
  });

  testWidgets(
    'two complete records for the same episode collapse into one grouped episode',
    (tester) async {
      await _prepareArtworkStorage(tester);
      final older = _item(taskId: 'old-complete', timestamp: 100);
      final newer = _item(taskId: 'new-complete', timestamp: 200);
      expect(older.task.taskId, isNot(newer.task.taskId));
      expect(downloadsPointAtSameTarget(older, newer), isTrue);
      expect(collapseDuplicateDownloads([older, newer]).visible, hasLength(1));
      expect(
        collapseDuplicateDownloads([older, newer]).visible.single.id,
        'new-complete',
      );
      expect(
        collapseDuplicateDownloads([older, newer]).extraCompleteRecords,
        hasLength(1),
      );
      expect(
        collapseDuplicateDownloads([older, newer])
            .extraCompleteRecords
            .single
            .id,
        'old-complete',
      );

      await tester.pumpWidget(_downloadsApp([older, newer]));
      await tester.pump();

      expect(find.text('المكتملة'), findsOneWidget);
      await tester.tap(find.text('المكتملة'));
      await tester.pumpAndSettle();

      expect(find.text('Black Torch'), findsOneWidget);
      expect(find.byType(ExpansionTile), findsOneWidget);
      expect(find.text('حلقة'), findsOneWidget);
      expect(find.text('مكتمل'), findsNothing);
      expect(find.byIcon(Icons.check_circle_rounded), findsNothing);
      expect(find.text('الحلقة 9'), findsNothing);

      await tester.tap(find.text('Black Torch'));
      await tester.pumpAndSettle();
      await _awaitArtworkLookups(tester);

      expect(find.text('الحلقة 9'), findsOneWidget);
      expect(find.byIcon(Icons.play_circle_fill_rounded), findsNothing);
      expect(
        find.descendant(
          of: find.byType(ExpansionTile),
          matching: find.byIcon(Icons.delete_outline_rounded),
        ),
        findsNWidgets(2),
      );
      expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
    },
  );

  test('canonical identity is task metaData / episode.url, not taskId', () {
    final a = _item(taskId: 'task-a', timestamp: 1);
    final b = _item(taskId: 'task-b', timestamp: 2);
    expect(a.task.metaData, a.episode!.url);
    expect(downloadsPointAtSameTarget(a, b), isTrue);

    final other = DownloadItem(
      task: _task(
        taskId: 'task-c',
        filename: 'الحلقة 10.mp4',
        metaData: 'https://animewitcher.test/black-torch/10',
      ),
      status: TaskStatus.complete,
      progress: 1.0,
      item: _blackTorch(),
      episode: Episode(
        name: 'الحلقة 10',
        url: 'https://animewitcher.test/black-torch/10',
        episode: 10,
        serverName: 'الحلقة 10',
      ),
      timestamp: 3,
    );
    expect(downloadsPointAtSameTarget(a, other), isFalse);
  });

  testWidgets('waiting overflow keeps في الانتظار without restyling the row', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => '/tmp',
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      ),
    );

    await tester.runAsync(TestFonts.loadWalkthroughFonts);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final runningItem = MultimediaItem(
      title: 'Black Torch',
      url: 'https://animewitcher.test/black-torch',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      tmdbId: 3,
    );
    final waitingItem = MultimediaItem(
      title: 'Black Torch',
      url: 'https://animewitcher.test/black-torch',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      tmdbId: 4,
    );
    final running = DownloadItem(
      task: _task(
        taskId: 'ep3',
        filename: 'الحلقة 3.mp4',
        metaData: 'https://animewitcher.test/black-torch/3',
      ),
      status: TaskStatus.running,
      progress: 0.18,
      item: runningItem,
      episode: Episode(
        name: 'الحلقة 3',
        url: 'https://animewitcher.test/black-torch/3',
        episode: 3,
        serverName: 'الحلقة 3',
      ),
      timestamp: 30,
    );
    final waiting = DownloadItem(
      task: _task(
        taskId: 'ep4',
        filename: 'الحلقة 4.mp4',
        metaData: 'https://animewitcher.test/black-torch/4',
      ),
      status: TaskStatus.enqueued,
      progress: 0,
      item: waitingItem,
      episode: Episode(
        name: 'الحلقة 4',
        url: 'https://animewitcher.test/black-torch/4',
        episode: 4,
        serverName: 'الحلقة 4',
      ),
      timestamp: 40,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          downloadsProvider.overrideWith(
            () => _StubDownloadsNotifier([waiting, running]),
          ),
          downloadProgressProvider.overrideWithValue({
            running.task.metaData: DownloadProgressData(
              taskId: 'ep3',
              progress: 0.18,
              status: TaskStatus.running,
              totalSize: 365400000,
            ),
            waiting.task.metaData: DownloadProgressData(
              taskId: 'ep4',
              progress: 0,
              status: TaskStatus.enqueued,
              totalSize: 462200000,
            ),
          }),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(
            brightness: Brightness.dark,
            fontFamily: 'NotoSansArabic',
            scaffoldBackgroundColor: Colors.black,
            colorScheme: const ColorScheme.dark(
              primary: Color(0xFFEEC60A),
              surface: Color(0xFF1A1A1A),
              onSurface: Color(0xFFE5E7EB),
            ),
          ),
          home: const Scaffold(
            body: RepaintBoundary(
              key: ValueKey('downloads-waiting-row'),
              child: DownloadsTab(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('التنزيلات'), findsWidgets);
    expect(find.text('المكتملة'), findsOneWidget);
    expect(find.text('جارٍ التنزيل...'), findsOneWidget);
    expect(find.text('في الانتظار...'), findsOneWidget);
    expect(find.text('قيد الانتظار'), findsNothing);
    expect(find.text('متوقف مؤقتاً'), findsNothing);
    expect(
      find.widgetWithIcon(IconButton, Icons.pause_rounded),
      findsNWidgets(2),
    );
    expect(
      find.widgetWithIcon(IconButton, Icons.play_arrow_rounded),
      findsNothing,
    );
    expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
    expect(find.byType(ExpansionTile), findsNothing);
    expect(find.byType(ReorderableListView), findsNothing);

    final artifacts = debugShotDirectory();
    if (artifacts == null) return;

    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('downloads-waiting-row')),
      );
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('${artifacts.path}/downloads_waiting_in_app.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
      File('${artifacts.path}/downloads_no_reorder_handle.png')
          .writeAsBytesSync(bytes.buffer.asUint8List());
    });
  });

  testWidgets('active tab keeps one ungrouped card per episode', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => '/tmp',
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      ),
    );

    final show = MultimediaItem(
      title: 'Kuroneko',
      url: 'https://animewitcher.test/kuro',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      tmdbId: 20,
    );
    DownloadItem episode(int n, TaskStatus status) {
      return DownloadItem(
        task: _task(
          taskId: 'ep$n',
          filename: 'الحلقة $n.mp4',
          metaData: 'https://animewitcher.test/kuro/$n',
        ),
        status: status,
        progress: status == TaskStatus.complete ? 1 : 0.2,
        item: show,
        episode: Episode(
          name: 'الحلقة $n',
          url: 'https://animewitcher.test/kuro/$n',
          episode: n,
          serverName: 'الحلقة $n',
        ),
        timestamp: n * 10,
      );
    }

    await tester.pumpWidget(
      _downloadsApp([
        episode(20, TaskStatus.running),
        episode(21, TaskStatus.enqueued),
      ]),
    );
    await tester.pump();

    expect(find.text('الحلقة 20'), findsOneWidget);
    expect(find.text('الحلقة 21'), findsOneWidget);
    expect(find.byType(ExpansionTile), findsNothing);
    expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
    expect(find.byType(FilterStyleTabBar), findsOneWidget);

    final artifacts = debugShotDirectory();
    if (artifacts != null) {
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('downloads-tab-root')),
        );
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('${artifacts.path}/downloads_active_ungrouped.png')
            .writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }
  });

  testWidgets('completed tab groups two episodes and uses dual count', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => '/tmp',
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      ),
    );

    final show = MultimediaItem(
      title: 'Bleach',
      url: 'https://animewitcher.test/bleach',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      tmdbId: 7,
    );
    DownloadItem episode(int n) {
      return DownloadItem(
        task: _task(
          taskId: 'bleach-$n',
          filename: 'الحلقة $n.mp4',
          metaData: 'https://animewitcher.test/bleach/$n',
        ),
        status: TaskStatus.complete,
        progress: 1,
        item: show,
        episode: Episode(
          name: 'الحلقة $n',
          url: 'https://animewitcher.test/bleach/$n',
          episode: n,
          serverName: 'الحلقة $n',
        ),
        timestamp: n,
      );
    }

    await tester.pumpWidget(_downloadsApp([episode(1), episode(2)]));
    await tester.pump();
    await tester.tap(find.text('المكتملة'));
    await tester.pumpAndSettle();

    expect(find.byType(ExpansionTile), findsOneWidget);
    expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
    expect(find.text('Bleach'), findsOneWidget);
    expect(find.text('حلقتان'), findsOneWidget);
    expect(find.text('مكتمل'), findsNothing);
    expect(find.byIcon(Icons.check_circle_rounded), findsNothing);
    expect(
      Directionality.of(tester.element(find.byType(TabBarView))),
      TextDirection.rtl,
    );
    expect(
      Directionality.of(tester.element(find.byType(ExpansionTile))),
      TextDirection.ltr,
    );

    final artifacts = debugShotDirectory();
    if (artifacts != null) {
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('downloads-tab-root')),
        );
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('${artifacts.path}/downloads_completed_grouped.png')
            .writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }
  });

  testWidgets(
    'completed groups only sort once opened and keep the details-page direction',
    (tester) async {
      await _prepareArtworkStorage(tester);
      final show = MultimediaItem(
        title: 'Scrambled',
        url: 'https://animewitcher.test/scrambled',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        tmdbId: 99,
      );

      DownloadItem episode(int number, int timestamp) => DownloadItem(
        task: _task(
          taskId: 'scrambled-$number',
          filename: 'الحلقة $number.mp4',
          metaData: 'https://animewitcher.test/scrambled/$number',
        ),
        status: TaskStatus.complete,
        progress: 1,
        item: show,
        episode: Episode(
          name: 'الحلقة $number',
          url: 'https://animewitcher.test/scrambled/$number',
          season: 1,
          episode: number,
          serverName: 'الحلقة $number',
        ),
        timestamp: timestamp,
      );

      var sortReads = 0;
      await tester.pumpWidget(
        _downloadsApp(
          [episode(10, 300), episode(12, 200), episode(11, 100)],
          episodeSortAscending: false,
          onReadEpisodeSort: () => sortReads++,
        ),
      );
      await tester.pump();
      await tester.tap(find.text('المكتملة'));
      await tester.pumpAndSettle();
      expect(find.text('Scrambled'), findsOneWidget);
      expect(sortReads, 0, reason: 'the completed group has not been expanded');
      await tester.tap(find.text('Scrambled'));
      await tester.pumpAndSettle();
      await _awaitArtworkLookups(tester);
      expect(sortReads, 1);

      final episode12Y = tester.getTopLeft(find.text('الحلقة 12')).dy;
      final episode11Y = tester.getTopLeft(find.text('الحلقة 11')).dy;
      final episode10Y = tester.getTopLeft(find.text('الحلقة 10')).dy;
      expect(episode12Y, lessThan(episode11Y));
      expect(episode11Y, lessThan(episode10Y));
    },
  );

  testWidgets(
    'expanded completed rows keep their order across unrelated updates',
    (tester) async {
      await tester.runAsync(TestFonts.loadWalkthroughFonts);
      await tester.binding.setSurfaceSize(const Size(425, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _prepareArtworkStorage(tester);
      const seriesTitle = 'أرشيف محلي';
      final show = MultimediaItem(
        title: seriesTitle,
        url: 'https://animewitcher.test/complete-sort',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        tmdbId: 765,
      );
      var orderReads = 0;
      DownloadItem row(
        int number, {
        int? displayNumber,
        TaskStatus status = TaskStatus.complete,
        double progress = 1,
      }) => DownloadItem(
        task: _task(
          taskId: 'order-$number',
          filename: 'unit-$number.mp4',
          metaData: 'https://animewitcher.test/complete-sort/$number',
        ),
        status: status,
        progress: progress,
        item: show,
        episode: _OrderProbeEpisode(
          displayNumber ?? number,
          () => orderReads++,
        ),
        timestamp: number,
        logicalId: 'video-order-$number',
      );
      final archive = List<DownloadItem>.generate(
        48,
        (i) => row(1 + ((i * 17) % 48)),
      );
      final notifier = _StubDownloadsNotifier([
        row(49, status: TaskStatus.running, progress: .3),
        ...archive,
      ]);
      final ascending = find.byKey(const ValueKey('order-1'));
      final second = find.byKey(const ValueKey('order-2'));
      final penultimate = find.byKey(const ValueKey('order-48'));
      final completed = find.byWidgetPredicate(
        (widget) =>
            widget is CompletedDownloadEpisodeCard &&
            widget.key == const ValueKey('order-49'),
      );
      await tester.pumpWidget(
        _downloadsApp(
          [],
          notifier: notifier,
          openDownloadsScreen: true,
          progressData: const {},
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DownloadsScreen), findsOneWidget);
      await tester.tap(find.text('المكتملة'));
      await tester.pumpAndSettle();
      await _awaitArtworkLookups(tester);
      final series = find.text(seriesTitle);
      expect(orderReads, 0, reason: 'closed groups still have no sorting work');
      await tester.tap(series);
      await tester.pumpAndSettle();
      expect(orderReads, greaterThan(0));
      expect(find.byType(CompletedDownloadEpisodeCard), findsNWidgets(48));
      expect(
        tester.getTopLeft(ascending).dy,
        lessThan(tester.getTopLeft(second).dy),
      );
      expect(completed, findsNothing);
      final firstRect = tester.getRect(ascending);
      orderReads = 0;
      for (var i = 0; i < 3; i++) {
        await tester.longPress(find.text('الحلقة 1'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('downloads-selection-bar')),
          findsOneWidget,
        );
        final selectedRect = tester.getRect(ascending);
        expect(selectedRect.topLeft, firstRect.topLeft);
        expect(selectedRect.width, firstRect.width);
        expect(
          find.descendant(
            of: ascending,
            matching: find.byIcon(Icons.check_circle_rounded),
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('downloads-clear-selection')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('downloads-selection-bar')),
          findsNothing,
        );
      }
      final selectionReads = orderReads;
      orderReads = 0;
      for (var i = 0; i < 6; i++) {
        notifier.publish([
          row(49, status: TaskStatus.running, progress: .35 + i * .05),
          ...archive,
        ]);
        await tester.pumpAndSettle();
        expect(tester.getRect(ascending), firstRect);
        expect(completed, findsNothing);
      }
      final progressReads = orderReads;
      debugPrint(
        'C20_DOWNLOADS_ORDER selection=$selectionReads progress=$progressReads',
      );
      expect(selectionReads, 0);
      expect(progressReads, 0);

      orderReads = 0;
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(DownloadsTab)),
      );
      scope.read(episodeSortAscendingProvider.notifier).setAscending(false);
      await tester.pumpAndSettle();
      expect(orderReads, greaterThan(0));
      expect(
        tester.getTopLeft(penultimate).dy,
        lessThan(tester.getTopLeft(second).dy),
      );
      expect(tester.getTopLeft(penultimate), firstRect.topLeft);

      orderReads = 0;
      // A fresh completion and metadata replacement under the same old task ID
      // must invalidate the expansion's cached order with the new rows.
      notifier.publish([
        row(49),
        for (final item in archive)
          if (item.id == 'order-1') row(1, displayNumber: 50) else item,
      ]);
      await tester.pumpAndSettle();
      expect(orderReads, greaterThan(0));
      expect(find.text('الحلقة 50'), findsOneWidget);
      expect(find.byType(CompletedDownloadEpisodeCard), findsNWidgets(49));
      expect(
        tester.getTopLeft(ascending).dy,
        lessThan(tester.getTopLeft(completed).dy),
      );
      expect(
        tester.getTopLeft(completed).dy,
        lessThan(tester.getTopLeft(penultimate).dy),
      );

      await tester.tap(series);
      await tester.pumpAndSettle();
      expect(find.byType(CompletedDownloadEpisodeCard), findsNothing);
      orderReads = 0;
      await tester.tap(series);
      await tester.pumpAndSettle();
      expect(
        orderReads,
        greaterThan(0),
        reason: 'collapse releases row ordering',
      );
      expect(
        tester.getTopLeft(ascending).dy,
        lessThan(tester.getTopLeft(completed).dy),
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets('tab swipe follows RTL and lands on the completed anime group', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => '/tmp',
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      ),
    );

    final show = MultimediaItem(
      title: 'Kuroneko',
      url: 'https://animewitcher.test/kuro',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      tmdbId: 20,
    );
    DownloadItem episode(int n, TaskStatus status) {
      return DownloadItem(
        task: _task(
          taskId: 'ep$n',
          filename: 'الحلقة $n.mp4',
          metaData: 'https://animewitcher.test/kuro/$n',
        ),
        status: status,
        progress: status == TaskStatus.complete ? 1 : 0.2,
        item: show,
        episode: Episode(
          name: 'الحلقة $n',
          url: 'https://animewitcher.test/kuro/$n',
          episode: n,
          serverName: 'الحلقة $n',
        ),
        timestamp: n * 10,
      );
    }

    await tester.pumpWidget(
      _downloadsApp([
        episode(20, TaskStatus.running),
        episode(9, TaskStatus.complete),
      ], shellDirection: TextDirection.ltr),
    );
    await tester.pump();

    expect(
      Directionality.of(tester.element(find.byType(TabBarView))),
      TextDirection.rtl,
    );
    expect(find.text('الحلقة 20'), findsOneWidget);

    await tester.fling(find.byType(TabBarView), const Offset(400, 0), 2000);
    await tester.pumpAndSettle();

    expect(find.text('Kuroneko'), findsOneWidget);
    expect(find.byType(ExpansionTile), findsOneWidget);
    expect(find.text('حلقة'), findsOneWidget);
    expect(find.text('الحلقة 9'), findsNothing);
    expect(find.text('مكتمل'), findsNothing);
    expect(find.byIcon(Icons.check_circle_rounded), findsNothing);
    expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);

    await tester.tap(find.text('Kuroneko'));
    await tester.pumpAndSettle();
    expect(find.text('الحلقة 9'), findsOneWidget);
  });

  testWidgets('completed single and multi downloads are both anime groups', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => '/tmp',
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      ),
    );

    final bleach = MultimediaItem(
      title: 'Bleach',
      url: 'https://animewitcher.test/bleach',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      tmdbId: 7,
    );
    final kimi = MultimediaItem(
      title: 'Kimi no Koto',
      url: 'https://animewitcher.test/kimi',
      posterUrl: '',
      contentType: MultimediaContentType.anime,
      tmdbId: 8,
    );
    DownloadItem bleachEp(int n) {
      return DownloadItem(
        task: _task(
          taskId: 'bleach-$n',
          filename: 'الحلقة $n.mp4',
          metaData: 'https://animewitcher.test/bleach/$n',
        ),
        status: TaskStatus.complete,
        progress: 1,
        item: bleach,
        episode: Episode(
          name: 'الحلقة $n',
          url: 'https://animewitcher.test/bleach/$n',
          episode: n,
          serverName: 'الحلقة $n',
        ),
        timestamp: n,
      );
    }

    final single = DownloadItem(
      task: _task(
        taskId: 'kimi-9',
        filename: 'الحلقة 9.mp4',
        metaData: 'https://animewitcher.test/kimi/9',
      ),
      status: TaskStatus.complete,
      progress: 1,
      item: kimi,
      episode: Episode(
        name: 'الحلقة 9',
        url: 'https://animewitcher.test/kimi/9',
        episode: 9,
        serverName: 'الحلقة 9',
      ),
      timestamp: 90,
    );

    await tester.pumpWidget(
      _downloadsApp([
        single,
        bleachEp(6),
        bleachEp(5),
        bleachEp(4),
      ], shellDirection: TextDirection.ltr),
    );
    await tester.pump();
    await tester.tap(find.text('المكتملة'));
    await tester.pumpAndSettle();

    expect(find.byType(ExpansionTile), findsNWidgets(2));
    expect(find.text('Kimi no Koto'), findsOneWidget);
    expect(find.text('Bleach'), findsOneWidget);
    expect(find.text('حلقة'), findsOneWidget);
    expect(find.text('3 حلقات'), findsOneWidget);
    final countParagraph = tester.renderObject<RenderParagraph>(
      find.text('3 حلقات'),
    );
    final numberBox = countParagraph
        .getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 1),
        )
        .single;
    final nounBoxes = countParagraph.getBoxesForSelection(
      const TextSelection(baseOffset: 2, extentOffset: 7),
    );
    // In Arabic reading order the number comes first, at the right.
    expect(
      numberBox.left,
      greaterThan(
        nounBoxes.map((box) => box.right).reduce((a, b) => a > b ? a : b),
      ),
    );
    expect(countParagraph.textDirection, TextDirection.rtl);
    expect(countParagraph.textAlign, TextAlign.left);
    ({Rect card, Rect poster, Rect title, Rect phrase, double glyphLeft})
    completedGeometry() {
      final group = find.ancestor(
        of: find.text('Bleach'),
        matching: find.byType(ExpansionTile),
      );
      final paragraph = tester.renderObject<RenderParagraph>(
        find.text('3 حلقات'),
      );
      final boxes = paragraph.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: 7),
      );
      final glyphLeft = boxes
          .map((box) => box.left)
          .reduce((a, b) => a < b ? a : b);
      return (
        card: tester.getRect(group),
        poster: tester.getRect(
          find.descendant(of: group, matching: find.byType(ClipRRect)).first,
        ),
        title: tester.getRect(find.text('Bleach')),
        phrase: tester.getRect(find.text('3 حلقات')),
        glyphLeft: paragraph.localToGlobal(Offset(glyphLeft, 0)).dx,
      );
    }

    final leftLayout = completedGeometry();
    expect(leftLayout.poster.left, lessThan(leftLayout.title.left));
    expect(leftLayout.title.left, closeTo(leftLayout.poster.right + 16, 0.5));
    // The whole phrase sits at the left after the 14px icon and 4px gap.
    expect(leftLayout.glyphLeft, closeTo(leftLayout.title.left + 18, 0.5));
    expect(leftLayout.glyphLeft, closeTo(leftLayout.phrase.left, 0.5));

    await tester.pumpWidget(
      _downloadsApp([
        single,
        bleachEp(6),
        bleachEp(5),
        bleachEp(4),
      ], shellDirection: TextDirection.rtl),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('المكتملة'));
    await tester.pumpAndSettle();
    final arabicLayout = completedGeometry();
    expect(arabicLayout.card, leftLayout.card);
    expect(arabicLayout.poster, leftLayout.poster);
    expect(arabicLayout.title, leftLayout.title);
    expect(arabicLayout.phrase, leftLayout.phrase);
    expect(arabicLayout.glyphLeft, closeTo(leftLayout.glyphLeft, 0.5));
    expect(find.text('مكتمل'), findsNothing);
    expect(find.byIcon(Icons.check_circle_rounded), findsNothing);

    final singlePoster = tester.getTopLeft(find.text('Kimi no Koto'));
    final groupPoster = tester.getTopLeft(find.text('Bleach'));
    expect(singlePoster.dx, greaterThan(40));
    expect(groupPoster.dx, greaterThan(40));
    expect((singlePoster.dx - groupPoster.dx).abs(), lessThan(24));

    await tester.tap(find.text('Kimi no Koto'));
    await tester.pumpAndSettle();
    expect(find.text('الحلقة 9'), findsOneWidget);
    expect(find.byIcon(Icons.play_circle_fill_rounded), findsNothing);
    expect(
      find.descendant(
        of: find.byType(ExpansionTile),
        matching: find.byIcon(Icons.delete_outline_rounded),
      ),
      findsNWidgets(3),
    );

    final artifacts = debugShotDirectory();
    if (artifacts != null) {
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('downloads-tab-root')),
        );
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('${artifacts.path}/downloads_completed_cards_ltr.png')
            .writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }
  });

  test('active FIFO is oldest first', () {
    final older = _item(
      taskId: 'old-run',
      timestamp: 10,
      filename: 'الحلقة 1.mp4',
      status: TaskStatus.running,
      metaData: 'https://animewitcher.test/black-torch/1',
      episode: Episode(
        name: 'الحلقة 1',
        url: 'https://animewitcher.test/black-torch/1',
        episode: 1,
        serverName: 'الحلقة 1',
      ),
    );
    final newer = _item(
      taskId: 'new-run',
      timestamp: 20,
      filename: 'الحلقة 10.mp4',
      status: TaskStatus.enqueued,
      metaData: 'https://animewitcher.test/black-torch/10',
      episode: Episode(
        name: 'الحلقة 10',
        url: 'https://animewitcher.test/black-torch/10',
        episode: 10,
        serverName: 'الحلقة 10',
      ),
    );
    final collapsed = sortByDownloadQueueOrder(
      collapseDuplicateDownloads([newer, older]).visible,
      idOf: (item) => item.id,
      order: const [],
      fallbackTimestamp: (item) => item.timestamp,
    );
    expect(collapsed.first.id, 'old-run');
    expect(collapsed.last.id, 'new-run');
    expect(
      collapseDuplicateDownloads([newer, older]).visible.map((item) => item.id),
      ['new-run', 'old-run'],
    );
  });

  testWidgets('paused downloads stay paused, not fake-running', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => '/tmp',
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      ),
    );
    await tester.runAsync(TestFonts.loadWalkthroughFonts);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    DownloadItem paused(int n) => DownloadItem(
      task: _task(
        taskId: 'ep$n',
        filename: 'الحلقة $n.mp4',
        metaData: 'https://animewitcher.test/black-torch/$n',
      ),
      status: TaskStatus.paused,
      progress: 0.02,
      item: _blackTorch(),
      episode: Episode(
        name: 'الحلقة $n',
        url: 'https://animewitcher.test/black-torch/$n',
        episode: n,
        serverName: 'الحلقة $n',
      ),
      timestamp: n * 10,
    );

    await tester.pumpWidget(_downloadsApp([paused(6), paused(7), paused(8)]));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('متوقف مؤقتاً'), findsNWidgets(3));
    expect(find.text('جارٍ التنزيل...'), findsNothing);
    expect(
      find.widgetWithIcon(IconButton, Icons.play_arrow_rounded),
      findsNWidgets(3),
    );
    expect(find.widgetWithIcon(IconButton, Icons.pause_rounded), findsNothing);
    expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);

    final artifacts = debugShotDirectory();
    if (artifacts == null) return;
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('downloads-tab-root')),
      );
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('${artifacts.path}/downloads_paused_not_running.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });

  testWidgets(
    'queued download shows an hourglass and no calculating placeholders',
    (tester) async {
      await _prepareArtworkStorage(tester);
      const logicalId = 'queued-logical-id';
      final queued = _item(
        taskId: 'queued-task',
        timestamp: 5,
        status: TaskStatus.enqueued,
        logicalId: logicalId,
      );
      await tester.pumpWidget(
        _downloadsApp(
          [queued],
          progressData: const <String, DownloadProgressData>{
            logicalId: DownloadProgressData(
              taskId: 'queued-task',
              progress: 0,
              status: TaskStatus.enqueued,
            ),
          },
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('في الانتظار...'), findsOneWidget);
      expect(find.byIcon(Icons.hourglass_top_rounded), findsOneWidget);
      expect(find.byIcon(Icons.download_rounded), findsNothing);
      // Queued cards never show speed or remaining time.
      expect(find.byKey(const ValueKey('download-card-speed')), findsNothing);
      expect(find.byKey(const ValueKey('download-card-eta')), findsNothing);
      expect(find.text('جارٍ الحساب…'), findsNothing);
    },
  );

  testWidgets('running download card shows speed and remaining time while paused hides them', (
    tester,
  ) async {
    await _prepareArtworkStorage(tester);
    const runningLogicalId = 'running-logical-id';
    const pausedLogicalId = 'paused-logical-id';
    final running = _item(
      taskId: 'running-task',
      timestamp: 5,
      status: TaskStatus.running,
      logicalId: runningLogicalId,
      totalBytes: 436500000,
    );
    final paused = _item(
      taskId: 'paused-task',
      timestamp: 6,
      status: TaskStatus.paused,
      logicalId: pausedLogicalId,
      totalBytes: 436500000,
    );
    await tester.pumpWidget(
      _downloadsApp(
        [running, paused],
        progressData: const <String, DownloadProgressData>{
          runningLogicalId: DownloadProgressData(
            taskId: 'running-task',
            progress: 0.4,
            status: TaskStatus.running,
            totalSize: 436500000,
            networkSpeedMBps: 1.8,
            timeRemaining: Duration(minutes: 2, seconds: 25),
          ),
          pausedLogicalId: DownloadProgressData(
            taskId: 'paused-task',
            progress: 0.4,
            status: TaskStatus.paused,
            totalSize: 436500000,
            networkSpeedMBps: 9.9,
            timeRemaining: Duration(seconds: 40),
          ),
        },
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final runningCard = find.byKey(const ValueKey('running-task'));
    final pausedCard = find.byKey(const ValueKey('paused-task'));
    expect(
      find.descendant(
        of: runningCard,
        matching: find.byKey(const ValueKey('download-card-speed')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: runningCard,
        matching: find.byKey(const ValueKey('download-card-eta')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: runningCard, matching: find.text('1.8 MB/s')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: runningCard, matching: find.text('2 د 25 ث')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: pausedCard,
        matching: find.byKey(const ValueKey('download-card-speed')),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: pausedCard,
        matching: find.byKey(const ValueKey('download-card-eta')),
      ),
      findsNothing,
    );
    expect(find.text('9.9 MB/s'), findsNothing);
    expect(find.text('40 ث'), findsNothing);
  });

  testWidgets('session strip stays hidden even when summary notifier is active', (
    tester,
  ) async {
    await _prepareArtworkStorage(tester);
    addTearDown(
      () => downloadSessionSummaryNotifier.value =
          const DownloadSessionSummaryV2.inactive(),
    );
    const logicalId = 'strip-logical-id';
    final running = _item(
      taskId: 'strip-task',
      timestamp: 5,
      status: TaskStatus.running,
      logicalId: logicalId,
    );
    await tester.pumpWidget(
      _downloadsApp([
        running,
      ], progressData: const <String, DownloadProgressData>{}),
    );
    await tester.pump();
    downloadSessionSummaryNotifier.value = const DownloadSessionSummaryV2(
      currentIndex: 1,
      batchTotal: 2,
      totalSpeedBytesPerSecond: 274000,
    );
    await tester.pump();
    expect(find.textContaining('يتم تنزيل'), findsNothing);
    expect(find.text('274KB/s'), findsNothing);
    expect(find.text('274 KB/s'), findsNothing);
  });
  downloadsPosterNativeCopyCases();
  downloadsCompletedEpisodeNativeCopyCases();
}
