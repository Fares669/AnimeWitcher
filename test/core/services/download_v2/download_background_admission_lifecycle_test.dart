import 'dart:async';

import 'package:animewitcher/core/services/download_v2/download_background_admission_lifecycle.dart';
import 'package:animewitcher/core/services/download_v2/download_manager_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_transport_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:animewitcher/core/services/download_v2/logical_download_store_v2.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'download_v2_test_support.dart';

// Count the durable admission-reader entry in the real manager. An empty
// queue gives one read per admission pass with no transport starts or I/O
// unrelated to the lifecycle request.
final class _CountingStore
    implements LogicalDownloadStoreV2, LogicalDownloadAdmissionReaderV2 {
  final _inner = InMemoryLogicalDownloadStoreV2();
  var reads = 0;
  Completer<void>? hold;

  @override
  Future<List<LogicalDownloadRecordV2>> admissionRecords() async {
    reads++;
    final gate = hold;
    if (gate != null) await gate.future;
    return (await _inner.all())
        .where(
          (row) =>
              row.intent == DownloadUserIntent.active && row.awaitingAdmission,
        )
        .toList();
  }

  @override
  Future<LogicalDownloadRecordV2?> get(DownloadLogicalId id) => _inner.get(id);

  @override
  Future<List<LogicalDownloadRecordV2>> all() => _inner.all();

  @override
  Future<void> put(LogicalDownloadRecordV2 record) => _inner.put(record);

  @override
  Future<void> remove(DownloadLogicalId id) => _inner.remove(id);

  @override
  Future<LogicalDownloadRecordV2?> mutate(
    DownloadLogicalId id,
    LogicalDownloadRecordV2? Function(LogicalDownloadRecordV2?) change,
  ) => _inner.mutate(id, change);
}

final class _EmptyGateway implements BackgroundDownloaderGateway {
  @override
  Future<void> initialize() async {}

  @override
  Future<List<DownloadTransportHandle>> rehydrate() async => [];

  @override
  Future<DownloadTransportHandle?> attach(String taskId) async => null;

  @override
  Future<DownloadTransportHandle> start(DownloadTaskSpecV2 spec) async =>
      throw StateError('The empty queue must never start a transfer');

  @override
  Future<void> removeTracking(String taskId) async {}
}

const _deadline = Duration(seconds: 5);

Future<void> _emit(WidgetTester t, AppLifecycleState state) async {
  // Let ServicesBinding synthesize the transition sequence, exactly as it
  // does for a native iOS lifecycle message. Do not manually call the helper.
  await t.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.lifecycle.name,
    SystemChannels.lifecycle.codec.encodeMessage(state.toString()),
    (_) {},
  ).timeout(_deadline);
}

Future<void> _resume(WidgetTester t) async {
  // Explicitly walk the legal foreground transition for the test binding.
  // In particular, a previously paused listener must see hidden and inactive
  // before resumed. Descent below still tests the native synthesized sequence.
  if (t.binding.lifecycleState == AppLifecycleState.paused) {
    await _emit(t, AppLifecycleState.hidden);
  }
  if (t.binding.lifecycleState == AppLifecycleState.hidden) {
    await _emit(t, AppLifecycleState.inactive);
  }
  await _emit(t, AppLifecycleState.resumed);
}

class _Fixture {
  final store = _CountingStore();
  late final manager = DownloadManagerV2(
    store: store,
    gateway: _EmptyGateway(),
    sourceResolver: StaticSourceResolverV2(),
  );
  final staged = <Future<void>>[];

  Future<void> stage() {
    final future = manager.stageQueuedDownloadsForBackground();
    staged.add(future);
    return future;
  }

  Future<void> initialize() async {
    await manager.initialize().timeout(_deadline);
    await manager.reconcileAdmission().timeout(_deadline);
  }

  Future<void> settle() async {
    await Future.wait(staged).timeout(_deadline);
  }

