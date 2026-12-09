import 'dart:async';
import 'dart:io';

import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_persistent_storage_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/manga_chapter_transport_v2.dart';
import 'package:animewitcher/core/storage/download_persistence_worker.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/manga_image_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final originalPathProvider = PathProviderPlatform.instance;
  late Directory root;
  const connectivity = MethodChannel('dev.fluttercommunity.plus/connectivity');
  const connectivityStatus =
      MethodChannel('dev.fluttercommunity.plus/connectivity_status');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('aw_manga_gateway_');
    messenger.setMockMethodCallHandler(connectivity, (_) async => ['none']);
    messenger.setMockMethodCallHandler(connectivityStatus, (_) async => null);
  });

  tearDownAll(() async {
    configuredFileDownloaderV2().destroy();
    await DownloadPersistenceWorker.forDirectory('${root.path}/support').close();
    PathProviderPlatform.instance = originalPathProvider;
    messenger.setMockMethodCallHandler(connectivity, null);
    messenger.setMockMethodCallHandler(connectivityStatus, null);
    await root.delete(recursive: true);
  });

  setUp(() {
    PathProviderPlatform.instance = _MangaTestPathProvider(root.path);
  });

  test('production background gateway exposes manga chapter transport', () async {
    final gateway = PackageBackgroundDownloaderGateway(
      initializePackage: () async {},
    );

    final downloader = configuredFileDownloaderV2();
    expect(await downloader.ready, isTrue);
    expect(downloader.database.storage, isA<DownloadPersistentStorageV2>());
    expect(configuredFileDownloaderV2(), same(downloader));
    expect(gateway, isA<MangaChapterGatewayV2>());
  });

  test('stale completed manga child is discarded when page file vanished', () async {
    final temp = await Directory.systemTemp.createTemp('aw_manga_stale_child_');
    addTearDown(() => temp.delete(recursive: true));
    var removed = 0;

    final reusable = await reusableMangaPageHandleV2(
      existing: _CompleteHandle('chapter_p0001'),
      destinationPath: '${temp.path}/0001.webp',
      removeTracking: () async => removed++,
    );

    expect(reusable, isNull);
    expect(removed, 1);
  });

  test('completed manga child is reusable while page file is valid', () async {
    final temp = await Directory.systemTemp.createTemp('aw_manga_valid_child_');
    addTearDown(() => temp.delete(recursive: true));
    final file = File('${temp.path}/0001.webp');
    await file.writeAsBytes(tinyMangaPng);
    var removed = 0;
    final handle = _CompleteHandle('chapter_p0001');

    final reusable = await reusableMangaPageHandleV2(
      existing: handle,
      destinationPath: file.path,
      removeTracking: () async => removed++,
    );

    expect(reusable, same(handle));
    expect(removed, 0);
  });

  test('disabled manga notifications preserve page task identity without a group label', () async {
    const page = MangaChapterPageTaskV2(
      taskId: 'chapter-with-an-earlier_p0001-suffix_p0017',
      pageIndex: 16,
      url: 'http://127.0.0.1/fixture.webp',
      headers: <String, String>{},
      destinationPath: 'manga/fixture/0017.webp',
      retries: 2,
    );
    final silent = await packageMangaPageTaskForV2(
      page, userInitiated: true, showRunningNotification: false,
    );
    expect(silent.notificationConfig, isNull);
    expect(silent.taskId, page.taskId);
    final audible = await packageMangaPageTaskForV2(page, userInitiated: true);
    expect(audible.notificationConfig?.groupNotificationId, 'manga_chapter-with-an-earlier_p0001-suffix');
  });

  test('recovered paused manga child resumes before reuse', () async {
    final handle = _PausedHandle('chapter_p0001', resumeAccepted: true);
    var removed = 0;

    final reusable = await reusableMangaPageHandleV2(
      existing: handle,
      destinationPath: 'unused.webp',
      removeTracking: () async => removed++,
    );

    expect(reusable, same(handle));
    expect(handle.resumeCalls, 1);
    expect(handle.cancelCalls, 0);
    expect(removed, 0);
  });

  test('unresumable paused manga child is replaced instead of staying parked', () async {
    final handle = _PausedHandle('chapter_p0001', resumeAccepted: false);
    var removed = 0;

    final reusable = await reusableMangaPageHandleV2(
      existing: handle,
      destinationPath: 'unused.webp',
      removeTracking: () async => removed++,
    );

    expect(reusable, isNull);
    expect(handle.resumeCalls, 1);
    expect(handle.cancelCalls, 1);
    expect(removed, 1);
  });

  test(
    'manga page tasks share one running notification without page completions',
    () async {
      final firstPageTask = await packageMangaPageTaskForV2(
        const MangaChapterPageTaskV2(
          taskId: 'chapter_p0001',
          pageIndex: 0,
          url: 'https://cdn.test/0001.webp',
          headers: <String, String>{'Referer': 'https://manga.test/'},
          destinationPath: 'manga/test/0001.webp',
          retries: 2,
        ),
        userInitiated: true,
      );
      final secondPageTask = await packageMangaPageTaskForV2(
        const MangaChapterPageTaskV2(
          taskId: 'chapter_p0002',
          pageIndex: 1,
          url: 'https://cdn.test/0002.webp',
          headers: <String, String>{'Referer': 'https://manga.test/'},
          destinationPath: 'manga/test/0002.webp',
          retries: 2,
        ),
        userInitiated: true,
      );

      expect(firstPageTask, isA<DownloadTask>());
      expect(firstPageTask, isNot(isA<ParallelDownloadTask>()));
      expect(firstPageTask.group, kDownloadV2SilentPackageGroup);
      expect(firstPageTask.taskId, 'chapter_p0001');
      expect(firstPageTask.notificationConfig, isNotNull);
      expect(
        firstPageTask.notificationConfig!.groupNotificationId,
        'manga_chapter',
      );
      expect(firstPageTask.notificationConfig!.running, isNotNull);
      expect(firstPageTask.notificationConfig!.complete, isNull);
      expect(
        secondPageTask.notificationConfig!.groupNotificationId,
        'manga_chapter',
      );
      expect(secondPageTask.notificationConfig!.complete, isNull);
    },
  );
}

