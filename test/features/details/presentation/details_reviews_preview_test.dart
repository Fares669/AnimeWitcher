import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_comments_preview.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final class _PreviewService extends AnimeWitcherAccountService {
  _PreviewService()
    : super(
        storage: StorageService(),
        secureStorage: SecureTokenStorage(StorageService()),
      );

  int loads = 0;

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    loads++;
    return const AnimeWitcherCommentPage(
      items: <AnimeWitcherComment>[],
      cursor: null,
      hasMore: false,
    );
  }
}

final class _CountedReviewItem extends MultimediaItem {
  _CountedReviewItem()
    : super(
        title: 'Review count fixture',
        url: 'https://animewitcher.com/anime/anime-id',
        posterUrl: '',
      );

  var urlReads = 0;

  @override
  String get url {
    urlReads++;
    return super.url;
  }
}

final class _TenReviewPages extends AnimeWitcherAccountService {
  _TenReviewPages()
    : super(
        storage: StorageService(),
        secureStorage: SecureTokenStorage(StorageService()),
      );

  int loads = 0;

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    const pageSize = 6;
    final start = loads++ * pageSize;
    return AnimeWitcherCommentPage(
      items: [
        for (var i = start; i < start + pageSize; i++)
          AnimeWitcherComment(
            id: '$i',
            path: 'anime_list/fixture/reviews/$i',
            text: 'Good season',
            userId: 'uid-$i',
            userName: 'fixture-review-$i',
            likes: 0,
            replies: 0,
            spoiler: false,
          ),
      ],
      cursor: null,
      hasMore: loads < 10,
    );
  }
}

