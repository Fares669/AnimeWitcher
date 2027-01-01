import 'dart:async';

import 'package:animewitcher/core/platform/desktop_window_state_refresh.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const delay = DesktopWindowStateRefresh.settleDelay;

  test('six window events share one native read pair and unchanged UI is skipped', () {
    fakeAsync((async) {
      var maximizedReads = 0;
      var fullScreenReads = 0;
      final changes = <DesktopWindowState>[];
      final refresh = DesktopWindowStateRefresh(
        readMaximized: () async {
          maximizedReads++;
          return true;
        },
        readFullScreen: () async {
          fullScreenReads++;
          return false;
        },
        onChanged: changes.add,
      );

      refresh.request();
      for (var i = 0; i < 5; i++) {
        async.elapse(const Duration(milliseconds: 20));
        refresh.request();
      }
      async.elapse(const Duration(milliseconds: 49));
      expect(maximizedReads, 0);
      expect(fullScreenReads, 0);

      async.elapse(const Duration(milliseconds: 1));
      expect(maximizedReads, 1);
      expect(fullScreenReads, 1);
      expect(changes, [(maximized: true, fullScreen: false)]);

      refresh.request();
      async.elapse(delay);
      expect(maximizedReads, 2);
      expect(fullScreenReads, 2);
      expect(changes, hasLength(1));
      refresh.dispose();
    });
  });

  test('continuous window events cannot indefinitely postpone refresh', () {
    fakeAsync((async) {
      var maximizedReads = 0;
      var fullScreenReads = 0;
      final refresh = DesktopWindowStateRefresh(
        readMaximized: () async {
          maximizedReads++;
          return false;
        },
        readFullScreen: () async {
          fullScreenReads++;
          return false;
        },
        onChanged: (_) {},
      );

      for (var i = 0; i < 15; i++) {
        refresh.request();
        async.elapse(const Duration(milliseconds: 30));
      }
      expect(maximizedReads, 3);
      expect(fullScreenReads, 3);
      refresh.dispose();
    });
  });

  test('an event during a pending read waits for one trailing fresh pair', () {
    fakeAsync((async) {
      final firstFullScreen = Completer<bool>();
      var maximizedReads = 0;
      var fullScreenReads = 0;
      final changes = <DesktopWindowState>[];
      final refresh = DesktopWindowStateRefresh(
        readMaximized: () async => ++maximizedReads == 2,
        readFullScreen: () {
          fullScreenReads++;
          return fullScreenReads == 1
              ? firstFullScreen.future
              : Future<bool>.value(true);
        },
        onChanged: changes.add,
      );

      refresh.request();
      async.elapse(delay);
      expect(maximizedReads, 1);
      expect(fullScreenReads, 1);
      expect(changes, isEmpty);

      refresh.request();
      refresh.request();
      async.elapse(delay);
      expect(maximizedReads, 1, reason: 'native reads must not overlap');
      expect(fullScreenReads, 1);

      firstFullScreen.complete(false);
      async.flushMicrotasks();
      expect(maximizedReads, 2);
      expect(fullScreenReads, 2);
      expect(changes, [(maximized: true, fullScreen: true)]);
      refresh.dispose();
    });
  });

  test('a failed query does not publish and the next event retries normally', () {
    fakeAsync((async) {
      var maximizedReads = 0;
      var fullScreenReads = 0;
      final changes = <DesktopWindowState>[];
      final errors = <Object>[];
      final refresh = DesktopWindowStateRefresh(
        readMaximized: () async {
          maximizedReads++;
          return false;
        },
        readFullScreen: () async {
          if (++fullScreenReads == 1) throw StateError('query failed');
          return true;
        },
        onChanged: changes.add,
        onError: (error, _) => errors.add(error),
      );

      refresh.request();
      async.elapse(delay);
      expect(errors.single, isA<StateError>());
      expect(changes, isEmpty);
      async.elapse(delay * 2);
      expect(maximizedReads, 1, reason: 'no autonomous retry poll');

      refresh.request();
      async.elapse(delay);
      expect(maximizedReads, 2);
      expect(fullScreenReads, 2);
      expect(changes, [(maximized: false, fullScreen: true)]);
      refresh.dispose();
    });
  });

  test('dispose before timer cancels even the first native query', () {
    fakeAsync((async) {
      var reads = 0;
      final refresh = DesktopWindowStateRefresh(
        readMaximized: () async {
          reads++;
          return false;
        },
        readFullScreen: () async {
          reads++;
          return false;
        },
        onChanged: (_) => fail('disposed refresher published a change'),
      );

      refresh.request();
      refresh.dispose();
      refresh.request();
      async.elapse(delay * 2);
      expect(reads, 0);
    });
  });

  test('dispose during native read prevents trailing IPC and stale publication', () {
    fakeAsync((async) {
      final pending = Completer<bool>();
      var maximizedReads = 0;
      var fullScreenReads = 0;
      final refresh = DesktopWindowStateRefresh(
        readMaximized: () {
          maximizedReads++;
          return pending.future;
        },
        readFullScreen: () async {
          fullScreenReads++;
          return false;
        },
        onChanged: (_) => fail('disposed refresher published a change'),
      );

      refresh.request();
      async.elapse(delay);
      expect(maximizedReads, 1);
      refresh.request();
      refresh.dispose();
      pending.complete(true);
      async.flushMicrotasks();
      async.elapse(delay * 2);
      expect(maximizedReads, 1);
      expect(fullScreenReads, 0);
    });
  });
}
