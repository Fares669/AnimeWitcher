import 'dart:ui' as ui;

import 'package:animewitcher/core/account/animewitcher_character_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_extra_tabs.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/settle_loading_layout.dart';

const _stock = bool.fromEnvironment('DETAILS_EXTRA_SCROLL_BASELINE');
const _frame = ValueKey('details-extra-scroll-frame');
const _leading = 1200.0;
const _trailing = 1800.0;
const _visibleOffset = 1120.0;
const _aboveOffset = 100.0;
const _belowOffset = 1950.0;
const _pager = ValueKey('details-extra-tab-view');

MultimediaItem _item(String title, String id) => MultimediaItem(
  title: title, url: 'https://example.test/$id', posterUrl: '', year: 2024,
  contentType: MultimediaContentType.anime,
);

// Count actual dispatch from the outer scroll position to the production
// DetailsExtraTabs listener. Other widget/viewport listeners retain their
// ordinary behavior and are not counted as this pane's work.
class _TraceController extends ScrollController {
  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) =>
    _TracePosition(physics: physics, context: context, oldPosition: oldPosition);
}

class _TracePosition extends ScrollPositionWithSingleContext {
  _TracePosition({required super.physics, required super.context, super.oldPosition});
  final _detailsCallbacks = <VoidCallback, VoidCallback>{};
  int dispatches = 0;
  int get listeners => _detailsCallbacks.length;

  @override
  void addListener(VoidCallback listener) {
    if (!listener.toString().contains('_handleScroll')) {
      super.addListener(listener);
      return;
    }
    assert(!_detailsCallbacks.containsKey(listener));
    void wrapped() {
      dispatches++;
      listener();
    }
    _detailsCallbacks[listener] = wrapped;
    super.addListener(wrapped);
  }

  @override
  void removeListener(VoidCallback listener) =>
    super.removeListener(_detailsCallbacks.remove(listener) ?? listener);
}

typedef _Inputs = ({
  AsyncValue<List<MultimediaItem>> similar,
  AsyncValue<List<MultimediaItem>> related,
  AsyncValue<List<Actor>> cast,
  bool bounce,
});

class _Fixture {
  _Fixture(this.sliver);
  final bool sliver;
  final scroll = _TraceController();
  final inputs = ValueNotifier<_Inputs>((
    similar: const AsyncLoading<List<MultimediaItem>>(),
    related: const AsyncLoading<List<MultimediaItem>>(),
    cast: const AsyncLoading<List<Actor>>(),
    bounce: false,
  ));
  final similar = [_item('عمل مشابه واحد', 'similar-1'), _item('عمل مشابه اثنان', 'similar-2')];
  final related = [_item('عمل مترابط واحد', 'related-1'), _item('عمل مترابط اثنان', 'related-2')];
  final cast = [
    Actor(id: 'first-fixture', name: 'شخصية أولى', role: 'Main'),
    Actor(id: 'second-fixture', name: 'شخصية ثانية', role: 'Supporting'),
  ];
  final visits = <int>[];
  final opened = <MultimediaItem>[];
  final actors = <Actor>[];
  int retries = 0;
  final counts = <String, int>{};
  final hashes = <String>[];

  _TracePosition get position => scroll.position as _TracePosition;
  Finder get section => find.byType(DetailsExtraTabs, skipOffstage: false);

  void publish({
    AsyncValue<List<MultimediaItem>>? similar,
    AsyncValue<List<MultimediaItem>>? related,
    AsyncValue<List<Actor>>? cast,
    bool? bounce,
  }) {
    final previous = inputs.value;
    inputs.value = (similar: similar ?? previous.similar, related: related ?? previous.related,
      cast: cast ?? previous.cast, bounce: bounce ?? previous.bounce);
  }

