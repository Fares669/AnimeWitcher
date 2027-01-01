import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/library_category.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/anime_preview_actions.dart';
import 'package:animewitcher/features/details/presentation/widgets/anime_quick_preview.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_hero_actions.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:animewitcher/shared/widgets/card_flight.dart';
import 'package:animewitcher/shared/widgets/interface_effects_scope.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../support/memory_storage_service.dart';

const _stock = bool.fromEnvironment('QUICK_PREVIEW_PLACEMENT_BASELINE');
const _frame = ValueKey('preview-placement-frame');
const _preview = ValueKey('anime-quick-preview');
const _summary = ValueKey('quick-preview-summary');
const _art = ValueKey('quick-preview-artwork');
const _story = ValueKey('quick-preview-synopsis');
const _title = ValueKey('quick-preview-title');
const _choose = ValueKey('anime-preview-choose-list');
const _detail = ValueKey('preview-placement-details');

MultimediaItem _item() => MultimediaItem(
  title: 'رحلة النجوم',
  url: 'https://animewitcher.com/watch/placement-fixture',
  posterUrl: '',
  description: 'قصة من بطاقة العمل.',
  provider: animeWitcherNativeProviderId,
  contentType: MultimediaContentType.anime,
  status: ShowStatus.completed,
);

class _VirtualItem extends MultimediaItem {
  _VirtualItem() : super(
    title: 'رحلة النجوم',
    url: 'https://animewitcher.com/watch/placement-virtual',
    posterUrl: '',
    description: 'قصة من بطاقة العمل.',
    provider: animeWitcherNativeProviderId,
    contentType: MultimediaContentType.anime,
    status: ShowStatus.completed,
  );

  // Placement must continue to read a potentially virtual source getter on
  // metadata publication, even when this particular value stays the same.
  @override
  MultimediaContentType get contentType => super.contentType;
}

class _Guest extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot();
}

class _Owner extends AnimeWitcherAccountService {
  _Owner(MemoryStorageService storage) : super(
    storage: storage,
    secureStorage: SecureTokenStorage(storage),
  );

  final reads = <String>[];
  @override
  bool get isSignedIn => true;
  @override
  String get accountUid => 'preview-placement-fixture';
  @override
  Object get animeLibrarySessionIdentity => accountUid;
  @override
  LibraryMembership? peekAnimeLibraryMembership(String url) => _membership;
  static const _membership = (category: LibraryCategory.watching, favorite: false);
  @override
  AnimeLibraryRead startAnimeLibraryRead(String url) {
    reads.add(url);
    return (
      category: Future.value((category: _membership.category)),
      membership: Future.value(_membership),
    );
  }
}

// Count real scale calls made by the original placement algorithm and its
// TextPainters without adding a hook or a second algorithm to production.
// The placement function scales its title size (17) exactly once per call.
// Painter scale calls witness actual TextPainter work, not GPU timing.
class _Work {
  bool measuring = false;
  int placements = 0;
  int painterScales = 0;

  void count(double size) {
    if (!measuring) return;
    final stack = StackTrace.current.toString();
    if (size == 17 && stack.contains('_previewPlacement') &&
        !stack.contains('previewExpandedActionsHeight')) {
      placements++;
    }
    if (stack.contains('previewExpandedActionsHeight') &&
        stack.contains('TextPainter')) {
      painterScales++;
    }
  }

  Future<({int placements, int painterScales})> during(
    Future<void> Function() update,
  ) async {
    placements = 0;
    painterScales = 0;
    measuring = true;
    try {
      await update();
    } finally {
      measuring = false;
    }
    return (placements: placements, painterScales: painterScales);
  }
}

final class _Scaler extends TextScaler {
  const _Scaler(this.factor, this.work);
  final double factor;
  final _Work work;
  @override
  double scale(double fontSize) {
    work.count(fontSize);
    return TextScaler.linear(factor).scale(fontSize);
  }
  @override
  double get textScaleFactor => factor;
}

