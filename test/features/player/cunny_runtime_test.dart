import 'dart:async';

import 'package:animewitcher/features/player/data/upscaling_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'physical fitted target honors DAR, the exact shader predicate and 2x cap',
    () {
      CunnySize? target(
        int w,
        int h,
        int displayW,
        int displayH, {
        bool cover = false,
      }) => cunnyTarget(
        decoded: (width: w, height: h),
        displayWidth: w,
        displayHeight: h,
        rotation: 0,
        viewport: (width: displayW, height: displayH, cover: cover),
      );
      expect(target(640, 480, 1280, 720), (width: 960, height: 720));
      expect(target(854, 480, 1920, 1080), (width: 1708, height: 960));
      expect(target(1280, 720, 1920, 1080), (width: 1920, height: 1080));
      expect(target(1920, 1080, 2560, 1440), (width: 2560, height: 1440));
      expect(target(1920, 1080, 3840, 2160), (width: 3840, height: 2160));
      expect(target(1280, 720, 1280, 720), isNull);
      expect(target(1280, 720, 1024, 600), isNull);
      expect(target(1000, 1000, 1300, 1300), isNull); // Strictly greater.
      expect(target(1280, 720, 1080, 1920), isNull); // portrait letterboxing
      expect(target(1280, 720, 1920, 1200, cover: true), (
        width: 2133,
        height: 1200,
      ));
    },
  );
  test('DS restores the source grid when regular upscaling is not needed', () {
    const src = (width: 1920, height: 1080);
    CunnySize? route(int w, int h, {bool ds = true, int? rotation = 0}) =>
        cunnyTarget(
          decoded: src,
          displayWidth: src.width,
          displayHeight: src.height,
          rotation: rotation,
          viewport: (width: w, height: h, cover: false),
          ds: ds,
        );
    for (final (w, h) in [
      (1920, 1080),
      (1280, 720),
      (2560, 1080), // pillarboxing: fitted size remains 1080p
      (2496, 1404), // 1.3x exactly, standard shader would be bypassed
    ]) {
      expect(route(w, h), src);
      expect(route(w, h, ds: false), isNull);
    }
    expect(route(2560, 1440), (width: 2560, height: 1440));
    expect(route(4096, 2304), (width: 3840, height: 2160));
    expect(route(1920, 0), isNull);
    expect(route(1920, 1080, rotation: null), isNull);
    expect(route(1920, 1080, rotation: 90), isNull);
  });
  test(
    'unknown, rotated or anamorphic input leaves the standard renderer alone',
    () {
      final view = (width: 3840, height: 2160, cover: false);
      for (final (src, dw, dh, rotation, viewport) in [
        ((width: 720, height: 480), 854, 480, 0, view),
        ((width: 720, height: 480), 720, 480, 90, view),
        ((width: 720, height: 480), 720, 480, null, view),
        ((width: 0, height: 480), 0, 480, 0, view),
        ((width: 720, height: 480), 720, 480, 0, null),
      ]) {
        expect(
          cunnyTarget(
            decoded: src,
            displayWidth: dw,
            displayHeight: dh,
            rotation: rotation,
            viewport: viewport,
          ),
          isNull,
        );
      }
    },
  );
  test('switches serialize slot writes, skip superseded presets and await rollback', () async {
    final q = UpscalingMutations();
    final pending = Completer<void>();
    final log = <String>[];
    final apply = q.run((live) async {
      log.add('stock off');
      await pending.future;
      if (!live()) log.add('release pending model');
    });
    final skipped = q.run((_) async => log.add('stale preset'));
    final latest = q.run((_) async => log.add('restore Anime4K'));
    expect(log, ['stock off']);
    expect(q.busy, isTrue);
    pending.complete();
    await Future.wait([apply, skipped, latest]);
    expect(log, ['stock off', 'release pending model', 'restore Anime4K']);
    expect(q.busy, isFalse);
  });
  test(
    'provider disposal invalidates an active probe; failure cannot block off',
    () async {
      final q = UpscalingMutations();
      final close = Completer<void>();
      final probe = q.run((live) async {
        await close.future;
        expect(live(), isFalse);
        throw StateError('failed shader admission');
      });
      final expectedError = expectLater(probe, throwsStateError);
      q.invalidate();
      var off = false;
      final clear = q.run((live) async {
        off = live();
      });
      close.complete();
      await expectedError;
      await clear;
      expect(off, isTrue);
    },
  );
}
