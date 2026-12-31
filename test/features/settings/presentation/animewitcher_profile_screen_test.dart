import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/animewitcher_discussion_report.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/providers/interface_effects_provider.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/avatar_image.dart';
import 'package:animewitcher/features/comments/presentation/widgets/animewitcher_account_activity_card.dart';
import 'package:animewitcher/features/comments/presentation/widgets/animewitcher_comment_sort_control.dart';
import 'package:animewitcher/features/comments/presentation/widgets/comment_list_skeleton.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/features/settings/presentation/animewitcher_profile_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/catalog_page.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:animewitcher/shared/widgets/app_page_header.dart';
import 'package:animewitcher/shared/widgets/interface_effects_scope.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../../support/memory_storage_service.dart';

const _canvas = ValueKey('social-profile-capture');
const _menu = ValueKey('animewitcher-profile-options');
const _settings = ValueKey('animewitcher-profile-account-settings');
const _bell = ValueKey('account-notifications-button');
const _profile = AnimeWitcherProfile(
  documentId: 'my-public-document',
  uid: 'my-auth-uid',
  signInMethod: AnimeWitcherSignInMethod.email,
  userName: 'كـايتو',
  email: 'private-reader@example.test',
  bio: 'أرشيفي الصغير لأعمال المغامرة والخيال.',
  country: 'فلسطين',
  birthYear: '2003',
);
const _visitor = 'public-reader';
const _coverUrl = 'https://profile.test/cover.png';
const _avatarUrl = 'https://profile.test/avatar.png';

class _FixtureAccount extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      const AnimeWitcherAccountSnapshot(profile: _profile);

  void switchTo(AnimeWitcherProfile profile) {
    state = AsyncData(AnimeWitcherAccountSnapshot(profile: profile));
  }
}

class _FixtureProfiles extends AnimeWitcherAccountService {
  _FixtureProfiles(this.store)
    : super(storage: store, secureStorage: SecureTokenStorage(store));

  final MemoryStorageService store;
  final queries = <String>[];
  final favoriteQueries = <FirestoreDocument?>[];
  final activityQueries = <AnimeWitcherSocialKind>[];
  final activityCursors = <AnimeWitcherPublicActivityCursor?>[];
  final activitySorts = <AnimeWitcherCommentSort>[];
  final openedReports = <String>[];
  final sentReports = <AnimeWitcherDiscussionReportReason>[];
  bool reportSession = false;
  bool shared = false;
  bool missing = false;
  bool fixtureArtwork = false;
  bool privateOnNextPage = false;
  bool favoritesRevoked = false;
  Future<AnimeWitcherPublicFavoritesPage> Function(
    String documentId,
    FirestoreDocument? cursor,
  )? favoritesOverride;
  Future<AnimeWitcherPublicProfile?>? heldOwn;
  Future<AnimeWitcherPublicActivityPage> Function()? activityOverride;

  @override
  bool get isSignedIn => reportSession || super.isSignedIn;

  @override
  Future<void> Function(AnimeWitcherDiscussionReportReason) beginDiscussionReport(
    AnimeWitcherComment comment,
  ) {
    openedReports.add(comment.path);
    return (reason) async => sentReports.add(reason);
  }

  @override
  bool ownsProfileDocument(String documentId) =>
      documentId == _profile.documentId;

  @override
  Future<AnimeWitcherPublicProfile?> loadPublicProfile(String documentId) async {
    queries.add(documentId);
    if (missing) return null;
    final own = documentId == _profile.documentId;
    final held = heldOwn;
    if (own && held != null) return held;
    return AnimeWitcherPublicProfile(
      documentId: documentId,
      userName: own ? _profile.userName : 'نـيزوكو',
      bio: own
          ? _profile.bio
          : 'أحب الأنميات اللي تخليني أفكر فيها بعد ما تخلص.\nوالخيال دائمًا له مكان في قائمتي.',
      country: own ? 'فلسطين' : 'العراق',
      birthYear: own ? '2003' : '2008',
      joinedAt: DateTime(2025, 8, 9),
      watchTime: Duration(days: own ? 7 : 70, hours: 3),
      watchedEpisodes: own ? 424 : 4188,
      watchedMovies: own ? 1 : 5,
      commentCount: own ? 42 : 264,
      reviewCount: own ? 6 : 12,
      showFavorites: own || shared,
      showComments: own || shared,
      showReviews: own || shared,
      coverUrl: fixtureArtwork ? _coverUrl : null,
      photoUrl: fixtureArtwork ? _avatarUrl : null,
    );
  }

  @override
  Future<AnimeWitcherPublicFavoritesPage> loadPublicProfileFavorites(
    String documentId, {
    FirestoreDocument? cursor,
  }) async {
    favoriteQueries.add(cursor);
    if (favoritesOverride case final load?) {
      return load(documentId, cursor);
    }
    if (privateOnNextPage) {
      if (cursor != null || favoritesRevoked) {
        favoritesRevoked = true;
        throw const AnimeWitcherAccountException(
          'profile-section-private',
          'No longer shared',
        );
      }
      return AnimeWitcherPublicFavoritesPage(
        items: [
          MultimediaItem(
            title: 'عمل مشترك',
            url: 'https://animewitcher.com/watch/fixture-title',
            posterUrl: '',
            contentType: MultimediaContentType.anime,
            provider: animeWitcherNativeProviderId,
          ),
        ],
        cursor: FirestoreDocument(
          id: 'fixture-title',
          path: 'users/$documentId/fav_anime/fixture-title',
          fields: const {},
        ),
        hasMore: true,
      );
    }
    return const AnimeWitcherPublicFavoritesPage(
      items: [],
      cursor: null,
      hasMore: false,
    );
  }

  @override
  Future<AnimeWitcherPublicActivityPage> loadPublicProfileActivity(
    String documentId, {
    required AnimeWitcherSocialKind kind,
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    AnimeWitcherPublicActivityCursor? cursor,
  }) async {
    activityQueries.add(kind);
    activityCursors.add(cursor);
    activitySorts.add(sort);
    if (activityOverride case final read?) return read();
    final isReviews = kind == AnimeWitcherSocialKind.reviews;
    final items = [
      AnimeWitcherComment(
        id: 'public-post',
        path: 'anime_list/Sousou no Frieren/${kind.name}/public-post',
        text: 'الكتابة ممتازة، وأحببت كيف تطورت الشخصيات من البداية.',
        userId: documentId,
        userName: 'نـيزوكو',
        userPhotoUrl: fixtureArtwork ? _avatarUrl : null,
        animeId: 'Sousou no Frieren',
        episodeName: isReviews ? null : 'الحلقة 11',
        likes: 11,
        replies: 2,
        spoiler: !isReviews,
        date: DateTime(2026, 11, 19),
      ),
      AnimeWitcherComment(
        id: 'public-post-2',
        path: 'anime_list/Vinland Saga/${kind.name}/public-post-2',
        text: isReviews
            ? 'عمل يستحق وقتك. أعجبني التوازن بين الصراع والشخصيات.'
            : 'من أجمل أعمال هذا الموسم بالنسبة لي ❤️',
        userId: documentId,
        userName: 'نـيزوكو',
        userPhotoUrl: fixtureArtwork ? _avatarUrl : null,
        animeId: 'Vinland Saga',
        episodeName: isReviews ? null : 'الحلقة 10',
        likes: 5,
        replies: 1,
        spoiler: false,
        repliesClosed: !isReviews,
        date: DateTime(2026, 10, 21),
      ),
      AnimeWitcherComment(
        id: 'public-post-3',
        path: isReviews
            ? 'anime_list/Violet Evergarden/reviews/public-post-3'
            : 'manga_list/fixture-manga/comments/public-post-3',
        text: isReviews
            ? 'الإخراج جميل، والتفاصيل الصغيرة صنعت تجربة مميزة.'
            : 'الرسم والتفاصيل رائعة، متحمسة للفصل القادم.',
        userId: documentId,
        userName: 'نـيزوكو',
        userPhotoUrl: fixtureArtwork ? _avatarUrl : null,
        animeId: isReviews ? 'Violet Evergarden' : null,
        mangaId: isReviews ? null : 'fixture-manga',
        mangaName: isReviews ? null : 'One Piece',
        likes: 4,
        replies: 0,
        spoiler: false,
        date: DateTime(2026, 9, 2),
      ),
      const AnimeWitcherComment(
        id: 'pending-post',
        path: 'anime_list/fictional-show/comments/pending-post',
        text: 'pending-private-body',
        userId: _visitor,
        userName: 'Pending',
        likes: 0,
        replies: 0,
        spoiler: false,
        published: false,
      ),
    ];
    if (sort == AnimeWitcherCommentSort.oldest) {
      return AnimeWitcherPublicActivityPage(
        items: items.reversed.toList(),
        cursor: null,
        hasMore: false,
      );
    }
    return AnimeWitcherPublicActivityPage(
      items: items,
      cursor: null,
      hasMore: false,
    );
  }
}

