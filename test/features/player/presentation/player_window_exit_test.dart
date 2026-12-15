import 'dart:async';

import 'package:animewitcher/features/player/presentation/player_teardown.dart';
// Use the app's Material navigator in the synthetic route tests.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

class _Window {
  bool fullscreen = true;
  bool shouldFailRead = false;
  bool shouldFailWrite = false;
  Completer<bool>? pending;
  int reads = 0;
  int leaves = 0;

  Future<bool> read() async {
    reads++;
    if (shouldFailRead) throw StateError('Window state unavailable');
    final waiting = pending;
    return waiting == null ? fullscreen : await waiting.future;
  }

  Future<void> leave() async {
    leaves++;
    if (shouldFailWrite) throw StateError('Fullscreen transition unavailable');
    fullscreen = false;
  }

  Future<void> restore({bool Function()? ownsWindow}) =>
      restoreDesktopPlayerWindow(
        isFullScreen: read,
        leaveFullScreen: leave,
        ownsWindow: ownsWindow ?? () => true,
      );
}

class _Routes {
  _Routes(this.tester);
  final WidgetTester tester;
  final key = GlobalKey<NavigatorState>();

  NavigatorState get navigator => key.currentState!;

  Future<void> mount() => tester.pumpWidget(
    MaterialApp(
      navigatorKey: key,
      home: const Scaffold(body: Text('Fixture library')),
    ),
  );

  MaterialPageRoute<void> page(String label) =>
      MaterialPageRoute<void>(builder: (_) => Scaffold(body: Text(label)));

  Future<void> push(Route<void> route) async {
    unawaited(navigator.push(route));
    await tester.pumpAndSettle();
  }

  bool finish(Route<void> route) =>
      dismissPlayerExitRoute(route, popCurrent: () => navigator.pop());

  Future<void> unmount() => tester.pumpWidget(const SizedBox.shrink());
}

void main() {
  group('desktop exit', () {
    testWidgets(
      'P501 a normal windowed player exits without waiting a second',
      (t) async {
        final window = _Window()..fullscreen = false;
        var done = false;
        final restoration = window.restore().then((_) => done = true);
        await t.pump();
        final completedDuringFirstFrame = done;
        await t.pump(const Duration(seconds: 1));
        await restoration;
        expect(
          (completedDuringFirstFrame, window.leaves),
          (true, 0),
          reason: 'Already-windowed Back does not need a display transition.',
        );
      },
    );

    testWidgets('P502 window state arriving late cannot act for an old route', (
      t,
    ) async {
      final window = _Window()..pending = Completer<bool>();
      var owned = true;
      final restoration = window.restore(ownsWindow: () => owned);
      await t.pump();
      owned = false;
      window.pending!.complete(true);
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      await restoration;
      expect((window.reads, window.leaves, window.fullscreen), (1, 0, true));
    });

    testWidgets(
      'P503 a superseded player never requests a desktop transition',
      (t) async {
        final window = _Window();
        final restoration = window.restore(ownsWindow: () => false);
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        await restoration;
        expect((window.reads, window.leaves), (0, 0));
      },
    );

    testWidgets('P504 an unavailable fullscreen query does not write state', (
      t,
    ) async {
      final window = _Window()..shouldFailRead = true;
      final restoration = window.restore();
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      await restoration;
      expect((window.reads, window.leaves, window.fullscreen), (1, 0, true));
    });

    testWidgets('P505 a failed real transition does not delay playback exit', (
      t,
    ) async {
      final window = _Window()..shouldFailWrite = true;
      await window.restore();
      expect(window.leaves, 1);
      expect(window.fullscreen, isTrue);
      expect(t.takeException(), isNull);
    });

    testWidgets('P506 real fullscreen keeps the existing one-second settle', (
      t,
    ) async {
      final window = _Window();
      var done = false;
      final restoration = window.restore().then((_) => done = true);
      await t.pump();
      expect(window.leaves, 1);
      await t.pump(const Duration(milliseconds: 999));
      expect(done, isFalse);
      await t.pump(const Duration(milliseconds: 1));
      await restoration;
      expect(done, isTrue);
      expect(window.leaves, 1);
    });

    testWidgets('P507 completing Back keeps an unrelated foreground dialog', (
      t,
    ) async {
      final routes = _Routes(t);
      await routes.mount();
      final player = routes.page('Fixture player');
      await routes.push(player);
      final covering = DialogRoute<void>(
        context: routes.key.currentContext!,
        builder: (_) => const AlertDialog(content: Text('Fixture dialog')),
      );
      await routes.push(covering);
      final poppedEarly = routes.finish(player);
      await t.pumpAndSettle();
      expect(covering.isCurrent, isTrue);
      expect(poppedEarly, isFalse);
      expect(find.text('Fixture dialog'), findsOneWidget);
      routes.navigator.pop();
      await t.pumpAndSettle();
      expect(routes.finish(player), isTrue);
      await t.pumpAndSettle();
      expect(player.isActive, isFalse);
      expect(find.text('Fixture library'), findsOneWidget);
      await routes.unmount();
    });

    testWidgets('P508 a newly opened page stays on top of a closing player', (
      t,
    ) async {
      final routes = _Routes(t);
      await routes.mount();
      final player = routes.page('Fixture player');
      await routes.push(player);
      final covering = routes.page('Fixture detail');
      await routes.push(covering);
      final poppedEarly = routes.finish(player);
      await t.pumpAndSettle();
      expect(covering.isCurrent, isTrue);
      expect(poppedEarly, isFalse);
      expect(find.text('Fixture detail'), findsOneWidget);
      routes.navigator.pop();
      await t.pumpAndSettle();
      expect(routes.finish(player), isTrue);
      await t.pumpAndSettle();
      expect(find.text('Fixture library'), findsOneWidget);
      expect(find.text('Fixture player'), findsNothing);
      await routes.unmount();
    });

    testWidgets('P509 a completely removed player cannot finish twice', (
      t,
    ) async {
      final routes = _Routes(t);
      await routes.mount();
      final player = routes.page('Fixture player');
      await routes.push(player);
      routes.navigator.removeRoute(player);
      await t.pumpAndSettle();
      expect(routes.finish(player), isFalse);
      await t.pumpAndSettle();
      expect(find.text('Fixture library'), findsOneWidget);
      await routes.unmount();
    });

    testWidgets('P510 Back still pops the current player normally', (t) async {
      final routes = _Routes(t);
      await routes.mount();
      final player = routes.page('Fixture player');
      await routes.push(player);
      expect(routes.finish(player), isTrue);
      await t.pumpAndSettle();
      expect(find.text('Fixture library'), findsOneWidget);
      expect(player.isActive, isFalse);
      await routes.unmount();
    });

    testWidgets(
      'P511 a visible declarative exit remains gone on router refresh',
      (t) async {
        late ModalRoute<dynamic> player;
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(body: Text('Fixture library')),
            ),
            GoRoute(
              path: '/fixture-player',
              builder: (_, _) => Builder(
                builder: (context) {
                  player = ModalRoute.of(context)!;
                  return const Scaffold(body: Text('Fixture player'));
                },
              ),
            ),
          ],
        );
        addTearDown(router.dispose);
        await t.pumpWidget(MaterialApp.router(routerConfig: router));
        unawaited(router.push<void>('/fixture-player'));
        await t.pumpAndSettle();
        expect(dismissPlayerExitRoute(player, popCurrent: router.pop), isTrue);
        await t.pumpAndSettle();
        router.refresh();
        await t.pumpAndSettle();
        expect(find.text('Fixture library'), findsOneWidget);
        expect(find.text('Fixture player'), findsNothing);
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
