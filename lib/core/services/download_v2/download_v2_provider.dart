import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../account/animewitcher_comment_models.dart'
    show animeWitcherNativeProviderId;
import '../../domain/entity/manga.dart';
import '../../extensions/base_provider.dart';
import '../../extensions/extension_manager.dart';
import '../../platform/platform_capabilities.dart';
import '../../storage/settings_repository.dart';
import '../../storage/storage_service.dart';
import '../download_concurrency.dart';
import '../download_url_refresh.dart';
import '../gopeed/gopeed_android_foreground_service.dart';
import '../gopeed/gopeed_client.dart';
import '../gopeed/gopeed_continued_processing.dart';
import '../gopeed/gopeed_desktop_tray.dart';
import '../gopeed/gopeed_download_gateway.dart';
import '../gopeed/gopeed_location_keep_alive.dart';
import '../gopeed/libgopeed_channel.dart';
import '../gopeed/libgopeed_worker.dart';
import 'download_artwork_store_v2.dart';
import 'download_integrity_verifier_v2.dart';
import 'download_manager_v2.dart';
import 'download_session_summary_v2.dart';
import 'download_source_resolver_v2.dart';
import 'download_transport_v2.dart';
import 'download_v2_diagnostics.dart';
import 'download_v2_models.dart';
import 'logical_download_store_v2.dart';
import 'manga_chapter_transport_v2.dart';

/// Durable application-owned V2 metadata, separate from libgopeed's BoltDB.
final logicalDownloadStoreV2Provider = Provider<LogicalDownloadStoreV2>((ref) {
  return HiveLogicalDownloadStoreV2();
});

final gopeedAndroidForegroundServiceProvider =
    Provider<GopeedAndroidForegroundService>((ref) {
      return GopeedAndroidForegroundService();
    });

final gopeedDesktopTrayProvider = Provider<GopeedDesktopTray>((ref) {
  final tray = GopeedDesktopTray();
  ref.onDispose(() {
    unawaited(tray.dispose());
  });
  return tray;
});

final gopeedContinuedProcessingProvider = Provider<GopeedContinuedProcessing>((
  ref,
) {
  return GopeedContinuedProcessing();
});

final gopeedLocationKeepAliveProvider = Provider<GopeedLocationKeepAlive>((
  ref,
) {
  return GopeedLocationKeepAlive();
});

final iosContinuedProcessingSupportedProvider = FutureProvider<bool>((ref) {
  if (!PlatformCapabilities.current.supportsBackgroundDownloads ||
      !Platform.isIOS) {
    return Future<bool>.value(false);
  }
  return ref.read(gopeedContinuedProcessingProvider).isSupported();
});

/// The single Gopeed-backed transport authority used by Download Manager V2.
final gopeedDownloadGatewayProvider = Provider<GopeedDownloadGateway>((ref) {
  final foregroundService = ref.read(gopeedAndroidForegroundServiceProvider);
  final desktopTray = ref.read(gopeedDesktopTrayProvider);
  final locationKeepAlive = ref.read(gopeedLocationKeepAliveProvider);
  final settingsRepo = ref.read(settingsRepositoryProvider);
  final caps = PlatformCapabilities.current;
  final isAndroid = !caps.isWeb && !caps.isTizen && Platform.isAndroid;
  final isIOS = !caps.isWeb && !caps.isTizen && Platform.isIOS;
  final isDesktop = caps.isDesktopOS;

  var notificationPrefs = settingsRepo.getDownloadNotificationPrefs();
  var lastActiveCount = 0;
  var lastBytesPerSec = 0.0;

  void applyActiveCount(int count, double bytesPerSec) {
    final normalizedCount = count < 0 ? 0 : count;
    final normalizedSpeed = bytesPerSec > 0 ? bytesPerSec : 0.0;
    lastActiveCount = normalizedCount;
    lastBytesPerSec = normalizedSpeed;

    final nextSummary = normalizedCount > 0
        ? DownloadSessionSummaryV2(
            currentIndex: 1,
            batchTotal: normalizedCount,
            totalSpeedBytesPerSecond: normalizedSpeed,
          )
        : const DownloadSessionSummaryV2.inactive();
    if (downloadSessionSummaryNotifier.value != nextSummary) {
      downloadSessionSummaryNotifier.value = nextSummary;
    }

    if (isAndroid) {
      unawaited(
        foregroundService.update(
          activeCount: normalizedCount,
          bytesPerSec: notificationPrefs.running ? normalizedSpeed : 0,
        ),
      );
    }
    if (isIOS) {
      if (settingsRepo.getIosBackgroundLocationEnabled() &&
          normalizedCount > 0) {
        unawaited(locationKeepAlive.start());
      } else {
        unawaited(locationKeepAlive.stop());
      }
    }
    if (isDesktop) {
      desktopTray.updateActiveDownloads(
        normalizedCount,
        bytesPerSec: normalizedSpeed,
      );
    }
  }

  Future<void> prefsApplier(DownloadNotificationPrefs prefs) async {
    notificationPrefs = prefs;
    if (isAndroid && lastActiveCount > 0) {
      await foregroundService.update(
        activeCount: lastActiveCount,
        bytesPerSec: prefs.running ? lastBytesPerSec : 0,
      );
    }
  }

  downloadNotificationPrefsApplier = prefsApplier;

  final client = GopeedClient(
    transport: Platform.isAndroid || Platform.isIOS
        ? LibgopeedChannel()
        : LibgopeedWorker(),
  );
  final gateway = GopeedDownloadGateway(
    client: client,
    ownsClient: true,
    onActiveTaskCountChanged: applyActiveCount,
    capabilities: caps,
  );

  ref.onDispose(() {
    if (identical(downloadNotificationPrefsApplier, prefsApplier)) {
      downloadNotificationPrefsApplier = null;
    }
    unawaited(gateway.dispose());
  });
  return gateway;
});