  void release() {
    final gate = store.hold;
    store.hold = null;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  Future<void> dispose() async {
    release();
    try {
      await settle();
    } finally {
      await manager.dispose().timeout(_deadline);
    }
  }
}

// This is the exact original provider callback. Both cases run against the
// same real AppLifecycleListener/ServicesBinding and DownloadManagerV2.
AppLifecycleListener _legacyListener(Future<void> Function() stage) =>
    AppLifecycleListener(onStateChange: (state) {
      if (state == AppLifecycleState.hidden ||
          state == AppLifecycleState.paused) {
        unawaited(stage());
      }
    });

void main() {
  for (final legacy in [true, false]) {
    testWidgets('background lifecycle admission ${legacy ? 'stock' : 'coalesced'}', (
      t,
    ) async {
      // Keep creation, lifecycle messages, held reads, drains and disposal in
      // one real async zone. Crossing FakeAsync while retaining manager
      // futures can strand a pending completion and leave observers attached.
      final completed = await t.runAsync(() async {
        final fixture = _Fixture();
        AppLifecycleListener? trace;
        AppLifecycleListener? listener;
        try {
          await fixture.initialize();
          await _resume(t);
          final states = <AppLifecycleState>[];
          trace = AppLifecycleListener(onStateChange: states.add);
          listener = legacy
              ? _legacyListener(fixture.stage)
              : createDownloadBackgroundAdmissionListener(fixture.stage);
          var before = fixture.store.reads;
          var beforeStages = fixture.staged.length;
          // One native pause message creates inactive, hidden and paused in
          // the binding in the same turn. There is no wall-clock debounce.
          await _emit(t, AppLifecycleState.paused);
          await fixture.settle();
          expect(states, [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
          ]);
          final simultaneousStages = fixture.staged.length - beforeStages;
          final simultaneousReads = fixture.store.reads - before;
          expect(simultaneousStages, legacy ? 2 : 1);
          expect(simultaneousReads, legacy ? 2 : 1);

          // Reverse hidden is still observed in the resume transition, as it
          // was by the previous listener. Later exits must stage again.
          before = fixture.store.reads;
          beforeStages = fixture.staged.length;
          await _resume(t);
          await fixture.settle();
          expect(fixture.staged.length - beforeStages, 1);
          expect(fixture.store.reads - before, 1);

          before = fixture.store.reads;
          beforeStages = fixture.staged.length;
          fixture.store.hold = Completer<void>();
          await _emit(t, AppLifecycleState.hidden);
          await Future<void>.delayed(Duration.zero);
          expect(fixture.staged.length - beforeStages, 1);
          expect(fixture.store.reads - before, 1,
              reason: 'staging starts before a delayed pause arrives');
          // The hidden pass is deliberately still in flight. A later pause
          // must request replay using the manager's original drain semantics.
          await _emit(t, AppLifecycleState.paused);
          await Future<void>.delayed(Duration.zero);
          expect(fixture.staged.length - beforeStages, 2);
          expect(fixture.store.reads - before, 1);
          fixture.release();
          await fixture.settle();
          final delayedReads = fixture.store.reads - before;
          expect(delayedReads, 2);

          await _resume(t);
          await fixture.settle();
          before = fixture.store.reads;
          beforeStages = fixture.staged.length;
          await _emit(t, AppLifecycleState.paused);
          await fixture.settle();
          expect(fixture.staged.length - beforeStages, legacy ? 2 : 1);
          expect(fixture.store.reads - before, legacy ? 2 : 1);
          await _resume(t);
          await fixture.settle();
          before = fixture.store.reads;
          beforeStages = fixture.staged.length;
          listener.dispose();
          listener = null;
          await _emit(t, AppLifecycleState.paused);
          await Future<void>.delayed(Duration.zero);
          expect(fixture.staged.length, beforeStages);
          expect(fixture.store.reads, before);
          debugPrint(
            'BACKGROUND_ADMISSION ${legacy ? 'stock' : 'coalesced'} '
            'synthesized_stages=$simultaneousStages reads=$simultaneousReads '
            'delayed_reads=$delayedReads',
          );
        } finally {
          listener?.dispose();
          trace?.dispose();
          try {
            await _resume(t);
          } finally {
            await fixture.dispose();
          }
        }
        return true;
      });
      expect(completed, isTrue);
    }, timeout: const Timeout(Duration(seconds: 30)));
  }

  testWidgets('listener attached after hidden still stages on paused', (t) async {
    final completed = await t.runAsync(() async {
      final fixture = _Fixture();
      AppLifecycleListener? listener;
      try {
        await fixture.initialize();
        await _resume(t);
        await _emit(t, AppLifecycleState.hidden);
        listener = createDownloadBackgroundAdmissionListener(fixture.stage);
        final before = fixture.store.reads;
        await _emit(t, AppLifecycleState.paused);
        await fixture.settle();
        expect(fixture.staged, hasLength(1));
        expect(fixture.store.reads - before, 1);
      } finally {
        listener?.dispose();
        try {
          await _resume(t);
        } finally {
          await fixture.dispose();
        }
      }
      return true;
    });
    expect(completed, isTrue);
  }, timeout: const Timeout(Duration(seconds: 30)));
}
