import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/playback_launcher.dart';
import 'package:animewitcher/features/details/presentation/widgets/download_management_dialog.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/custom_widgets.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('DOWNLOAD_MANAGEMENT_WORK_BASELINE');
const _frame = ValueKey('download-management-render-work-frame');
const _unrelatedCount = 48;
const _ticks = 12;
final _item = MultimediaItem(
  title: 'أنمي محفوظ للمشاهدة دون اتصال',
  url: 'https://example.test/series',
  posterUrl: '',
  provider: 'own.anime',
);
final _episode = Episode(
  name: 'الحلقة المحفوظة',
  url: 'https://example.test/episode',
  season: 2,
  episode: 15,
  posterUrl: '',
);
final _otherEpisode = _episode.copyWith(url: 'https://example.test/other-episode');

class _Probe {
  int statusReads = 0;
}

/// Observe the real filter's status getter, not a synthetic iteration of a
/// list. No other mock consumer inspects the active transfer rows.
class _ObservedDownload extends DownloadItem {
  _ObservedDownload(
    this.probe, {
    required String id,
    required MultimediaItem item,
    required Episode? episode,
    required String tracking,
    required TaskStatus status,
    DownloadMediaKind kind = DownloadMediaKind.videoEpisode,
    String? logicalId,
    int tick = 0,
  }) : super(
    task: DownloadTaskPresentation(
      taskId: id,
      url: 'https://example.test/file/$id',
      filename: '$id.mp4',
      metaData: tracking,
    ),
    item: item,
    episode: episode,
    trackingUrl: tracking,
    logicalId: logicalId,
    mediaKind: kind,
    timestamp: 0,
    status: status,
    progress: status == TaskStatus.complete ? 1 : tick / 100,
    transferredBytes: tick * 1000,
    totalBytes: 100000,
  );

  final _Probe probe;

  @override
  TaskStatus get status {
    probe.statusReads++;
    return super.status;
  }
}

List<DownloadItem> _snapshot(_Probe probe, String generation, {int tick = 0}) => [
  _ObservedDownload(probe, id: '$generation-target', item: _item,
      episode: null, tracking: ' ${_episode.url} ', status: TaskStatus.complete,
      logicalId: 'saved-target'),
  // Older sidecars can have a different tracking key but the exact episode.
  _ObservedDownload(probe, id: '$generation-episode-alias', item: _item,
      episode: _episode, tracking: 'https://example.test/legacy-key',
      status: TaskStatus.complete, logicalId: 'saved-episode-alias'),
  _ObservedDownload(probe, id: 'foreign',
      item: _item.copyWith(provider: 'other.anime'), episode: _episode,
      tracking: _episode.url, status: TaskStatus.complete),
  _ObservedDownload(probe, id: 'other-episode', item: _item,
      episode: _otherEpisode, tracking: _otherEpisode.url,
      status: TaskStatus.complete),
  _ObservedDownload(probe, id: 'still-running-target', item: _item,
      episode: _episode, tracking: _episode.url, status: TaskStatus.running,
      tick: tick),
  _ObservedDownload(probe, id: 'manga-same-key', item: _item,
      episode: null, tracking: _episode.url, status: TaskStatus.complete,
      kind: DownloadMediaKind.mangaChapter),
  for (var i = 0; i < _unrelatedCount; i++)
    _ObservedDownload(probe, id: 'unrelated-$i', item: _item,
        episode: null, tracking: 'https://example.test/unrelated/$i',
        status: TaskStatus.running, tick: tick),
];

class _Downloads extends DownloadsNotifier {
  _Downloads(this.initial);

  final List<DownloadItem> initial;
  int boots = 0;
  final requests = <List<DownloadItem>>[];

  @override
  Future<List<DownloadItem>> build() async {
    boots++;
    return initial;
  }

  void publish(List<DownloadItem> rows) => state = AsyncData(rows);

  @override
  Future<bool> removeDownloads(List<DownloadItem> items) async {
    requests.add(List.of(items));
    // Model the existing command boundary's refusal of a replaced task
    // incarnation. The dialog must pass the admitted snapshot, not silently
    // select the replacement when the confirmation returns.
    final current = state.value ?? const <DownloadItem>[];
    return items.every((requested) => current.any((row) =>
        row.id == requested.id && row.logicalId == requested.logicalId));
  }
}

class _Details extends DetailsController {
  @override
  DetailsState build(String itemUrl) => DetailsState(item: _item);

  void publish(MultimediaItem item) => state = state.copyWith(item: item);
}

class _Files extends DownloadedFiles {
  final removed = <String>[];

  @override
  Map<String, File?> build() => {};

