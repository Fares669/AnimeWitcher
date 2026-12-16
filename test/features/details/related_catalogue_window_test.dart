import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/core/router/app_router.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/details/presentation/extra_anime_list_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
// Match the app's Material facade.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../support/memory_storage_service.dart';
import '../home/presentation/discovery/phone_render.dart';

const _origin = 'fixture://origin';
const _child = 'fixture://moon';
const _moon = 'القمر';
const _night = 'الليل';
const _error = 'تعذر تحميل النتائج';
const _retry = 'إعادة المحاولة';
const _footRetry = 'إعادة محاولة تحديث النتائج';
const _deadline = Duration(seconds: 31);
MultimediaItem _work(
  String name, {
  String url = _child,
  String? provider,
  Map<String, String>? sync,
  String? label,
}) => MultimediaItem(
  title: name,
  url: url,
  provider: provider,
  posterUrl: '',
  syncData: sync,
  relationLabel: label,
  contentType: MultimediaContentType.anime,
);

final class _Fetch {
  _Fetch(this.source, this.similar, this.all);
  final String source;
  final bool similar;
  final bool all;
  final gate = Completer<List<MultimediaItem>>();
  void answer([List<MultimediaItem>? rows]) =>
      gate.complete(rows ?? [_work(_moon)]);
  void fail() => gate.completeError(StateError('Local fixture failed'));
}

final class _Source extends WitanimeProvider {
  _Source([this.tag = 'witanime', this.display = 'Witanime'])
    : super(
        (uri, {cancelToken}) async =>
            throw StateError('Only offline fixtures are allowed'),
      );
  final String tag;
  final String display;
  @override
  String get packageName => tag;
  @override
  String get name => display;
  final requests = <_Fetch>[];
  Future<List<MultimediaItem>> _request(String url, bool similar, bool all) {
    final call = _Fetch(url, similar, all);
    requests.add(call);
    return call.gate.future;
  }

  @override
  Future<RelatedAnimePage> getRelatedPage(
    String url, {
    bool includeAll = false,
  }) async => RelatedAnimePage(items: await _request(url, false, includeAll));
  @override
  Future<SimilarAnimePage> getRecommendationsPage(
    String url, {
    bool includeAll = false,
  }) async => SimilarAnimePage(items: await _request(url, true, includeAll));
}

final class _Current extends ActiveProvider {
  _Current(this.first);
  final _Source? first;
  @override
  AnimeWitcherProvider? build() => first;
  void choose(_Source? value) => state = value;
}

final class _Sources extends ExtensionManager {
  _Sources(this.builtins);
  final List<_Source> builtins;
  @override
  List<AnimeWitcherProvider> build() => builtins;
}

Finder _card(String name) =>
    find.byWidgetPredicate((w) => w is MultimediaCard && w.title == name);
Future<void> _tick(WidgetTester t, [Duration elapsed = Duration.zero]) async {
  await t.pump(elapsed);
  await t.pump();
  await t.pump();
}

final class _Shelf {
  final first = _Source();
  final second = _Source('catalog.b', 'Catalog B');
  final opens = <DetailsRouteExtra>[];
  late final ProviderContainer scope;
  late final GoRouter router;
  late final ValueNotifier<MultimediaItem> origin;
  List<_Fetch> get requests => first.requests;
  void choose(_Source? value) =>
      (scope.read(activeProviderProvider.notifier) as _Current).choose(value);
  Future<void> start(
    WidgetTester t, {
    bool similar = false,
    String? pin,
    String url = _origin,
    bool missing = false,
    bool keepFirst = false,
    Size size = const Size(390, 844),
    double scale = 1,
  }) async {
    final old = artworkFallbackEnabled.value;
    artworkFallbackEnabled.value = false;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(() {
      artworkFallbackEnabled.value = old;
      t.view.reset();
    });
    await useDiscoveryFonts(t);
    origin = ValueNotifier(_work('الأصل', url: url, provider: pin));
    addTearDown(origin.dispose);
    router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => ValueListenableBuilder(
            valueListenable: origin,
            builder: (_, source, _) => similar
                ? SimilarAnimeScreen(source: source)
                : RelatedAnimeScreen(source: source),
          ),
        ),
        GoRoute(
          path: '/details',
          builder: (_, state) {
            final extra = state.extra! as DetailsRouteExtra;
            if (opens.isEmpty || !identical(opens.last, extra)) {
              opens.add(extra);
            }
            return const Scaffold(body: Text('تفاصيل العمل'));
          },
        ),
      ],
    );
    addTearDown(router.dispose);
    scope = ProviderContainer(
      overrides: [
        activeProviderProvider.overrideWith(
          () => _Current(missing ? null : first),
        ),
        extensionManagerProvider.overrideWith(
          () => _Sources([if (keepFirst) first]),
        ),
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
      ],
    );
    addTearDown(scope.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp.router(
          routerConfig: router,
          theme: ThemeData(
            platform: TargetPlatform.iOS,
            fontFamily: 'Readex Pro',
          ),
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (ctx, body) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(
              disableAnimations: true,
              textScaler: TextScaler.linear(scale),
            ),
            child: body!,
          ),
        ),
      ),
    );
    await _tick(t);
  }

  Future<DetailsRouteExtra> open(WidgetTester t, String name) async {
    await t.tap(_card(name).hitTestable());
    await t.pumpAndSettle();
    expect(find.text('تفاصيل العمل'), findsOneWidget);
    return opens.single;
  }

  Future<void> refresh(WidgetTester t) =>
      t.widget<RefreshIndicator>(find.byType(RefreshIndicator)).onRefresh();
}

