import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/catalog_label.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _shared = bool.fromEnvironment(
  'AW_AIRING_SHARED_LIFECYCLE',
  defaultValue: true,
);
const _cardCount = 12;
const _oneMinute = 'بعد دقيقة';
const _underMinute = 'بعد أقل من دقيقة';
const _eightMinutes = 'بعد 8 دقائق';

// The two actual card-clock observer classes implement only lifecycle events.
// Proxy just those observers through the real Flutter binding, forwarding the
// original notification and counting actual observer dispatches separately
// from the still-required visible-card work.
class _ClockObserverProxy with WidgetsBindingObserver {
  _ClockObserverProxy(this._target, this._count, this._countMetrics);
  final WidgetsBindingObserver _target;
  final VoidCallback _count;
  final VoidCallback _countMetrics;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _count();
    _target.didChangeAppLifecycleState(state);
  }

  @override
  void didChangeMetrics() {
    _countMetrics();
    _target.didChangeMetrics();
  }
}

class _ClockBinding extends AutomatedTestWidgetsFlutterBinding {
  final _clocks = <WidgetsBindingObserver, _ClockObserverProxy>{};
  int dispatched = 0;
  int metricsDispatched = 0;
  int attached = 0;
  int detached = 0;
  int get registered => _clocks.length;

  @override
  void addObserver(WidgetsBindingObserver observer) {
    final type = observer.runtimeType.toString();
    if (type != '_AiringCardClockState' && type != '_AiringCardLifecycle') {
      super.addObserver(observer);
      return;
    }
    if (_clocks.containsKey(observer)) {
      throw StateError('Airing clock registered more than once');
    }
    final proxy = _ClockObserverProxy(
      observer,
      () => dispatched++,
      () => metricsDispatched++,
    );
    _clocks[observer] = proxy;
    attached++;
    super.addObserver(proxy);
  }

  @override
  bool removeObserver(WidgetsBindingObserver observer) {
    final proxy = _clocks.remove(observer);
    if (proxy != null) detached++;
    return super.removeObserver(proxy ?? observer);
  }
}

