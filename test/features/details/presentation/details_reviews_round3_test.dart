import 'dart:async';

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/comments/presentation/widgets/comment_list_skeleton.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_comments_preview.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_section.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/comment_skeleton_actions.dart';

MultimediaItem _item(String id, {String? provider}) => MultimediaItem(
  title: 'العنوان $id',
  url: 'https://animewitcher.com/anime/$id',
  posterUrl: '',
  provider: provider,
);

AnimeWitcherComment _review(
  String id, {
  int likes = 0,
  int replies = 0,
  String? text,
  bool spoiler = false,
}) => AnimeWitcherComment(
  id: id,
  path: 'anime_list/fixture/reviews/$id',
  text: text ?? 'body of review $id',
  userId: 'user-$id',
  userName: 'reviewer-$id',
  likes: likes,
  replies: replies,
  spoiler: spoiler,
);

FirestoreDocument _cursor(String id) => FirestoreDocument(
  id: id,
  path: 'anime_list/fixture/reviews/$id',
  fields: const {},
);

AnimeWitcherCommentPage _page(
  List<AnimeWitcherComment> reviews, {
  bool more = false,
  String? cursor,
}) => AnimeWitcherCommentPage(
  items: reviews,
  cursor: cursor == null ? null : _cursor(cursor),
  hasMore: more,
);

final class _Service extends AnimeWitcherAccountService {
  _Service()
    : super(
        storage: StorageService(),
        secureStorage: SecureTokenStorage(StorageService()),
      );

  final requests =
      <
        ({
          String path,
          String? cursor,
          int limit,
          Completer<AnimeWitcherCommentPage> response,
        })
      >[];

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
      response: response,
    ));
    return response.future;
  }
}

final class _Mount {
  _Mount({
    this.scale = 1,
    this.width = 390,
    this.sliver = false,
    this.leadingSpace = 0,
  }) {
    addTearDown(scroll.dispose);
    addTearDown(item.dispose);
  }

  final double scale;
  final double width;
  final bool sliver;
  final double leadingSpace;
  final scroll = ScrollController();
  final service = _Service();
  final item = ValueNotifier(_item('fixture'));