final class _CompleteHandle implements DownloadTransportHandle {
  _CompleteHandle(this.taskId);

  @override
  final String taskId;

  @override
  DownloadTransportSnapshot get current => DownloadTransportSnapshot(
        taskId: taskId,
        status: DownloadTransportStatus.complete,
        progress: 1,
      );

  @override
  Stream<DownloadTransportSnapshot> get snapshots =>
      const Stream<DownloadTransportSnapshot>.empty();

  @override
  Future<bool> pause() async => false;

  @override
  Future<bool> resume() async => false;

  @override
  Future<bool> cancel() async => true;
}



final class _PausedHandle implements DownloadTransportHandle {
  _PausedHandle(this.taskId, {required this.resumeAccepted});

  @override
  final String taskId;
  final bool resumeAccepted;
  int resumeCalls = 0;
  int cancelCalls = 0;
  DownloadTransportStatus status = DownloadTransportStatus.paused;

  @override
  DownloadTransportSnapshot get current => DownloadTransportSnapshot(
        taskId: taskId,
        status: status,
        progress: 0.4,
      );

  @override
  Stream<DownloadTransportSnapshot> get snapshots =>
      const Stream<DownloadTransportSnapshot>.empty();

  @override
  Future<bool> pause() async => true;

  @override
  Future<bool> resume() async {
    resumeCalls++;
    return resumeAccepted;
  }

  @override
  Future<bool> cancel() async {
    cancelCalls++;
    status = DownloadTransportStatus.canceled;
    return true;
  }
}

final class _MangaTestPathProvider extends PathProviderPlatform {
  _MangaTestPathProvider(this.root);

  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => '$root/support';

  @override
  Future<String?> getApplicationDocumentsPath() async => '$root/documents';

  @override
  Future<String?> getTemporaryPath() async => root;
}