void main() {
  final binding = _ClockBinding();

  testWidgets('visible airing clocks share binding dispatch and park when covered', (
    t,
  ) async {
    final previousFallback = artworkFallbackEnabled.value;
    final previousUnreachable = malArtworkUnreachable.value;
    artworkFallbackEnabled.value = false;
    malArtworkUnreachable.value = false;
    t.view.physicalSize = const Size(1024, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      artworkFallbackEnabled.value = previousFallback;
      malArtworkUnreachable.value = previousUnreachable;
      t.view.reset();
    });
    final count = ValueNotifier(_cardCount);
    addTearDown(count.dispose);
    final navigator = GlobalKey<NavigatorState>();
    var now = DateTime.utc(2027, 1, 23, 18);
    final expires = now.add(const Duration(seconds: 65));
    int lifecycleCycle() {
      final before = binding.dispatched;
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        binding.handleAppLifecycleStateChanged(state);
      }
      return binding.dispatched - before;
    }
    void lifecycle(AppLifecycleState state) =>
        binding.handleAppLifecycleStateChanged(state);
    lifecycle(AppLifecycleState.resumed);
    final mountAttachments = binding.attached;
    try {
      final cards = List.generate(_cardCount, (index) => SizedBox(
        width: 120,
        height: 232,
        child: MultimediaCard.fromItem(
          item: MultimediaItem(
            title: 'Episode $index',
            url: '/fixture/schedule/$index',
            posterUrl: '',
            contentType: MultimediaContentType.anime,
            nextAiring: NextAiring(
              episode: 2,
              unixTime: expires.millisecondsSinceEpoch ~/ 1000,
            ),
          ),
          heroTag: 'local-airing-observer-$index',
          onTap: () {},
          timing: MultimediaCardTiming.broadcast,
          airingClock: () => now,
        ),
      ));
      await t.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData.dark(),
        home: Scaffold(
          body: ValueListenableBuilder<int>(
            valueListenable: count,
            builder: (_, visible, _) => Wrap(
              children: cards.take(visible).toList(growable: false),
            ),
          ),
        ),
      ));
      await t.pump();
      expect(find.byType(MultimediaCard), findsNWidgets(_cardCount));
      expect(find.text(_oneMinute), findsNWidgets(_cardCount));
      final mountedObservers = binding.attached - mountAttachments;
      expect(mountedObservers, _shared ? 1 : _cardCount);
      expect(binding.registered, _shared ? 1 : _cardCount);
      final beforeVisibleMetrics = binding.metricsDispatched;
      binding.handleMetricsChanged();
      await t.pump();
      final visibleMetrics = binding.metricsDispatched - beforeVisibleMetrics;
      expect(visibleMetrics, _shared ? 1 : _cardCount);

      bool tickerEnabled() => TickerMode.getValuesNotifier(t.element(
        find.byType(MultimediaCard, skipOffstage: false).first,
      )).value.enabled;
      Future<void> cover({required bool opaque}) async {
        unawaited(navigator.currentState!.push<void>(PageRouteBuilder<void>(
          opaque: opaque,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => opaque
              ? const ColoredBox(color: Colors.black)
              : const SizedBox.expand(),
        )));
        await t.pump();
      }
      Future<void> reveal() async {
        navigator.currentState!.pop();
        await t.pump();
      }

      // A transparent route and an inactive but visible window must leave all
      // clocks alive. A real timer updates every visible label under the cover.
      await cover(opaque: false);
      expect(tickerEnabled(), isTrue);
      final startVisible = binding.dispatched;
      lifecycle(AppLifecycleState.inactive);
      final visibleDispatch = binding.dispatched - startVisible;
      expect(visibleDispatch, _shared ? 1 : _cardCount);
      now = now.add(const Duration(seconds: 10));
      await t.pump(const Duration(seconds: 10));
      expect(find.text(_underMinute), findsNWidgets(_cardCount));
      await reveal();
      lifecycle(AppLifecycleState.resumed);

      await cover(opaque: true);
      expect(tickerEnabled(), isFalse);
      expect(find.byType(MultimediaCard, skipOffstage: false),
          findsNWidgets(_cardCount));
      expect(binding.registered, _shared ? 0 : _cardCount);
      final beforeParkedMetrics = binding.metricsDispatched;
      binding.handleMetricsChanged();
      await t.pump();
      final parkedMetrics = binding.metricsDispatched - beforeParkedMetrics;
      expect(parkedMetrics, _shared ? 0 : _cardCount);
      final parkedDispatch = lifecycleCycle();
      expect(parkedDispatch, _shared ? 0 : _cardCount * 6);
      // Restore the route with a wall-clock correction made while it was
      // covered; do not require an obsolete timer or background callback.
      now = expires.subtract(const Duration(minutes: 8));
      await reveal();
      expect(tickerEnabled(), isTrue);
      expect(find.text(_eightMinutes), findsNWidgets(_cardCount));
      expect(binding.registered, _shared ? 1 : _cardCount);

      // A visible route's observer must stay registered while the app is
      // paused, and every card must recalculate from the clock on resume.
      final beforeCycle = binding.dispatched;
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.paused);
      expect(binding.registered, _shared ? 1 : _cardCount);
      now = expires.add(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      await t.pump();
      final resumeDispatch = binding.dispatched - beforeCycle;
      expect(resumeDispatch, _shared ? 6 : _cardCount * 6);
      expect(find.textContaining('بعد '), findsNothing);
      // Expired visible entries still respond when the wall clock goes back.
      now = expires.subtract(const Duration(seconds: 20));
      expect(lifecycleCycle(), _shared ? 6 : _cardCount * 6);
      await t.pump();
      expect(find.text(_underMinute), findsNWidgets(_cardCount));

      final beforeDetach = binding.detached;
      count.value = 1;
      await t.pump();
      expect(binding.registered, 1);
      expect(binding.detached - beforeDetach, _shared ? 0 : _cardCount - 1);
      expect(find.text(_underMinute), findsOneWidget);
      count.value = 0;
      await t.pump();
      expect(binding.registered, 0);
      expect(binding.detached - beforeDetach, _shared ? 1 : _cardCount);
      expect(lifecycleCycle(), 0);
      await t.pumpWidget(const SizedBox.shrink());
      expect(binding.registered, 0);
      expect(t.takeException(), isNull);
      debugPrint(
        'AIRING_BINDING_DISPATCH mounted=$mountedObservers visible=$visibleDispatch '
        'opaque=$parkedDispatch resume=$resumeDispatch labels=$_cardCount '
        'metrics_visible=$visibleMetrics metrics_opaque=$parkedMetrics',
      );
    } finally {
      // Leave the next test a resumed binding and no registered card clocks,
      // even if an assertion above fails while a route or the app is hidden.
      if (binding.lifecycleState == AppLifecycleState.paused) {
        lifecycle(AppLifecycleState.hidden);
      }
      if (binding.lifecycleState == AppLifecycleState.hidden) {
        lifecycle(AppLifecycleState.inactive);
      }
      if (binding.lifecycleState != AppLifecycleState.resumed) {
        lifecycle(AppLifecycleState.resumed);
      }
      await t.pumpWidget(const SizedBox.shrink());
    }
  }, timeout: const Timeout(Duration(seconds: 40)));
}