class _Fixture {
  _Fixture({required this.english, required this.reduced, required this.virtual, this.cached = false, this.liveMotion = false});
  final bool english;
  final bool reduced;
  final bool virtual;
  final bool cached;
  final bool liveMotion;
  String readyTitle = 'رحلة النجوم';
  String readyStory = 'تبدأ الرحلة.';
  late final item = virtual ? _VirtualItem() : _item();
  final storage = MemoryStorageService();
  late final owner = _Owner(storage);
  final responses = <Completer<MultimediaItem?>>[];
  final requestedItems = <MultimediaItem>[];
  final cachedResults = <MultimediaItem>[];
  final disposed = <int>[];
  final opened = <DetailsRouteExtra>[];
  final hashes = <String>[];
  final focus = FocusNode();
  final work = _Work();
  late final scaler = ValueNotifier<TextScaler>(_Scaler(1, work));
  late final motion = liveMotion ? ValueNotifier<bool>(reduced) : null;
  late final GoRouter router;
  late final ProviderContainer container;
  int taps = 0;

  Finder get card => find.byType(MultimediaCard);
  Finder get source => find.descendant(of: card, matching: find.byType(CardFlightSource));
  Finder get panel => find.byType(BlurredMenuPanel);
  Finder get preview => find.byKey(_preview);
  Finder get banner => find.byKey(_art);
  Finder get actions => find.byType(AnimePreviewActions);