AnimeWitcherPublicFavoritesPage _fixtureFavorites(
  String documentId,
  FirestoreDocument? cursor, {
  int total = 50,
  List<String> posterUrls = const [],
}) {
  final start = cursor?.fields['offset'] as int? ?? 0;
  final end = (start + 12).clamp(start, total).toInt();
  return AnimeWitcherPublicFavoritesPage(
    items: [
      for (var i = start; i < end; i++)
        MultimediaItem(
          title: 'عمل رقم ${i + 1}',
          url: 'https://animewitcher.com/watch/favorite-$i',
          posterUrl: posterUrls.isEmpty ? '' : posterUrls[i % posterUrls.length],
          contentType: MultimediaContentType.anime,
          provider: animeWitcherNativeProviderId,
        ),
    ],
    cursor: end == start
        ? cursor
        : FirestoreDocument(
            id: 'favorite-${end - 1}',
            path: 'users/$documentId/fav_anime/favorite-${end - 1}',
            fields: {'offset': end},
          ),
    hasMore: end < total,
  );
}

Future<void> _mount(
  WidgetTester tester,
  _FixtureProfiles service, {
  String? profileId,
  _FixtureAccount? account,
  Size size = const Size(430, 932),
  double scale = 1,
  bool reduceAnimationsForWork = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = const FakeViewPadding(top: 25, bottom: 16);
  addTearDown(tester.view.reset);
  final theme = Platform.environment['AW_SOCIAL_CAPTURE_DIR'] == null
      ? AppTheme.createDarkTheme(null)
      : AppTheme.createPaletteTheme(AppTheme.oceanPalette);
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        storageServiceProvider.overrideWithValue(service.store),
        animeWitcherAccountControllerProvider.overrideWith(
          () => account ?? _FixtureAccount(),
        ),
        animeWitcherAccountServiceProvider.overrideWithValue(service),
        accountNotificationCountProvider.overrideWith((_) async => 3),
      ],
      child: MaterialApp(
        theme: theme.copyWith(platform: TargetPlatform.iOS),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: reduceAnimationsForWork ? true : null,
          ),
          child: RepaintBoundary(
            key: _canvas,
            child: InterfaceEffectsScope(child: child!),
          ),
        ),
        home: AnimeWitcherProfileScreen(profileId: profileId),
      ),
    ),
  );
  await tester.pump();
}

class _FixtureActivityCursor extends Fake implements AnimeWitcherPublicActivityCursor {}

class _CountedActivity extends AnimeWitcherComment {
  _CountedActivity(int index,{String? body})
      : rawPath='anime_list/fixture/comments/row-$index',
        super(id:'row-$index',path:'anime_list/fixture/comments/row-$index',text:body??'تعليق رقم $index',userId:_visitor,userName:'نـيزوكو',likes:2,replies:0,spoiler:false);
  final String rawPath;
  int pathReads=0;
  @override String get path {pathReads++;return rawPath;}
}

Future<String> _activityPagePixels(WidgetTester t) async {
  final boundary=t.renderObject<RenderRepaintBoundary>(find.byKey(_canvas));
  return (await t.runAsync(() async {
    final image=await boundary.toImage();
    try {
      final bytes=(await image.toByteData(format:ui.ImageByteFormat.rawRgba))!;
      return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes,bytes.lengthInBytes)).toString();
    } finally {image.dispose();}
  }))!;
}

