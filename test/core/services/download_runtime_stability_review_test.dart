import 'dart:io';

import 'package:animewitcher/core/services/download_concurrency.dart';
import 'package:animewitcher/core/services/download_telemetry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('runtime download stability review', () {
    test('sub-second callback bursts are not reported as download speed', () {
      final estimator = DownloadTelemetryEstimator();
      final start = DateTime(2026, 9, 9, 12);
      estimator.observe(
        taskId: 'episode',
        transferredBytes: 0,
        expectedBytes: 20 * 1000 * 1000,
        now: start,
      );
      final burst = estimator.observe(
        taskId: 'episode',
        transferredBytes: 2 * 1000 * 1000,
        expectedBytes: 20 * 1000 * 1000,
        now: start.add(const Duration(milliseconds: 200)),
      );
      expect(burst.speedBytesPerSecond, 0);

      final stable = estimator.observe(
        taskId: 'episode',
        transferredBytes: 4 * 1000 * 1000,
        expectedBytes: 20 * 1000 * 1000,
        now: start.add(const Duration(seconds: 2)),
      );
      expect(stable.speedBytesPerSecond, closeTo(2 * 1000 * 1000, 1));
    });

    test('engine ownership keeps a session alive through a DB/UI gap', () {
      expect(
        downloadSessionHasRemainingWork(
          runningCount: 0,
          waitingCount: 0,
          activeEngineCount: 1,
        ),
        isTrue,
      );
      expect(
        downloadSessionHasRemainingWork(
          runningCount: 0,
          waitingCount: 0,
          activeEngineCount: 0,
        ),
        isFalse,
      );
    });

    test('iOS system task uses rolling speed and does not finish on a gap', () {
      final swift = File('ios/Runner/DownloadNativeWaitingQueue.swift')
          .readAsStringSync();
      expect(swift, contains('speedWindowInterval: CFTimeInterval = 4.0'));
      expect(swift, contains('chunkBridgeInterval: CFTimeInterval = 1.0'));
      expect(swift, contains('taskBridgeInterval: CFTimeInterval = 1.0'));
      expect(swift, contains('if bridgedToDart && !isAppInForeground()'));
      expect(swift, contains('elapsed >= speedMinimumWindow'));
      expect(swift, contains('speedStaleInterval: CFTimeInterval = 3.0'));
      expect(swift, contains('let hasKnownOutstandingEpisode'));
      expect(swift, contains('let batchStillOutstanding'));
      expect(swift, isNot(contains('lastWrites: [String: WriteSample]')));
    });

    test('multipart coordinator errors recover instead of pausing parent', () {
      final source = File('lib/core/services/persistent_parallel_download.dart')
          .readAsStringSync();
      expect(source, contains('void _scheduleCoordinatorRecovery'));
      expect(source, contains('await _restoreNativeOwnership(session);'));
      expect(source, contains('await _status(session, TaskStatus.running);'));
      expect(source, contains('DownloadTelemetryEstimator _speedTelemetry'));
      expect(
        source,
        contains('kParallelProgressCoalesceDelay = Duration(seconds: 1)'),
      );
      expect(source, contains('kParallelProgressPersistInterval'));
      expect(source, contains('final nativeBridgeFresh ='));
      expect(source, contains('_scheduleProgressPersist(session)'));
    });

    test('multipart parent presentation clock is not serialized behind IO', () {
      final source = File('lib/core/services/persistent_parallel_download.dart')
          .readAsStringSync();
      final start = source.indexOf('void _scheduleAggregateProgress(');
      final end = source.indexOf('void _scheduleCoordinatorRecovery', start);
      expect(start, greaterThanOrEqualTo(0));
      expect(end, greaterThan(start));
      final section = source.substring(start, end);
      expect(section, isNot(contains('session.serialize(')));
      expect(section, contains('void _emitAggregateProgress('));
      expect(section, contains('_writeParentRecord('));
    });
    test(
      'multipart manifests persist generation, byte and resource identity',
      () {
        final source = File(
          'lib/core/services/persistent_parallel_download.dart',
        ).readAsStringSync();
        expect(source, contains('_wideNativeReceiptFenceSchema = 11'));
        expect(source, contains('_wideNativeManifestSchema = 10'));
        expect(source, contains('kParallelManifestSchemaVersion = _wideNativeReceiptFenceSchema'));
        expect(source, contains("'pendingWideNativeReceipt':"));
        expect(source, contains('_settledManifestSchema = 8'));
        expect(source, contains("'schemaVersion': session.nativeLargeSnapshotAssembly || session.requireWideOriginProof"));
        expect(source, contains('session.settledStoreId != null ? _settledManifestSchema : 7'));
        // Both discovery and restore must reject malformed native journals,
        // never downgrade an actively owned stage into an ordinary v8 writer.
        expect(source, contains('_compatibleAssemblyHeader(snapshot, schemaVersion)'));
        expect(source, contains('_compatibleAssemblyHeader(json, schemaVersion)'));
        expect(source, contains("'generation': session.generation"));
        expect(source, contains("'parentTask': session.task.toJson()"));
        expect(source, contains("'expectedBytes': session.size"));
        expect(
          source,
          contains("'resourceValidator': session.resourceValidator"),
        );
        expect(source, contains('generation: savedGeneration'));
        expect(
          source,
          contains(
            "final savedValidator = json['resourceValidator'] is String",
          ),
        );
        expect(
          source.replaceAll(RegExp(r'\s+'), ' '),
          contains(
            'resourceValidator: savedValidator.isEmpty ? null : savedValidator',
          ),
        );
        expect(source, contains('if (!contiguous) continue;'));
        expect(source, contains("'readyToPublish': session.readyToPublish!.toJson(session)"));
        expect(source, contains("raw['parentTaskId'] != session.task.taskId"));
        expect(source, contains("raw['generation'] != session.generation"));
        expect(source, contains("raw['expectedBytes'] != session.size"));
        expect(source, contains("'sha256': sha256Digest"));
        expect(source, contains('_fileDigest(File file) => downloadFileDigest(file)'));
        final digestSource = File('lib/core/utils/download_file_digest.dart').readAsStringSync();
        expect(digestSource, contains('sha256.bind(file.openRead()).first'));
        // A ready marker is not a completion claim based on size alone. The
        // cold recovery branch must call the same guarded digest verifier as
        // ambiguous publication, and require no live writer before adoption.
        final verifyStart = source.indexOf('Future<bool> _matchesReadyBytes(');
        final recoverStart = source.indexOf('Future<bool> _recoverReadyPublication(');
        expect(verifyStart, greaterThanOrEqualTo(0));
        expect(recoverStart, greaterThan(verifyStart));
        final verifier = source.substring(verifyStart, recoverStart);
        expect(verifier, contains('before.size != size'));
        expect(verifier, contains('await _fileDigest(file) != ready.sha256Digest'));
        expect(verifier, contains('after.size == size'));
        expect(verifier, contains('before.changed == after.changed'));
        expect(verifier, contains('before.modified == after.modified'));
        expect(verifier, contains('FileSystemEntity.type(file.path, followLinks: false)'));
        final recovered = source.indexOf('await _finishCompleteSession(session);', recoverStart);
        expect(recovered, greaterThan(recoverStart));
        final adoption = source.substring(recoverStart, recovered);
        expect(adoption, contains('!session.publicationOwnershipKnown'));
        expect(adoption, contains('sourceType == FileSystemEntityType.notFound'));
        expect(adoption, contains('targetType == FileSystemEntityType.file'));
        expect(adoption, contains('await _matchesReadyBytes(target, session.size, ready)'));
        expect(adoption, contains('_activeConnectionsForSession(session) == 0'));
        expect(adoption, contains('!await _settledOwnersClear(session)'));
      },
    );

    test('continued-processing speed zero explicitly clears stale speed', () {
      final swift = File('ios/Runner/DownloadContinuedProcessingManager.swift')
          .readAsStringSync();
      expect(swift, contains('speedBytesPerSecond >= 0'));
    });
    test('background Dart updates are accepted only when they advance', () {
      final swift = File('ios/Runner/DownloadContinuedProcessingManager.swift')
          .readAsStringSync();
      // A lease-kept Dart is an authoritative byte source; a briefly-woken
      // stale one is not. The gate tells them apart by strict advancement.
      expect(swift, contains('transferredBytes > snapshot.transferredBytes'));
      expect(swift, contains('taskId != snapshot.currentTaskId'));
      expect(swift, contains('continued.native.rejected'));
    });
    test('continued-processing banner pulses a full update every second', () {
      final swift = File('ios/Runner/DownloadContinuedProcessingManager.swift')
          .readAsStringSync();
      // Presentation is refreshed per beat, started on attach and stopped
      // on session end. The dot reflects fresh throughput; title changes
      // do not extend the OS lease or substitute for real Progress updates.
      expect(swift, contains('enum DownloadPresentationPulse'));
      expect(swift, contains('pulseFilled.toggle()'));
      expect(swift, contains('startPulse()'));
      expect(swift, contains('stopPulse()'));
    });
    test('continued-processing presentation is rate-limited to once per second', () {
      final swift = File('ios/Runner/DownloadContinuedProcessingManager.swift')
          .readAsStringSync();
      // Device logs (2026-10-30) showed the banner changing 3-5 times in a
      // second when the native background feed burst. Every feeder — Dart
      // updates, the native feed, the pulse — must funnel through the one
      // presentation clock in the manager.
      expect(swift, contains('private var lastPresentationAt'));
      expect(swift, contains('private func presentIfDue('));
      expect(
        swift,
        contains('now - lastPresentationAt >= DownloadPresentationPulse.interval'),
      );
      // update() and the pulse beat present only through the gate; only
      // attach/start and session end may write outside it.
      expect(swift, contains('presentIfDue(snapshot, to: task)'));
      expect(swift, contains('pulseFilled.toggle()'));
    });
    test(
      'continued-processing metric updates are coalesced to one per second',
      () {
        final source = File(
          'lib/core/services/download_continued_processing_service.dart',
        ).readAsStringSync();
        expect(
          source,
          contains('_updateSampleInterval = Duration(seconds: 1)'),
        );
        expect(source, contains('Future<void> _queueUpdate('));
        expect(source, contains('_pendingUpdate = arguments'));
        expect(source, contains('_cancelPendingUpdate();'));
      },
    );
    test('steady multipart progress does not rescan the scheduler', () {
      final source = File('lib/core/services/persistent_parallel_download.dart')
          .readAsStringSync();

      final nativeStart = source.indexOf(
        'Future<void> handleNativeChunkUpdate',
      );
      final nativeEnd = source.indexOf('bool handleUpdate(', nativeStart);
      expect(nativeStart, greaterThanOrEqualTo(0));
      expect(nativeEnd, greaterThan(nativeStart));
      expect(
        source.substring(nativeStart, nativeEnd),
        isNot(contains('_schedulePumpAll();')),
      );

      final progressStart = source.indexOf('if (update is TaskProgressUpdate');
      final progressEnd = source.indexOf(
        'if (update is! TaskStatusUpdate) return;',
        progressStart,
      );
      expect(progressStart, greaterThanOrEqualTo(0));
      expect(progressEnd, greaterThan(progressStart));
      expect(
        source.substring(progressStart, progressEnd),
        isNot(contains('_schedulePumpAll();')),
      );
    });

    test('pause intent fences a queued multipart slow-start pump', () {
      final source = File('lib/core/services/persistent_parallel_download.dart')
          .readAsStringSync();
      expect(source, contains('session.pauseRequested = true;'));
      expect(source, contains('session.pauseRequested = false;'));
      expect(source, contains('session.pauseRequested ||'));
      expect(source, contains('!session.pauseRequested &&'));
    });

    test('single-episode iOS overlay cannot multiply the file total', () {
      final swift = File('ios/Runner/DownloadNativeWaitingQueue.swift')
          .readAsStringSync();
      expect(swift, contains('if state.sessionBatchTotal <= 1'));
      expect(swift, contains('retainedNativeOwners + dartTransferring'));
      expect(
        swift,
        isNot(contains('current.transferringTaskIds + dartTransferring')),
      );
      expect(swift, contains('acceptsDartOverlayUpdates()'));

      final appDelegate = File('ios/Runner/AppDelegate.swift')
          .readAsStringSync();
      expect(
        appDelegate,
        contains('if !manager.acceptsDartUpdate('),
      );
      expect(appDelegate, contains('inForeground: DownloadNativeWaitingQueue.acceptsDartOverlayUpdates()'));
      expect(appDelegate, contains('completedPages: (arguments["completedPages"] as? NSNumber)?.intValue'));
    });

    test(
      'iOS background multipart refills the proven connection width natively',
      () {
        final parallel = File(
          'lib/core/services/persistent_parallel_download.dart',
        ).readAsStringSync();
        expect(parallel, contains('nativeBackgroundPlans()'));
        expect(parallel, contains('maxConcurrent: provenWidth.clamp('));
        expect(parallel, contains('part.progress > 0 ||'));
        expect(parallel, contains('part.credibleProgress > 0'));
        expect(parallel, contains('!part.sourceValidationRequired'));
        expect(
          parallel,
          contains('attemptGeneration == part.attemptGeneration'),
        );

        final swift = File('ios/Runner/DownloadNativeWaitingQueue.swift')
            .readAsStringSync();
        expect(swift, contains('struct MultipartPlan: Codable'));
        expect(swift, contains('promoteMultipartIfPossible('));
        expect(swift, contains('session.getAllTasks'));
        expect(swift, contains('startMultipartChild(waiter, on: session)'));
        expect(swift, contains('task.priority = URLSessionTask.highPriority'));
        expect(swift, contains('background.multipart.promote'));
        expect(swift, contains('values["attemptGeneration"] = attempt'));
      },
    );

    test(
      'multipart native bytes keep iOS continued-processing progress alive',
      () {
        final swift = File('ios/Runner/DownloadNativeWaitingQueue.swift')
            .readAsStringSync();
        final start = swift.indexOf(
          'private static func postMultipartChunkUpdate(',
        );
        final end = swift.indexOf('static func handleBytesWritten(', start);
        expect(start, greaterThanOrEqualTo(0));
        expect(end, greaterThan(start));
        final section = swift.substring(start, end);
        expect(section, contains('multipartChildSamples[parentId]'));
        expect(section, contains('state.runningSamples[parentId]'));
        expect(section, contains('overlayPresentation('));
        expect(section, contains('shouldUpdateNativeOverlay'));
        expect(section, contains('!isAppInForeground()'));
        expect(section, contains('upsertSessionOverlay('));
        expect(section, contains('never used as durable resume evidence'));
      },
    );

    test('final assembly publication requires the exclusive native publisher and fails closed', () {
      final source = File('lib/core/services/persistent_parallel_download.dart')
          .readAsStringSync();
      final start = source.indexOf('Future<bool> _promoteCompletedFile(');
      final end = source.indexOf('Future<void> _assemble(', start);
      expect(start, greaterThanOrEqualTo(0));
      expect(end, greaterThan(start));
      final section = source.substring(start, end);
      expect(section, contains('await _prepareReadyPublication('));
      expect(section, contains('FileSystemEntity.type(target.path, followLinks: false)'));
      expect(section, contains('FileSystemEntityType.notFound'));
      expect(section, contains('final publisher = promoteFile;'));
      expect(section, contains('await publisher(source, target, session.size)'));
      expect(
        section.indexOf('await _prepareReadyPublication('),
        lessThan(section.indexOf('await publisher(source, target, session.size)')),
      );
      final unsupportedStart = section.indexOf('if (publisher == null)');
      final unsupportedEnd = section.indexOf('try {', unsupportedStart);
      expect(unsupportedStart, greaterThanOrEqualTo(0));
      expect(unsupportedEnd, greaterThan(unsupportedStart));
      final unsupported = section.substring(unsupportedStart, unsupportedEnd);
      expect(unsupported, contains('await _parkPublication(session);'));
      expect(unsupported, contains('return false;'));
      expect(section, isNot(contains('create(exclusive: true)')));
      expect(section, isNot(contains('.promoting')));
      expect(section, isNot(contains('source.rename(')));
      expect(section, isNot(contains('source.copy(')));
      expect(section, isNot(contains('target.delete(')));

      final swift = File('ios/Runner/DownloadCallbackCompatibility.swift').readAsStringSync();
      final nativeStart = swift.indexOf('enum DownloadFilePromotion {');
      expect(nativeStart, greaterThanOrEqualTo(0));
      final promotion = swift.substring(nativeStart);
      expect(promotion, contains('renamex_np(sourceFS, targetFS, UInt32(RENAME_EXCL))'));
      expect(promotion, contains('failure == EEXIST ? "DESTINATION_EXISTS"'));
      expect(promotion, contains('guard result == 0 else'));
      expect(promotion, isNot(contains(RegExp(r'\brename\s*\('))));
      expect(promotion, isNot(contains('copyItem')));
      expect(promotion, isNot(contains('removeItem')));
      expect(promotion, isNot(contains('unlink(')));
    });
  });
}
