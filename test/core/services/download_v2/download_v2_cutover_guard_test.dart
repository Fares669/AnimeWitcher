import 'dart:io';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/download_v2/background_downloader_gateway.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_provider.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:animewitcher/features/library/presentation/download_progress_v2_provider.dart';
import 'package:animewitcher/features/library/presentation/downloads_provider.dart';
import 'package:animewitcher/core/services/download_v2/download_task_presentation.dart';
import 'package:animewitcher/core/services/download_v2/download_task_status.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'download_v2_test_support.dart';

void main() {
  group('V2 production cutover', () {
    test('production wiring uses the V2 manager and transport boundary', () {
      final provider = _read(
        'lib/core/services/download_v2/download_v2_provider.dart',
      );
      final main = _read('lib/main.dart');
      final launcher = _read(
        'lib/features/details/presentation/download_launcher.dart',
      );
      final downloads = _read(
        'lib/features/library/presentation/downloads_provider.dart',
      );
      final progressDialog = _read(
        'lib/features/details/presentation/widgets/download_progress_dialog.dart',
      );
      final completed = _read(
        'lib/features/details/presentation/downloaded_file_provider.dart',
      );

      for (final source in <String>[
        provider,
        main,
        launcher,
        downloads,
        progressDialog,
      ]) {
        expect(source, contains('downloadManagerV2Provider'));
      }

      // Completed playback uses the same V2 durable and integrity authorities
      // without waiting for transport recovery to publish its first snapshot.
      expect(completed, contains('logicalDownloadStoreV2Provider'));
      expect(completed, contains('downloadIntegrityVerifierV2Provider'));
      expect(completed, contains('verifier.verify('));
      expect(completed, isNot(contains('manager.records.first')));

      expect(
        provider,
        contains('packageBackgroundDownloaderGatewayV2Provider'),
      );
      expect(
        provider,
        isNot(contains('_MigrationFirstBackgroundDownloaderGateway')),
      );
    });

    test('download management keeps its V2 lifecycle without log UI', () {
      final managementDialog = _read(
        'lib/features/details/presentation/widgets/download_management_dialog.dart',
      );
      expect(managementDialog, contains('deleteLegacyDownloadedVideo(file)'));
      expect(
        File('lib/features/settings/presentation/widgets/download_log_dialog.dart')
            .existsSync(),
        isFalse,
      );
    });

    test('presentation metadata is durable before a V2 writer can start', () {
      final launcher = _read(
        'lib/features/details/presentation/download_launcher.dart',
      );
      final metadataWrite = launcher.indexOf('.saveDownloadMetadata(');
      final transportStart = launcher.indexOf('downloadManager.start(');

      expect(metadataWrite, greaterThanOrEqualTo(0));
      expect(transportStart, greaterThan(metadataWrite));
      expect(
        launcher.substring(metadataWrite, transportStart),
        contains('logicalId.value'),
      );
      expect(launcher, contains('removeDownloadMetadata(logicalId.value)'));
    });

    test('logical variant identity is semantic, never server/source identity', () {
      final launcher = _read(
        'lib/features/details/presentation/download_launcher.dart',
      );

      expect(launcher, contains('downloadVariantKeyV2('));
      expect(launcher, isNot(contains('final variantKey = <String>[')));
    });

    test(
      'progress keeps logical variants distinct as tracking URLs change',
      () async {
        const sharedUrl = 'https://example.invalid/episode';
        const renewedUrl = 'https://example.invalid/episode-renewed';
        final lowId = logicalDownloadIdFor(
          animeId: 'show',
          episodeKey: '1',
          variantKey: 'default|480p',
        );
        final highId = logicalDownloadIdFor(
          animeId: 'show',
          episodeKey: '1',
          variantKey: 'default|1080p',
        );

        DownloadItem row(
          DownloadLogicalId logicalId,
          String trackingUrl,
          double progress,
        ) => DownloadItem(
          task: DownloadTaskPresentation(
            taskId: taskIdForGeneration(logicalId, 1),
            url: trackingUrl,
            filename: '${logicalId.value}.mp4',
          ),
          status: TaskStatus.running,
          progress: progress,
          item: MultimediaItem(title: 'Show', url: 'show://1', posterUrl: ''),
          logicalId: logicalId.value,
          trackingUrl: trackingUrl,
          timestamp: 1,
        );

        final high = row(highId, sharedUrl, .7);
        final downloads = _ProgressDownloads([row(lowId, sharedUrl, .2), high]);
        final resolver = StaticSourceResolverV2();
        final manager = DownloadManagerV2(
          store: InMemoryLogicalDownloadStoreV2(),
          gateway: _NoProgressTransport(),
          sourceResolver: resolver,
        );
        final container = ProviderContainer(
          overrides: [
            downloadsProvider.overrideWith(() => downloads),
            downloadManagerV2Provider.overrideWithValue(manager),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await manager.dispose();
        });

        await container.read(downloadsProvider.future);
        final initial = container.read(downloadProgressProvider);
        expect(initial.keys, unorderedEquals([lowId.value, highId.value]));
        expect(initial[lowId.value]!.taskId, taskIdForGeneration(lowId, 1));
        expect(initial[lowId.value]!.progress, .2);
        expect(initial[highId.value]!.taskId, taskIdForGeneration(highId, 1));
        expect(initial[highId.value]!.progress, .7);

        // URL compatibility aliases may follow their unambiguous owner, but
        // callers using the logical IDs must keep reading the same variants.
        downloads.publish([row(lowId, renewedUrl, .4), high]);
        final updated = container.read(downloadProgressProvider);
        expect(updated[lowId.value]!.taskId, initial[lowId.value]!.taskId);
        expect(updated[lowId.value]!.progress, .4);
        expect(updated[highId.value]!.taskId, initial[highId.value]!.taskId);
        expect(updated[highId.value]!.progress, .7);
        expect(updated[renewedUrl], same(updated[lowId.value]));
        expect(updated[sharedUrl], same(updated[highId.value]));
        expect(resolver.calls, 0);
      },
    );

    test('production manager receives the explicit integrity verifier provider', () {
      final provider = _read(
        'lib/core/services/download_v2/download_v2_provider.dart',
      );

      expect(
        provider,
        contains("import 'download_integrity_verifier_v2.dart';"),
      );
      expect(
        provider,
        contains('final downloadIntegrityVerifierV2Provider ='),
      );
      expect(provider, contains('Provider<DownloadIntegrityVerifierV2>'));
      expect(
        provider,
        contains(
          'integrityVerifier: ref.read(downloadIntegrityVerifierV2Provider)',
        ),
      );
    });

    test('iOS V2 background refill is plan-fenced and retry stays Dart-owned', () {
      final native = _read('ios/Runner/DownloadNativeWaitingQueue.swift');

      expect(
        native,
        contains('private static func ownsPromotableMultipartParent('),
      );
      expect(native, contains('private static func isPromotableMultipartPart('));
      expect(native, contains('private static func isV2DurableMultipartPart('));
      expect(native, contains('private static func isObservableMultipartPart('));
      expect(native, contains('state.multipartPlans.contains'));

      expect(
        native,
        contains('if isPromotableMultipartPart(task) {'),
      );
      expect(
        native,
        contains(
          'if isDownloadPart(task) {\n'
          '      return false\n'
          '    }',
        ),
        reason:
            'Multipart Range failures must return to V2 rather than being '
            'recreated by native retry ownership.',
      );

      expect(
        native,
        contains('guard isObservableMultipartPart(task) else { return }'),
      );
      expect(
        native,
        contains(
          'guard isObservableMultipartPart(downloadTask) else { return }',
        ),
      );
      expect(
        native,
        contains(
          'guard isObservableMultipartParent(parentId) else { return }',
        ),
      );
    });

    test('user pause never opts into continued native range draining', () {
      final gateway = _read(
        'lib/core/services/download_v2/background_downloader_gateway.dart',
      );

      expect(
        gateway,
        isNot(contains('shouldDrainPartOnPause: (_) => _isIOS()')),
      );
      expect(
        gateway,
        isNot(contains('preserveLiveParts: Platform.isIOS')),
      );
    });

    test(
      'single package fallback is self-settling when requested width is parallel',
      () {
        final gateway = _read(
          'lib/core/services/download_v2/background_downloader_gateway.dart',
        );

        expect(gateway, contains('transfer.task is ParallelDownloadTask'));
        expect(
          gateway,
          contains('_SelfSettlingPackageDownloadTransportHandle'),
        );
      },
    );

    test('V2 manager exposes logical observation and completed availability', () {
      final manager = _read(
        'lib/core/services/download_v2/download_manager_v2.dart',
      );

      expect(
        manager,
        contains('Stream<List<LogicalDownloadRecordV2>> get records'),
      );
      expect(manager, contains('Future<bool> hasCompletedDownload('));
    });
    test(
      'existing presentation metadata refreshes only after successful V2 start',
      () {
        final launcher = _read(
          'lib/features/details/presentation/download_launcher.dart',
        );
        final manga = _read(
          'lib/features/manga/presentation/manga_details_controller.dart',
        );

        final launcherStart = launcher.indexOf('await downloadManager.start(');
        final launcherRefresh = launcher.indexOf(
          'if (hasExistingMetadata)',
          launcherStart,
        );
        expect(launcherStart, greaterThanOrEqualTo(0));
        expect(launcherRefresh, greaterThan(launcherStart));
        expect(
          launcher.substring(
            launcherRefresh,
            launcher.indexOf('}', launcherRefresh) + 1,
          ),
          contains('saveDownloadMetadata'),
        );

        final mangaManager = manga.indexOf(
          'final manager = ref.read(downloadManagerV2Provider)',
        );
        final mangaStart = manga.indexOf('await manager.start(request');
        expect(mangaManager, greaterThanOrEqualTo(0));
        expect(mangaStart, greaterThan(mangaManager));
        final mangaRefresh = manga.indexOf('if (hasExistingMetadata)', mangaStart);
        expect(mangaStart, greaterThanOrEqualTo(0));
        expect(mangaRefresh, greaterThan(mangaStart));
        expect(
          manga.substring(mangaRefresh, manga.indexOf('}', mangaRefresh) + 1),
          contains('saveDownloadMetadata'),
        );
      },
    );


    test('CI builds Android and exercises download recovery on Windows', () {
      final ci = _read('.github/workflows/ci.yml');

      expect(ci, contains('android-v2-build:'));
      expect(ci, contains('flutter build apk --debug'));
      expect(ci, contains('windows-v2-tests:'));
      expect(ci, contains('runs-on: windows-2022'));
      expect(ci, contains('persistent_parallel_download_test.dart'));
    });

  });
}

String _read(String path) => File(path).readAsStringSync();

final class _ProgressDownloads extends DownloadsNotifier {
  _ProgressDownloads(this.initial);

  final List<DownloadItem> initial;

  @override
  Future<List<DownloadItem>> build() async => initial;

  void publish(List<DownloadItem> rows) => state = AsyncData(rows);
}

final class _NoProgressTransport extends Fake
    implements BackgroundDownloaderGateway {}