  @override
  void removeFile(String key) => removed.add(key);
}

class _Launch extends PlaybackLauncher {
  _Launch(super.ref);
  int calls = 0;
  bool currentRoute = false;
  String? identity;
  MultimediaItem? base;
  MultimediaItem? details;
  Episode? episode;
  Future<String?> Function()? localFile;

  @override
  Future<void> play(
    BuildContext context,
    String url, {
    required MultimediaItem baseItem,
    MultimediaItem? detailedItem,
    Episode? episode,
    StreamResult? preselectedSource,
    Future<String?> Function()? resolveUrl,
    Future<void> Function()? onMissingFile,
  }) async {
    calls++;
    currentRoute = ModalRoute.of(context)?.isCurrent ?? false;
    identity = url;
    base = baseItem;
    details = detailedItem;
    this.episode = episode;
    localFile = resolveUrl;
  }
}

class _Mount {
  final probe = _Probe();
  late final downloads = _Downloads(_snapshot(probe, 'original'));
  final details = _Details();
  final files = _Files();
  late _Launch launch;
  late final File file;

  final dialog = find.byType(DownloadManagementDialog);
  AppLocalizations labels(WidgetTester t) => AppLocalizations.of(t.element(dialog))!;

  Future<void> start(WidgetTester t) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    final previousHighlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    final temp = Directory.systemTemp.createTempSync('download-dialog-work-');
    file = File('${temp.path}/episode.mp4')..writeAsBytesSync([0, 1, 2, 3]);
    addTearDown(() {
      t.view.reset();
      debugDefaultTargetPlatformOverride = previousPlatform;
      FocusManager.instance.highlightStrategy = previousHighlight;
      temp.deleteSync(recursive: true);
    });
    await t.pumpWidget(ProviderScope(
      overrides: [
        detailsControllerProvider(detailsControllerKey(_item)).overrideWith(() => details),
        downloadedFilesProvider.overrideWith(() => files),
        downloadsProvider.overrideWith(() => downloads),
        playbackLauncherProvider.overrideWith((ref) => launch = _Launch(ref)),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.iOS),
        builder: (_, child) => RepaintBoundary(key: _frame, child: child!),
        home: Scaffold(body: Center(child: Builder(builder: (context) => TextButton(
          onPressed: () => DownloadManagementDialog.show(context, _item, file, episode: _episode),
          child: const Text('إدارة التنزيل'),
        )))),
      ),
    ));
    // The dialog must still activate a cold archive provider without making
    // the user press Delete first.
    expect(downloads.boots, 0);
    await t.tap(find.text('إدارة التنزيل'));
    await t.pumpAndSettle();
    expect(dialog, findsOneWidget);
    expect(downloads.boots, 1);
  }

  Future<void> openDelete(WidgetTester t, AppLocalizations l10n) async {
    await t.tap(find.text(l10n.delete));
    await t.pumpAndSettle();
    expect(find.text(l10n.yesDelete), findsOneWidget);
  }
}

