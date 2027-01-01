import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_comments_preview.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('DETAILS_REVIEW_SCROLL_BASELINE');
const _frame = ValueKey('details-review-scroll-dispatch-frame');
const _retry = 'إعادة المحاولة';
const _leading = 1600.0;
const _trailing = 1200.0;

MultimediaItem _item(String id) => MultimediaItem(
  title: 'العمل $id',
  url: 'https://animewitcher.com/anime/$id',
  posterUrl: '',
);

AnimeWitcherComment _review(String source, int number) => AnimeWitcherComment(
  id: '$number',
  path: 'anime_list/$source/reviews/$number',
  text: 'مراجعة العمل $source — $number',
  userId: 'guest-$source-$number',
  userName: 'مستخدم $number',
  likes: number,
  replies: 0,
  spoiler: false,
);

FirestoreDocument _cursor(String source, int number) => FirestoreDocument(
  id: '$number',
  path: 'anime_list/$source/reviews/$number',
  fields: const {},
);

AnimeWitcherCommentPage _page(
  String source,
  List<int> numbers, {
  bool more = false,
}) => AnimeWitcherCommentPage(
  items: [for (final number in numbers) _review(source, number)],
  cursor: numbers.isEmpty ? null : _cursor(source, numbers.last),
  hasMore: more,
);

typedef _Request = ({
  String path,
  String? cursor,
  int limit,
  Completer<AnimeWitcherCommentPage> reply,
});

final class _Service extends AnimeWitcherAccountService {
  _Service() : super(
    storage: StorageService(),
    secureStorage: SecureTokenStorage(StorageService()),
  );

  final requests = <_Request>[];

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) {
    final response = Completer<AnimeWitcherCommentPage>();
    requests.add((
      path: target.collectionPath,
      cursor: cursor?.id,
      limit: limit,
      reply: response,
    ));
    return response.future;
  }
}

// The same real ScrollPosition wrapper used for the adjacent Details news
// listener trace. Count dispatch of the production review callback, not a
// count of hypothetical work inferred from a loop or listener registration.
class _TraceController extends ScrollController {
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition,
  ) => _TracePosition(physics: physics, context: context, oldPosition: oldPosition);
}

class _TracePosition extends ScrollPositionWithSingleContext {
  _TracePosition({
    required super.physics,
    required super.context,
    super.oldPosition,
  });
  final _reviewCallbacks = <VoidCallback, VoidCallback>{};
  int dispatches = 0;
  int get listeners => _reviewCallbacks.length;

  @override
  void addListener(VoidCallback listener) {
    if (!listener.toString().contains('_onPageScroll')) {
      super.addListener(listener);
      return;
    }
    assert(!_reviewCallbacks.containsKey(listener));
    void wrapped() {
      dispatches++;
      listener();
    }
    _reviewCallbacks[listener] = wrapped;
    super.addListener(wrapped);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(_reviewCallbacks.remove(listener) ?? listener);
  }
}

typedef _Mode = ({String source, bool active, bool bounce});

class _Mount {
  _Mount(this.sliver);
  final bool sliver;
  final service = _Service();
  final scroll = _TraceController();
  final mode = ValueNotifier<_Mode>((source: 'a', active: true, bounce: false));
  final counts = <String, int>{};
  final frames = <String>[];

  _TracePosition get position => scroll.position as _TracePosition;