void main() {
  final capturePath = Platform.environment['AW_SOCIAL_CAPTURE_DIR'];
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await font.load();
    if (capturePath != null) {
      final icons = FontLoader('MaterialIcons');
      icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
    }
  });

  testWidgets('visitor activity append does not reindex distant published comments', (t) async {
    final service=_FixtureProfiles(MemoryStorageService())..shared=true..reportSession=true;
    final committed=<_CountedActivity>[for(var i=0;i<20;i++) _CountedActivity(i)];
    AnimeWitcherPublicActivityCursor cursor=_FixtureActivityCursor();
    service.activityOverride=() async=>AnimeWitcherPublicActivityPage(items:List.of(committed),cursor:cursor,hasMore:true);
    await _mount(t,service,profileId:_visitor);
    await t.pumpAndSettle();
    final tile=find.byKey(const ValueKey('profile-comments'));
    await t.ensureVisible(tile);
    await t.pumpAndSettle();
    expect(tile.hitTestable(),findsOneWidget);
    await t.tap(tile.hitTestable());
    await t.pumpAndSettle();
    expect(service.activityQueries,[AnimeWitcherSocialKind.comments]);
    expect(service.activityCursors,[null]);
    final cards=find.byType(AnimeWitcherAccountActivityCard);
    final list=find.byType(ListView);
    final scroll=find.descendant(of:list,matching:find.byType(Scrollable));
    final footer=find.text('عرض المزيد');
    Finder card(_CountedActivity row)=>find.byKey(ValueKey(row.rawPath));
    ScrollPosition position()=>t.state<ScrollableState>(scroll).position;
    int slots()=> (t.widget<ListView>(list).childrenDelegate as SliverChildBuilderDelegate).childCount!;
    Future<void> revealFooter() async {
      for(var attempt=0;attempt<16 && footer.hitTestable().evaluate().isEmpty;attempt++) {
        final p=position();
        p.jumpTo(p.maxScrollExtent);
        await t.pumpAndSettle();
      }
      expect(footer.hitTestable(),findsOneWidget);
    }
    expect(list,findsOneWidget);
    expect(scroll,findsOneWidget);
    expect(card(committed.first),findsOneWidget);
    expect(Directionality.of(t.element(list)),TextDirection.rtl);
    expect(find.byTooltip('الإبلاغ عن تعليق'),findsWidgets);
    final firstRect=t.getRect(card(committed.first));
    final frames=<String>[await _activityPagePixels(t)];
    final distantCounts=<int>[];
    final distantReads=<int>[];
    final cursors=<AnimeWitcherPublicActivityCursor?>[null];
    for(var page=0;page<6;page++) {
      await revealFooter();
      expect(card(committed.last),findsOneWidget);
      final lastSize=t.getSize(card(committed.last));
      final gate=Completer<AnimeWitcherPublicActivityPage>();
      service.activityOverride=()=>gate.future;
      cursors.add(cursor);
      await t.tap(footer.hitTestable());
      await t.pump(const Duration(milliseconds:16));
      expect(service.activityCursors,cursors);
      expect(find.byType(CommentListSkeleton),findsOneWidget);
      final distant=committed.take(committed.length-12).toList(growable:false);
      expect(distant,isNotEmpty);
      for(final item in distant) {expect(card(item),findsNothing); item.pathReads=0;}
      final duplicateOnly=page==2;
      final mixed=page==1;
      final additions=<_CountedActivity>[
        if(!duplicateOnly) for(var i=0;i<(mixed?19:20);i++) _CountedActivity(committed.length+i),
      ];
      final incoming=<AnimeWitcherComment>[
        if(duplicateOnly) for(var i=0;i<20;i++) _CountedActivity(i,body:'duplicate private body $i'),
        if(mixed) _CountedActivity(0,body:'duplicate private body 0'),
        ...additions,
      ];
      final next=_FixtureActivityCursor();
      gate.complete(AnimeWitcherPublicActivityPage(items:incoming,cursor:next,hasMore:true));
      await t.pumpAndSettle();
      for(final item in distant) {expect(card(item),findsNothing);}
      distantCounts.add(distant.length);
      distantReads.add(distant.fold<int>(0,(sum,item)=>sum+item.pathReads));
      expect(card(committed.last),findsOneWidget);
      expect(t.getSize(card(committed.last)),lastSize);
      committed.addAll(additions);
      expect(slots(),2*committed.length+1);
      expect(find.byType(CommentListSkeleton),findsNothing);
      cursor=next;
      FocusManager.instance.primaryFocus?.unfocus();
      position().jumpTo(0);
      await t.pumpAndSettle();
      expect(card(committed.first),findsOneWidget);
      expect(t.getRect(card(committed.first)),firstRect);
      expect(find.text(committed.first.text),findsOneWidget);
      expect(find.textContaining('duplicate private body'),findsNothing);
      frames.add(await _activityPagePixels(t));
    }
    debugPrint('PROFILE_ACTIVITY_APPEND distant_rows=$distantCounts path_reads=$distantReads frames=${frames.join(",")}');
    const baseline=bool.fromEnvironment('PROFILE_ACTIVITY_APPEND_BASELINE');
    expect(distantReads,baseline?distantCounts:List<int>.filled(6,0));
    expect(frames.toSet(),hasLength(1));
    await revealFooter();
    final denied=Completer<AnimeWitcherPublicActivityPage>();
    service.activityOverride=()=>denied.future;
    cursors.add(cursor);
    await t.tap(footer.hitTestable());
    await t.pump(const Duration(milliseconds:16));
    expect(service.activityCursors,cursors);
    denied.completeError(const AnimeWitcherAccountException('profile-section-private','fixture-revoked'));
    await t.pumpAndSettle();
    expect(cards,findsNothing);
    expect(find.text('خاصة بصاحب الحساب'),findsOneWidget);
    expect(find.text(committed.first.text),findsNothing);
    expect(footer,findsNothing);
    final refreshed=_CountedActivity(0,body:'مشاركة جديدة بنفس الهوية');
    service.activityOverride=() async=>AnimeWitcherPublicActivityPage(items:[refreshed],cursor:null,hasMore:false);
    unawaited(t.state<RefreshIndicatorState>(find.byType(RefreshIndicator)).show(atTop:true));
    await t.pumpAndSettle();
    expect(service.activityCursors,[...cursors,null]);
    expect(find.text(refreshed.text),findsOneWidget);
    expect(cards,findsOneWidget);
    expect(find.text('خاصة بصاحب الحساب'),findsNothing);
    expect(t.takeException(),isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('own cached header stays visible and ellipsis opens private settings', (tester) async {
    final pending = Completer<AnimeWitcherPublicProfile?>();
    final service = _FixtureProfiles(MemoryStorageService())..heldOwn = pending.future;
    await _mount(tester, service, profileId: _profile.documentId);
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text(_profile.userName!), findsOneWidget);
    expect(find.text(_profile.email!), findsNothing);
    expect(tester.getCenter(find.byKey(_menu)).dx, greaterThan(tester.getCenter(find.byKey(_bell)).dx));
    pending.complete(AnimeWitcherPublicProfile.fromCachedOwner(_profile));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(_menu));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_settings));
    await tester.pumpAndSettle();
    expect(find.byType(AnimeWitcherAccountSettingsScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hidden visitor sections do not fetch, show counts, or open lists', (tester) async {
    final service = _FixtureProfiles(MemoryStorageService());
    await _mount(tester, service, profileId: _visitor);
    await tester.pumpAndSettle();

    expect(find.text('نـيزوكو'), findsOneWidget);
    expect(find.byKey(_menu), findsNothing);
    expect(find.byKey(_bell), findsNothing);
    expect(find.text('264'), findsNothing);
    expect(find.text('خاصة بصاحب الحساب'), findsWidgets);
    final comments = find.byKey(const ValueKey('profile-comments'));
    await tester.ensureVisible(comments);
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(comments).onTap, isNull);
    expect(service.favoriteQueries, isEmpty);
    expect(find.byKey(const ValueKey('profile-favorites-view-all')), findsNothing);
    expect(service.activityQueries, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final own in [true, false]) {
    testWidgets('${own ? 'Account' : 'Public profile'} scrolls beneath the shared blur header and preserves layout when disabled', (tester) async {
      final service = _FixtureProfiles(MemoryStorageService());
      await _mount(
        tester,
        service,
        profileId: own ? null : _visitor,
        size: const Size(390, 640),
      );
      await tester.pumpAndSettle();
      final profile = find.byType(AnimeWitcherProfileScreen);
      final header = find.byType(AppProgressiveHeaderBackdrop);
      final hero = find.byKey(const ValueKey('profile-hero'));
      final scrollView = find.byKey(const ValueKey('profile-scroll'));
      final scroll = tester.state<ScrollableState>(find.descendant(
        of: scrollView,
        matching: find.byType(Scrollable),
      ).first);
      final tint = find.descendant(
        of: header,
        matching: find.byWidgetPredicate((widget) =>
          widget is DecoratedBox &&
          widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).gradient != null,
        ),
      );
      final context = tester.element(profile);
      final container = ProviderScope.containerOf(context);
      final themeSurface = Theme.of(context).scaffoldBackgroundColor;
      final solid = find.descendant(
        of: header,
        matching: find.byWidgetPredicate((widget) =>
          widget is ColoredBox && widget.color == themeSurface,
        ),
      );
      expect(tester.widget<Scaffold>(find.descendant(of: profile, matching: find.byType(Scaffold))).extendBodyBehindAppBar, isTrue);
      expect(tester.getRect(scrollView).top, tester.getRect(header).top);
      expect(tester.getRect(hero).top - tester.getRect(header).bottom, closeTo(12, 1));
      expect(tint, findsOneWidget);
      expect(solid, findsNothing);

      // Move the first card into the header's visible region. It must be
      // composed behind the progressive backdrop, not clipped at its edge.
      expect(scroll.position.maxScrollExtent, greaterThan(48));
      scroll.position.jumpTo(48);
      await tester.pumpAndSettle();
      final heroWhileScrolled = tester.getRect(hero);
      final headerRect = tester.getRect(header);
      expect(heroWhileScrolled.top, lessThan(headerRect.bottom));
      expect(heroWhileScrolled.bottom, greaterThan(headerRect.bottom));

      await container.read(interfaceBlurProvider.notifier).setEnabled(false);
      await tester.pumpAndSettle();
      expect(tint, findsNothing);
      expect(solid, findsOneWidget);
      expect(tester.getRect(solid), headerRect);
      expect(find.descendant(of: header, matching: find.byType(BackdropFilter)), findsNothing);
      expect(tester.getRect(hero), heroWhileScrolled);
      expect(scroll.position.pixels, 48);

      await container.read(interfaceBlurProvider.notifier).setEnabled(true);
      await tester.pumpAndSettle();
      expect(tint, findsOneWidget);
      expect(solid, findsNothing);
      expect(tester.getRect(header), headerRect);
      expect(tester.getRect(hero), heroWhileScrolled);
      expect(scroll.position.pixels, 48);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('shared visitor comments are read-only, filter pending posts and gate spoilers', (tester) async {
    final service = _FixtureProfiles(MemoryStorageService())
      ..shared = true
      ..reportSession = true;
    await _mount(tester, service, profileId: _visitor);
    await tester.pumpAndSettle();

    final comments = find.byKey(const ValueKey('profile-comments'));
    await tester.ensureVisible(comments);
    await tester.pumpAndSettle();
    expect(comments.hitTestable(), findsOneWidget);
    for (final kind in ['comments', 'reviews']) {
      final tile = find.byKey(ValueKey('profile-$kind'));
      final arrow = find.descendant(
        of: tile,
        matching: find.byIcon(Icons.chevron_left_rounded),
      );
      expect(tester.widget<Icon>(arrow).textDirection, TextDirection.ltr);
    }
    await tester.tap(comments);
    await tester.pumpAndSettle();
    expect(service.activityQueries, [AnimeWitcherSocialKind.comments]);
    final cards = find.byType(AnimeWitcherAccountActivityCard);
    expect(cards, findsNWidgets(3));
    expect(find.text('Sousou no Frieren'), findsOneWidget);
    expect(find.text('الردود متوقفة'), findsOneWidget);
    final header = find.byType(AppPageAppBar);
    expect(
      tester.getRect(cards.first).top - tester.getRect(header).bottom,
      closeTo(12, 1),
    );
    expect(
      tester.getCenter(find.text('Sousou no Frieren')).dy,
      closeTo(tester.getCenter(find.text('الحلقة 11')).dy, 1),
    );
    final flag = find.byTooltip('الإبلاغ عن تعليق').hitTestable().first;
    expect(find.descendant(of: cards.first, matching: find.byIcon(Icons.flag_outlined)), findsOneWidget);
    expect(find.byTooltip('المزيد من الخيارات'), findsNothing);
    await tester.tap(flag);
    await tester.pumpAndSettle();
    expect(find.text('الإبلاغ عن تعليق'), findsOneWidget);
    expect(find.text('اختر سبب الإبلاغ'), findsOneWidget);
    expect(service.openedReports, ['anime_list/Sousou no Frieren/comments/public-post']);
    expect(find.text('تعديل'), findsNothing);
    expect(find.text('حذف'), findsNothing);
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    expect(service.sentReports, isEmpty);
    expect(find.textContaining('تطورت الشخصيات'), findsNothing);
    expect(find.text('pending-private-body'), findsNothing);
    await tester.tap(find.text('إظهار الحرق'));
    await tester.pumpAndSettle();
    expect(find.textContaining('تطورت الشخصيات'), findsOneWidget);

    await tester.tap(find.byKey(kAnimeWitcherCommentSortControlKey).hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('الأقدم').hitTestable().first);
    await tester.pumpAndSettle();
    expect(service.activitySorts, [
      AnimeWitcherCommentSort.newest,
      AnimeWitcherCommentSort.oldest,
    ]);
    expect(
      tester.widget<AnimeWitcherAccountActivityCard>(cards.first).comment.id,
      'public-post-3',
    );
    await tester.tap(
      find.byKey(const ValueKey('animewitcher-profile-link')).hitTestable().first,
    );
    await tester.pumpAndSettle();
    expect(find.byType(AnimeWitcherProfileScreen), findsOneWidget);
    expect(cards, findsNothing);
    final reviews = find.byKey(const ValueKey('profile-reviews'));
    await tester.ensureVisible(reviews);
    await tester.pumpAndSettle();
    await tester.tap(reviews);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(cards.first).top - tester.getRect(header).bottom,
      closeTo(12, 1),
    );
    expect(find.byTooltip('الإبلاغ عن مراجعة').hitTestable(), findsWidgets);
    expect(find.byTooltip('المزيد من الخيارات'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('episode and anime tags wrap within the activity card at large Arabic text', (tester) async {
    final service = _FixtureProfiles(MemoryStorageService())..shared = true;
    await _mount(tester, service, profileId: _visitor, size: const Size(320, 830), scale: 2);
    await tester.pumpAndSettle();
    final comments = find.byKey(const ValueKey('profile-comments'));
    // At 2x text size the activity section may start beyond the ListView's
    // build cache. Scroll the actual profile viewport until its tile exists.
    final scrollable = find.descendant(
      of: find.byKey(const ValueKey('profile-scroll')),
      matching: find.byType(Scrollable),
    ).first;
    await tester.scrollUntilVisible(comments, 220, scrollable: scrollable);
    await tester.pumpAndSettle();
    expect(comments.hitTestable(), findsOneWidget);
    await tester.tap(comments);
    await tester.pumpAndSettle();
    final card = tester.getRect(find.byType(AnimeWitcherAccountActivityCard).first);
    final anime = tester.getRect(find.text('Sousou no Frieren'));
    final episode = tester.getRect(find.text('الحلقة 11'));
    expect(episode.top, greaterThanOrEqualTo(anime.bottom));
    for (final tag in [anime, episode]) {
      expect(tag.left, greaterThanOrEqualTo(card.left + 14));
      expect(tag.right, lessThanOrEqualTo(card.right - 14));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('favorites rail uses inline View All and catalogue pages past thirty', (tester) async {
    final preview = Completer<AnimeWitcherPublicFavoritesPage>();
    final firstCatalogPage = Completer<AnimeWitcherPublicFavoritesPage>();
    final service = _FixtureProfiles(MemoryStorageService())..shared = true;
    var initialReads = 0;
    service.favoritesOverride = (id, cursor) async {
      if (cursor != null) return _fixtureFavorites(id, cursor);
      initialReads++;
      if (initialReads == 1) return preview.future;
      if (initialReads == 2) return firstCatalogPage.future;
      return _fixtureFavorites(id, null);
    };
    await _mount(tester, service, profileId: _visitor);
    await tester.pump(const Duration(milliseconds: 40));
    final skeleton = find.byKey(const ValueKey('profile-favorites-skeleton'));
    final all = find.byKey(const ValueKey('profile-favorites-view-all'));
    await tester.ensureVisible(skeleton);
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      find.descendant(of: skeleton, matching: find.byType(AnimePosterShimmer)),
      findsWidgets,
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(all, findsNothing);
    preview.complete(_fixtureFavorites(_visitor, null));
    await tester.pumpAndSettle();
    await tester.ensureVisible(all);
    await tester.pumpAndSettle();
    expect(find.text('عرض الكل'), findsOneWidget);
    expect(find.text('عرض المزيد'), findsNothing);
    final heading = tester.getCenter(find.text('المفضلة'));
    final action = tester.getCenter(all);
    expect(action.dx, lessThan(heading.dx));
    expect(action.dy, closeTo(heading.dy, 2));
    expect(service.favoriteQueries, [null]);

    await tester.tap(all);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(CatalogPage), findsOneWidget);
    expect(find.byType(AnimeCatalogShimmer), findsOneWidget);
    expect(service.favoriteQueries, [null, null]);
    firstCatalogPage.complete(_fixtureFavorites(_visitor, null));
    await tester.pumpAndSettle();
    final catalog = find.byKey(const ValueKey('profile-favorites-catalog'));
    int count() => tester.widget<CatalogBody>(catalog).itemCount;
    expect(count(), greaterThanOrEqualTo(12));
    expect(count(), lessThan(50));
    for (var i = 0; i < 8 && count() < 50; i++) {
      final previous = count();
      final grid = tester.widget<GridView>(find.byType(GridView));
      grid.controller!.jumpTo(grid.controller!.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(count(), greaterThan(previous));
    }
    expect(count(), 50);
    expect(service.favoriteQueries.map((cursor) => cursor?.fields['offset']), [
      null, null, 12, 24, 36, 48,
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'C61 actual public favorites retains paging, blocked scroll and privacy wire',
    (tester) async {
      // C61_LISTENER_SCOPE_BEGIN main
      final service = _FixtureProfiles(MemoryStorageService())..shared = true;
      final held = Completer<AnimeWitcherPublicFavoritesPage>();
      final refreshing = Completer<AnimeWitcherPublicFavoritesPage>();
      final requests = <List<String?>>[];
      var firstReads = 0;

      AnimeWitcherPublicFavoritesPage page(
        String prefix,
        int count,
        String? next, {
        int start = 0,
      }) => AnimeWitcherPublicFavoritesPage(
        items: [
          for (var i = start; i < start + count; i++)
            MultimediaItem(
              title: '$prefix ${i + 1}',
              url: 'https://animewitcher.com/watch/c61-$prefix-$i',
              posterUrl: '',
              contentType: MultimediaContentType.anime,
              provider: animeWitcherNativeProviderId,
            ),
        ],
        cursor: next == null ? null : FirestoreDocument(
          id: next,
          path: 'users/$_visitor/fav_anime/$next',
          fields: const {},
        ),
        hasMore: next != null,
      );

      service.favoritesOverride = (id, cursor) async {
        // Record every service entry, including failures. Widget-test
        // guarded assertions are not safe inside deferred UI callbacks.
        requests.add([id, cursor?.id]);
        if (id != _visitor) throw StateError('Unexpected profile ID');
        switch (cursor?.id) {
          case null:
            if (++firstReads == 3) return refreshing.future;
            return switch (firstReads) {
              1 => page('Preview', 1, null),
              2 => page('Favorite', 60, 'c60'),
              4 => page('Retried', 42, 'denied-next'),
              _ => throw StateError('Unexpected first page'),
            };
          case 'c60':
            return held.future;
          case 'c61':
            return page('Sparse', 0, 'c62');
          case 'c62':
            return page('Sparse', 0, 'c63');
          case 'c63':
            return page('Favorite', 20, null, start: 60);
          case 'failed-next':
            throw StateError('fixture append failure');
          case 'denied-next':
            throw const AnimeWitcherAccountException(
              'profile-section-private', 'fixture visibility revoked',
            );
          default:
            throw StateError('Unexpected cursor');
        }
      };

      final catalog = find.byKey(const ValueKey('profile-favorites-catalog'));
      final all = find.byKey(const ValueKey('profile-favorites-view-all'));
      final locked = find.text('خاصة بصاحب الحساب');
      CatalogBody state() => tester.widget<CatalogBody>(catalog);
      Finder within(Finder target) => find.descendant(of: catalog, matching: target);
      Finder card(String title) => within(find.byWidgetPredicate(
        (widget) => widget is MultimediaCard && widget.title == title,
      ));
      ScrollPosition position() => state().scrollController!.position;
      final wire = <Object?>[];

      Future<void> frames([int n = 3]) async {
        for (var i = 0; i < n; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      // All captures use the actual mounted catalogue and its visible row
      // geometry. Shimmer is deliberately reduced-motion in both variants.
      Future<String> pixels() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_canvas));
        return (await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1).timeout(
            const Duration(seconds: 5),
          );
          try {
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            return sha256.convert(bytes.buffer.asUint8List(
              bytes.offsetInBytes, bytes.lengthInBytes,
            )).toString();
          } finally {
            image.dispose();
          }
        }))!;
      }

      Future<void> capture(String phase, {bool grid = true}) async {
        final body = state();
        final visible = within(find.byType(MultimediaCard)).hitTestable();
        final rows = [
          for (final element in visible.evaluate())
            [
              (element.widget as MultimediaCard).title,
              element.widget.key.toString(),
              tester.getRect(find.byWidget(element.widget)).toString(),
            ],
        ];
        if (grid) expect(rows, isNotEmpty, reason: phase);
        final p = grid ? position() : null;
        wire.add([
          phase,
          body.itemCount,
          body.footer.name,
          body.isLoading,
          body.errorMessage,
          p?.pixels,
          p?.maxScrollExtent,
          rows,
          await pixels(),
          [for (final request in requests) List<String?>.of(request)],
        ]);
      }

      Future<void> tail() async {
        final p = position();
        expect(p.maxScrollExtent, greaterThan(600));
        p.jumpTo(p.maxScrollExtent);
        await frames();
      }

      Future<void> sweep(String phase) async {
        final p = position();
        final beforeRequests = requests.length;
        final base = p.maxScrollExtent - 220;
        expect(base, greaterThan(p.minScrollExtent + 10));
        p.jumpTo(base - 4);
        await frames();
        var dispatches = 0;
        void dispatched() => dispatches++;
        p.addListener(dispatched);
        try {
          // Genuine controller/position events within the auto-page edge;
          // not a manual call of the catalogue callback or fake metric.
          for (var i = 0; i < 64; i++) {
            final target = base + i * 2;
            expect(target, isNot(p.pixels));
            p.jumpTo(target);
            await tester.pump(const Duration(milliseconds: 16));
            expect(position(), same(p));
            expect(p.extentAfter, lessThanOrEqualTo(500));
          }
        } finally {
          p.removeListener(dispatched);
        }
        expect(dispatches, greaterThanOrEqualTo(64));
        expect(requests, hasLength(beforeRequests));
        // ignore: avoid_print
        print('C61_FAVORITES_OFFSETS $phase $dispatches');
        await tail();
        await capture(phase);
      }

      await _mount(
        tester, service, profileId: _visitor, reduceAnimationsForWork: true,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(all);
      await tester.pumpAndSettle();
      expect(all.hitTestable(), findsOneWidget);
      expect(requests, [[_visitor, null]]);
      await tester.tap(all);
      await tester.pumpAndSettle();
      expect(state().itemCount, 60);
      expect(state().footer, CatalogFooter.none);
      expect(requests, [[_visitor, null], [_visitor, null]]);
      expect(card('Favorite 1').hitTestable(), findsOneWidget);
      await capture('initial');

      // A normal near-end admission enters an actual held append; its
      // existing rows remain scrollable while subsequent pixels are refused.
      await tail();
      expect(requests.last, [_visitor, 'c60']);
      expect(requests, hasLength(3));
      expect(state().itemCount, 60);
      expect(state().footer, CatalogFooter.loading);
      await sweep('held');
      held.complete(page('Sparse', 0, 'c61'));

      // Complete three empty cursor pages. Layout/metrics and the direct
      // success fill may advance a short tail; an explicit real scroll is
      // also still admissible when rows are present. Stop only at the
      // original three-page sparse continuation boundary.
      for (var i = 0; i < 8 && state().footer != CatalogFooter.continuation; i++) {
        await tester.pumpAndSettle();
        if (state().footer != CatalogFooter.continuation) await tail();
      }
      await tester.pumpAndSettle();
      expect(state().itemCount, 60);
      expect(state().footer, CatalogFooter.continuation);
      expect(requests, [
        [_visitor, null], [_visitor, null], [_visitor, 'c60'],
        [_visitor, 'c61'], [_visitor, 'c62'],
      ]);
      await sweep('sparse');
      final continueButton = within(find.byWidgetPredicate(
        (widget) => widget is IconButton &&
            widget.icon is Icon &&
            (widget.icon as Icon).icon == Icons.more_horiz_rounded,
      ));
      expect(continueButton.hitTestable(), findsOneWidget);
      await tester.tap(continueButton.hitTestable());
      await tester.pumpAndSettle();
      expect(state().itemCount, 80);
      expect(state().footer, CatalogFooter.none);
      expect(requests.last, [_visitor, 'c63']);
      expect(requests, hasLength(6));
      await sweep('exhausted');
      position().jumpTo(0);
      await tester.pumpAndSettle();
      expect(card('Favorite 1').hitTestable(), findsOneWidget);
      await capture('exhausted-top');

      // Invoke the mounted indicator's public refresh handler directly:
      // explicit demand must rearm paging independently of the parked
      // subscriber. The shared mouse-pull gesture has its own widget test.
      final refresh = within(find.byType(RefreshIndicator));
      expect(refresh, findsOneWidget);
      final refreshController = state().scrollController!;
      final refreshCompletion = tester.widget<RefreshIndicator>(refresh)
          .onRefresh();
      expect(requests, hasLength(7), reason: 'Refresh requests: $requests');
      expect(requests.last, [_visitor, null]);
      // Model an asynchronous reset: let the old grid detach and queued
      // metrics callbacks drain while the actual request is still held.
      await frames();
      expect(requests, hasLength(7));
      expect(state().itemCount, 0);
      expect(state().isLoading, isTrue, reason: 'Error: ${state().errorMessage}');
      expect(within(find.byType(AnimeCatalogShimmer)), findsOneWidget);
      expect(refreshController.hasClients, isFalse);
      refreshing.complete(page('Refreshed', 40, 'failed-next'));
      await refreshCompletion;
      await tester.pumpAndSettle();
      expect(state().itemCount, 40);
      expect(requests.last, [_visitor, null]);
      expect(requests, hasLength(7));
      expect(card('Refreshed 1').hitTestable(), findsOneWidget);
      expect(card('Favorite 1'), findsNothing);
      await capture('refresh-rearmed');
      await tail();
      await tester.pumpAndSettle();
      expect(requests.last, [_visitor, 'failed-next']);
      expect(requests, hasLength(8));
      expect(state().itemCount, 0);
      expect(state().errorMessage, 'تعذر تحميل المفضلة');
      expect(within(find.byType(MultimediaCard)), findsNothing);
      await capture('failed', grid: false);

      final retry = within(find.ancestor(
        of: find.text('إعادة المحاولة'),
        matching: find.byWidgetPredicate((widget) => widget is FilledButton),
      ));
      expect(retry.hitTestable(), findsOneWidget);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(state().itemCount, 42);
      expect(card('Retried 1').hitTestable(), findsOneWidget);
      expect(requests.last, [_visitor, null]);
      expect(requests, hasLength(9));
      await capture('retry-rearmed');

      // The next authoritative page denies visibility. Existing failure
      // logic must drop the catalogue immediately AND the retained preview.
      await tail();
      await tester.pumpAndSettle();
      expect(requests.last, [_visitor, 'denied-next']);
      expect(requests, hasLength(10));
      expect(state().itemCount, 0);
      expect(state().onRefresh, isNull);
      expect(within(locked), findsOneWidget);
      expect(within(find.byType(MultimediaCard)), findsNothing);
      await capture('denied', grid: false);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(catalog, findsNothing);
      expect(requests, hasLength(10));
      expect(find.byWidgetPredicate(
        (widget) => widget is MultimediaCard && widget.title == 'Preview 1',
      ), findsNothing);
      final privateTile = find.ancestor(
        of: find.text('المفضلة'), matching: find.byType(ListTile),
      );
      expect(privateTile, findsOneWidget);
      await tester.ensureVisible(privateTile);
      await tester.pumpAndSettle();
      expect(find.descendant(of: privateTile, matching: locked), findsOneWidget);
      expect(all, findsNothing);
      wire.add(['preview-denied', await pixels(), requests]);
      expect(tester.takeException(), isNull);
      // ignore: avoid_print
      print('C61_FAVORITES_WIRE ${wire.length} '
          '${sha256.convert(utf8.encode(jsonEncode(wire)))}');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      // C61_LISTENER_SCOPE_END main
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'C61 actual public favorites retires a held owner and disposes an active owner',
    (tester) async {
      // C61_LISTENER_SCOPE_BEGIN owner
      final held = Completer<AnimeWitcherPublicFavoritesPage>();
      final account = _FixtureAccount();
      final service = _FixtureProfiles(MemoryStorageService())..shared = true;
      var replacement = false;
      var oldFirstReads = 0;
      final requests = <List<Object?>>[];
      AnimeWitcherPublicFavoritesPage page(
        String prefix, int count, String? next,
      ) => AnimeWitcherPublicFavoritesPage(
        items: [
          for (var i = 0; i < count; i++)
            MultimediaItem(
              title: '$prefix ${i + 1}',
              url: 'https://animewitcher.com/watch/c61-owner-$prefix-$i',
              posterUrl: '',
              contentType: MultimediaContentType.anime,
              provider: animeWitcherNativeProviderId,
            ),
        ],
        cursor: next == null ? null : FirestoreDocument(
          id: next,
          path: 'users/$_visitor/fav_anime/$next',
          fields: const {},
        ),
        hasMore: next != null,
      );

      service.favoritesOverride = (id, cursor) async {
        expect(id, _visitor);
        requests.add([replacement, id, cursor?.id]);
        if (replacement) {
          expect(cursor, isNull);
          return page('Replacement', 40, 'replacement-open');
        }
        if (cursor == null) {
          return switch (++oldFirstReads) {
            1 => page('OldPreview', 1, null),
            2 => page('OldCatalog', 48, 'held-old'),
            _ => throw StateError('Unexpected old first read'),
          };
        }
        expect(cursor.id, 'held-old');
        return held.future;
      };

      final all = find.byKey(const ValueKey('profile-favorites-view-all'));
      final catalog = find.byKey(const ValueKey('profile-favorites-catalog'));
      CatalogBody body() => tester.widget<CatalogBody>(catalog);
      Finder card(String title) => find.descendant(
        of: catalog,
        matching: find.byWidgetPredicate(
          (widget) => widget is MultimediaCard && widget.title == title,
        ),
      );
      await _mount(
        tester, service, profileId: _visitor, account: account,
        reduceAnimationsForWork: true,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(all);
      await tester.pumpAndSettle();
      expect(all.hitTestable(), findsOneWidget);
      await tester.tap(all);
      await tester.pumpAndSettle();
      expect(body().itemCount, 48);
      final old = body().scrollController!;
      expect(old.hasClients, isTrue);
      old.jumpTo(old.position.maxScrollExtent);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(body().footer, CatalogFooter.loading);
      expect(requests, [
        [false, _visitor, null], [false, _visitor, null],
        [false, _visitor, 'held-old'],
      ]);

      // Same public document, different verified viewer UID: the real outer
      // key must retire the old parked state, not reuse its held cursor.
      replacement = true;
      account.switchTo(_profile.copyWith(uid: 'c61-other-auth'));
      await tester.pumpAndSettle();
      expect(body().itemCount, 40);
      final fresh = body().scrollController!;
      expect(fresh, isNot(same(old)));
      expect(old.hasClients, isFalse);
      expect(fresh.hasClients, isTrue);
      expect(card('Replacement 1').hitTestable(), findsOneWidget);
      expect(card('OldCatalog 1'), findsNothing);
      expect(requests.skip(3), isNotEmpty);
      expect(requests.skip(3).every(
        (request) => request[0] == true && request[2] == null,
      ), isTrue);
      final afterOwnerChange = requests.length;
      final before = await _activityPagePixels(tester);
      final firstRect = tester.getRect(card('Replacement 1'));

      held.complete(page('Retired', 12, 'retired-next'));
      await tester.pumpAndSettle();
      expect(body().scrollController, same(fresh));
      expect(body().itemCount, 40);
      expect(body().footer, CatalogFooter.none);
      expect(requests, hasLength(afterOwnerChange));
      expect(card('Retired 1'), findsNothing);
      expect(card('Replacement 1').hitTestable(), findsOneWidget);
      expect(tester.getRect(card('Replacement 1')), firstRect);
      final after = await _activityPagePixels(tester);
      expect(after, before);

      // Dispose while the replacement's next cursor is still admissible.
      // No old/retired or unrequested continuation may be read.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(fresh.hasClients, isFalse);
      expect(requests, hasLength(afterOwnerChange));
      expect(tester.takeException(), isNull);
      // C61_LISTENER_SCOPE_END owner
      // ignore: avoid_print
      print('C61_FAVORITES_OWNER ${requests.length} '
          '${sha256.convert(utf8.encode(jsonEncode([requests, before, after, firstRect.toString()])))}');
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets('viewer change clears held favorites catalogue pages', (tester) async {
    final held = Completer<AnimeWitcherPublicFavoritesPage>();
    final service = _FixtureProfiles(MemoryStorageService())..shared = true;
    final account = _FixtureAccount();
    var reads = 0;
    service.favoritesOverride = (id, cursor) async {
      if (++reads == 1) return _fixtureFavorites(id, cursor, total: 1);
      return held.future;
    };
    await _mount(tester, service, profileId: _visitor, account: account);
    await tester.pumpAndSettle();
    final all = find.byKey(const ValueKey('profile-favorites-view-all'));
    await tester.ensureVisible(all);
    await tester.pumpAndSettle();
    await tester.tap(all);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AnimeCatalogShimmer), findsOneWidget);
    service.favoritesOverride = (_, _) async =>
        const AnimeWitcherPublicFavoritesPage(
          items: [],
          cursor: null,
          hasMore: false,
        );
    account.switchTo(_profile.copyWith(uid: 'other-auth', documentId: 'other-profile'));
    await tester.pumpAndSettle();
    held.complete(_fixtureFavorites(_visitor, null, total: 1));
    await tester.pumpAndSettle();
    expect(find.byType(CatalogPage), findsOneWidget);
    expect(find.text('لا توجد أعمال في المفضلة'), findsOneWidget);
    expect(find.text('عمل رقم 1'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a denied next page removes prior favorites instead of retaining them', (tester) async {
    final service = _FixtureProfiles(MemoryStorageService())
      ..shared = true
      ..privateOnNextPage = true;
    await _mount(tester, service, profileId: _visitor);
    await tester.pumpAndSettle();
    final favoriteCard = find.byWidgetPredicate(
      (widget) => widget is MultimediaCard && widget.title == 'عمل مشترك',
    );
    expect(favoriteCard, findsOneWidget);
    final all = find.byKey(const ValueKey('profile-favorites-view-all'));
    await tester.ensureVisible(all);
    await tester.pumpAndSettle();
    expect(all.hitTestable(), findsOneWidget);
    expect(find.text('عرض المزيد'), findsNothing);
    await tester.tap(all);
    await tester.pumpAndSettle();
    expect(find.byType(CatalogPage), findsOneWidget);
    expect(service.favoriteQueries, hasLength(3));
    expect(favoriteCard, findsNothing);
    expect(find.text('خاصة بصاحب الحساب'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(service.favoriteQueries, hasLength(3));
    final lockedFavorites = find.ancestor(
      of: find.text('المفضلة'),
      matching: find.byType(ListTile),
    );
    expect(lockedFavorites, findsOneWidget);
    await tester.ensureVisible(lockedFavorites);
    await tester.pumpAndSettle();
    expect(favoriteCard, findsNothing);
    expect(find.text('عمل مشترك'), findsNothing);
    expect(
      find.descendant(
        of: lockedFavorites,
        matching: find.text('خاصة بصاحب الحساب'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('switching the viewer discards a held activity response', (tester) async {
    final held = Completer<AnimeWitcherPublicActivityPage>();
    final service = _FixtureProfiles(MemoryStorageService())
      ..shared = true
      ..activityOverride = () => held.future;
    final account = _FixtureAccount();
    await _mount(tester, service, profileId: _visitor, account: account);
    await tester.pumpAndSettle();
    final reviews = find.byKey(const ValueKey('profile-reviews'));
    await tester.ensureVisible(reviews);
    await tester.pumpAndSettle();
    expect(reviews.hitTestable(), findsOneWidget);
    await tester.tap(reviews);
    // Start the pushed route on its first frame, then finish the iOS page
    // transition. pumpAndSettle cannot be used with a live held shimmer.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(service.activityQueries, [AnimeWitcherSocialKind.reviews]);
    final loading = find.byType(CommentListSkeleton);
    expect(loading, findsOneWidget);
    final skeleton = tester.widget<CommentListSkeleton>(loading);
    expect(skeleton.topInset, closeTo(tester.getRect(find.byType(AppPageAppBar)).bottom, 1));

    service.activityOverride = () async => const AnimeWitcherPublicActivityPage(
      items: [],
      cursor: null,
      hasMore: false,
    );
    account.switchTo(_profile.copyWith(uid: 'other-auth', documentId: 'other-profile'));
    await tester.pumpAndSettle();
    held.complete(
      const AnimeWitcherPublicActivityPage(
        items: [
          AnimeWitcherComment(
            id: 'stale',
            path: 'anime_list/show/reviews/stale',
            text: 'must-not-leak',
            userId: _visitor,
            userName: 'Visitor',
            likes: 0,
            replies: 0,
            spoiler: false,
          ),
        ],
        cursor: null,
        hasMore: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(service.activityQueries, hasLength(2));
    expect(find.text('must-not-leak'), findsNothing);
    expect(find.text('لا توجد مراجعات منشورة'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('requests retry on demand and the profile fits enlarged Arabic', (tester) async {
    final service = _FixtureProfiles(MemoryStorageService())..missing = true;
    await _mount(
      tester, service, profileId: _visitor, size: const Size(320, 830), scale: 2,
    );
    await tester.pumpAndSettle();
    expect(find.text('الملف الشخصي غير متاح'), findsOneWidget);
    service.missing = false;
    await tester.tap(find.text('حاول مجددًا'));
    await tester.pumpAndSettle();
    expect(find.text('نـيزوكو'), findsOneWidget);
    expect(service.queries, [_visitor, _visitor]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('capture actual Arabic favorites loading, rail and View All', (tester) async {
    final directory = Directory(capturePath!)..createSync(recursive: true);
    final posters = (await tester.runAsync(_cacheFavoriteCapturePosters))!;
    addTearDown(posters.dispose);
    final pending = Completer<AnimeWitcherPublicFavoritesPage>();
    final service = _FixtureProfiles(MemoryStorageService())..shared = true;
    service.favoritesOverride = (id, cursor) => pending.future;
    await _mount(tester, service, profileId: _visitor);
    await tester.pump(const Duration(milliseconds: 60));
    final skeleton = find.byKey(const ValueKey('profile-favorites-skeleton'));
    await tester.ensureVisible(skeleton);
    await tester.pump(const Duration(milliseconds: 180));
    expect(tester.getRect(skeleton).overlaps(Offset.zero & tester.view.physicalSize), isTrue);
    await _capture(tester, directory, '07-profile-favorites-loading.png');

    service.favoritesOverride = (id, cursor) async =>
        _fixtureFavorites(id, cursor, total: 16, posterUrls: posters.urls);
    pending.complete(
      _fixtureFavorites(_visitor, null, total: 16, posterUrls: posters.urls),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final all = find.byKey(const ValueKey('profile-favorites-view-all'));
    await tester.ensureVisible(all);
    await tester.pump(const Duration(milliseconds: 300));
    expect(all.hitTestable(), findsOneWidget);
    await _waitForFavoriteCapturePosters(tester, minimum: 3);
    await _capture(tester, directory, '08-profile-favorites-rail.png');
    await tester.tap(all);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(CatalogPage), findsOneWidget);
    await _waitForFavoriteCapturePosters(tester, minimum: 6);
    await _capture(tester, directory, '09-profile-favorites-view-all.png');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: capturePath == null);

  testWidgets('capture actual Arabic Flutter social profile screens', (tester) async {
    final directory = Directory(capturePath!)..createSync(recursive: true);
    final art = (await tester.runAsync(() async => <String, Uint8List>{
      '/cover.png': await _fixtureCover(),
      '/avatar.png': await _fixtureAvatar(),
    }))!;
    final previousImages = debugNetworkImageHttpClientProvider;
    debugNetworkImageHttpClientProvider = () => _FixtureImages(art);
    addTearDown(() {
      debugNetworkImageHttpClientProvider = previousImages;
      imageCache
        ..clear()
        ..clearLiveImages();
    });

    final visitor = _FixtureProfiles(MemoryStorageService())..fixtureArtwork = true;
    await _mount(tester, visitor, profileId: _visitor);
    await _settleImages(tester);
    expect(find.text('نـيزوكو'), findsOneWidget);
    expect(find.text('4188'), findsOneWidget);
    await _capture(tester, directory, '03-public-profile-private-lists.png');

    final own = _FixtureProfiles(MemoryStorageService())..fixtureArtwork = true;
    await _mount(tester, own);
    await _settleImages(tester);
    expect(find.text('كـايتو'), findsOneWidget);
    await _capture(tester, directory, '01-my-profile.png');
    await tester.tap(find.byKey(_menu));
    await tester.pumpAndSettle();
    await _capture(tester, directory, '02-my-profile-menu.png');

    final shared = _FixtureProfiles(MemoryStorageService())
      ..fixtureArtwork = true
      ..shared = true;
    await _mount(tester, shared, profileId: _visitor);
    await _settleImages(tester);
    // Seed the app's actual avatar provider cache from the synthetic PNG.
    // The production card still uses avatarImage; no network is involved.
    final context = tester.element(find.byType(AnimeWitcherProfileScreen));
    final provider = avatarImage(context, _avatarUrl, radius: 20)!;
    final key = await provider.obtainKey(createLocalImageConfiguration(context));
    final avatar = (await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(art['/avatar.png']!);
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    }))!;
    imageCache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(Future.value(ImageInfo(image: avatar))),
    );
    await tester.pumpAndSettle();
    final comments = find.byKey(const ValueKey('profile-comments'));
    final reviews = find.byKey(const ValueKey('profile-reviews'));
    await tester.ensureVisible(comments);
    await tester.pumpAndSettle();
    expect(comments.hitTestable(), findsOneWidget);
    expect(reviews.hitTestable(), findsOneWidget);
    await _capture(tester, directory, '05-public-profile-activity.png');
    await tester.ensureVisible(reviews);
    await tester.pumpAndSettle();
    expect(reviews.hitTestable(), findsOneWidget);
    await tester.tap(reviews);
    await tester.pumpAndSettle();
    await _capture(tester, directory, '04-public-profile-reviews.png');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.ensureVisible(comments);
    await tester.pumpAndSettle();
    await tester.tap(comments.hitTestable());
    await tester.pumpAndSettle();
    await _capture(tester, directory, '06-public-profile-comments.png');
    expect(tester.takeException(), isNull);
  }, skip: capturePath == null);
}

Future<void> _settleImages(WidgetTester tester) async {
  await tester.pumpAndSettle();
  // Codec callbacks happen outside the widget tester's fake clock.
  for (var i = 0; i < 30; i++) {
    if (imageCache.pendingImageCount == 0) break;
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
  await tester.pumpAndSettle();
  expect(imageCache.pendingImageCount, 0);
}

Future<void> _capture(WidgetTester tester, Directory directory, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_canvas));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await File('${directory.path}/$name').writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}

class _FixtureImages extends Fake implements HttpClient {
  _FixtureImages(this.bytes);

  final Map<String, Uint8List> bytes;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _ImageRequest(
    url.host == 'profile.test' ? bytes[url.path] : null,
  );
}

class _ImageRequest extends Fake implements HttpClientRequest {
  _ImageRequest(this.bytes);
  final Uint8List? bytes;

  @override
  Future<HttpClientResponse> close() async => _ImageResponse(bytes);
}

class _ImageResponse extends Stream<List<int>> implements HttpClientResponse {
  _ImageResponse(this.bytes);

  final Uint8List? bytes;

  @override
  int get statusCode => bytes == null ? HttpStatus.notFound : HttpStatus.ok;

  @override
  int get contentLength => bytes?.length ?? 0;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(bytes ?? const []).listen(
    onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Original synthetic art for the fixture, not a production user's photos.
Future<Uint8List> _fixtureCover() => _drawImage(1100, 440, (canvas, rect) {
  canvas.drawRect(
    rect,
    Paint()..shader = const LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xff121a35), Color(0xff2d4265), Color(0xff697999)],
    ).createShader(rect),
  );
  canvas.drawCircle(const Offset(300, 129), 50, Paint()..color = const Color(0xffe8cec2));
  for (var i = 0; i < 50; i++) {
    canvas.drawCircle(
      Offset((i * 107 % 1100).toDouble(), (i * 71 % 216).toDouble()),
      i.isEven ? 1.5 : 1,
      Paint()..color = const Color(0xffe7e8ff).withValues(alpha: 0.50),
    );
  }
  final bands = [
    (const Color(0xff4a6285), [259.0, 184.0, 228.0, 113.0, 251.0, 183.0, 258.0, 154.0, 214.0, 163.0, 241.0]),
    (const Color(0xff263c59), [284.0, 240.0, 290.0, 258.0, 310.0, 222.0, 285.0, 193.0, 256.0, 227.0, 256.0]),
    (const Color(0xff182a41), [324.0, 296.0, 340.0, 288.0, 345.0, 299.0, 320.0, 290.0, 317.0, 261.0, 277.0]),
    (const Color(0xff121f33), [400.0, 359.0, 351.0, 375.0, 356.0, 332.0, 361.0, 330.0, 363.0, 312.0, 355.0]),
  ];
  for (final (color, skyline) in bands) {
    final path = Path()..moveTo(0, skyline.first);
    for (var i = 1; i < skyline.length; i++) {
      path.lineTo(i * 110.0, skyline[i]);
    }
    path
      ..lineTo(rect.right, rect.bottom)
      ..lineTo(0, rect.bottom)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }
});

Future<Uint8List> _fixtureAvatar() => _drawImage(192, 192, (canvas, rect) {
  canvas.drawRect(
    rect,
    Paint()..shader = const LinearGradient(
      colors: [Color(0xff3f5b78), Color(0xff243952)],
    ).createShader(rect),
  );
  canvas.drawCircle(const Offset(94, 86), 62, Paint()..color = const Color(0xff8ca5b4));
  final cloak = Path()
    ..moveTo(14, 192)
    ..quadraticBezierTo(22, 142, 64, 131)
    ..quadraticBezierTo(77, 129, 76, 114)
    ..quadraticBezierTo(59, 100, 56, 79)
    ..quadraticBezierTo(56, 37, 95, 37)
    ..quadraticBezierTo(134, 36, 142, 78)
    ..quadraticBezierTo(137, 92, 124, 111)
    ..lineTo(115, 130)
    ..quadraticBezierTo(166, 138, 178, 192)
    ..close();
  canvas.drawPath(cloak, Paint()..color = const Color(0xff152236));
  final face = Path()
    ..moveTo(76, 80)
    ..quadraticBezierTo(94, 82, 118, 64)
    ..quadraticBezierTo(123, 89, 119, 98)
    ..quadraticBezierTo(110, 118, 98, 122)
    ..quadraticBezierTo(81, 111, 76, 80)
    ..close();
  canvas.drawPath(face, Paint()..color = const Color(0xffe1bdaa));
  canvas.drawLine(
    const Offset(101, 89),
    const Offset(114, 87),
    Paint()
      ..color = const Color(0xff1f354a)
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round,
  );
});

Future<Uint8List> _drawImage(int width, int height, void Function(Canvas, Rect) paint) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  paint(canvas, Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()));
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

class _FavoriteCapturePaths extends PathProviderPlatform {
  _FavoriteCapturePaths(this.root);

  final String root;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

typedef _FavoriteCapturePosters = ({
  List<String> urls,
  Future<void> Function() dispose,
});

const _favoriteArtPrefix = 'https://favorites-fixture.invalid/poster-';

Future<_FavoriteCapturePosters> _cacheFavoriteCapturePosters() async {
  final directory = await Directory.systemTemp.createTemp('profile-posters-');
  final previousPaths = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _FavoriteCapturePaths(directory.path);
  Future<void> dispose() async {
    imageCache
      ..clear()
      ..clearLiveImages();
    await posterCacheManager.dispose();
    PathProviderPlatform.instance = previousPaths;
    await directory.delete(recursive: true);
  }

  try {
    // Same local cache initialization as the instant-Details capture. Only
    // mock URLs backed by the repository's existing artwork are ever shown.
    await posterCacheManager.config.repo.open();
    await posterCacheManager.config.repo.close();
    await posterCacheManager.config.fileSystem.createFile('initialization');
    final codec = await ui.instantiateImageCodec(
      await File('assets/images/anime4k_sample.jpg').readAsBytes(),
    );
    final source = (await codec.getNextFrame()).image;
    final urls = <String>[];
    try {
      for (var i = 0; i < 3; i++) {
        final width = source.height * (2 / 3);
        final crop = Rect.fromLTWH(
          (source.width - width) * i / 2,
          0,
          width,
          source.height.toDouble(),
        );
        final bytes = await _drawImage(360, 540, (canvas, rect) {
          canvas.drawImageRect(
            source,
            crop,
            rect,
            Paint()..filterQuality = FilterQuality.high,
          );
        });
        final url = '$_favoriteArtPrefix$i.png';
        urls.add(url);
        await posterCacheManager.putFile(
          url,
          bytes,
          fileExtension: 'png',
          maxAge: const Duration(hours: 1),
        );
      }
    } finally {
      source.dispose();
      codec.dispose();
    }
    return (urls: urls, dispose: dispose);
  } catch (_) {
    await dispose();
    rethrow;
  }
}

Future<void> _waitForFavoriteCapturePosters(
  WidgetTester tester, {
  required int minimum,
}) async {
  final decoded = find.byElementPredicate((element) {
    final widget = element.widget;
    return widget is RawImage &&
        widget.image != null &&
        (element.findAncestorWidgetOfExactType<FallbackPosterImage>()
                ?.imageUrl
                .startsWith(_favoriteArtPrefix) ??
            false);
  });
  for (var i = 0; i < 160; i++) {
    if (decoded.evaluate().length >= minimum &&
        imageCache.pendingImageCount == 0) {
      break;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 25));
  }
  expect(decoded.evaluate().length, greaterThanOrEqualTo(minimum));
  await tester.pump(const Duration(milliseconds: 200));
  expect(decoded.evaluate().length, greaterThanOrEqualTo(minimum));
}