void main() {
  testWidgets(
    'Related shelf: Legacy source names bind unlabeled children to the actual catalogue identifier',
    (t) async {
      final s = _Shelf();
      await s.start(t, pin: 'Witanime');
      s.requests.single.answer();
      await _tick(t);
      final target = await s.open(t, _moon);
      expect(target.item.provider, 'witanime');
    },
  );
  testWidgets(
    'Related shelf: A similar episode credited by display name preserves its typed resume jump',
    (t) async {
      final s = _Shelf();
      await s.start(t, similar: true);
      const watch = 'https://witanime.site/watch/new/7';
      final link = WitanimeProvider.parseCatalogLink(watch)!;
      s.requests.single.answer([
        _work(
          _moon,
          provider: ' Witanime ',
          url: link.work.toString(),
          sync: {WitanimeProvider.watchUrlKey: watch},
        ),
      ]);
      await _tick(t);
      final target = await s.open(t, _moon);
      expect(target.resumeEpisodeUrl, watch);
      expect(target.item.provider, WitanimeProvider.id);
    },
  );
  testWidgets(
    'Related shelf: The originating title cannot recommend itself through a display-name alias',
    (t) async {
      final s = _Shelf();
      await s.start(t, pin: 'Witanime');
      s.requests.single.answer([
        _work('الأصل', provider: 'witanime', url: _origin),
        _work(_moon),
      ]);
      await _tick(t);
      expect(_card('الأصل'), findsNothing);
      expect(_card(_moon), findsOneWidget);
    },
  );
  testWidgets(
    'Related shelf: A name and package credit for one URL keep the first readable relation only',
    (t) async {
      final s = _Shelf();
      await s.start(t);
      s.requests.single.answer([
        _work(_moon, provider: ' Witanime ', label: 'تتمة'),
        _work(_night, provider: 'witanime', label: 'تكرار'),
      ]);
      await _tick(t);
      expect(_card(_night), findsNothing);
      expect((await s.open(t, _moon)).item.relationLabel, 'تتمة');
    },
  );
  testWidgets(
    'Related shelf: A distinct case-sensitive foreign credit is not swallowed as a catalogue alias',
    (t) async {
      final s = _Shelf();
      await s.start(t);
      final foreign = _work(_night, provider: 'WITANIME');
      s.requests.single.answer([_work(_moon), foreign]);
      await _tick(t);
      expect(_card(_moon), findsOneWidget);
      expect((await s.open(t, _night)).item, same(foreign));
    },
  );
  testWidgets(
    'Related shelf: Surrounding source whitespace is removed before requesting all recommendations',
    (t) async {
      final s = _Shelf();
      await s.start(t, similar: true, url: '  $_origin  ');
      final call = s.requests.single;
      expect((call.source, call.similar, call.all), (_origin, true, true));
      call.answer();
      await _tick(t);
      expect(_card(_moon), findsOneWidget);
    },
  );
  testWidgets(
    'Related shelf: An empty source URL never initiates an arbitrary related-title lookup',
    (t) async {
      final s = _Shelf();
      await s.start(t, url: '  ');
      expect(s.requests, isEmpty);
      expect(find.text(_error), findsOneWidget);
      await t.tap(find.text(_retry));
      await _tick(t);
      expect(s.requests, isEmpty);
      s.origin.value = _work('عنوان متاح', url: _origin);
      await _tick(t);
      s.requests.single.answer();
      await _tick(t);
      expect(_card(_moon), findsOneWidget);
    },
  );
  testWidgets(
    'Related shelf: Outer-space metadata edits do not restart a settled catalogue or hide cards',
    (t) async {
      final s = _Shelf();
      await s.start(t, pin: 'witanime');
      s.requests.single.answer();
      await _tick(t);
      s.origin.value = _work(
        'عنوان مصحح',
        provider: ' witanime ',
        url: ' $_origin ',
      );
      await _tick(t);
      expect(s.requests, hasLength(1));
      expect(_card(_moon), findsOneWidget);
      expect(find.byType(AnimePosterShimmer), findsNothing);
    },
  );
  testWidgets(
    'Related shelf: A new unpinned source supersedes the former provider before its first result',
    (t) async {
      final s = _Shelf();
      await s.start(t, similar: true);
      s.choose(s.second);
      await _tick(t);
      expect(s.second.requests.single.all, isTrue);
      s.second.requests.single.answer();
      await _tick(t);
      s.requests.single.answer([_work(_night)]);
      await _tick(t);
      expect(_card(_night), findsNothing);
      expect((await s.open(t, _moon)).item.provider, 'catalog.b');
    },
  );
  testWidgets(
    'Related shelf: Changing a settled unpinned catalogue hides its posters before the new load',
    (t) async {
      final s = _Shelf();
      await s.start(t);
      s.requests.single.answer();
      await _tick(t);
      s.choose(s.second);
      await _tick(t);
      expect(_card(_moon), findsNothing);
      expect(find.byType(AnimePosterShimmer), findsWidgets);
      s.second.requests.single.fail();
      await _tick(t);
      expect(find.text(_error), findsOneWidget);
      expect(find.byTooltip(_footRetry), findsNothing);
    },
  );
  testWidgets(
    'Related shelf: Switching unrelated providers leaves an explicitly pinned available catalogue alone',
    (t) async {
      final s = _Shelf();
      await s.start(t, pin: 'witanime', keepFirst: true);
      s.requests.single.answer();
      await _tick(t);
      s.choose(s.second);
      await _tick(t);
      expect(s.second.requests, isEmpty);
      expect(s.requests, hasLength(1));
      expect((await s.open(t, _moon)).item.provider, 'witanime');
    },
  );
  testWidgets(
    'Related shelf: A replacement instance with the same ID owns recommendation completion',
    (t) async {
      final s = _Shelf();
      await s.start(t, pin: 'witanime', similar: true);
      final replacement = _Source();
      s.choose(replacement);
      await _tick(t);
      replacement.requests.single.answer();
      await _tick(t);
      s.requests.single.fail();
      await _tick(t);
      expect(find.text(_error), findsNothing);
      expect(_card(_moon), findsOneWidget);
    },
  );
  testWidgets(
    'Related shelf: Losing an explicit source removes stale posters without crossing to another catalogue',
    (t) async {
      final s = _Shelf();
      await s.start(t, pin: 'witanime');
      s.requests.single.answer();
      await _tick(t);
      s.choose(s.second);
      await _tick(t);
      expect(s.second.requests, isEmpty);
      expect(_card(_moon), findsNothing);
      expect(find.text(_error), findsOneWidget);
      await t.tap(find.text(_retry));
      await _tick(t);
      expect(s.second.requests, isEmpty);
    },
  );
  testWidgets(
    'Related shelf: A previously missing explicit catalogue recovers as soon as it becomes available',
    (t) async {
      final s = _Shelf();
      await s.start(t, pin: 'witanime', missing: true);
      expect(find.text(_error), findsOneWidget);
      s.choose(s.first);
      await _tick(t);
      s.requests.single.answer();
      await _tick(t);
      expect(_card(_moon), findsOneWidget);
      expect(find.text(_error), findsNothing);
    },
  );
  testWidgets(
    'Related shelf: A frozen first request shows an explicit failure instead of an endless loading grid',
    (t) async {
      final s = _Shelf();
      await s.start(t);
      await _tick(t, _deadline);
      expect(find.byType(AnimePosterShimmer), findsNothing);
      expect(find.text(_error), findsOneWidget);
      expect(find.text(_retry).hitTestable(), findsOneWidget);
      expect(s.requests, hasLength(1));
    },
  );
  testWidgets(
    'Related shelf: Retrying a stalled recommendation ignores the expired success without an implicit second retry',
    (t) async {
      final s = _Shelf();
      await s.start(t, similar: true);
      await _tick(t, _deadline);
      await t.tap(find.text(_retry));
      await _tick(t);
      expect(s.requests, hasLength(2));
      s.requests.last.answer();
      await _tick(t);
      s.requests.first.answer([_work(_night)]);
      await _tick(t);
      expect(_card(_moon), findsOneWidget);
      expect(_card(_night), findsNothing);
    },
  );
  testWidgets(
    'Related shelf: An expired refresh keeps usable cards and exposes an actionable footer',
    (t) async {
      final s = _Shelf();
      await s.start(t);
      s.requests.single.answer();
      await _tick(t);
      bool released = false;
      unawaited(s.refresh(t).then((_) => released = true));
      await _tick(t, _deadline);
      expect(released, isTrue);
      expect(_card(_moon), findsOneWidget);
      await t.tap(find.byTooltip(_footRetry));
      await _tick(t);
      s.requests.last.answer([_work(_night)]);
      await _tick(t);
      expect(_card(_night), findsOneWidget);
      expect(find.byTooltip(_footRetry), findsNothing);
    },
  );
  testWidgets(
    'Related shelf: Popping a pending refresh promptly releases the waiting route',
    (t) async {
      final s = _Shelf();
      await s.start(t);
      s.requests.single.answer();
      await _tick(t);
      bool released = false;
      unawaited(s.refresh(t).then((_) => released = true));
      await _tick(t);
      await t.pumpWidget(const SizedBox());
      await _tick(t);
      expect(released, isTrue);
      s.requests.last.fail();
      await _tick(t);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Related shelf: Changing the parent work releases the older refresh before replacement completion',
    (t) async {
      final s = _Shelf();
      await s.start(t);
      s.requests.single.answer();
      await _tick(t);
      bool released = false;
      unawaited(s.refresh(t).then((_) => released = true));
      await _tick(t);
      s.origin.value = _work('تغيير', url: 'fixture://new');
      await _tick(t);
      expect(released, isTrue);
      expect(s.requests.last.source, 'fixture://new');
      s.requests.last.answer([_work(_night)]);
      await _tick(t);
      expect(_card(_night), findsOneWidget);
    },
  );
  testWidgets(
    'Related shelf: Refresh after a near-deadline success has its own full window',
    (t) async {
      final s = _Shelf();
      await s.start(t, similar: true);
      await _tick(t, const Duration(seconds: 29));
      s.requests.single.answer();
      await _tick(t);
      unawaited(s.refresh(t));
      await _tick(t, const Duration(seconds: 2));
      expect(find.byTooltip(_footRetry), findsNothing);
      s.requests.last.answer([]);
      await _tick(t);
      expect(find.text('لا يوجد بيانات!'), findsOneWidget);
      expect(_card(_moon), findsNothing);
    },
  );
  testWidgets(
    'Related shelf: The 300 percent Arabic heading fits above its first related poster',
    (t) async {
      final s = _Shelf();
      await s.start(t, size: const Size(844, 390), scale: 3);
      final title = find.text('أعمال مرتبطة');
      final height = t.getSize(title).height;
      final required = t
          .renderObject<RenderBox>(title)
          .getMaxIntrinsicHeight(t.getSize(title).width);
      debugPrint('RELATED heading=$height intrinsic=$required');
      expect(height, greaterThanOrEqualTo(required - .1));
      s.requests.single.answer();
      await _tick(t);
      expect(
        t.getRect(_card(_moon)).top,
        greaterThanOrEqualTo(t.getRect(title).bottom),
      );
    },
  );
  testWidgets(
    'Related shelf: Failed recommendations can be retried in a short landscape viewport',
    (t) async {
      final s = _Shelf();
      await s.start(t, similar: true, size: const Size(700, 260), scale: 2.5);
      s.requests.single.fail();
      await _tick(t);
      expect(t.takeException(), isNull);
      await t.ensureVisible(find.text(_retry));
      await _tick(t);
      await t.tap(find.text(_retry).hitTestable());
      await _tick(t);
      s.requests.last.answer();
      await _tick(t);
      expect(_card(_moon), findsOneWidget);
    },
  );
  testWidgets(
    'Related shelf: A standard handset keeps the existing 56 dp toolbar and poster gap',
    (t) async {
      final s = _Shelf();
      await s.start(t);
      final bar = t.getRect(find.byType(AppBar));
      expect(bar.height, 56);
      s.requests.single.answer();
      await _tick(t);
      expect(t.getRect(_card(_moon)).top, closeTo(bar.bottom + 16, .1));
    },
  );
}