  Future<void> draw(WidgetTester t) async {
    t.view.physicalSize = const Size(430, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      mode.dispose();
      scroll.dispose();
      t.view.reset();
    });
    await t.pumpWidget(ProviderScope(
      overrides: [
        animeWitcherAccountServiceProvider.overrideWithValue(service),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.linux),
        builder: (context, child) => RepaintBoundary(
          key: _frame,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: sliver),
            child: child!,
          ),
        ),
        home: Scaffold(body: ValueListenableBuilder<_Mode>(
          valueListenable: mode,
          builder: (_, state, _) {
            final physics = state.bounce
                ? const BouncingScrollPhysics()
                : const ClampingScrollPhysics();
            final reviews = TickerMode(
              enabled: state.active,
              child: DetailsCommentsPreview(item: _item(state.source), sliver: sliver),
            );
            return sliver
                ? CustomScrollView(
                    controller: scroll,
                    physics: physics,
                    slivers: [
                      const SliverToBoxAdapter(child: SizedBox(height: _leading)),
                      reviews,
                      const SliverToBoxAdapter(child: SizedBox(height: _trailing)),
                    ],
                  )
                : SingleChildScrollView(
                    controller: scroll,
                    physics: physics,
                    child: Column(children: [
                      const SizedBox(height: _leading),
                      reviews,
                      const SizedBox(height: _trailing),
                    ]),
                  );
          },
        )),
      ),
    ));
    await t.pumpAndSettle();
  }

  void expectListener(bool canAct) {
    expect(position.listeners, canAct || _stock ? 1 : 0);
  }

  Future<void> fixedFrame(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
  }

  Future<void> jump(WidgetTester t, double offset, {bool pending = false}) async {
    expect(offset, inInclusiveRange(position.minScrollExtent, position.maxScrollExtent));
    scroll.jumpTo(offset);
    if (pending) {
      await fixedFrame(t);
    } else {
      await t.pumpAndSettle();
    }
  }

  Future<void> storm(
    WidgetTester t,
    String label,
    double origin, {
    required bool canAct,
    bool pending = false,
    int steps = 24,
  }) async {
    await jump(t, origin, pending: pending);
    expectListener(canAct);
    final owner = position;
    final before = owner.dispatches;
    final requests = service.requests.length;
    for (var i = 1; i <= steps; i++) {
      final offset = origin + i * 2;
      expect(offset, lessThan(position.maxScrollExtent));
      scroll.jumpTo(offset);
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(position, same(owner));
    expect(position.pixels, origin + steps * 2);
    final count = owner.dispatches - before;
    counts[label] = count;
    expect(count, canAct || _stock ? steps : 0, reason: label);
    expect(service.requests, hasLength(requests), reason: 'no duplicate or automatic retry: $label');
  }

  void request(int index, String source, String? cursor) {
    final request = service.requests[index];
    expect(request.path, 'anime_list/$source/reviews');
    expect(request.cursor, cursor);
    expect(request.limit, kDetailsCommentsPageSize);
  }

  Future<void> capture(WidgetTester t) async {
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
    frames.add((await t.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return sha256.convert(bytes.buffer.asUint8List(
          bytes.offsetInBytes, bytes.lengthInBytes,
        )).toString();
      } finally {
        image.dispose();
      }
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
    await (FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  for (final sliver in [false, true]) {
    testWidgets('reviews dispatch only eligible real scroll events (sliver=$sliver)', (t) async {
      final h = _Mount(sliver);
      await h.draw(t);
      expect(h.service.requests, isEmpty);
      await h.storm(t, 'discover', 0, canAct: true, steps: 16);
      expect(h.service.requests, isEmpty);
      await h.jump(t, 1000, pending: true);
      expect(h.service.requests, hasLength(1));
      h.request(0, 'a', null);
      expect(Directionality.of(t.element(find.text('المراجعات'))), TextDirection.rtl);
      await h.storm(t, 'initial-held', 1000, canAct: false, pending: true);
      await h.capture(t);
      h.service.requests[0].reply.complete(_page('a', [0, 1], more: true));
      await t.pumpAndSettle();
      expect(h.service.requests, hasLength(1));
      expect(h.position.extentAfter, greaterThan(kDetailsCommentsLoadMargin));
      await h.storm(t, 'ready', 1400, canAct: true);
      expect(find.text('مراجعة العمل a — 0'), findsOneWidget);
      await h.capture(t);

      // The actual scroll position can be replaced by new platform physics.
      // Eligible listeners move exactly once; retired positions keep none.
      final oldReadyPosition = h.position;
      h.mode.value = (source: 'a', active: true, bounce: true);
      await t.pumpAndSettle();
      expect(h.position, isNot(same(oldReadyPosition)));
      expect(oldReadyPosition.listeners, 0);
      h.expectListener(true);
      expect(h.service.requests, hasLength(1));
      await h.jump(t, h.position.maxScrollExtent - kDetailsCommentsLoadMargin - 1);
      expect(h.position.extentAfter, greaterThan(kDetailsCommentsLoadMargin));
      expect(h.service.requests, hasLength(1));

      h.mode.value = (source: 'a', active: false, bounce: true);
      await t.pumpAndSettle();
      await h.storm(
        t, 'inactive', h.position.maxScrollExtent - 100,
        canAct: false,
      );
      expect(h.position.extentAfter, lessThan(kDetailsCommentsLoadMargin));
      expect(h.service.requests, hasLength(1));
      h.mode.value = (source: 'a', active: true, bounce: true);
      await t.pumpAndSettle();
      h.expectListener(true);
      // Resuming does not invent a request. The next real scroll into the
      // unchanged original 700px end margin starts the same cursor.
      expect(h.service.requests, hasLength(1));
      await h.jump(t, h.position.maxScrollExtent, pending: true);
      expect(h.service.requests, hasLength(2));
      h.request(1, 'a', '1');
      await h.storm(t, 'append-held', 1400, canAct: false, pending: true);
      await h.capture(t);
      h.service.requests[1].reply.completeError(StateError('held append failed'));
      await t.pumpAndSettle();
      await h.storm(t, 'append-failed', 1400, canAct: false);
      final retry = find.widgetWithText(TextButton, _retry);
      expect(retry, findsOneWidget);
      await t.ensureVisible(retry);
      await t.pumpAndSettle();
      expect(retry.hitTestable(), findsOneWidget);
      expect(find.text('تعذر تحميل المزيد من المراجعات'), findsOneWidget);
      await h.capture(t);
      await t.tap(retry);
      await h.fixedFrame(t);
      expect(h.service.requests, hasLength(3));
      h.request(2, 'a', '1');
      await h.storm(t, 'retry-held', 1400, canAct: false, pending: true);
      await h.capture(t);
      h.service.requests[2].reply.complete(_page('a', [1, 2]));
      await t.pumpAndSettle();
      await h.storm(t, 'complete', 1400, canAct: false);
      expect(find.text('مراجعة العمل a — 0'), findsOneWidget);
      expect(find.text('مراجعة العمل a — 1'), findsOneWidget);
      expect(find.text('مراجعة العمل a — 2'), findsOneWidget);
      await h.capture(t);

      final retiredPosition = h.position;
      h.mode.value = (source: 'a', active: true, bounce: false);
      await t.pumpAndSettle();
      expect(h.position, isNot(same(retiredPosition)));
      expect(retiredPosition.listeners, 0);
      h.expectListener(false);
      await h.storm(t, 'complete-new-position', 1000, canAct: false);
      expect(h.service.requests, hasLength(3));

      // A new source really can discover reviews after exhaustion. Its held
      // response cannot publish rows or reattach the prior source's listener.
      await h.jump(t, 0);
      h.mode.value = (source: 'b', active: true, bounce: false);
      await t.pumpAndSettle();
      h.expectListener(true);
      expect(h.service.requests, hasLength(3));
      await h.jump(t, 1000, pending: true);
      expect(h.service.requests, hasLength(4));
      h.request(3, 'b', null);
      await h.jump(t, 0, pending: true);
      h.mode.value = (source: 'c', active: true, bounce: false);
      await t.pumpAndSettle();
      h.expectListener(true);
      h.service.requests[3].reply.complete(_page('b', [9], more: true));
      await t.pumpAndSettle();
      expect(find.text('مراجعة العمل b — 9'), findsNothing);
      expect(h.service.requests, hasLength(4));
      await h.jump(t, 1000, pending: true);
      expect(h.service.requests, hasLength(5));
      h.request(4, 'c', null);
      h.service.requests[4].reply.completeError(StateError('initial failed'));
      await t.pumpAndSettle();
      await h.storm(t, 'initial-failed', 1400, canAct: false);
      expect(find.text('تعذر تحميل المراجعات'), findsOneWidget);
      expect(retry.hitTestable(), findsOneWidget);
      await h.capture(t);
      await t.tap(retry);
      await h.fixedFrame(t);
      expect(h.service.requests, hasLength(6));
      h.request(5, 'c', null);
      h.expectListener(false);
      h.service.requests[5].reply.complete(_page('c', [3], more: true));
      await t.pumpAndSettle();
      expect(find.text('مراجعة العمل c — 3'), findsOneWidget);
      expect(find.text('مراجعة العمل a — 0'), findsNothing);
      h.expectListener(true);
      await h.capture(t);
      // Even an initial retry can recover a genuine continuation. Its
      // successful response must make the next scroll eligible again.
      await h.jump(t, h.position.maxScrollExtent, pending: true);
      expect(h.service.requests, hasLength(7));
      h.request(6, 'c', '3');
      h.expectListener(false);
      h.service.requests[6].reply.complete(_page('c', [4]));
      await t.pumpAndSettle();
      await h.jump(t, 1400);
      expect(find.text('مراجعة العمل c — 3'), findsOneWidget);
      expect(find.text('مراجعة العمل c — 4'), findsOneWidget);
      h.expectListener(false);
      await h.capture(t);
      expect(h.frames.toSet().length, greaterThan(4));
      expect(t.takeException(), isNull);
      debugPrint('DETAILS_REVIEW_SCROLL_WORK sliver=$sliver stock=$_stock '
          'dispatches=${h.counts} requests=${h.service.requests.length}');
      debugPrint('DETAILS_REVIEW_SCROLL_FRAMES sliver=$sliver hashes=${h.frames.join(",")}');
      final lastPosition = h.position;
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
      expect(lastPosition.listeners, 0);
    });
  }
}
