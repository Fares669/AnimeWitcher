import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/data/models/github_release.dart';
import 'package:animewitcher/core/extensions/providers/anime3rb_webview_solver.dart';
import 'package:animewitcher/core/platform/platform_capabilities.dart';
import 'package:animewitcher/core/providers/update_provider.dart';
import 'package:animewitcher/core/services/download_concurrency.dart';
import 'package:animewitcher/core/services/download_v2/download_transport_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/external_player_service.dart';
import 'package:animewitcher/core/services/update_service.dart';
import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/features/manga/reader/manga_reader_image_actions.dart';
import 'package:animewitcher/features/player/presentation/local_video_launcher.dart';
import 'package:animewitcher/features/settings/presentation/account_image_input.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const tizen = PlatformCapabilities.forEnvironment(
    isWeb: false,
    operatingSystem: 'tizen',
  );

  setUp(() {
    PlatformCapabilities.debugOverride = tizen;
  });

  tearDown(() {
    PlatformCapabilities.debugOverride = null;
    debugDefaultTargetPlatformOverride = null;
  });

  group('ExternalPlayerService on Tizen', () {
    test('returns empty players and false on launch even when host is Linux', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;

      expect(ExternalPlayerService.instance.getPlayersForPlatform(), isEmpty);
      expect(ExternalPlayerService.instance.getPlayerById('vlc'), isNull);
      final launched = await ExternalPlayerService.instance.launch(
        'https://example.invalid/episode.mp4',
        playerId: 'vlc',
      );
      expect(launched, isFalse);
    });
  });

  group('UpdateController on Tizen', () {
    test('stays UpdateInitial and skips update service calls', () async {
      final service = _RecordingUpdateService();
      final container = ProviderContainer(
        overrides: [
          updateServiceProvider.overrideWithValue(service),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(updateControllerProvider), isA<UpdateInitial>());

      final notifier = container.read(updateControllerProvider.notifier);
      await notifier.checkForUpdates();
      expect(container.read(updateControllerProvider), isA<UpdateInitial>());
      expect(service.checkCalls, 0);

      final release = GithubRelease(
        tagName: 'v9.9.9',
        htmlUrl: 'https://example.invalid/release',
        body: '',
        assets: const [],
        prerelease: false,
      );
      await notifier.downloadAndInstall(release);
      expect(container.read(updateControllerProvider), isA<UpdateInitial>());
      expect(service.findAssetCalls, 0);
      expect(service.downloadCalls, 0);
    });
  });

  group('Download V2 noop gateway on Tizen', () {
    test('provider returns NoopBackgroundDownloaderGateway', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final gateway = container.read(backgroundDownloaderGatewayV2Provider);
      expect(gateway, isA<NoopBackgroundDownloaderGateway>());
    });

    test('initializes cleanly and never throws on queue/pause/resume/cancel/status calls', () async {
      const gateway = NoopBackgroundDownloaderGateway();

      await gateway.initialize();
      expect(await gateway.rehydrate(), isEmpty);
      expect(await gateway.attach('aw_v2_missing'), isNull);
      await gateway.removeTracking('aw_v2_missing');

      final handle = await gateway.start(
        const DownloadTaskSpecV2(
          taskId: 'aw_v2_task_1',
          url: 'https://example.invalid/video.mp4',
          destinationPath: '/tmp/video.mp4',
          headers: <String, String>{},
          allowPause: true,
          retries: 0,
          parallelChunks: 1,
        ),
      );

      expect(handle.taskId, 'aw_v2_task_1');
      expect(handle.current.status, DownloadTransportStatus.canceled);
      expect(handle.current.isFinal, isTrue);
      expect(handle.isSettled, isTrue);
      expect(await handle.snapshots.isEmpty, isTrue);
      expect(await handle.pause(), isFalse);
      expect(await handle.resume(), isFalse);
      expect(await handle.cancel(), isTrue);
    });

    test('setDownloadNotificationPrefs skips FileDownloader on Tizen', () async {
      final repo = _FakeSettingsRepository();
      final container = ProviderContainer(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(container.dispose);

      await container
          .read(generalSettingsProvider.notifier)
          .setDownloadNotificationPrefs(DownloadNotificationPrefs.enabled);

      expect(repo.savedNotificationPrefs, isNotNull);
      expect(repo.savedNotificationPrefs!.noneEnabled, isFalse);
      expect(
        container.read(generalSettingsProvider).downloadNotifications.running,
        isTrue,
      );
    });
  });

  group('Anime3rbWebViewSolver on Tizen', () {
    test('reports unsupported and skips WebView entry points even on iOS target', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

      expect(Anime3rbWebViewSolver.isSupported, isFalse);

      final solver = Anime3rbWebViewSolver.instance;
      expect(
        await solver.solveCloudflareChallenge(Uri.parse('https://anime3rb.com/')),
        isNull,
      );
      expect(
        await solver.solveVid3rbTurnstile(
          Uri.parse('https://video.vid3rb.com/player/test'),
        ),
        isNull,
      );
      expect(
        await solver.fetchViaWebView(Uri.parse('https://anime3rb.com/titles')),
        isNull,
      );
      solver.disposeParkedSession();
    });
  });

  group('file_picker and share_plus guards on Tizen', () {
    test('local video playback and picker are disabled', () async {
      expect(supportsLocalVideoPlayback, isFalse);
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final picked = await container.read(localVideoPickerProvider)();
      expect(picked, isNull);
    });

    test('account image reader refuses unsupported platform', () async {
      final file = _FakePlatformFile(
        name: 'avatar.png',
        Uint8List.fromList(const [1, 2, 3]),
      );
      await expectLater(
        () => readAnimeWitcherAccountImage(file),
        throwsA(
          isA<AnimeWitcherAccountException>().having(
            (e) => e.code,
            'code',
            'file-picker-unsupported',
          ),
        ),
      );
    });

    test('manga reader image share returns cleanly without invoking plugin', () async {
      await shareMangaReaderPageImage(
        bytes: Uint8List.fromList(const [0x89, 0x50, 0x4E, 0x47]),
        fileName: 'page_1.png',
      );
    });
  });
}

