import 'dart:async';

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
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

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
      response: response,
    ));
    return response.future;
  }
}

final class _Mount {
  _Mount({this.scale = 1, this.width = 390, this.sliver = false}) {
    addTearDown(scroll.dispose);
    addTearDown(item.dispose);
  }

  final double scale;
  final double width;
  final bool sliver;
  final scroll = ScrollController();
  final service = _Service();
  final item = ValueNotifier(_item('fixture'));

  Future<void> start(WidgetTester t) async {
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
            child: child!,
          ),
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: item,
              builder: (_, item, _) => sliver
                  ? CustomScrollView(
                      controller: scroll,
                      slivers: [
                        DetailsCommentsPreview(item: item, sliver: true),
                        const SliverToBoxAdapter(child: SizedBox(height: 220)),
                      ],
                    )
                  : SingleChildScrollView(
                      controller: scroll,
                      child: Column(
                        children: [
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
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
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
}
