import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:animewitcher/core/services/download_v2/download_v2_diagnostics.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('lazy transport skips disabled fields and retains the exact allowlist', () async {
    final directory = await Directory.systemTemp.createTemp('aw-v2-lazy-log-');
    addTearDown(() => directory.delete(recursive: true));
    var fieldsBuilt = 0;
    var fileChecks = 0;
    var fileEnabled = false;
    final file = FileDownloadDiagnosticsV2(
      directoryProvider: () async => directory,
      enabled: () {
        fileChecks++;
        return fileEnabled;
      },
    );
    Map<String, Object?> fields() {
      fieldsBuilt++;
      return {'manifestPartCount': 77, 'nativeLive': true, 'headers': 'hidden'};
    }

    const NoopDownloadDiagnosticsV2()
        .recordTransportLazy('background.checkpoint', fields);
    file.recordTransportLazy('bad/event', fields);
    file.recordTransportLazy('background.checkpoint', fields);
    expect(fieldsBuilt, 0);
    expect(fileChecks, 1);
    fileEnabled = true;
    final memory = InMemoryDownloadDiagnosticsV2();
    memory.recordTransportLazy('background.checkpoint', fields);
    file.recordTransportLazy('background.checkpoint', fields);
    expect(fieldsBuilt, 2);
    expect(fileChecks, 2);
    await file.flush();
    final onDisk = jsonDecode(
      await (await file.listFiles()).single.readAsString(),
    ) as Map<String, dynamic>;
    expect(memory.transportEvents.single, {
      'event': 'background.checkpoint',
      'manifestPartCount': 77,
      'nativeLive': true,
    });
    expect(onDisk, containsPair('manifestPartCount', 77));
    expect(onDisk, containsPair('nativeLive', true));
    expect(onDisk.keys, isNot(contains('headers')));
  });

  test('verification timeout diagnostics retain bounded byte and phase evidence', () {
    final diagnostics = InMemoryDownloadDiagnosticsV2();
    diagnostics.recordTransport('parallel.sourceVerificationSettled', {
      'verifiedBytes': 4096,
      'verificationPhase': 'body',
      'timeoutKind': 'inactivity',
      'headers': {'Authorization': 'Bearer secret'},
    });
    expect(diagnostics.transportEvents.single, {
      'event': 'parallel.sourceVerificationSettled',
      'verifiedBytes': 4096,
      'verificationPhase': 'body',
      'timeoutKind': 'inactivity',
    });
    diagnostics.recordTransport('parallel.sourceVerificationSettled', {
      'verifiedBytes': -1,
      'verificationPhase': 'https://private.invalid/token',
      'timeoutKind': 'token=secret',
    });
    expect(diagnostics.transportEvents.last, {
      'event': 'parallel.sourceVerificationSettled',
    });
  });

  test(
    'transport diagnostics retain probe retries and stale callback state',
    () {
      final diagnostics = InMemoryDownloadDiagnosticsV2();
      diagnostics.recordTransport('parallel.probeRetry', {
        'reason': 'connectTimeout',
        'retryable': true,
        'httpStatus': 503,
        'retryAttempt': 2,
        'delayMs': 400,
        'callbackAttempt': 3,
        'currentAttempt': 4,
        'draining': 2,
        'url': 'https://private.invalid/file?token=secret',
        'headers': {'Authorization': 'Bearer secret'},
        'error': 'token=secret',
      });

      expect(diagnostics.transportEvents.single, {
        'event': 'parallel.probeRetry',
        'reason': 'connectTimeout',
        'retryable': true,
        'httpStatus': 503,
        'retryAttempt': 2,
        'delayMs': 400,
        'callbackAttempt': 3,
        'currentAttempt': 4,
        'draining': 2,
      });
    },
  );

  test('transport diagnostics reject unsafe and unbounded retry values', () {
    final diagnostics = InMemoryDownloadDiagnosticsV2();
    diagnostics.recordTransport('parallel.probeRetry', {
      'reason': 'https://private.invalid/file?token=secret',
      'retryable': 'Bearer secret',
      'httpStatus': double.infinity,
      'retryAttempt': 'token=secret',
      'delayMs': double.nan,
      'callbackAttempt': List.filled(161, 'x').join(),
      'currentAttempt': {'Authorization': 'Bearer secret'},
      'draining': ['secret'],
    });

    expect(diagnostics.transportEvents.single, {
      'event': 'parallel.probeRetry',
    });
  });

  test('file diagnostics identify schema and unknown build honestly', () async {
    final directory = await Directory.systemTemp.createTemp('aw-v2-build-log-');
    addTearDown(() => directory.delete(recursive: true));
    final diagnostics = FileDownloadDiagnosticsV2(
      directoryProvider: () async => directory,
      enabled: () => true,
    );

    diagnostics.recordTransport('parallel.heartbeat', {'taskId': 'episode'});
    await diagnostics.flush();

    final row = jsonDecode(
      await (await diagnostics.listFiles()).single.readAsString(),
    ) as Map<String, dynamic>;
    expect(row['schemaVersion'], 1);
    expect(row['appVersion'], 'unknown');
    expect(row['appBuildNumber'], 'unknown');
    expect(row['buildFingerprint'], 'unknown+unknown');
    expect(row.keys, isNot(contains('commit')));
  });

  test('pause diagnostics retain the actual nonnegative drain count', () {
    final diagnostics = InMemoryDownloadDiagnosticsV2();
    diagnostics.recordTransport('parallel.pauseCommitted', {'draining': 2});
    expect(diagnostics.transportEvents.single, {
      'event': 'parallel.pauseCommitted',
      'draining': 2,
    });

    for (final invalid in <Object>[-1, 1.5, true]) {
      diagnostics.recordTransport('parallel.pauseCommitted', {'draining': invalid});
      expect(diagnostics.transportEvents.last, {
        'event': 'parallel.pauseCommitted',
      });
    }
  });

  test('retry state rejects wrong types and negative counters', () {
    final diagnostics = InMemoryDownloadDiagnosticsV2();
    diagnostics.recordTransport('parallel.probeRetry', {
      'retryable': 'secret',
      'retryAttempt': -1,
      'delayMs': 1.5,
      'callbackAttempt': 'secret',
      'currentAttempt': -1,
      'draining': 'secret',
    });

    expect(diagnostics.transportEvents.single, {
      'event': 'parallel.probeRetry',
    });
  });

  test('missing platform metadata never prevents JSONL output', () async {
    final directory = await Directory.systemTemp.createTemp('aw-v2-build-error-');
    addTearDown(() => directory.delete(recursive: true));
    var calls = 0;
    final diagnostics = FileDownloadDiagnosticsV2(
      directoryProvider: () async => directory,
      enabled: () => true,
      buildIdentityProvider: () async {
        calls++;
        throw StateError('https://private.invalid/?token=secret');
      },
    );

    diagnostics.recordTransport('parallel.heartbeat', {'taskId': 'episode'});
    diagnostics.recordTransport('parallel.heartbeat', {'taskId': 'episode'});
    await diagnostics.flush();

    final text = await (await diagnostics.listFiles()).single.readAsString();
    final rows = const LineSplitter().convert(text)
        .map((line) => jsonDecode(line) as Map<String, dynamic>);
    expect(rows, hasLength(2));
    expect(rows.every((row) => row['buildFingerprint'] == 'unknown+unknown'), isTrue);
    expect(text, isNot(contains('secret')));
    expect(calls, 1);
    expect(diagnostics.lastError, isNull);
  });

  test('stalled build metadata cannot stall the diagnostic write queue', () async {
    final directory = await Directory.systemTemp.createTemp('aw-v2-build-stall-');
    addTearDown(() => directory.delete(recursive: true));
    final pending = Completer<({String version, String buildNumber})>();
    final diagnostics = FileDownloadDiagnosticsV2(
      directoryProvider: () async => directory,
      enabled: () => true,
      buildIdentityProvider: () => pending.future,
    );

    diagnostics.recordTransport('parallel.heartbeat', {'taskId': 'episode'});
    var stalled = false;
    await diagnostics.flush().timeout(const Duration(seconds: 2), onTimeout: () {
      stalled = true;
    });

    expect(stalled, isFalse);
    final row = jsonDecode(await (await diagnostics.listFiles()).single.readAsString())
        as Map<String, dynamic>;
    expect(row['buildFingerprint'], 'unknown+unknown');
    expect(diagnostics.lastError, isNull);
  });

  test('control diagnostics preserve safe timing and identity fields', () {
    final diagnostics = InMemoryDownloadDiagnosticsV2();
    diagnostics.recordTransport('command.timedOut', {
      'logicalId': 'dl_123',
      'taskId': 'aw_v2_dl_123_g1',
      'action': 'pause',
      'durationMs': 30000,
      'url': 'https://secret.invalid',
      'error': 'token=private',
    });
    expect(diagnostics.transportEvents.single, {
      'event': 'command.timedOut',
      'logicalId': 'dl_123',
      'taskId': 'aw_v2_dl_123_g1',
      'action': 'pause',
      'durationMs': 30000,
    });
  });

  test('diagnostic event serializes only allowlisted non-secret fields', () {
    final event = DownloadDiagnosticEventV2(
      logicalId: const DownloadLogicalId('logical-episode'),
      generation: 2,
      taskId: 'aw_v2_parent_g2',
      status: DownloadTransportStatus.failed,
      progress: 0.5,
      transferredBytes: 50,
      totalBytes: 100,
      networkSpeedMBps: 3.25,
      timeRemainingSeconds: 15,
      configuredConnections: 16,
      activeConnections: 8,
      failureCategory: DownloadFailureCategory.sourceExpired,
      holdCategory: DownloadV2HoldCategory.packageHeld,
      sourceRefreshReason: DownloadV2SourceRefreshReason.authorizationExpired,
      integrityResult: DownloadV2IntegrityResult.sizeMismatch,
    );

    final json = event.toJson();
    final encoded = jsonEncode(json).toLowerCase();

    expect(
      json.keys,
      unorderedEquals(<String>{
        'logicalId',
        'generation',
        'taskId',
        'status',
        'progress',
        'transferredBytes',
        'totalBytes',
        'networkSpeedMBps',
        'timeRemainingSeconds',
        'configuredConnections',
        'activeConnections',
        'failureCategory',
        'holdCategory',
        'sourceRefreshReason',
        'integrityResult',
      }),
    );
    expect(json['transferredBytes'], 50);
    expect(json['totalBytes'], 100);
    expect(json['networkSpeedMBps'], 3.25);
    expect(json['timeRemainingSeconds'], 15);
    expect(json['configuredConnections'], 16);
    expect(json['activeConnections'], 8);

    for (final forbidden in <String>[
      '"url"',
      'token=',
      'bearer ',
      '"headers"',
      'failuremessage',
    ]) {
      expect(encoded, isNot(contains(forbidden)));
    }
  });

  test('in-memory diagnostics records structured events without free-form data', () {
    final diagnostics = InMemoryDownloadDiagnosticsV2();
    final event = DownloadDiagnosticEventV2(
      logicalId: const DownloadLogicalId('logical-episode'),
      generation: 1,
      taskId: 'aw_v2_parent_g1',
      status: DownloadTransportStatus.running,
      progress: 0.25,
    );

    diagnostics.record(event);

    expect(diagnostics.events, <DownloadDiagnosticEventV2>[event]);
  });

  test('a single diagnostic file still rotates at its size limit', () async {
    final directory = await Directory.systemTemp.createTemp('aw-v2-one-log-');
    addTearDown(() => directory.delete(recursive: true));
    final diagnostics = FileDownloadDiagnosticsV2(
      directoryProvider: () async => directory,
      enabled: () => true,
      maxFiles: 1,
      maxBytes: 450,
      sessionId: 'one',
    );
    for (var index = 0; index < 20; index++) {
      diagnostics.recordTransport('parallel.heartbeat', {
        'taskId': 'episode',
        'liveBytes': index,
      });
    }
    await diagnostics.flush();
    final files = await diagnostics.listFiles();
    expect(files, hasLength(1));
    expect(await files.single.length(), lessThanOrEqualTo(450));
    final rows = (await files.single.readAsLines())
        .map((line) => jsonDecode(line) as Map)
        .toList();
    expect(rows.last['liveBytes'], 19);
    expect(diagnostics.lastError, isNull);
  });

  test('file diagnostics exposes support directory and files without V1', () async {
    final directory = await Directory.systemTemp.createTemp('aw-v2-support-log-');
    addTearDown(() => directory.delete(recursive: true));
    final diagnostics = FileDownloadDiagnosticsV2(
      directoryProvider: () async => directory,
      enabled: () => true,
      nowMillis: () => 7,
    );

    expect(await diagnostics.directory(), directory);
    expect(await diagnostics.listFiles(), isEmpty);
    expect(diagnostics.lastError, isNull);

    diagnostics.record(
      const DownloadDiagnosticEventV2(
        logicalId: DownloadLogicalId('support-episode'),
        generation: 1,
        taskId: 'aw_v2_support_g1',
        status: DownloadTransportStatus.running,
        progress: 0.1,
      ),
    );
    await diagnostics.flush();

    final files = await diagnostics.listFiles();
    expect(files, hasLength(1));
    expect(files.single.path, endsWith('download_v2.jsonl'));
    expect(diagnostics.lastError, isNull);
  });

  test('file diagnostics correlates snapshot and transport records in one session', () async {
    final directory = await Directory.systemTemp.createTemp('aw-v2-correlated-log-');
    addTearDown(() => directory.delete(recursive: true));
    var now = 1000;
    final diagnostics = FileDownloadDiagnosticsV2(
      directoryProvider: () async => directory,
      enabled: () => true,
      nowMillis: () => now,
      sessionId: 'session-test',
    );

    diagnostics.record(
      const DownloadDiagnosticEventV2(
        logicalId: DownloadLogicalId('logical-episode'),
        generation: 1,
        taskId: 'aw_v2_dl_x_g1',
        status: DownloadTransportStatus.running,
        progress: 0.25,
        transferredBytes: 25,
        totalBytes: 100,
      ),
    );
    now = 1250;
    diagnostics.recordTransport('parallel.heartbeat', <String, Object?>{
      'taskId': 'aw_v2_dl_x_g1',
      'childTaskId': 'aw_v2_dl_x_g1.part.0',
      'liveBytes': 30,
      'durableBytes': 20,
      'diskBytes': 20,
      'nativeWrittenBytes': 30,
      'checkpointSequence': 4,
      'activeConnections': 1,
      'configuredConnections': 1,
      'lastByteAgeMs': 50,
      'lastCheckpointAgeMs': 250,
      'nativeLive': true,
      'packagePaused': false,
      'resumeDataPresent': true,
      'reason': 'nativeProgress',
    });
    await diagnostics.flush();

    final file = File(
      '${directory.path}${Platform.pathSeparator}download_v2.jsonl',
    );
    final rows = (await file.readAsLines())
        .map((line) => jsonDecode(line) as Map<String, dynamic>)
        .toList(growable: false);

    expect(rows, hasLength(2));
    expect(rows.map((row) => row['sessionId']).toSet(), <Object?>{'session-test'});
    expect(rows.map((row) => row['sequence']).toList(), <Object?>[1, 2]);
    expect(rows.first['recordType'], 'snapshot');
    expect(rows.last['recordType'], 'transport');
    expect(rows.last['event'], 'parallel.heartbeat');
    expect(rows.last['liveBytes'], 30);
    expect(rows.last['durableBytes'], 20);
    expect(rows.last['nativeWrittenBytes'], 30);
    expect(rows.last['reason'], 'nativeProgress');
    expect(rows.last.keys, isNot(contains('url')));
    expect(rows.last.keys, isNot(contains('headers')));
  });

  test('file diagnostics rotates bounded JSONL files', () async {
    final directory = await Directory.systemTemp.createTemp('aw-v2-rotate-log-');
    addTearDown(() => directory.delete(recursive: true));
    var now = 0;
    final diagnostics = FileDownloadDiagnosticsV2(
      directoryProvider: () async => directory,
      enabled: () => true,
      nowMillis: () => now++,
      sessionId: 'rotate-test',
      maxBytes: 320,
      maxFiles: 2,
    );

    for (var i = 0; i < 12; i++) {
      diagnostics.recordTransport('parallel.heartbeat', <String, Object?>{
        'taskId': 'aw_v2_rotate_g1',
        'liveBytes': i * 1000,
        'durableBytes': i * 800,
        'totalBytes': 100000,
        'activeConnections': 16,
        'configuredConnections': 16,
      });
    }
    await diagnostics.flush();

    final files = (await diagnostics.listFiles())
        .where((file) => file.path.contains('download_v2'))
        .toList(growable: false);
    expect(files.length, lessThanOrEqualTo(2));
    expect(files.any((file) => file.path.endsWith('download_v2.jsonl')), isTrue);
    expect(files.any((file) => file.path.endsWith('download_v2.1.jsonl')), isTrue);

    for (final file in files) {
      for (final line in await file.readAsLines()) {
        expect(() => jsonDecode(line), returnsNormally);
      }
    }
  });

  test('file diagnostics appends JSONL and honors the logging switch', () async {
    final directory = await Directory.systemTemp.createTemp('aw-v2-log-');
    addTearDown(() => directory.delete(recursive: true));
    var enabled = true;
    final diagnostics = FileDownloadDiagnosticsV2(
      directoryProvider: () async => directory,
      enabled: () => enabled,
      nowMillis: () => 42,
    );

    diagnostics.record(
      const DownloadDiagnosticEventV2(
        logicalId: DownloadLogicalId('logical-episode'),
        generation: 3,
        taskId: 'aw_v2_parent_g3',
        status: DownloadTransportStatus.running,
        progress: 0.75,
      ),
    );
    await diagnostics.flush();

    final file = File(
      '${directory.path}${Platform.pathSeparator}download_v2.jsonl',
    );
    final firstLines = await file.readAsLines();
    expect(firstLines, hasLength(1));
    final first = jsonDecode(firstLines.single) as Map<String, dynamic>;
    expect(first['timestampMillis'], 42);
    expect(first['logicalId'], 'logical-episode');
    expect(first['taskId'], 'aw_v2_parent_g3');
    expect(first.keys, isNot(contains('url')));
    expect(first.keys, isNot(contains('headers')));
    expect(first.keys, isNot(contains('failureMessage')));

    enabled = false;
    diagnostics.record(
      const DownloadDiagnosticEventV2(
        logicalId: DownloadLogicalId('logical-episode'),
        generation: 3,
        taskId: 'aw_v2_parent_g3',
        status: DownloadTransportStatus.complete,
        progress: 1,
      ),
    );
    await diagnostics.flush();

    expect(await file.readAsLines(), hasLength(1));
  });
}