  Future<void> start(WidgetTester t, {ValueListenable<bool>? active}) async {
    t.view.physicalSize = Size(width, 550);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          animeWitcherAccountServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createLightTheme(null)
              .copyWith(platform: TargetPlatform.iOS),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: active == null
                ? child!
                : ValueListenableBuilder<bool>(
                    valueListenable: active,
                    child: child,
                    builder: (_, enabled, content) =>
                        TickerMode(enabled: enabled, child: content!),
                  ),
          ),
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: item,
              builder: (_, item, _) => sliver
                  ? CustomScrollView(
                      controller: scroll,
                      slivers: [
                        if (leadingSpace > 0)
                          SliverToBoxAdapter(
                            child: SizedBox(height: leadingSpace),
                          ),
                        DetailsCommentsPreview(item: item, sliver: true),
                        const SliverToBoxAdapter(child: SizedBox(height: 220)),
                      ],
                    )
                  : SingleChildScrollView(
                      controller: scroll,
                      child: Column(
                        children: [
                          if (leadingSpace > 0) SizedBox(height: leadingSpace),
                          DetailsCommentsPreview(item: item),
                          const SizedBox(height: 220),
                        ],
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
    await t.pump();
  }

  Future<void> change(WidgetTester t, MultimediaItem media) async {
    item.value = media;
    await t.pump();
    await t.pump();
  }

  Future<void> respond(
    WidgetTester t,
    int index,
    AnimeWitcherCommentPage page,
  ) async {
    service.requests[index].response.complete(page);
    await t.pump();
    await t.pump();
  }

  Future<void> fail(WidgetTester t, int index) async {
    service.requests[index].response.completeError(
      StateError('fixture details are private'),
    );
    await t.pump();
    await t.pump();
  }

  Future<void> edge(WidgetTester t) async {
    final max = scroll.position.maxScrollExtent;
    if (max > 0) scroll.jumpTo(0);
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await t.pump();
  }

  Future<void> fillForPaging(WidgetTester t) => respond(
    t,
    0,
    _page(
      [for (var index = 0; index < 6; index++) _review('a$index')],
      more: true,
      cursor: 'a5',
    ),
  );
}

void main() {
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
  });

  testWidgets(
    'Details reviews: a filtered first page does not mean the whole thread is empty',
    (t) async {
      final m = _Mount(sliver: true);
      await m.start(t);
      await m.respond(t, 0, _page([], cursor: 'hidden', more: true));
      expect(find.text('لا توجد مراجعات منشورة بعد.'), findsNothing);
      final more = find.text('عرض المزيد');
      expect(more.hitTestable(), findsOneWidget);
      await t.tap(more);
      await t.pump();
      expect(m.service.requests.last.cursor, 'hidden');
      await m.respond(t, 1, _page([_review('first')]));
      expect(find.text('reviewer-first'), findsOneWidget);
      expect(more, findsNothing);
    },
  );
  testWidgets(
    'Details reviews: a short box page can be extended without scrolling',
    (t) async {
      final m = _Mount();
      await m.start(t);
      await m.respond(t, 0, _page([_review('one')], cursor: 'one', more: true));
      expect(m.scroll.position.maxScrollExtent, 0);
      final more = find.text('عرض المزيد');
      expect(more.hitTestable(), findsOneWidget);
      await t.tap(more);
      await t.tap(more);
      await t.pump();
      expect(m.service.requests, hasLength(2));
      await m.respond(t, 1, _page([_review('two')]));
      expect(find.text('reviewer-one'), findsOneWidget);
      expect(find.text('reviewer-two'), findsOneWidget);
    },
  );
  testWidgets(
    'Details reviews: a completely empty cursorless response cannot poll itself on bounce',
    (t) async {
      final m = _Mount();
      await m.start(t);
      await m.respond(t, 0, _page([], more: true));
      m.scroll.jumpTo(1);
      await t.pump();
      expect(m.service.requests, hasLength(1));
      expect(find.text('لا توجد مراجعات منشورة بعد.'), findsOneWidget);
      expect(find.text('عرض المزيد'), findsNothing);
    },
  );
  testWidgets(
    'Details reviews: a failed append with no visible rows can retry the same cursor',
    (t) async {
      final m = _Mount(sliver: true);
      await m.start(t);
      await m.respond(t, 0, _page([], more: true, cursor: 'hidden'));
      m.scroll.jumpTo(1);
      await t.pump();
      expect(m.service.requests, hasLength(2));
      await m.fail(t, 1);
      final retry = find.text('إعادة المحاولة');
      expect(retry.hitTestable(), findsOneWidget);
      await t.tap(retry);
      await t.pump();
      expect(m.service.requests.last.cursor, 'hidden');
      await m.respond(t, 2, _page([_review('restored')]));
      expect(find.text('reviewer-restored'), findsOneWidget);
    },
  );
  testWidgets(
    'Details reviews: one pending retry owns the first page after a pair of taps',
    (t) async {
      final m = _Mount();
      await m.start(t);
      await m.fail(t, 0);
      final retry = find.text('إعادة المحاولة');
      await t.tap(retry);
      await t.tap(retry);
      await t.pump();
      expect(m.service.requests, hasLength(2));
      await m.respond(t, 1, _page([_review('recovered')]));
      expect(find.text('reviewer-recovered'), findsOneWidget);
    },
  );
  testWidgets(
    'Details reviews: losing a real cursor cannot restart pagination from the beginning',
    (t) async {
      final m = _Mount();
      await m.start(t);
      await m.fillForPaging(t);
      await m.edge(t);
      await m.respond(t, 1, _page([_review('last')], more: true));
      await m.edge(t);
      expect(m.service.requests, hasLength(2));
      expect(find.text('reviewer-last'), findsOneWidget);
    },
  );
  testWidgets(
    'Details reviews: a two-cursor cycle cannot issue the same request forever',
    (t) async {
      final m = _Mount(sliver: true);
      await m.start(t);
      await m.fillForPaging(t);
      await m.edge(t);
      await m.respond(t, 1, _page([_review('next')], more: true, cursor: 'b'));
      await m.edge(t);
      await m.respond(t, 2, _page([_review('last')], more: true, cursor: 'a5'));
      await m.edge(t);
      expect(m.service.requests.map((request) => request.cursor), [
        null,
        'a5',
        'b',
      ]);
      expect(find.text('reviewer-last'), findsOneWidget);
    },
  );
  testWidgets(
    'Details reviews: cursorless adapters must contribute a new row to keep paging',
    (t) async {
      final m = _Mount();
      final rows = [for (int i = 0; i < 6; i++) _review('same$i')];
      await m.start(t);
      await m.respond(t, 0, _page(rows, more: true));
      await m.edge(t);
      await m.respond(t, 1, _page(rows, more: true));
      await m.edge(t);
      expect(m.service.requests, hasLength(2));
      expect(find.text('reviewer-same0'), findsOneWidget);
    },
  );
  testWidgets(
    'Details reviews: an inactive handset page defers its first read until visible',
    (t) async {
      final active = ValueNotifier(false);
      addTearDown(active.dispose);
      final m = _Mount(sliver: true);
      await m.start(t, active: active);
      expect(m.service.requests, isEmpty);
      active.value = true;
      await t.pump();
      await t.pump();
      expect(m.service.requests, hasLength(1));
      await m.respond(t, 0, _page([_review('current')]));
      expect(find.text('reviewer-current'), findsOneWidget);
    },
  );
  for (final (label, width, sliver) in [
    ('handset sliver', 390.0, true),
    ('wide box', 1200.0, false),
  ]) {
    testWidgets('Details reviews: $label loads at first visible overlap', (
      t,
    ) async {
      final active = ValueNotifier(true);
      addTearDown(active.dispose);
      final m = _Mount(width: width, sliver: sliver, leadingSpace: 800);
      await m.start(t, active: active);
      final position = m.scroll.position;
      final edge = m.leadingSpace - position.viewportDimension;

      // Border contact alone isn't visible, even with the review sliver mounted.
      m.scroll.jumpTo(edge);
      await t.pump();
      await t.pump();
      expect(
        find.byKey(kDetailsCommentsPreviewKey, skipOffstage: false),
        findsOneWidget,
      );
      expect(m.service.requests, isEmpty);

      active.value = false;
      await t.pump();
      m.scroll.jumpTo(edge + 1);
      await t.pump();
      expect(m.service.requests, isEmpty);

      active.value = true;
      await t.pump();
      await t.pump();
      expect(m.service.requests, hasLength(1));
      final request = m.service.requests.single;
      expect(request.path, 'anime_list/fixture/reviews');
      expect(request.cursor, isNull);
      expect(request.limit, kDetailsCommentsPageSize);
      expect(request.response.isCompleted, isFalse);

      m.scroll.jumpTo(edge + 180);
      await t.pump();
      await m.respond(t, 0, _page([_review('first-visible')]));
      expect(find.text('reviewer-first-visible').hitTestable(), findsOneWidget);
      m.scroll.jumpTo(0);
      await t.pump();
      m.scroll.jumpTo(edge + 180);
      await t.pump();
      expect(m.service.requests, hasLength(1));
      expect(m.scroll.position, same(position));
      expect(find.text('reviewer-first-visible').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'Details reviews: a parked page ignores scroll notifications without losing its cursor',
    (t) async {
      final active = ValueNotifier(true);
      addTearDown(active.dispose);
      final m = _Mount();
      await m.start(t, active: active);
      await m.fillForPaging(t);
      active.value = false;
      await t.pump();
      await m.edge(t);
      expect(m.service.requests, hasLength(1));
      active.value = true;
      await t.pump();
      await m.edge(t);
      expect(m.service.requests.last.cursor, 'a5');
      await m.respond(t, 1, _page([]));
    },
  );
  testWidgets(
    'Details reviews: a reply count has its own finger target inside a tappable review',
    (t) async {
      final m = _Mount(width: 335);
      await m.start(t);
      await m.respond(t, 0, _page([_review('one', replies: 3)]));
      final replies = t.getSize(find.byTooltip('الردود'));
      debugPrint('reply tally: $replies');
      expect(replies.shortestSide, greaterThanOrEqualTo(44));
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Details reviews: like and reply figures are announced with their meaning',
    (t) async {
      final m = _Mount();
      await m.start(t);
      await m.respond(t, 0, _page([_review('one', likes: 34, replies: 8)]));
      expect(find.bySemanticsLabel(RegExp('الإعجابات.*34')), findsWidgets);
      final replies = find.bySemanticsLabel(RegExp('الردود.*8'));
      expect(replies, findsOneWidget);
      expect(t.getSemantics(replies), isSemantics(hasTapAction: true));
    },
  );
  for (final sliver in [false, true]) {
    testWidgets('Details reviews: pending cards replace the ring ($sliver)', (
      t,
    ) async {
      final m = _Mount(sliver: sliver);
      await m.start(t);
      final skeleton = find.byType(CommentListSkeleton);
      final masks = find.descendant(
        of: skeleton,
        matching: find.byType(ShimmerPlaceholder),
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.bySemanticsLabel('جارٍ تحميل المراجعات'), findsOneWidget);
      expect(find.byType(HomeViewAllButton), findsOneWidget);
      expect(masks, findsNWidgets(3));
      expect(
        find.descendant(of: skeleton, matching: find.byType(InkWell)),
        findsNothing,
      );
      final first = t.getRect(masks.first);
      final actions = expectCircularSkeletonActionPairs(t, masks.first);
      final heart = actions.last.center;
      final replies = actions[1].center;
      expect(actions.first.left, closeTo(first.left, .1));
      // Both actions share the name row, not a second row beneath the text.
      expect(heart.dy, closeTo(first.top + 7.5, .1));

      await m.fillForPaging(t);
      expect(skeleton, findsNothing);
      expect(find.text('reviewer-a0'), findsOneWidget);
      // Compare the skeleton's two action slots to the actual inline tallies.
      expect(
        t.getCenter(find.byIcon(Icons.favorite_rounded).first).dx,
        closeTo(heart.dx, 5),
      );
      expect(
        t.getCenter(find.byIcon(Icons.mode_comment_outlined).first).dx,
        closeTo(replies.dx, 5),
      );
      await m.edge(t);
      expect(
        find.bySemanticsLabel('جارٍ تحميل المزيد من المراجعات'),
        findsOneWidget,
      );
      expect(masks, findsNWidgets(2));
      expectCircularSkeletonActionPairs(t, masks.first);
      expect(find.text('reviewer-a5'), findsOneWidget);
      await m.respond(t, 1, _page([]));
      expect(skeleton, findsNothing);
      expect(t.takeException(), isNull);
    });
  }
  testWidgets(
    'Details reviews: imported Latin punctuation keeps its order inside the Arabic shell',
    (t) async {
      final m = _Mount();
      await m.start(t);
      await m.respond(
        t,
        0,
        _page([
          _review('one', text: 'Good season!'),
          _review('two', text: 'موسم رائع!'),
        ]),
      );
      expect(
        t.widget<Text>(find.text('Good season!')).textDirection,
        TextDirection.ltr,
      );
      expect(
        t.widget<Text>(find.text('موسم رائع!')).textDirection,
        TextDirection.rtl,
      );
    },
  );
  testWidgets(
    'Details reviews: inconsistent negative counters cannot appear on the card',
    (t) async {
      final m = _Mount();
      await m.start(t);
      await m.respond(t, 0, _page([_review('one', likes: -2, replies: -1)]));
      expect(find.text('-2'), findsNothing);
      expect(find.text('-1'), findsNothing);
      expect(find.text('0'), findsNWidgets(2));
      expect(find.byTooltip('الردود'), findsNothing);
    },
  );

  testWidgets(
    'C381 returning to native reviews after same-URL provider change fetches fresh rows',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      await mount.respond(t, 0, _page([_review('first')]));
      expect(find.text('reviewer-first'), findsOneWidget);
      await mount.change(t, _item('fixture', provider: 'different.extension'));
      expect(find.byKey(kDetailsCommentsPreviewKey), findsNothing);
      await mount.change(t, _item('fixture'));
      expect(mount.service.requests, hasLength(2));
      expect(find.text('reviewer-first'), findsNothing);
      await mount.respond(t, 1, _page([_review('new')]));
      expect(find.text('reviewer-new'), findsOneWidget);
    },
  );

  testWidgets(
    'C382 when returning to the same anime, its older request cannot replace new rows',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      await mount.change(t, _item('another'));
      await mount.change(t, _item('fixture'));
      expect(mount.service.requests, hasLength(3));
      await mount.respond(t, 2, _page([_review('selected-now')]));
      await mount.respond(t, 0, _page([_review('stale')]));
      expect(find.text('reviewer-selected-now'), findsOneWidget);
      expect(find.text('reviewer-stale'), findsNothing);
      await mount.respond(t, 1, _page([]));
    },
  );

  testWidgets(
    'C383 delayed first failure is ignored after returning and loading fresh reviews',
    (t) async {
      final mount = _Mount(sliver: true);
      await mount.start(t);
      await mount.change(t, _item('another'));
      await mount.change(t, _item('fixture'));
      await mount.respond(t, 2, _page([_review('still-current')]));
      await mount.fail(t, 0);
      expect(find.text('reviewer-still-current'), findsOneWidget);
      expect(find.text('تعذر تحميل المراجعات'), findsNothing);
      await mount.respond(t, 1, _page([]));
    },
  );

  testWidgets('C384 overlapping review pages do not show the same card twice', (
    t,
  ) async {
    final mount = _Mount();
    await mount.start(t);
    await mount.fillForPaging(t);
    await mount.edge(t);
    expect(mount.service.requests.last.cursor, 'a5');
    await mount.respond(t, 1, _page([_review('a5'), _review('next')]));
    expect(find.text('reviewer-a5'), findsOneWidget);
    expect(find.text('reviewer-next'), findsOneWidget);
  });

  testWidgets(
    'C385 initial review load errors show a discoverable retry action',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      await mount.fail(t, 0);
      expect(find.text('fixture details are private'), findsNothing);
      final retry = find.text('إعادة المحاولة');
      expect(retry.hitTestable(), findsOneWidget);
      await t.tap(retry);
      await t.pump();
      await mount.respond(t, 1, _page([_review('recovered')]));
      expect(find.text('reviewer-recovered'), findsOneWidget);
    },
  );

  testWidgets(
    'C386 failed pagination retains reviews and retries the same cursor explicitly',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      await mount.fillForPaging(t);
      await mount.edge(t);
      await mount.fail(t, 1);
      expect(find.text('reviewer-a5'), findsOneWidget);
      final retry = find.text('إعادة المحاولة');
      await t.ensureVisible(retry);
      await t.pump();
      expect(retry.hitTestable(), findsOneWidget);
      await t.tap(retry);
      await t.pump();
      expect(mount.service.requests.last.cursor, 'a5');
      await mount.respond(t, 2, _page([_review('continued')]));
      expect(find.text('reviewer-continued'), findsOneWidget);
    },
  );

  testWidgets(
    'C387 scrolling a failed preview footer does not repeatedly send the same request',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      await mount.fillForPaging(t);
      await mount.edge(t);
      await mount.fail(t, 1);
      for (var i = 0; i < 4; i++) {
        await mount.edge(t);
      }
      expect(mount.service.requests, hasLength(2));
    },
  );

  testWidgets(
    'C388 giant review counters leave readable text inside an iOS narrow row',
    (t) async {
      final mount = _Mount(width: 285, scale: 2);
      await mount.start(t);
      final mask = find.byType(ShimmerPlaceholder).first;
      final actions = expectCircularSkeletonActionPairs(t, mask);
      final bounds = t.getRect(mask);
      expect(actions.last.right, closeTo(bounds.right - 48, .1));
      expect(actions.last.center.dy, greaterThan(bounds.center.dy));
      await mount.respond(
        t,
        0,
        _page([_review('large', likes: 12345678, replies: 87654321)]),
      );
      expect(t.takeException(), isNull);
      expect(t.getSize(find.text('reviewer-large')).width, greaterThan(115));
      expect(find.text('87654321'), findsOneWidget);
    },
  );

  testWidgets('C389 marked spoiler text stays hidden on the details route', (
    t,
  ) async {
    final mount = _Mount();
    await mount.start(t);
    await mount.respond(
      t,
      0,
      _page([_review('spoiler', spoiler: true, text: 'hidden twist')]),
    );
    expect(find.text('hidden twist'), findsNothing);
    expect(find.text('يحتوي على حرق — افتح للقراءة'), findsOneWidget);
  });

  testWidgets(
    'C390 updated artwork with the same collection does not reload reviews',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      await mount.respond(t, 0, _page([_review('unchanged')]));
      await mount.change(
        t,
        _item('fixture').copyWith(posterUrl: 'fixture://poster/new'),
      );
      expect(mount.service.requests, hasLength(1));
      expect(find.text('reviewer-unchanged'), findsOneWidget);
    },
  );

  testWidgets(
    'C391 unloaded second collection cannot show the first collection',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      await mount.respond(t, 0, _page([_review('old-set')]));
      await mount.change(t, _item('next-series'));
      expect(mount.service.requests, hasLength(2));
      expect(find.text('reviewer-old-set'), findsNothing);
      expect(find.byType(CommentListSkeleton), findsOneWidget);
      await mount.respond(t, 1, _page([]));
    },
  );

  testWidgets(
    'C392 empty preview remains a successful readable state with no automatic retry',
    (t) async {
      final mount = _Mount();
      await mount.start(t);
      await mount.respond(t, 0, _page([]));
      expect(find.text('لا توجد مراجعات منشورة بعد.'), findsOneWidget);
      expect(find.text('تعذر تحميل المراجعات'), findsNothing);
      expect(mount.service.requests, hasLength(1));
    },
  );

  testWidgets(
    'Details reviews: View All aligns horizontally with the Anime News View All button',
    (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);

      final service = _Service();
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            animeWitcherAccountServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createDarkTheme(null),
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    NewsSection(
                      title: 'أخبار الأنمي',
                      showTitleAccent: false,
                      items: const [
                        NewsItem(
                          id: 'n1',
                          title: 'خبر تجريبي',
                          imageUrl: '',
                          newsUrl: 'https://example.com/n1',
                        ),
                      ],
                      onViewAll: () {},
                    ),
                    const SizedBox(height: 24),
                    DetailsCommentsPreview(item: _item('fixture')),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await t.pump();
      await t.pump();
      if (service.requests.isNotEmpty) {
        service.requests.first.response.complete(_page([_review('one')]));
        await t.pump();
      }

      final newsButton = find.descendant(
        of: find.byType(NewsSection),
        matching: find.byType(HomeViewAllButton),
      );
      final reviewsButton = find.descendant(
        of: find.byType(DetailsCommentsPreview),
        matching: find.byType(HomeViewAllButton),
      );
      expect(newsButton, findsOneWidget);
      expect(reviewsButton, findsOneWidget);

      final newsRect = t.getRect(newsButton);
      final reviewsRect = t.getRect(reviewsButton);
      expect(reviewsRect.left, closeTo(newsRect.left, 0.5));
      expect(reviewsRect.right, closeTo(newsRect.right, 0.5));
    },
  );
}