final backgroundDownloaderGatewayV2Provider =
    Provider<BackgroundDownloaderGateway>((ref) {
      if (!PlatformCapabilities.current.supportsBackgroundDownloads) {
        return const NoopBackgroundDownloaderGateway();
      }
      return ref.watch(gopeedDownloadGatewayProvider);
    });

/// Production source renewal adapter.
final downloadSourceResolverV2Provider = Provider<DownloadSourceResolverV2>((
  ref,
) {
  final extensions = ref.read(extensionManagerProvider.notifier);
  return _ProviderDownloadSourceResolverV2(
    DownloadUrlRefresher(providerForId: extensions.getProvider),
  );
});

final mangaChapterPageResolverV2Provider = Provider<MangaChapterPageResolverV2>(
  (ref) {
    final extensions = ref.read(extensionManagerProvider.notifier);
    return ProviderMangaChapterPageResolverV2(extensions.getProvider);
  },
);

/// Diagnostics are no longer recorded in the app. Preserve the injectable
/// sink boundary so download transport and recovery tests need no rewiring.
final downloadDiagnosticsV2Provider = Provider<DownloadDiagnosticsV2>(
  (_) => const NoopDownloadDiagnosticsV2(),
);

final downloadIntegrityVerifierV2Provider =
    Provider<DownloadIntegrityVerifierV2>(
      (_) => const DownloadIntegrityVerifierV2(),
    );

/// Keep-alive production coordinator. Reading this provider and calling
/// [DownloadManagerV2.initialize] is the single application startup hook for
/// V2; individual screens do not create their own managers or gateways.
final downloadManagerV2Provider = Provider<DownloadManagerV2>((ref) {
  late final DownloadManagerV2 manager;
  final extensions = ref.read(extensionManagerProvider.notifier);
  final supportsBackgroundDownloads =
      PlatformCapabilities.current.supportsBackgroundDownloads;
  final artwork = DownloadArtworkObserverV2(
    sourceFor: (record) async {
      final storage = ref.read(storageServiceProvider);
      var metadata = await storage.getDownloadMetadata(record.logicalId.value);
      if (metadata == null ||
          !downloadArtworkMetadataMatchesRecordV2(metadata, record)) {
        metadata = await storage.getDownloadMetadata(record.taskId);
        if (metadata == null ||
            !downloadArtworkMetadataMatchesRecordV2(metadata, record)) {
          return null;
        }
      }
      final item = metadata['item'];
      final episode = metadata['episode'];
      final poster = item is Map ? item['posterUrl'] : null;
      final thumbnail = episode is Map ? episode['posterUrl'] : null;
      final banner = item is Map ? item['bannerUrl'] : null;
      return DownloadArtworkSourceV2(
        posterUrl: poster is String ? poster : null,
        bannerUrl: banner is String ? banner : null,
        episodeUrl: thumbnail is String ? thumbnail : null,
        legacyTaskId: record.taskId,
      );
    },
  );
  manager = DownloadManagerV2(
    store: ref.read(logicalDownloadStoreV2Provider),
    gateway: ref.read(backgroundDownloaderGatewayV2Provider),
    sourceResolver: ref.read(downloadSourceResolverV2Provider),
    mangaChapterPageResolver: ref.read(mangaChapterPageResolverV2Provider),
    integrityVerifier: ref.read(downloadIntegrityVerifierV2Provider),
    diagnostics: ref.read(downloadDiagnosticsV2Provider),
    presentationObservers: <DownloadPresentationObserverV2>[artwork],
    maxConcurrentDownloads: () =>
        ref.read(settingsRepositoryProvider).getDownloadConcurrency(),
    sourceAllowed: (descriptor) {
      final providerId = descriptor['providerId']?.toString().trim() ?? '';
      return providerId.isEmpty ||
          providerId == animeWitcherNativeProviderId ||
          providerId == 'animewitcher.native' ||
          providerId == 'AnimeWitcher' ||
          providerId == 'Local' ||
          providerId == 'Remote' ||
          extensions.getProvider(providerId) != null;
    },
  );
  // iOS suspends Dart shortly after backgrounding, and queue advancement is
  // Dart-only: run a final admission pass (within the configured
  // concurrency cap) while the process is still alive to do it.
  final lifecycleListener = supportsBackgroundDownloads && Platform.isIOS
      ? AppLifecycleListener(
          onStateChange: (state) {
            if (state == AppLifecycleState.hidden ||
                state == AppLifecycleState.paused) {
              unawaited(manager.stageQueuedDownloadsForBackground());
            }
          },
        )
      : null;
  ref.onDispose(() {
    lifecycleListener?.dispose();
    unawaited(manager.dispose());
  });
  return manager;
});