  Future<void> mount(WidgetTester t) async {
    final platform = debugDefaultTargetPlatformOverride;
    final highlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.physicalSize = const Size(430, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      inputs.dispose();
      scroll.dispose();
      t.view.reset();
      debugDefaultTargetPlatformOverride = platform;
      FocusManager.instance.highlightStrategy = highlight;
    });
    await t.pumpWidget(ProviderScope(child: MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.android),
      builder: (context, child) => RepaintBoundary(key: _frame, child: MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: sliver, navigationMode: NavigationMode.traditional),
        child: child!,
      )),
      home: Scaffold(body: ValueListenableBuilder<_Inputs>(
        valueListenable: inputs,
        builder: (_, data, _) {
          final panel = DetailsExtraTabs(
            similar: data.similar, related: data.related, relatedHasMore: false, cast: data.cast,
            onTabBecameVisible: visits.add, onAnimeTap: opened.add, onCharacterTap: actors.add,
            onRetryRelated: () {
              retries++;
              publish(related: const AsyncLoading<List<MultimediaItem>>());
            },
          );
          final physics = data.bounce ? const BouncingScrollPhysics() : const ClampingScrollPhysics();
          const prefix = SizedBox(height: _leading, child: Center(child: Text('الحلقات')));
          const suffix = SizedBox(height: _trailing, child: Center(child: Text('المراجعات')));
          return sliver
            ? CustomScrollView(controller: scroll, physics: physics, slivers: [
                // The existing Details loading-rail fixture uses a box
                // column in a real sliver. It keeps the section mounted
                // even while the leading/trailing content is on screen.
                SliverToBoxAdapter(child: Column(children: [prefix, panel, suffix])),
              ])
            : SingleChildScrollView(controller: scroll, physics: physics,
                child: Column(children: [prefix, panel, suffix]));
        },
      )),
    )));
    await t.pumpAndSettle();
    expect(visits, isEmpty);
    expect(section, findsOneWidget);
    expect(Directionality.of(t.element(section)), TextDirection.rtl);
  }

  TabController controller(WidgetTester t) => t.widget<TabBar>(find.byType(TabBar)).controller!;
  Finder card(String prefix, int index) => find.byKey(ValueKey('$prefix-$index'));
  Finder skeleton(String key) => find.byKey(ValueKey(key));
  FocusNode focus(WidgetTester t, String prefix, int index) => t.widget<Focus>(find.descendant(
    of: find.descendant(of: card(prefix, index), matching: find.byType(CardsWrapper)),
    matching: find.byType(Focus),
  ).first).focusNode!;

  void expectListener(bool eligible) => expect(position.listeners, eligible || _stock ? 1 : 0);

  Future<void> pendingFrame(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
  }

  Future<void> tabFrame(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 16));
  }

  Future<void> jump(WidgetTester t, double offset, {bool pending = false}) async {
    expect(offset, inInclusiveRange(position.minScrollExtent, position.maxScrollExtent));
    scroll.jumpTo(offset);
    if (pending) { await pendingFrame(t); } else { await t.pumpAndSettle(); }
  }

  Future<void> storm(WidgetTester t, String name, double origin, {
    required bool eligible, bool pending = false, int steps = 24,
  }) async {
    await jump(t, origin, pending: pending);
    expectListener(eligible);
    final owner = position;
    final before = owner.dispatches;
    final previousVisits = visits.toList();
    final previousRetries = retries;
    for (var i = 1; i <= steps; i++) {
      final offset = origin + i * 2;
      expect(offset, lessThan(owner.maxScrollExtent));
      scroll.jumpTo(offset);
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(position, same(owner));
    expect(position.pixels, origin + steps * 2);
    final count = owner.dispatches - before;
    counts[name] = count;
    expect(count, eligible || _stock ? steps : 0, reason: name);
    expect(visits, previousVisits, reason: 'no duplicate pane visit: $name');
    expect(retries, previousRetries, reason: 'no automatic retry: $name');
  }

  Future<void> capture(WidgetTester t) async {
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
    hashes.add((await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)).toString();
      } finally { image.dispose(); }
    }))!);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      fonts.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await fonts.load();
    await (FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  for (final sliver in [false, true]) {
    testWidgets('extra details only dispatch scroll work while discovery or pending is needed (sliver=$sliver)', (t) async {
      final h = _Fixture(sliver);
      await h.mount(t);
      final section = t.element(h.section);
      await h.storm(t, 'undiscovered', _aboveOffset, eligible: true, steps: 16);
      expect(h.visits, isEmpty);
      expect(h.skeleton('similar-loading-0'), findsNothing);

      // Real viewport resize exposes the pending panel without another
      // scroll. Shrinking the viewport hides it again, with the same visit.
      t.view.physicalSize = const Size(430, 1280);
      await h.pendingFrame(t);
      expect(h.visits, [detailsExtraSimilarTabIndex]);
      expect(h.skeleton('similar-loading-0'), findsOneWidget);
      h.expectListener(true);
      await h.capture(t);
      t.view.physicalSize = const Size(430, 844);
      await h.pendingFrame(t);
      expect(h.skeleton('similar-loading-0'), findsNothing);
      await h.jump(t, _visibleOffset, pending: true);
      expect(h.skeleton('similar-loading-0'), findsOneWidget);
      expect(h.visits, [detailsExtraSimilarTabIndex]);
      await h.capture(t);

      h.publish(similar: AsyncData(h.similar));
      await t.pumpAndSettle();
      h.expectListener(false);
      expect(h.card('similar', 0).hitTestable(), findsOneWidget);
      expect(h.card('similar', 1).hitTestable(), findsOneWidget);
      final originalBody = t.getSize(find.byKey(_pager));
      final firstFocus = h.focus(t, 'similar', 0);
      final secondFocus = h.focus(t, 'similar', 1);
      firstFocus.requestFocus();
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(firstFocus));
      await h.storm(t, 'similar-settled-visible', _visibleOffset, eligible: false);
      expect(FocusManager.instance.primaryFocus, same(firstFocus));
      expect(h.focus(t, 'similar', 0), same(firstFocus));
      await h.capture(t);
      await h.storm(t, 'similar-settled-above', _aboveOffset, eligible: false);
      await h.storm(t, 'similar-settled-below', _belowOffset, eligible: false);

      // The original position retires even if its listener is already idle;
      // the replacement does not acquire a listener until a real pending tab.
      final settledPosition = h.position;
      h.publish(bounce: true);
      await t.pumpAndSettle();
      expect(h.position, isNot(same(settledPosition)));
      expect(settledPosition.listeners, 0);
      h.expectListener(false);
      await h.storm(t, 'similar-new-position', _visibleOffset, eligible: false);
      expect(h.focus(t, 'similar', 0), same(firstFocus));
      expect(FocusManager.instance.primaryFocus, same(firstFocus));
      expect(t.getSize(find.byKey(_pager)), originalBody);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(secondFocus));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(h.opened, [h.similar[1]]);
      await h.capture(t);

      // A true TabBar tap changes controller.index at animation start, not
      // only when the animation completes. The incoming pending pane is
      // eligible in that interval as well as after settling.
      await t.tap(find.text(animeWitcherRelatedTabLabel).hitTestable());
      await t.pump();
      expect(h.controller(t).index, detailsExtraRelatedTabIndex);
      h.expectListener(true);
      await h.tabFrame(t);
      expect(h.controller(t).offset, 0);
      expect(h.visits, [detailsExtraSimilarTabIndex, detailsExtraRelatedTabIndex]);
      expect(h.skeleton('related-loading-0'), findsOneWidget);
      expect(t.getSize(find.byKey(_pager)), originalBody);
      await h.storm(t, 'related-pending-visible', _visibleOffset, eligible: true, pending: true);
      await h.capture(t);
      await h.storm(t, 'related-pending-away', _aboveOffset, eligible: true, pending: true);
      expect(h.skeleton('related-loading-0'), findsNothing);

      // Replace real physics again, this time while the listener is needed.
      final pendingPosition = h.position;
      h.publish(bounce: false);
      await h.pendingFrame(t);
      expect(h.position, isNot(same(pendingPosition)));
      expect(pendingPosition.listeners, 0);
      h.expectListener(true);
      await h.jump(t, _visibleOffset, pending: true);
      expect(h.skeleton('related-loading-0'), findsOneWidget);
      await h.capture(t);

      h.publish(related: AsyncError<List<MultimediaItem>>(StateError('fixture related error'), StackTrace.empty));
      await t.pumpAndSettle();
      h.expectListener(false);
      await h.storm(t, 'related-error', _visibleOffset, eligible: false);
      final retry = find.widgetWithText(FilledButton, 'إعادة المحاولة').hitTestable();
      expect(retry, findsOneWidget);
      expect(find.text(animeWitcherRelatedErrorMessage), findsOneWidget);
      await h.capture(t);
      await t.tap(retry);
      await h.pendingFrame(t);
      expect(h.retries, 1);
      h.expectListener(true);
      expect(h.skeleton('related-loading-0'), findsOneWidget);
      await h.capture(t);
      await h.storm(t, 'related-retry-away', _aboveOffset, eligible: true, pending: true);
      expect(h.skeleton('related-loading-0'), findsNothing);

      // A completed response can arrive while the pending pane is hidden.
      // Even though loading has ended, visibility is still undiscovered;
      // keep the callback until the first real return into the viewport.
      h.publish(related: AsyncData(h.related));
      await t.pumpAndSettle();
      h.expectListener(true);
      await h.storm(t, 'related-ready-undiscovered', _aboveOffset, eligible: true);
      await h.jump(t, _visibleOffset);
      h.expectListener(false);
      expect(h.card('related', 0).hitTestable(), findsOneWidget);
      expect(t.getSize(find.byKey(_pager)), originalBody);
      await h.storm(t, 'related-complete-visible', _visibleOffset, eligible: false);
      await h.capture(t);

      // Use the real horizontal PageView swipe; the selected pending
      // Characters pane was not visited by the earlier Related tap.
      final pager = find.byKey(_pager);
      final bounds = t.getRect(pager);
      final page = t.widget<PageView>(find.descendant(of: pager, matching: find.byType(PageView))).controller!;
      expect(page.page, closeTo(1, .001));
      final swipe = await t.startGesture(Offset(bounds.left + 20, bounds.center.dy));
      for (var i = 0; i < 6; i++) {
        await swipe.moveBy(Offset(bounds.width * .8 / 6, 0));
        await t.pump(const Duration(milliseconds: 50));
      }
      // This is actual in-viewport movement to the next RTL page, not an
      // inferred selection after a timer. The visit waits for settlement.
      expect(page.page, greaterThan(1.5));
      expect(h.visits, [detailsExtraSimilarTabIndex, detailsExtraRelatedTabIndex]);
      await swipe.up();
      await settleLoadingLayout(t);
      expect(h.controller(t).index, detailsExtraCharactersTabIndex);
      expect(h.controller(t).offset, 0);
      expect(h.visits, [detailsExtraSimilarTabIndex, detailsExtraRelatedTabIndex, detailsExtraCharactersTabIndex]);
      h.expectListener(true);
      expect(h.skeleton('characters-loading-main'), findsOneWidget);
      await h.storm(t, 'characters-pending', _visibleOffset, eligible: true, pending: true);
      await h.capture(t);
      h.publish(cast: AsyncData(h.cast));
      await t.pumpAndSettle();
      h.expectListener(false);
      await h.storm(t, 'characters-ready-visible', _visibleOffset, eligible: false);
      final main = find.byKey(const ValueKey('details-character-Main-0'));
      final support = find.byKey(const ValueKey('details-character-Supporting-0'));
      expect(main.hitTestable(), findsOneWidget);
      expect(support.hitTestable(), findsOneWidget);
      for (final (card, actor) in [(main, h.cast.first), (support, h.cast.last)]) {
        // Missing portrait artwork also displays the name. Verify the real
        // single-line caption, and activate the corresponding exact card.
        expect(find.descendant(of: card, matching: find.byWidgetPredicate((widget) =>
          widget is Text && widget.data == actor.name && widget.maxLines == 1)), findsOneWidget);
      }
      await t.tap(main);
      await t.pumpAndSettle();
      expect(h.actors, [h.cast.first]);
      await h.capture(t);
      await h.storm(t, 'characters-ready-below', _belowOffset, eligible: false);
      expect(t.element(h.section), same(section));
      expect(h.retries, 1);
      expect(h.visits, [0, 1, 2]);
      expect(h.hashes.toSet().length, greaterThan(6));
      expect(t.takeException(), isNull);
      debugPrint('DETAILS_EXTRA_SCROLL_WORK sliver=$sliver stock=$_stock dispatches=${h.counts} visits=${h.visits} retries=${h.retries}');
      debugPrint('DETAILS_EXTRA_SCROLL_FRAMES sliver=$sliver hashes=${h.hashes.join(",")}');
      final lastPosition = h.position;
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
      expect(lastPosition.listeners, 0);
    });
  }
}
