import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/details/presentation/details_controller.dart';
import 'package:animewitcher/features/details/presentation/downloaded_file_provider.dart';
import 'package:animewitcher/features/details/presentation/playback_launcher.dart';
import 'package:animewitcher/features/details/presentation/widgets/download_management_dialog.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final _item = MultimediaItem(
  title: 'المسلسل الذي نريد أن نشاهده من التنزيلات بعد انقطاع الإنترنت',
  url: 'https://example.test/series',
  posterUrl: '',
  provider: 'own.anime',
);
final _episode = Episode(
  name: 'الحلقة الأخيرة من السلسلة الطويلة الممتعة',
  url: 'https://example.test/episode',
  episode: 15,
  season: 2,
  posterUrl: '',
);

class _Details extends DetailsController {
  @override
  DetailsState build(String itemUrl) => DetailsState(item: _item);
}

class _Files extends DownloadedFiles {
  @override
  Map<String, File?> build() => {};
}

DownloadItem _download(String id, MultimediaItem item) => DownloadItem(
  item: item,
  episode: _episode,
  task: DownloadTaskPresentation(
    taskId: id,
    url: 'https://example.test/file',
    filename: '$id.mp4',
    metaData: _episode.url,
  ),
  progress: 1,
  timestamp: 0,
  status: TaskStatus.complete,
);

class _Downloads extends DownloadsNotifier {
  final removed = <String>[];
  Completer<bool>? gate;
  @override
  Future<List<DownloadItem>> build() async => [
    _download('ours', _item),
    _download('other', _item.copyWith(provider: 'other.anime')),
  ];
  @override
  Future<bool> removeDownloads(List<DownloadItem> items) async {
    removed.addAll(items.map((item) => item.id));
    return await gate?.future ?? true;
  }
}

class _Launch extends PlaybackLauncher {
  _Launch(super.ref);
  bool current = false;
  String? routedOn;
  String? identity;
  Future<String?> Function()? resolveLocalUrl;
  Episode? picked;
  int calls = 0;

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
    final route = ModalRoute.of(context);
    current = route?.isCurrent ?? false;
    routedOn = route?.settings.name;
    identity = url;
    picked = episode;
    resolveLocalUrl = resolveUrl;
    calls++;
  }
}

class _Mount {
  final downloads = _Downloads();
  late _Launch launch;
  late final File file;
  final navKey = GlobalKey<NavigatorState>();

  Future<void> start(
    WidgetTester t, {
    Size size = const Size(390, 844),
    double scale = 1,
  }) async {
    final temp = Directory.systemTemp.createTempSync(
      'download-management-test-',
    );
    addTearDown(() => temp.deleteSync(recursive: true));
    file = File('${temp.path}/download.mp4')..writeAsBytesSync([0, 1, 2, 3]);
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          detailsControllerProvider(detailsControllerKey(_item))
              .overrideWith(_Details.new),
          downloadedFilesProvider.overrideWith(_Files.new),
          downloadsProvider.overrideWith(() => downloads),
          playbackLauncherProvider.overrideWith((ref) => launch = _Launch(ref)),
        ],
        child: MaterialApp(
          navigatorKey: navKey,
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(platform: TargetPlatform.iOS),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => DownloadManagementDialog.show(
                  context,
                  _item,
                  file,
                  episode: _episode,
                ),
                child: const Text('إدارة التنزيل'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('إدارة التنزيل'));
    await t.pumpAndSettle();
  }
}

void main() {
  testWidgets('C447 Play now hands the saved episode to a current route', (
    t,
  ) async {
    final mount = _Mount();
    await mount.start(t);
    await t.tap(find.text('تشغيل الآن'));
    await t.pumpAndSettle();
    expect(mount.launch.calls, 1);
    expect(mount.launch.current, isTrue);
    expect(mount.launch.routedOn, '/');
    expect(mount.launch.identity, _episode.url);
    expect(mount.launch.picked, same(_episode));
    expect(find.text('إدارة التنزيل').hitTestable(), findsOneWidget);
  });

  testWidgets(
    'C448 saved episode does not fall back to streaming if file disappeared',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      await t.tap(find.text('تشغيل الآن'));
      await t.pumpAndSettle();
      final read = mount.launch.resolveLocalUrl;
      expect(read, isNotNull);
      final resolved = await t.runAsync(() => read!());
      expect(resolved, mount.file.absolute.path);
      mount.file.deleteSync();
      final notAvailable = await t.runAsync(() => read!());
      expect(notAvailable, isNull);
    },
  );

  testWidgets(
    'C449 confirmed delete keeps other providers download with same URL',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      final l10n = AppLocalizations.of(
        t.element(find.byType(DownloadManagementDialog)),
      )!;
      await t.tap(find.text(l10n.delete));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.yesDelete));
      await t.pumpAndSettle();
      expect(mount.downloads.removed, ['ours']);
      expect(mount.file.existsSync(), isTrue);
    },
  );

  testWidgets('C450 delete cancellation never touches downloaded records', (
    t,
  ) async {
    final mount = _Mount();
    await mount.start(t);
    final l10n = AppLocalizations.of(
      t.element(find.byType(DownloadManagementDialog)),
    )!;
    await t.tap(find.text(l10n.delete));
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.no));
    await t.pumpAndSettle();
    expect(mount.downloads.removed, isEmpty);
    expect(find.byType(DownloadManagementDialog), findsOneWidget);
  });

  testWidgets(
    'C451 tall title does not cover local-play button at large iOS text',
    (t) async {
      final mount = _Mount();
      await mount.start(t, size: const Size(320, 412), scale: 2);
      expect(t.takeException(), isNull);
      expect(find.text('تشغيل الآن').hitTestable(), findsOneWidget);
      expect(find.byType(DownloadManagementDialog), findsOneWidget);
    },
  );

  testWidgets(
    'C456 scheduled deletion cannot close a new route over the dialog',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      mount.downloads.gate = Completer<bool>();
      final l10n = AppLocalizations.of(
        t.element(find.byType(DownloadManagementDialog)),
      )!;
      await t.tap(find.text(l10n.delete));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.yesDelete));
      await t.pumpAndSettle();
      expect(mount.downloads.removed, isNotEmpty);
      unawaited(
        mount.navKey.currentState!.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('صفحة تغطي الحوار')),
          ),
        ),
      );
      await t.pumpAndSettle();
      mount.downloads.gate!.complete(true);
      await t.pumpAndSettle();
      expect(find.text('صفحة تغطي الحوار'), findsOneWidget);
    },
  );
}
