import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/network/poster_decode_queue.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

class _Frame implements ui.FrameInfo {
  _Frame(this.image);
  @override
  final ui.Image image;
  @override
  Duration get duration => Duration.zero;
}

class _Codec implements ui.Codec {
  _Codec({this.frameCount = 1});
  @override
  final int frameCount;
  @override
  int get repetitionCount => frameCount == 1 ? 0 : -1;
  final requests = <Completer<ui.FrameInfo>>[];
  int disposals = 0;
  bool throwSynchronously = false;
  @override
  Future<ui.FrameInfo> getNextFrame() {
    if (throwSynchronously) throw StateError('Synchronous decoder failure');
    final result = Completer<ui.FrameInfo>();
    requests.add(result);
    return result.future;
  }

  void finish(ui.Image image) => requests
      .firstWhere((r) => !r.isCompleted)
      .complete(_Frame(image.clone()));
  void fail() => requests
      .firstWhere((r) => !r.isCompleted)
      .completeError(StateError('Asynchronous decoder failure'));
  @override
  void dispose() => disposals++;
}

Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ui.Image image;
  setUp(() {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xff123456), ui.BlendMode.src);
    final picture = recorder.endRecording();
    image = picture.toImageSync(2, 2);
    picture.dispose();
  });
  tearDown(() => image.dispose());

  test(
    'requires positive concurrency and leaves animated codecs untouched',
    () {
      expect(() => PosterDecodeQueue(concurrency: 0), throwsArgumentError);
      final animated = _Codec(frameCount: 2);
      expect(PosterDecodeCodec.wrap(animated), same(animated));
      expect(animated.disposals, 0);
    },
  );

  test('bounds initial native requests, transfers FIFO, and drains', () async {
    final queue = PosterDecodeQueue(concurrency: 2);
    final delegates = List.generate(4, (_) => _Codec());
    final codecs = delegates
        .map((c) => PosterDecodeCodec.wrap(c, queue: queue))
        .toList();
    final first = codecs[0].getNextFrame();
    final second = codecs[1].getNextFrame();
    final third = codecs[2].getNextFrame();
    expect(queue.activeCount, 2);
    expect(queue.queuedCount, 1);
    expect(delegates[2].requests, isEmpty);
    delegates[0].finish(image);
    final fourth = first.then((frame) {
      frame.image.dispose();
      return codecs[3].getNextFrame();
    });
    await _flush();
    expect(delegates[2].requests, hasLength(1));
    expect(delegates[3].requests, isEmpty);
    expect(queue.activeCount, 2);
    delegates[1].finish(image);
    (await second).image.dispose();
    await _flush();
    expect(delegates[3].requests, hasLength(1));
    delegates[2].finish(image);
    delegates[3].finish(image);
    (await third).image.dispose();
    (await fourth).image.dispose();
    expect(queue.activeCount, 0);
    expect(queue.queuedCount, 0);
    for (final codec in codecs) {
      codec.dispose();
    }
  });

  test(
    'single-frame poster rows do not need overlapping permit bookkeeping',
    () async {
      debugPrint('ARTWORK_0031_SINGLE_BEGIN');
      final queue = PosterDecodeQueue(concurrency: 4);
      for (var i = 0; i < 36; i++) {
        final native = _Codec();
        final codec = PosterDecodeCodec.wrap(native, queue: queue);
        final result = codec.getNextFrame();
        expect(native.requests, hasLength(1));
        native.finish(image);
        final frame = await result;
        expect(frame.image.width, 2);
        frame.image.dispose();
        codec.dispose();
        expect(native.disposals, 1);
      }
      debugPrint('ARTWORK_0031_SINGLE_END');
      expect(queue.activeCount, 0);
      expect(queue.queuedCount, 0);
    },
  );

  test('24 real native static poster decodes leave no waiters', () async {
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    final bytes = png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
    final queue = PosterDecodeQueue(concurrency: 4);
    debugPrint('ARTWORK_0063_NATIVE_BEGIN');
    for (var batch = 0; batch < 6; batch++) {
      final codecs = [
        for (var index = 0; index < 4; index++)
          PosterDecodeCodec.wrap(
            await ui.instantiateImageCodec(bytes),
            queue: queue,
          ),
      ];
      final frames = [for (final codec in codecs) codec.getNextFrame()];
      expect(queue.activeCount, 4);
      expect(queue.queuedCount, 0);
      for (final frame in await Future.wait(frames)) {
        expect((frame.image.width, frame.image.height), (2, 2));
        final rgba = (await frame.image.toByteData())!;
        expect(rgba.getUint32(0), 0x123456ff);
        frame.image.dispose();
      }
      for (final codec in codecs) {
        codec.dispose();
      }
      expect(queue.activeCount, 0);
    }
    debugPrint('ARTWORK_0063_NATIVE_END');
  });

  test('concurrent initial calls own distinct frames, cached calls bypass', () async {
    final queue = PosterDecodeQueue(concurrency: 1);
    final native = _Codec();
    final codec = PosterDecodeCodec.wrap(native, queue: queue);
    final first = codec.getNextFrame();
    final second = codec.getNextFrame();
    expect(native.requests, hasLength(1));
    native.finish(image);
    final one = await first;
    await _flush();
    expect(native.requests, hasLength(2));
    native.finish(image);
    final two = await second;
    expect(identical(one.image, two.image), isFalse);
    one.image.dispose();
    // Disposing one caller's frame must not invalidate another caller's handle.
    expect(two.image.debugDisposed, isFalse);
    expect(two.image.width, 2);
    two.image.dispose();
    final blocker = _Codec();
    final blocked = PosterDecodeCodec.wrap(
      blocker,
      queue: queue,
    ).getNextFrame();
    final cached = codec.getNextFrame();
    expect(native.requests, hasLength(3));
    expect(queue.activeCount, 1);
    native.finish(image);
    (await cached).image.dispose();
    blocker.finish(image);
    (await blocked).image.dispose();
    codec.dispose();
    expect(queue.activeCount, 0);
  });

  test(
    'both synchronous and asynchronous errors release slots for retry',
    () async {
      final queue = PosterDecodeQueue(concurrency: 1);
      final native = _Codec()..throwSynchronously = true;
      final codec = PosterDecodeCodec.wrap(native, queue: queue);
      await expectLater(codec.getNextFrame(), throwsStateError);
      expect(queue.activeCount, 0);
      native.throwSynchronously = false;
      final failed = codec.getNextFrame();
      final observed = expectLater(failed, throwsStateError);
      native.fail();
      await observed;
      expect(queue.activeCount, 0);
      final retry = codec.getNextFrame();
      native.finish(image);
      (await retry).image.dispose();
      expect(queue.activeCount, 0);
      codec.dispose();
    },
  );

  test(
    'a retry beside earlier pending frames preserves cancellation order',
    () async {
      final queue = PosterDecodeQueue(concurrency: 1);
      final native = _Codec();
      final codec = PosterDecodeCodec.wrap(native, queue: queue);
      final failed = codec.getNextFrame();
      final failedExpected = expectLater(failed, throwsStateError);
      final running = codec.getNextFrame();
      final canceled = <String>[];
      Future<void> observeCancel(Future<ui.FrameInfo> request, String name) =>
          request.then<void>(
            (value) => throw StateError('queued frame unexpectedly ran: $name'),
            onError: (Object error) {
              expect(error, isA<StateError>());
              canceled.add(name);
            },
          );
      final early = observeCancel(codec.getNextFrame(), 'early');
      native.fail();
      await failedExpected;
      await _flush();
      expect(native.requests, hasLength(2));
      final later = observeCancel(codec.getNextFrame(), 'later');
      codec.dispose();
      await Future.wait([early, later]);
      expect(canceled, ['early', 'later']);
      expect(queue.activeCount, 1);
      expect(queue.queuedCount, 0);
      native.finish(image);
      (await running).image.dispose();
      expect(queue.activeCount, 0);
      expect(native.disposals, 1);
    },
  );

  test(
    'dispose cancels a transferred permit before its waiter starts',
    () async {
      final queue = PosterDecodeQueue(concurrency: 1);
      final nativeA = _Codec();
      final nativeB = _Codec();
      final a = PosterDecodeCodec.wrap(nativeA, queue: queue);
      final b = PosterDecodeCodec.wrap(nativeB, queue: queue);
      final first = a.getNextFrame();
      final waiting = b.getNextFrame();
      final observed = expectLater(waiting, throwsStateError);
      // The wrapper's await was registered first: it transfers the slot, then
      // this callback cancels B before B's queued continuation starts.
      final cancel = nativeA.requests.single.future.then((_) => b.dispose());
      nativeA.finish(image);
      (await first).image.dispose();
      await cancel;
      await observed;
      expect(nativeB.requests, isEmpty);
      expect(nativeB.disposals, 1);
      expect(queue.activeCount, 0);
      expect(queue.queuedCount, 0);
      a.dispose();
    },
  );

  test(
    'a large canceled decode burst unlinks only waiters and grants survivors FIFO',
    () async {
      final queue = PosterDecodeQueue(concurrency: 1);
      final delegates = List.generate(257, (_) => _Codec());
      final codecs = delegates
          .map((c) => PosterDecodeCodec.wrap(c, queue: queue))
          .toList();
      const survivors = [0, 2, 17, 80, 160, 220];
      final futures = <Future<ui.FrameInfo>>[];
      final canceled = <Future<void>>[];
      for (var index = 0; index < codecs.length; index++) {
        final request = codecs[index].getNextFrame();
        futures.add(request);
        if (!survivors.contains(index)) {
          canceled.add(expectLater(request, throwsStateError));
        }
      }
      expect(queue.activeCount, 1);
      expect(queue.queuedCount, 256);
      // Dispose newest-to-oldest, including tail, middle and original head.
      for (var index = codecs.length - 1; index > 0; index--) {
        if (!survivors.contains(index)) {
          codecs[index].dispose();
          codecs[index].dispose();
        }
      }
      await Future.wait(canceled);
      expect(queue.activeCount, 1);
      expect(queue.queuedCount, survivors.length - 1);
      // A native request already running must hold its slot until settled.
      codecs[0].dispose();
      codecs[0].dispose();
      expect(queue.activeCount, 1);
      for (final (position, index) in survivors.indexed) {
        expect(delegates[index].requests, hasLength(1));
        expect(queue.activeCount, 1);
        expect(queue.queuedCount, survivors.length - position - 1);
        for (final later in survivors.skip(position + 1)) {
          expect(delegates[later].requests, isEmpty);
        }
        delegates[index].finish(image);
        final frame = await futures[index];
        expect(frame.image.debugDisposed, isFalse);
        frame.image.dispose();
        codecs[index].dispose();
        await _flush();
      }
      for (var index = 0; index < delegates.length; index++) {
        expect(delegates[index].disposals, 1);
        expect(
          delegates[index].requests,
          hasLength(survivors.contains(index) ? 1 : 0),
        );
      }
      expect(queue.activeCount, 0);
      expect(queue.queuedCount, 0);
    },
  );

  test(
    'dispose rejects queued/new calls, without releasing running native work',
    () async {
      final queue = PosterDecodeQueue(concurrency: 1);
      final nativeA = _Codec();
      final nativeB = _Codec();
      final a = PosterDecodeCodec.wrap(nativeA, queue: queue);
      final b = PosterDecodeCodec.wrap(nativeB, queue: queue);
      final running = a.getNextFrame();
      final waiting = b.getNextFrame();
      final observed = expectLater(waiting, throwsStateError);
      b.dispose();
      b.dispose();
      await observed;
      expect(nativeB.disposals, 1);
      expect(nativeB.requests, isEmpty);
      expect(queue.queuedCount, 0);
      expect(queue.activeCount, 1);
      await expectLater(b.getNextFrame(), throwsStateError);
      a.dispose();
      a.dispose();
      expect(nativeA.disposals, 1);
      expect(queue.activeCount, 1);
      nativeA.finish(image);
      final owned = await running;
      expect(owned.image.debugDisposed, isFalse);
      owned.image.dispose();
      expect(queue.activeCount, 0);
    },
  );
}
