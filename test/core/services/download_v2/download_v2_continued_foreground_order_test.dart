import 'dart:async';

import 'package:animewitcher/core/services/download_continued_processing_service.dart';
import 'package:animewitcher/core/services/download_v2/download_continued_processing_v2.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_identity.dart';
import 'package:animewitcher/core/services/download_v2/download_v2_models.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/widget_completion.dart';

const channel = MethodChannel(
  'com.animewitcher.app/download_continued_processing',
);
const record = LogicalDownloadRecordV2(
  schemaVersion: kLogicalDownloadSchemaVersionV2,
  logicalId: DownloadLogicalId('foreground-order'),
  mediaId: 'owned-test',
  unitKey: 'episode-one',
  variantKey: 'original',
  generation: 1,
  taskId: 'aw_v2_foreground_order_g1',
  intent: DownloadUserIntent.active,
  destinationPath: 'downloads/owned-test.mp4',
  sourceDescriptor: {},
  expectedBytes: 1024,
  updatedAtMillis: 1,
);

DownloadTransportSnapshot running(double progress) => DownloadTransportSnapshot(
  taskId: record.taskId,
  status: DownloadTransportStatus.running,
  progress: progress,
  totalBytes: 1024,
  configuredConnections: 2,
  activeConnections: 2,
);

DownloadTransportSnapshot get paused => DownloadTransportSnapshot(
  taskId: record.taskId,
  status: DownloadTransportStatus.paused,
  progress: .3,
  totalBytes: 1024,
);

class ControlledNativeBoundary {
  ControlledNativeBoundary(this.tester);
  final WidgetTester tester;
  final firstCheckpoint = Completer<Object?>();
  final firstStart = Completer<Object?>();
  bool holdFirstStart = false;
  bool holdFirstCheckpoint = false;
  bool grantForegroundStart = true;
  bool updateAccepted = true;
  final calls =
      <
        ({
          String method,
          AppLifecycleState? lifecycle,
          Map<Object?, Object?> args,
        })
      >[];
  int offersReleased = 0;

  List<
    ({String method, AppLifecycleState? lifecycle, Map<Object?, Object?> args})
  >
  of(String method) => calls.where((entry) => entry.method == method).toList();
  List<AppLifecycleState?> get startStates =>
      of('start').map((entry) => entry.lifecycle).toList();

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          final args = Map<Object?, Object?>.from(call.arguments as Map);
          final state = tester.binding.lifecycleState;
          calls.add((method: call.method, lifecycle: state, args: args));
          if (call.method == 'persistNativeQueue') {
            if (holdFirstCheckpoint && of('persistNativeQueue').length == 1) {
              return await firstCheckpoint.future;
            }
            return {
              'acceptedVersion': args['snapshotVersion'],
              'nativePromotionAvailable': true,
            };
          }
          if (call.method == 'start') {
            if (holdFirstStart && of('start').length == 1) {
              return await firstStart.future;
            }
            final foreground =
                state == AppLifecycleState.resumed ||
                state == AppLifecycleState.inactive;
            // This is a mocked method-channel policy, never an actual OS grant.
            return grantForegroundStart && foreground
                ? 'fixture-foreground-request'
                : false;
          }
          if (call.method == 'update') return updateAccepted;
          return true;
        });
  }

  void releaseCheckpoint({bool successfullyAcknowledged = true}) {
    if (firstCheckpoint.isCompleted) return;
    final request = of('persistNativeQueue').first.args;
    firstCheckpoint.complete(
      successfullyAcknowledged
          ? {
              'acceptedVersion': request['snapshotVersion'],
              'nativePromotionAvailable': true,
            }
          : null,
    );
  }

  IosDownloadContinuedProcessingObserverV2 observer() =>
      IosDownloadContinuedProcessingObserverV2(
        service: DownloadContinuedProcessingService(
          onSystemCancel: (_) async {},
          forceAvailableForTesting: true,
        ),
        nativeBackgroundPlans: () => [
          <String, Object>{
            'parentTaskId': record.taskId,
            'maxConcurrent': 2,
            'parentCapacity': 2,
            'globalCapacity': 16,
            'waiters': [
              {'taskId': record.taskId + '.part.2', 'generation': 1},
            ],
          },
        ],
        releaseNativeBackgroundOffers: () => offersReleased++,
      );

  Future<void> entry() => pumpUntil(
    tester,
    () => of('persistNativeQueue').isNotEmpty,
    'native checkpoint dispatch',
  );
  void log(String label) {
    print(
      'ORDER $label ' +
          calls
              .map((e) => e.method + ':' + (e.lifecycle?.name ?? 'unknown'))
              .join(",") +
          ' offersReleased=$offersReleased',
    );
  }
}