  Future<void> frames(WidgetTester t) async {
    // Includes the real route morph, summary and menu transitions; the
    // indeterminate linear progress bar is intentionally live while held.
    await t.pump();
    for (var i = 0; i < 40; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
  }

  Future<void> mount(WidgetTester t) async {
    final platform = debugDefaultTargetPlatformOverride;
    final highlight = FocusManager.instance.highlightStrategy;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    t.view.physicalSize = const Size(430, 1000);
    t.view.devicePixelRatio = 1;
    await storage.setString('interface_blur', 'off');
    router = GoRouter(routes: [
      GoRoute(path: '/', builder: (context, _) => Scaffold(body: Align(
        alignment: Alignment.center,
        child: SizedBox(width: 130, height: 250, child: MultimediaCard.fromItem(
          item: item,
          heroTag: 'preview-placement-fixture',
          focusNode: focus,
          onTap: () {
            taps++;
            unawaited(item.openCatalogDetails(context));
          },
        )),
      ))),
      GoRoute(path: '/details', pageBuilder: (_, state) {
        final extra = state.extra! as DetailsRouteExtra;
        if (!opened.contains(extra)) opened.add(extra);
        final child = Scaffold(key: _detail, body: Center(child: Text(extra.item.description!)));
        return extra.flight == null
            ? MaterialPage<void>(key: state.pageKey, child: child)
            : CardFlightPage<void>(key: state.pageKey, flight: extra.flight!, child: child);
      }),
    ]);
    addTearDown(() {
      router.dispose();
      focus.dispose();
      scaler.dispose();
      motion?.dispose();
      t.view.reset();
      debugDefaultTargetPlatformOverride = platform;
      FocusManager.instance.highlightStrategy = highlight;
    });
    await t.pumpWidget(ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(storage),
        animeWitcherAccountServiceProvider.overrideWithValue(owner),
        animeWitcherAccountControllerProvider.overrideWith(_Guest.new),
        nativeQuickPreviewSeedProvider.overrideWith((ref, requested) {
          final generation = requestedItems.length;
          requestedItems.add(requested);
          ref.onDispose(() => disposed.add(generation));
          // The actual native seed provider returns a synchronously warmed
          // projection when cached. This fixture exercises that path too.
          if (cached) {
            final value = requested.copyWith(title: readyTitle, description: readyStory);
            cachedResults.add(value);
            return value;
          }
          final gate = Completer<MultimediaItem?>();
          responses.add(gate);
          return gate.future;
        }),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        locale: Locale(english ? 'en' : 'ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.android),
        builder: (context, child) => RepaintBoundary(
          key: _frame,
          child: InterfaceEffectsScope(child: ValueListenableBuilder<TextScaler>(
            valueListenable: scaler,
            builder: (context, value, child) {
              Widget media(bool disabled) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: value,
                  disableAnimations: disabled,
                  navigationMode: NavigationMode.traditional,
                ),
                child: child!,
              );
              final preference = motion;
              return preference == null ? media(reduced) : ValueListenableBuilder<bool>(
                valueListenable: preference,
                builder: (_, disabled, _) => media(disabled),
              );
            },
            child: child,
          )),
        ),
      ),
    ));
    await t.pumpAndSettle();
    container = ProviderScope.containerOf(t.element(card), listen: false);
    expect(responses, isEmpty);
    focus.requestFocus();
    await t.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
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

  void assertMenu(WidgetTester t) {
    final widget = t.widget<BlurredMenuPanel>(panel);
    expect(widget.items, hasLength(6));
    expect(widget.selectedValue, LibraryCategory.watching.storageKey);
    expect(widget.rowsEnabled, isTrue);
    final pill = t.widget<DetailsHeroPill>(find.byKey(_choose));
    expect(pill.selected, isTrue);
    expect(pill.onPressed, isNotNull);
    for (final entry in widget.items) {
      expect(find.descendant(of: panel, matching: find.text(entry.label)).hitTestable(), findsOneWidget);
    }
    expect(t.getRect(panel).bottom, lessThanOrEqualTo(t.view.physicalSize.height + .01));
  }

  void complete(String story) => responses.last.complete(item.copyWith(description: story));
  void invalidate() => container.invalidate(nativeQuickPreviewSeedProvider(item));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await loader.load();
    await (FontLoader('MaterialIcons')..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  for (final reduced in [false, true]) {
    for (final virtual in [false, true]) {
      for (final english in reduced ? [true] : [false, true]) {
      // Only the four normal-motion cases are paired against pinned stock.
      // Its reduced-motion size-changing workload is known to assert.
      final label = reduced ? 'quick preview reduced dynamic metadata' : 'quick preview metadata placement';
      testWidgets('$label (virtual=$virtual english=$english reduced=$reduced)', (t) async {
        final f = _Fixture(english: english, reduced: reduced, virtual: virtual);
        await f.mount(t);
        final cardElement = t.element(f.card);
        await f.capture(t);
        final cold = await f.work.during(() async {
          await t.longPress(f.card);
          await f.frames(t);
        });
        expect(cold.placements, greaterThan(0));
        expect(cold.painterScales, greaterThan(0));
        expect(f.responses, hasLength(1));
        expect(f.disposed, isEmpty);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(find.byKey(_story), findsOneWidget);
        expect(t.widget<Text>(find.byKey(_story)).data, f.item.description);
        final route = ModalRoute.of(t.element(f.preview));
        final actionElement = t.element(f.actions);
        final targetElement = t.element(find.byType(CardFlightPreviewTarget));
        final firstGeometry = t.getRect(f.banner);
        expect(f.owner.reads, [f.item.url]);
        await f.capture(t);

        await t.tap(find.byKey(_choose));
        await f.frames(t);
        f.assertMenu(t);
        if (reduced) {
          expect(find.descendant(of: f.preview, matching: find.byType(AnimatedSize)), findsNothing);
          expect(t.takeException(), isNull);
        }
        expect(t.getRect(f.banner), firstGeometry);
        final menuElement = t.element(f.panel);
        expect(FocusManager.instance.primaryFocus, isNotNull);
        await f.capture(t);

        var placementTotal = 0;
        var painterTotal = 0;
        final edges = <({int placements, int painterScales})>[];
        Future<void> metadataEdge(Future<void> Function() change) async {
          final before = t.getRect(f.banner);
          final menuFocus = FocusManager.instance.primaryFocus;
          final work = await f.work.during(change);
          edges.add(work);
          placementTotal += work.placements;
          painterTotal += work.painterScales;
          expect(t.getRect(f.banner), before);
          expect(t.element(f.actions), same(actionElement));
          expect(t.element(f.panel), same(menuElement));
          expect(t.element(find.byType(CardFlightPreviewTarget)), same(targetElement));
          expect(ModalRoute.of(t.element(f.preview)), same(route));
          expect(FocusManager.instance.primaryFocus, same(menuFocus));
          f.assertMenu(t);
          expect(f.owner.reads, [f.item.url]);
          if (reduced) {
            expect(find.descendant(of: f.preview, matching: find.byType(AnimatedSize)), findsNothing);
            expect(t.takeException(), isNull);
          }
          if (_stock || virtual) {
            expect(work.placements, greaterThan(0));
            expect(work.painterScales, greaterThan(0));
          } else {
            expect(work.placements, 0);
            expect(work.painterScales, 0);
          }
          await f.capture(t);
        }

        const storyA = 'رحلة طويلة لفريق يكتشف مدناً وأسراراً جديدة تحت ضوء النجوم.';
        const storyB = 'يتابع الأصدقاء مغامرتهم عبر الغابات والجبال بعيداً عن المدينة.';
        const storyC = 'قصة جديدة بعد تحديث البيانات، مع ذكريات الأصدقاء والمغامرات.';
        await metadataEdge(() async {
          f.complete(storyA);
          await f.frames(t);
          expect(t.widget<Text>(find.byKey(_story)).data, storyA);
          expect(find.byType(LinearProgressIndicator), findsNothing);
        });

        // Real viewport and inherited text-scale changes still re-run the
        // original placement algorithm even while the chooser remains open.
        final reflow = await f.work.during(() async {
          t.view.physicalSize = const Size(500, 1080);
          await f.frames(t);
        });
        expect(reflow.placements, greaterThan(0));
        expect(reflow.painterScales, greaterThan(0));
        expect(t.getRect(f.banner).width, greaterThan(firstGeometry.width));
        f.assertMenu(t);
        await f.capture(t);
        final font = await f.work.during(() async {
          f.scaler.value = _Scaler(1.25, f.work);
          await f.frames(t);
        });
        expect(font.placements, greaterThan(0));
        expect(font.painterScales, greaterThan(0));
        expect(MediaQuery.textScalerOf(t.element(f.preview)).scale(16), 20);
        f.assertMenu(t);
        await f.capture(t);

        for (final story in [storyB, storyC]) {
          final previous = f.responses.length;
          await metadataEdge(() async {
            f.invalidate();
            await f.frames(t);
            expect(f.responses, hasLength(previous + 1));
            expect(f.disposed, List<int>.generate(previous, (i) => i));
            expect(find.byType(LinearProgressIndicator), findsOneWidget);
            final visible = f.container.read(nativeQuickPreviewSeedProvider(f.item));
            expect(visible.isLoading, isTrue);
            expect(t.widget<Text>(find.byKey(_story)).data,
                visible.asData?.value?.description ?? f.item.description);
          });
          await metadataEdge(() async {
            f.complete(story);
            await f.frames(t);
            expect(t.widget<Text>(find.byKey(_story)).data, story);
            expect(find.byType(LinearProgressIndicator), findsNothing);
          });
        }

        // The fluid flight hands off the refreshed item. Reduced motion's
        // existing fallback invokes the original source card action instead.
        expect(f.responses, hasLength(3));
        await t.tap(find.byKey(_choose));
        await t.pumpAndSettle();
        expect(f.panel, findsNothing);
        expect(t.element(f.actions), same(actionElement));
        await f.capture(t);
        final returnedRect = t.getRect(f.source);
        await t.tap(find.byKey(_story).hitTestable());
        await t.pumpAndSettle();
        await t.pump();
        await t.pump();
        expect(find.byKey(_detail), findsOneWidget);
        expect(f.opened, hasLength(1));
        expect(f.opened.single.item.description, reduced ? f.item.description : storyC);
        expect(f.taps, reduced ? 1 : 0);
        expect(f.disposed, [0, 1, 2]);
        await f.capture(t);
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
        expect(f.preview, findsNothing);
        expect(t.element(f.card), same(cardElement));
        expect(t.getRect(f.source), returnedRect);
        expect(t.renderObject<RenderOpacity>(f.source).opacity, 1);
        expect(f.focus.hasFocus, isTrue);
        await f.capture(t);

        // Reopen before answering the fourth seed, dismiss with the actual
        // backdrop, then finish that disposed future. No new subscription or
        // stale content may return to the route or source.
        await t.longPress(f.card);
        await f.frames(t);
        expect(f.responses, hasLength(4));
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        await f.capture(t);
        await t.tapAt(const Offset(4, 4));
        await t.pumpAndSettle();
        await t.pump();
        await t.pump();
        expect(f.disposed, [0, 1, 2, 3]);
        f.complete('نتيجة متأخرة بعد الإغلاق.');
        await t.pumpAndSettle();
        expect(f.preview, findsNothing);
        expect(f.responses, hasLength(4));
        expect(f.owner.reads, [f.item.url, f.item.url]);
        expect(f.taps, reduced ? 1 : 0);
        expect(f.requestedItems, hasLength(4));
        for (final requested in f.requestedItems) {
          expect(requested, same(f.item));
        }
        expect(t.element(f.card), same(cardElement));
        expect(t.getRect(f.source), returnedRect);
        expect(t.renderObject<RenderOpacity>(f.source).opacity, 1);
        await f.capture(t);
        expect(t.takeException(), isNull);
        // Exactly five independent metadata publications; source-level
        // placement reserves twelve TextPainter layouts on each invocation.
        expect(edges, hasLength(5));
        final marker = reduced ? 'QUICK_PREVIEW_REDUCED_DYNAMIC_WORK' : 'QUICK_PREVIEW_PLACEMENT_WORK';
        print('$marker virtual=$virtual english=$english reduced=$reduced edges=$edges placements=$placementTotal painterScales=$painterTotal cold=$cold reflow=$reflow font=$font reads=${f.owner.reads.length} generations=${f.responses.length} disposed=${f.disposed} frames=${f.hashes.join(',')}');
        await t.pumpWidget(const SizedBox.shrink());
      });
      }
    }
  }

  // Same-height synchronous cached updates can also trigger the stock
  // zero-duration RenderAnimatedSize failure. These candidate-only cases
  // assert actual updated text, plus a live preference change both ways.
  for (final virtual in [false, true]) {
    testWidgets('quick preview reduced motion cached metadata (virtual=$virtual)', (t) async {
      final f = _Fixture(english: true, reduced: true, virtual: virtual, cached: true, liveMotion: true);
      await f.mount(t);
      final cardElement = t.element(f.card);
      final sourceRect = t.getRect(f.source);
      await f.capture(t);
      final cold = await f.work.during(() async {
        await t.longPress(f.card);
        await f.frames(t);
      });
      expect(cold.placements, greaterThan(0));
      expect(cold.painterScales, greaterThan(0));
      expect(f.requestedItems, [f.item]);
      expect(f.responses, isEmpty);
      expect(f.disposed, isEmpty);
      expect(f.owner.reads, [f.item.url]);
      expect(MediaQuery.disableAnimationsOf(t.element(f.preview)), isTrue);
      final sizeTransitions = find.descendant(
        of: f.preview, matching: find.byType(AnimatedSize),
      );
      expect(sizeTransitions, findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(t.widget<Text>(find.byKey(_title)).data, f.readyTitle);
      expect(t.widget<Text>(find.byKey(_story)).data, f.readyStory);
      expect(t.takeException(), isNull);
      final route = ModalRoute.of(t.element(f.preview));
      final summary = find.byKey(_summary);
      final summaryRect = t.getRect(summary);
      final artRect = t.getRect(f.banner);
      final actionRect = t.getRect(f.actions);
      final actionElement = t.element(f.actions);
      final targetElement = t.element(find.byType(CardFlightPreviewTarget));
      final primaryFocus = FocusManager.instance.primaryFocus;
      await f.capture(t);

      final edges = <({int placements, int painterScales})>[];
      // Description alone is not part of MultimediaItem equality, so two
      // synchronous cached results with only its description changed do not
      // notify AsyncData listeners. Publish a real changed display title too;
      // both titles and stories still fit the exact same single-line height.
      for (final (title, story) in [
        ('رحلة القمر', 'تستمر الرحلة.'),
        ('رحلة الشمس', 'تنتهي الرحلة.'),
      ]) {
        final previous = f.requestedItems.length;
        final priorSeed = f.cachedResults.last;
        final work = await f.work.during(() async {
          f.readyTitle = title;
          f.readyStory = story;
          f.invalidate();
          await f.frames(t);
        });
        edges.add(work);
        expect(f.requestedItems, hasLength(previous + 1));
        expect(f.disposed, List<int>.generate(previous, (i) => i));
        expect(f.cachedResults, hasLength(previous + 1));
        expect(f.cachedResults.last, isNot(equals(priorSeed)));
        expect(f.cachedResults.last.url, priorSeed.url);
        expect(f.cachedResults.last.provider, priorSeed.provider);
        expect(f.cachedResults.last.contentType, priorSeed.contentType);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(t.widget<Text>(find.byKey(_title)).data, title);
        expect(t.widget<Text>(find.byKey(_story)).data, story);
        expect(t.getRect(summary), summaryRect);
        expect(t.getRect(f.banner), artRect);
        expect(t.getRect(f.actions), actionRect);
        expect(t.element(f.actions), same(actionElement));
        expect(t.element(find.byType(CardFlightPreviewTarget)), same(targetElement));
        expect(ModalRoute.of(t.element(f.preview)), same(route));
        expect(FocusManager.instance.primaryFocus, same(primaryFocus));
        expect(f.owner.reads, [f.item.url]);
        final pill = t.widget<DetailsHeroPill>(find.byKey(_choose));
        expect(pill.selected, isTrue);
        expect(pill.onPressed, isNotNull);
        if (_stock || virtual) {
          expect(work.placements, greaterThan(0));
          expect(work.painterScales, greaterThan(0));
        } else {
          expect(work.placements, 0);
          expect(work.painterScales, 0);
        }
        expect(t.takeException(), isNull);
        await f.capture(t);
      }

      // Toggle the actual accessibility preference while both the summary
      // and expanded chooser are mounted. The conditional size wrapper must
      // retain their elements and focus, not rebuild either as a new subtree.
      await t.tap(find.byKey(_choose));
      await t.pumpAndSettle();
      f.assertMenu(t);
      expect(sizeTransitions, findsNothing);
      final summaryElement = t.element(summary);
      final menuElement = t.element(f.panel);
      final menuRect = t.getRect(f.panel);
      final chooserFocus = FocusManager.instance.primaryFocus;
      expect(chooserFocus, isNotNull);
      await f.capture(t);
      for (final disabled in [false, true]) {
        f.motion!.value = disabled;
        await t.pumpAndSettle();
        expect(MediaQuery.disableAnimationsOf(t.element(f.preview)), disabled);
        expect(sizeTransitions, disabled ? findsNothing : findsNWidgets(2));
        if (!disabled) {
          expect(t.widgetList<AnimatedSize>(sizeTransitions).map((size) => size.duration),
              unorderedEquals([const Duration(milliseconds: 180), const Duration(milliseconds: 220)]));
        }
        expect(t.element(summary), same(summaryElement));
        expect(t.element(f.panel), same(menuElement));
        expect(t.element(f.actions), same(actionElement));
        expect(t.element(find.byType(CardFlightPreviewTarget)), same(targetElement));
        expect(ModalRoute.of(t.element(f.preview)), same(route));
        expect(FocusManager.instance.primaryFocus, same(chooserFocus));
        expect(t.getRect(summary), summaryRect);
        expect(t.getRect(f.panel), menuRect);
        expect(f.requestedItems, hasLength(3));
        expect(f.owner.reads, [f.item.url]);
        f.assertMenu(t);
        expect(t.takeException(), isNull);
        await f.capture(t);
      }
      await t.tap(find.byKey(_choose));
      await t.pumpAndSettle();
      expect(f.panel, findsNothing);
      expect(sizeTransitions, findsNothing);
      expect(t.getRect(f.actions), actionRect);
      expect(t.getRect(summary), summaryRect);
      expect(t.takeException(), isNull);
      await f.capture(t);

      // With motion disabled the existing ordinary source action, not
      // the animated summary handoff, opens the details page.
      await t.tap(find.byKey(_story).hitTestable());
      await t.pumpAndSettle();
      await t.pump();
      await t.pump();
      expect(find.byKey(_detail), findsOneWidget);
      expect(f.opened, hasLength(1));
      expect(f.opened.single.item.title, f.item.title);
      expect(f.opened.single.item.description, f.item.description);
      expect(f.taps, 1);
      expect(f.disposed, [0, 1, 2]);
      await f.capture(t);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(f.preview, findsNothing);
      expect(t.element(f.card), same(cardElement));
      expect(t.getRect(f.source), sourceRect);
      expect(t.renderObject<RenderOpacity>(f.source).opacity, 1);
      expect(f.focus.hasFocus, isTrue);
      await f.capture(t);

      await t.longPress(f.card);
      await f.frames(t);
      expect(f.requestedItems, hasLength(4));
      expect(t.widget<Text>(find.byKey(_title)).data, f.readyTitle);
      expect(t.widget<Text>(find.byKey(_story)).data, f.readyStory);
      expect(t.getRect(summary), summaryRect);
      await f.capture(t);
      await t.tapAt(const Offset(4, 4));
      await t.pumpAndSettle();
      await t.pump();
      await t.pump();
      expect(f.preview, findsNothing);
      expect(f.owner.reads, [f.item.url, f.item.url]);
      expect(f.disposed, [0, 1, 2, 3]);
      expect(f.taps, 1);
      expect(t.element(f.card), same(cardElement));
      expect(t.getRect(f.source), sourceRect);
      expect(t.renderObject<RenderOpacity>(f.source).opacity, 1);
      for (final requested in f.requestedItems) {
        expect(requested, same(f.item));
      }
      await f.capture(t);
      expect(t.takeException(), isNull);
      print('QUICK_PREVIEW_REDUCED_STABLE_WORK virtual=$virtual english=true reduced=true edges=$edges cold=$cold reads=${f.owner.reads.length} generations=${f.requestedItems.length} disposed=${f.disposed} frames=${f.hashes.join(',')}');
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
}