Future<String> _pixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256.convert(bytes.buffer.asUint8List(
        bytes.offsetInBytes, bytes.lengthInBytes,
      )).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final readex = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets('saved episode management does not redraw for unrelated transfer telemetry', (t) async {
    final h = _Mount();
    await h.start(t);
    final l10n = h.labels(t);
    final route = ModalRoute.of(t.element(h.dialog));
    final alert = find.byType(AlertDialog);
    final buttons = find.descendant(of: h.dialog, matching: find.byType(CustomButton));
    final play = find.widgetWithText(FilledButton, l10n.playNow);
    expect(buttons, findsNWidgets(3));
    expect(Directionality.of(t.element(h.dialog)), TextDirection.rtl);
    final focus = t.widget<FilledButton>(play).focusNode!;
    focus.requestFocus();
    await t.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(focus));
    final dialogElement = t.element(h.dialog);
    final alertElement = t.element(alert);
    final buttonElements = buttons.evaluate().toSet();
    final alertRect = t.getRect(alert);
    final playRect = t.getRect(play);
    final frames = <String>[await _pixels(t)];
    h.probe.statusReads = 0;
    var dialogBuilds = 0, alertBuilds = 0, buttonBuilds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (identical(element, dialogElement)) dialogBuilds++;
      if (identical(element, alertElement)) alertBuilds++;
      if (buttonElements.contains(element)) buttonBuilds++;
    };
    try {
      for (var tick = 1; tick <= _ticks; tick++) {
        h.downloads.publish(_snapshot(h.probe, 'original', tick: tick));
        await t.pump(const Duration(milliseconds: 16));
        expect(ModalRoute.of(t.element(h.dialog)), same(route));
        expect(t.element(alert), same(alertElement));
        expect(buttons.evaluate(), unorderedEquals(buttonElements));
        expect(t.getRect(alert), alertRect);
        expect(t.getRect(play), playRect);
        expect(t.widget<FilledButton>(play).focusNode, same(focus));
        expect(FocusManager.instance.primaryFocus, same(focus));
        expect(h.downloads.requests, isEmpty);
        if (tick % 4 == 0) frames.add(await _pixels(t));
      }
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    final reads = h.probe.statusReads;
    debugPrint('DOWNLOAD_MANAGEMENT_WORK ticks=$_ticks rows=${_unrelatedCount + 6} '
        'dialog=$dialogBuilds alert=$alertBuilds buttons=$buttonBuilds statusReads=$reads');
    debugPrint('DOWNLOAD_MANAGEMENT_FRAMES ${frames.join(",")}');
    expect(dialogBuilds, _stock ? _ticks : 0);
    expect(alertBuilds, _stock ? _ticks : 0);
    expect(buttonBuilds, _stock ? _ticks * 3 : 0);
    expect(reads, _stock ? _ticks * (_unrelatedCount + 6) : 0);
    expect(frames, everyElement(frames.first));
    expect(h.downloads.boots, 1);
  });

  testWidgets('delete selects the latest completed matching task and episode alias at the tap', (t) async {
    final h = _Mount();
    await h.start(t);
    final l10n = h.labels(t);
    final newer = _snapshot(h.probe, 'newer-before-tap');
    h.downloads.publish(newer);
    await t.pumpAndSettle();
    await h.openDelete(t, l10n);
    await t.tap(find.text(l10n.yesDelete));
    await t.pumpAndSettle();
    expect(h.downloads.requests, hasLength(1));
    expect(h.downloads.requests.single, hasLength(2));
    expect(h.downloads.requests.single[0], same(newer[0]));
    expect(h.downloads.requests.single[1], same(newer[1]));
    expect(h.downloads.requests.single.map((row) => row.id), [
      'newer-before-tap-target', 'newer-before-tap-episode-alias',
    ]);
    expect(h.files.removed, [downloadedFileKey(_item, episode: _episode)]);
    expect(h.dialog, findsNothing);
  });

  testWidgets('held confirmation never retargets a replacement, cancellation and retry stay exact', (t) async {
    final h = _Mount();
    await h.start(t);
    final l10n = h.labels(t);
    await h.openDelete(t, l10n);
    final replacement = _snapshot(h.probe, 'after-confirmation-open');
    h.downloads.publish(replacement);
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.yesDelete));
    await t.pumpAndSettle();
    expect(h.downloads.requests, hasLength(1));
    expect(h.downloads.requests.single.map((row) => row.id), [
      'original-target', 'original-episode-alias',
    ]);
    expect(h.files.removed, isEmpty);
    expect(h.dialog, findsOneWidget);

    await h.openDelete(t, l10n);
    await t.tap(find.text(l10n.no));
    await t.pumpAndSettle();
    expect(h.downloads.requests, hasLength(1));
    expect(h.dialog, findsOneWidget);

    await h.openDelete(t, l10n);
    await t.tap(find.text(l10n.yesDelete));
    await t.pumpAndSettle();
    expect(h.downloads.requests, hasLength(2));
    expect(h.downloads.requests.last, hasLength(2));
    expect(h.downloads.requests.last[0], same(replacement[0]));
    expect(h.downloads.requests.last[1], same(replacement[1]));
    expect(h.files.removed, [downloadedFileKey(_item, episode: _episode)]);
    expect(h.dialog, findsNothing);
  });

  testWidgets('play still uses refreshed details and the admitted local episode', (t) async {
    final h = _Mount();
    await h.start(t);
    final l10n = h.labels(t);
    final updated = _item.copyWith(title: 'عنوان الأنمي المحدّث');
    h.details.publish(updated);
    await t.pumpAndSettle();
    expect(find.textContaining(updated.title), findsOneWidget);
    await t.tap(find.text(l10n.playNow));
    await t.pumpAndSettle();
    expect(h.launch.calls, 1);
    expect(h.launch.currentRoute, isTrue);
    expect(h.launch.identity, _episode.url);
    expect(h.launch.base, same(updated));
    expect(h.launch.details, same(updated));
    expect(h.launch.episode, same(_episode));
    expect(await t.runAsync(() => h.launch.localFile!()), h.file.absolute.path);
    h.file.deleteSync();
    expect(await t.runAsync(() => h.launch.localFile!()), isNull);
    expect(h.downloads.requests, isEmpty);
    expect(h.dialog, findsNothing);
  });
}