void toBackground(WidgetTester t) {
  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    t.binding.handleAppLifecycleStateChanged(state);
  }
}

void toForeground(WidgetTester t) {
  for (final state in [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    t.binding.handleAppLifecycleStateChanged(state);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets(
    'foreground request is independent of delayed native checkpoint ACK',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final seam = ControlledNativeBoundary(tester)..holdFirstCheckpoint = true;
      seam.install();
      final observer = seam.observer();
      final work = observer.observe(record, running(.25));
      try {
        await seam.entry();
        await tester.pump();
        final atForegroundBoundary = List.of(seam.startStates);
        final releasesBeforeAck = seam.offersReleased;
        toBackground(tester);
        seam.releaseCheckpoint();
        await pumpUntilFuture(
          tester,
          work,
          'late checkpoint must finish safely',
        );
        seam.log('delayed-ack');
        expect(releasesBeforeAck, 0);
        expect(seam.offersReleased, 1);
        expect(
          atForegroundBoundary,
          [AppLifecycleState.resumed],
          reason: 'the legitimate foreground start must not wait behind durable checkpoint ACK',
        );
        expect(seam.startStates, [
          AppLifecycleState.resumed,
        ], reason: 'no request submitted after hidden/paused transition');
      } finally {
        if (!seam.firstCheckpoint.isCompleted) seam.releaseCheckpoint();
        await pumpUntilFuture(
          tester,
          observer.dispose(),
          'dispose delayed-ACK observer',
        );
        toForeground(tester);
      }
    },
  );

  testWidgets(
    'coalesced progress preserves checkpoint retry version and one start',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final seam = ControlledNativeBoundary(tester)..holdFirstCheckpoint = true;
      seam.install();
      final observer = seam.observer();
      final first = observer.observe(record, running(.25));
      try {
        await seam.entry();
        final next = observer.observe(record, running(.4));
        seam.releaseCheckpoint(successfullyAcknowledged: false);
        await pumpUntilFuture(
          tester,
          Future.wait([first, next]),
          'retry durable snapshot and coalesced progress',
        );
        final writes = seam.of('persistNativeQueue');
        seam.log('lost-ack-overlap');
        expect(writes, hasLength(2));
        expect(
          writes[1].args['snapshotVersion'],
          writes[0].args['snapshotVersion'],
        );
        expect(
          writes[1].args['snapshotCreatedAtMicros'],
          writes[0].args['snapshotCreatedAtMicros'],
        );
        expect(writes[1].args, writes[0].args);
        expect(seam.startStates, [AppLifecycleState.resumed]);
      } finally {
        if (!seam.firstCheckpoint.isCompleted) seam.releaseCheckpoint();
        await pumpUntilFuture(
          tester,
          observer.dispose(),
          'dispose overlap observer',
        );
      }
    },
  );

  testWidgets(
    'manual pause with checkpoint held preserves withdrawal and ends only one valid lease',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final seam = ControlledNativeBoundary(tester)..holdFirstCheckpoint = true;
      seam.install();
      final observer = seam.observer();
      final first = observer.observe(record, running(.25));
      try {
        await seam.entry();
        final terminal = observer.observe(
          record.copyWith(intent: DownloadUserIntent.paused),
          paused,
        );
        toBackground(tester);
        seam.releaseCheckpoint();
        await pumpUntilFuture(
          tester,
          Future.wait([first, terminal]),
          'drain initial checkpoint then explicit pause',
        );
        seam.log('manual-pause');
        expect(seam.startStates, [
          AppLifecycleState.resumed,
        ], reason: 'pause cannot authorize a new background request');
        expect(seam.of('stop'), hasLength(1));
        expect(seam.of('stop').single.args['endSession'], true);
        expect(
          seam.of('persistNativeQueue').last.args['multipartPlans'],
          isEmpty,
        );
        expect(seam.of('persistNativeQueue').last.args['pausedTaskIds'], [
          record.taskId,
        ]);
      } finally {
        if (!seam.firstCheckpoint.isCompleted) seam.releaseCheckpoint();
        await pumpUntilFuture(
          tester,
          observer.dispose(),
          'dispose paused observer',
        );
        toForeground(tester);
      }
    },
  );

  testWidgets(
    'terminal completion behind held checkpoint closes one foreground session',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final seam = ControlledNativeBoundary(tester)..holdFirstCheckpoint = true;
      seam.install();
      final observer = seam.observer();
      final first = observer.observe(record, running(.25));
      try {
        await seam.entry();
        final completion = observer.observe(
          record,
          DownloadTransportSnapshot(
            taskId: record.taskId,
            status: DownloadTransportStatus.complete,
            progress: 1,
            totalBytes: 1024,
            transferredBytes: 1024,
          ),
        );
        toBackground(tester);
        seam.releaseCheckpoint();
        await pumpUntilFuture(
          tester,
          Future.wait([first, completion]),
          'drain initial checkpoint then successful completion',
        );
        seam.log('completion-behind-checkpoint');
        expect(seam.startStates, [AppLifecycleState.resumed]);
        expect(seam.of('finish'), hasLength(1));
        expect(seam.of('finish').single.args['endSession'], true);
        expect(seam.of('finish').single.args['success'], true);
        expect(
          seam.of('persistNativeQueue').last.args['multipartPlans'],
          isEmpty,
        );
      } finally {
        if (!seam.firstCheckpoint.isCompleted) seam.releaseCheckpoint();
        await pumpUntilFuture(
          tester,
          observer.dispose(),
          'dispose complete observer',
        );
        toForeground(tester);
      }
    },
  );

  testWidgets(
    'first active observation while already paused does not start a new system request',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final seam = ControlledNativeBoundary(tester);
      seam.install();
      toBackground(tester);
      final observer = seam.observer();
      try {
        await pumpUntilFuture(
          tester,
          observer.observe(record, running(.25)),
          'background-only initial recovery',
        );
        seam.log('initial-while-away');
        expect(seam.startStates, isEmpty);
        expect(seam.of('persistNativeQueue'), hasLength(1));
        expect(seam.offersReleased, 1);
      } finally {
        await pumpUntilFuture(
          tester,
          observer.dispose(),
          'dispose background-only observer',
        );
        toForeground(tester);
      }
    },
  );

  for (final backgroundState in [
    AppLifecycleState.hidden,
    AppLifecycleState.detached,
  ]) {
    testWidgets(
      'initial observation while ' + backgroundState.name + ' only checkpoints',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final seam = ControlledNativeBoundary(tester);
        seam.install();
        for (final step in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.detached,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(step);
          if (step == backgroundState) break;
        }
        final observer = seam.observer();
        try {
          await pumpUntilFuture(
            tester,
            observer.observe(record, running(.15)),
            'initial background recovery',
          );
          expect(seam.startStates, isEmpty);
          expect(seam.of('persistNativeQueue'), hasLength(1));
          expect(seam.offersReleased, 1);
        } finally {
          await pumpUntilFuture(
            tester,
            observer.dispose(),
            'dispose background observer',
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        }
      },
    );
  }

  testWidgets(
    'concurrent lost start ACK does not release terminal until checkpoint settles or retry while away',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final seam = ControlledNativeBoundary(tester)
        ..holdFirstCheckpoint = true
        ..holdFirstStart = true;
      seam.install();
      final observer = seam.observer();
      final first = observer.observe(record, running(.25));
      try {
        await seam.entry();
        await pumpUntil(
          tester,
          () => seam.startStates.isNotEmpty,
          'first foreground request',
        );
        expect(seam.startStates, [AppLifecycleState.resumed]);
        expect(seam.offersReleased, 0);
        toBackground(tester);
        final later = observer.observe(record, running(.45));
        final terminal = observer.observe(
          record.copyWith(intent: DownloadUserIntent.paused),
          paused,
        );
        seam.firstStart.complete(null);
        await tester.pump();
        expect(seam.of('stop'), isEmpty);
        expect(seam.of('persistNativeQueue'), hasLength(1));
        expect(seam.offersReleased, 0);
        seam.releaseCheckpoint();
        await pumpUntilFuture(
          tester,
          Future.wait([first, later, terminal]),
          'terminal after both ACK paths',
        );
        expect(seam.startStates, [AppLifecycleState.resumed]);
        expect(seam.of('stop'), hasLength(1));
        expect(seam.of('stop').single.args['endSession'], true);
        expect(
          seam.of('persistNativeQueue').last.args['multipartPlans'],
          isEmpty,
        );
        seam.log('lost-start-before-checkpoint');
      } finally {
        if (!seam.firstStart.isCompleted) seam.firstStart.complete(null);
        if (!seam.firstCheckpoint.isCompleted) seam.releaseCheckpoint();
        await pumpUntilFuture(
          tester,
          observer.dispose(),
          'dispose lost-start observer',
        );
        toForeground(tester);
      }
    },
  );

  testWidgets(
    'a denied foreground request is not repeatedly submitted while backgrounded',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final seam = ControlledNativeBoundary(tester)
        ..grantForegroundStart = false;
      seam.install();
      final observer = seam.observer();
      try {
        await pumpUntilFuture(
          tester,
          observer.observe(record, running(.25)),
          'denied foreground request',
        );
        toBackground(tester);
        await pumpUntilFuture(
          tester,
          observer.observe(record, running(.35)),
          'background progress after denied request',
        );
        await pumpUntilFuture(
          tester,
          observer.observe(record, running(.45)),
          'second background progress',
        );
        seam.log('denied-start');
        final whileAway = List.of(seam.startStates);
        seam.grantForegroundStart = true;
        toForeground(tester);
        await pumpUntilFuture(
          tester,
          observer.observe(record, running(.55)),
          'recover when user returns',
        );
        expect(whileAway, [AppLifecycleState.resumed]);
        expect(seam.startStates, [
          AppLifecycleState.resumed,
          AppLifecycleState.resumed,
        ]);
      } finally {
        await pumpUntilFuture(
          tester,
          observer.dispose(),
          'dispose denied observer',
        );
      }
    },
  );

  testWidgets(
    'expired granted lease defers resubmission and still checkpoints',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final seam = ControlledNativeBoundary(tester);
      seam.install();
      final observer = seam.observer();
      try {
        await pumpUntilFuture(
          tester,
          observer.observe(record, running(.25)),
          'foreground request',
        );
        toBackground(tester);
        seam.updateAccepted = false;
        await pumpUntilFuture(
          tester,
          observer.observe(record, running(.35)),
          'lost session update',
        );
        await pumpUntilFuture(
          tester,
          observer.observe(record, running(.45)),
          'progress after expiration',
        );
        expect(seam.startStates, [AppLifecycleState.resumed]);
        expect(seam.of('update'), isNotEmpty);
        seam.log('expired-away');
        seam.updateAccepted = true;
        toForeground(tester);
        await pumpUntilFuture(
          tester,
          observer.observe(record, running(.55)),
          'foreground resumption',
        );
        expect(seam.startStates, [
          AppLifecycleState.resumed,
          AppLifecycleState.resumed,
        ]);
      } finally {
        await pumpUntilFuture(
          tester,
          observer.dispose(),
          'dispose expired observer',
        );
      }
    },
  );
}