void main() {
  testWidgets('long handset review feed mounts only nearby loaded cards', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(430, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _TenReviewPages();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final item = MultimediaItem(
      title: 'Anime',
      url: 'https://animewitcher.com/anime/fixture',
      posterUrl: '',
    );
    const stock = bool.fromEnvironment('AW_CYCLE0215_STOCK');
    final Widget sliver = stock
        ? SliverToBoxAdapter(child: DetailsCommentsPreview(item: item))
        : Function.apply(DetailsCommentsPreview.new, const [], {
            #item: item,
            #sliver: true,
          }) as Widget;
    final print = debugPrint;
    var peakConfigs = 0;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message?.startsWith('DETAILS0221_CONFIGS=') ?? false) {
        final count = int.parse(message!.split('=').last);
        if (count > peakConfigs) peakConfigs = count;
      } else {
        print(message, wrapWidth: wrapWidth);
      }
    };
    addTearDown(() => debugPrint = print);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          animeWitcherAccountServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: CustomScrollView(
              controller: controller,
              slivers: [
                const SliverToBoxAdapter(child: SizedBox(height: 1250)),
                sliver,
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(service.loads, 0);
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(service.loads, 1);
    for (var attempt = 0; attempt < 24 && service.loads < 10; attempt++) {
      final max = controller.position.maxScrollExtent;
      controller.jumpTo((max - 24).clamp(0.0, max).toDouble());
      await tester.pumpAndSettle();
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
    }
    expect(service.loads, 10);
    for (var attempt = 0; attempt < 4; attempt++) {
      if (find.text('fixture-review-59').hitTestable().evaluate().isNotEmpty) {
        break;
      }
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
    }
    final nearEnd = find.byWidgetPredicate(
      (widget) =>
          widget is Text &&
          (widget.data?.startsWith('fixture-review-') ?? false),
      skipOffstage: false,
    );
    final mounted = nearEnd.evaluate().length;
    if (stock) {
      expect(mounted, 60);
    } else {
      expect(mounted, lessThan(24));
    }
    expect(find.text('fixture-review-59'), findsOneWidget);
    if (const bool.fromEnvironment('AW_CYCLE0215_INSTRUMENTED')) {
      debugPrint(
        'DETAILS0215 terminal mounted review rows=$mounted after ${service.loads} pages',
      );
    }
    controller.jumpTo(1250);
    await tester.pumpAndSettle();
    expect(find.text('fixture-review-0'), findsOneWidget);
    expect(service.loads, 10);
    if (const bool.fromEnvironment('AW_CYCLE0221_INSTRUMENTED')) {
      const stock = bool.fromEnvironment('AW_CYCLE0221_STOCK');
      expect(peakConfigs, stock ? 60 : 24);
      print('DETAILS0221 peak retained handset review configs=$peakConfigs');
    }
    expect(find.byKey(kDetailsCommentsPreviewKey), findsOneWidget);
  });

  testWidgets('review preview does not reparse unchanged route target', (
    tester,
  ) async {
    final service = _PreviewService();
    final item = MultimediaItem(
      title: 'Anime',
      url: 'https://animewitcher.com/anime/target',
      posterUrl: '',
    );
    Future<void> draw(MultimediaItem anime) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            animeWitcherAccountServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                child: DetailsCommentsPreview(item: anime),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await draw(item);
    expect(service.loads, 1);
    var targets = 0;
    final print = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message == 'DETAILS0211_REVIEW_TARGET') targets++;
    };
    try {
      for (var i = 0; i < 8; i++) {
        await draw(item.copyWith(posterUrl: 'fixture://poster/$i'));
      }
    } finally {
      debugPrint = print;
    }
    const stock = bool.fromEnvironment('AW_CYCLE0211_STOCK');
    if (const bool.fromEnvironment('AW_CYCLE0211_INSTRUMENTED')) {
      expect(targets, stock ? 8 : 0);
      debugPrint('DETAILS0211 review target resolutions=$targets');
    }
    expect(service.loads, 1);
    expect(find.byKey(kDetailsCommentsPreviewKey), findsOneWidget);
    await draw(item.copyWith(provider: 'foreign.extension'));
    expect(find.byKey(kDetailsCommentsPreviewKey), findsNothing);
    await draw(
      item.copyWith(title: 'New review title', url: '${item.url}-second'),
    );
    expect(service.loads, 2);
    expect(find.byKey(kDetailsCommentsPreviewKey), findsOneWidget);
  });

  for (final useSlivers in <bool>[false, true]) {
    testWidgets(
      'reviews wait until visible in a ${useSlivers ? 'sliver' : 'box'} viewport',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final controller = ScrollController();
        addTearDown(controller.dispose);
        final service = _PreviewService();
        final content = Column(
          children: [
            const SizedBox(height: 2000),
            DetailsCommentsPreview(
              item: MultimediaItem(
                title: 'Anime',
                url: 'https://animewitcher.com/anime/anime-id',
                posterUrl: '',
              ),
            ),
          ],
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              animeWitcherAccountServiceProvider.overrideWithValue(service),
            ],
            child: MaterialApp(
              locale: const Locale('ar'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: useSlivers
                    ? CustomScrollView(
                        controller: controller,
                        slivers: [SliverToBoxAdapter(child: content)],
                      )
                    : SingleChildScrollView(
                        controller: controller,
                        child: content,
                      ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(service.loads, 0);

        controller.jumpTo(1000);
        await tester.pumpAndSettle();
        expect(service.loads, 0);

        controller.jumpTo(controller.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(service.loads, 1);
        expect(find.text('لا توجد مراجعات منشورة بعد.'), findsOneWidget);

        controller.jumpTo(0);
        await tester.pumpAndSettle();
        controller.jumpTo(controller.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(service.loads, 1);
      },
    );
  }

  testWidgets(
    'offscreen review geometry batches scroll notifications by frame',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final service = _PreviewService();
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final previous = debugPrint;
      var visibilityChecks = 0;
      debugPrint = (message, {wrapWidth}) {
        if (message == 'DETAILS0196_REVIEW_VISIBILITY') visibilityChecks++;
      };
      addTearDown(() => debugPrint = previous);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            animeWitcherAccountServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(
                controller: controller,
                child: Column(
                  children: [
                    const SizedBox(height: 2000),
                    DetailsCommentsPreview(item: _CountedReviewItem()),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(service.loads, 0);
      visibilityChecks = 0;
      for (var frame = 0; frame < 4; frame++) {
        for (var tick = 1; tick <= 8; tick++) {
          controller.jumpTo(frame * 150 + tick * 4);
        }
        await tester.pump();
        expect(service.loads, 0);
      }
      if (const bool.fromEnvironment('AW_CYCLE0196_INSTRUMENTED')) {
        previous('DETAILS0196 offscreen visibility checks=$visibilityChecks');
        const stock = bool.fromEnvironment('AW_CYCLE0196_STOCK');
        expect(visibilityChecks, stock ? 32 : 4);
      }
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(service.loads, 1);
      expect(find.text('لا توجد مراجعات منشورة بعد.'), findsOneWidget);
    },
  );

  testWidgets('scrolling exhausted reviews skips canonical target work', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _PreviewService();
    final item = _CountedReviewItem();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          animeWitcherAccountServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              controller: controller,
              child: Column(
                children: [
                  const SizedBox(height: 2000),
                  DetailsCommentsPreview(item: item),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(service.loads, 0);
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(service.loads, 1);
    expect(find.text('لا توجد مراجعات منشورة بعد.'), findsOneWidget);
    item.urlReads = 0;
    for (var i = 1; i <= 12; i++) {
      controller.jumpTo(controller.position.maxScrollExtent - i * 4);
      await tester.pump();
    }
    debugPrint('DETAILS0191 exhausted target URL reads=${item.urlReads}');
    const stock = bool.fromEnvironment('AW_CYCLE0191_STOCK');
    expect(item.urlReads, stock ? greaterThanOrEqualTo(24) : 0);
    expect(service.loads, 1);
  });

  testWidgets('details footer shows reviews where comments used to be', (
    tester,
  ) async {
    final item = MultimediaItem(
      title: 'Anime',
      url: 'https://animewitcher.com/anime/anime-id',
      posterUrl: '',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          animeWitcherAccountServiceProvider.overrideWithValue(
            _PreviewService(),
          ),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: DetailsCommentsPreview(item: item),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('المراجعات'), findsOneWidget);
    expect(find.text('التعليقات'), findsNothing);
    expect(find.text('لا توجد مراجعات منشورة بعد.'), findsOneWidget);
  });
}