class _RecordingUpdateService extends Fake implements UpdateService {
  int checkCalls = 0;
  int findAssetCalls = 0;
  int downloadCalls = 0;

  @override
  Future<GithubRelease?> checkForUpdate() async {
    checkCalls++;
    return null;
  }

  @override
  Future<GithubAsset?> findPlatformAsset(GithubRelease release) async {
    findAssetCalls++;
    return null;
  }
}

final class _FakePlatformFile extends PlatformFile {
  _FakePlatformFile(this._bytes, {required this.name});

  @override
  final String name;
  final Uint8List _bytes;

  @override
  Uri get uri => Uri.parse('file:///$name');

  @override
  Never get xFile => throw UnsupportedError('Not used in this test.');

  @override
  int? lengthSync() => _bytes.length;

  @override
  Future<int?> length() async => _bytes.length;

  @override
  Future<Uint8List> readAsBytes() async => _bytes;

  @override
  Stream<Uint8List> readAsByteStream() => Stream<Uint8List>.value(_bytes);
}

final class _FakeSettingsRepository extends Fake implements SettingsRepository {
  DownloadNotificationPrefs? savedNotificationPrefs;

  @override
  List<String> getTaskbarOrder() => const <String>[];

  @override
  Set<String> getHiddenTaskbarItems() => const <String>{};

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) => defaultValue;

  @override
  String getDefaultHomeScreen() => '/home';

  @override
  bool isAlwaysOnTop() => false;

  @override
  int getDownloadConcurrency() => 1;

  @override
  int getDownloadParallelParts() => 1;

  @override
  DownloadNotificationPrefs getDownloadNotificationPrefs() =>
      savedNotificationPrefs ?? DownloadNotificationPrefs.disabled;

  @override
  Future<void> setDownloadNotificationPrefs(
    DownloadNotificationPrefs prefs,
  ) async {
    savedNotificationPrefs = prefs;
  }

  bool _iosContinuedProcessingEnabled = true;

  @override
  bool getIosContinuedProcessingEnabled() => _iosContinuedProcessingEnabled;

  @override
  Future<void> setIosContinuedProcessingEnabled(bool enabled) async {
    _iosContinuedProcessingEnabled = enabled;
  }

  bool _iosBackgroundLocationEnabled = false;

  @override
  bool getIosBackgroundLocationEnabled() => _iosBackgroundLocationEnabled;

  @override
  Future<void> setIosBackgroundLocationEnabled(bool enabled) async {
    _iosBackgroundLocationEnabled = enabled;
  }
}