final class ProviderMangaChapterPageResolverV2
    implements MangaChapterPageResolverV2 {
  const ProviderMangaChapterPageResolverV2(this._providerForId);

  final AnimeWitcherProvider? Function(String packageName) _providerForId;

  @override
  Future<List<MangaPage>> resolve(Map<String, Object?> descriptor) async {
    final providerId = descriptor['providerId']?.toString().trim() ?? '';
    final mangaUrl = descriptor['mangaUrl']?.toString().trim() ?? '';
    final mangaId = descriptor['mangaId']?.toString().trim() ?? '';
    final chapterId = descriptor['chapterId']?.toString().trim() ?? '';
    final chapterUrl = descriptor['chapterUrl']?.toString().trim() ?? '';
    final chapterName = descriptor['chapterName']?.toString() ?? '';
    final chapterNumber = double.tryParse(
      descriptor['chapterNumber']?.toString() ?? '',
    );

    if (providerId.isEmpty ||
        mangaUrl.isEmpty ||
        mangaId.isEmpty ||
        chapterId.isEmpty ||
        chapterUrl.isEmpty) {
      throw StateError('Invalid Manga V2 source descriptor');
    }

    final provider = _providerForId(providerId);
    if (provider == null) {
      throw StateError('Manga provider is unavailable: $providerId');
    }

    return provider.refreshMangaChapterPages(
      mangaUrl,
      MangaChapter(
        id: chapterId,
        mangaId: mangaId,
        url: chapterUrl,
        name: chapterName.trim().isEmpty ? chapterId : chapterName,
        number: chapterNumber,
      ),
    );
  }
}

final class _ProviderDownloadSourceResolverV2
    implements DownloadSourceResolverV2 {
  const _ProviderDownloadSourceResolverV2(this._refresher);

  final DownloadUrlRefresher _refresher;

  @override
  Future<ResolvedDownloadSourceV2> resolve(
    Map<String, Object?> descriptor,
  ) async {
    final refreshDescriptor = DownloadUrlRefreshDescriptor.fromJson(descriptor);
    if (refreshDescriptor == null) {
      throw StateError('Invalid V2 download source descriptor');
    }

    final refreshed = await _refresher.refresh(
      refreshDescriptor,
      // The V2 durable record intentionally contains no signed current URL.
      // DownloadUrlRefresher resolves from stable provider/source metadata.
      currentUrl: '',
    );
    if (refreshed == null || refreshed.url.trim().isEmpty) {
      throw StateError('Unable to resolve a fresh V2 download source');
    }

    return ResolvedDownloadSourceV2(
      url: refreshed.url.trim(),
      headers: Map<String, String>.from(refreshed.headers),
    );
  }
}

/// No-op transport gateway used on platforms where background downloads are
/// unavailable (such as Samsung Tizen and Web) so `libgopeed` channels and
/// FFI workers are never instantiated.
final class NoopBackgroundDownloaderGateway
    implements BackgroundDownloaderGateway {
  const NoopBackgroundDownloaderGateway();

  @override
  Future<void> initialize() async {}

  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async =>
      _NoopDownloadTransportHandle(spec.taskId);

  @override
  Future<DownloadTransportHandle?> attach(String taskId) async => null;

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async =>
      const <DownloadTransportHandle>[];

  @override
  Future<void> removeTracking(String taskId) async {}
}

final class _NoopDownloadTransportHandle implements DownloadTransportHandle {
  const _NoopDownloadTransportHandle(this.taskId);

  @override
  final String taskId;

  @override
  DownloadTransportSnapshot get current => DownloadTransportSnapshot(
    taskId: taskId,
    status: DownloadTransportStatus.canceled,
    progress: 0,
    activeConnections: 0,
    failureCategory: DownloadFailureCategory.unknown,
    failureMessage: 'Background downloads are not supported on this platform.',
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
