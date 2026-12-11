import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/features/details/presentation/adult_content_warning.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_ratings_row.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_rating_actions.dart';
import 'package:animewitcher/features/details/presentation/details_ratings.dart';
import 'package:animewitcher/features/details/presentation/widgets/scale_rating_bar.dart';
import 'package:animewitcher/features/details/presentation/widgets/premium_details_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/test_fonts.dart';
import '../../../support/debug_shots.dart';

class _FakeAccountService extends AnimeWitcherAccountService {
  _FakeAccountService({this.signedIn = false, this.userRating})
    : super(
        storage: StorageService(),
        secureStorage: SecureTokenStorage(StorageService()),
      );

  final bool signedIn;
  int? userRating;
  final bool reviewsClosedLive = false;
  final List<String> writes = <String>[];
  final List<String> deletes = <String>[];
  final List<String> reads = <String>[];
  final List<String> reviewChecks = <String>[];

  @override
  bool get isSignedIn => signedIn;

  @override
  AnimeWitcherAccountSnapshot get snapshot => AnimeWitcherAccountSnapshot(
    profile: signedIn
        ? const AnimeWitcherProfile(
            documentId: 'user-doc',
            uid: 'uid-1',
            signInMethod: AnimeWitcherSignInMethod.email,
            userName: 'Me',
          )
        : null,
  );

  @override
  Future<int?> loadAnimeUserRating(String animeId) async {
    reads.add(animeId);
    return userRating;
  }

  @override
  Future<int?> saveAnimeUserRating(String animeId, int rate) async {
    writes.add('$animeId:$rate');
    userRating = rate;
    return rate;
  }

  @override
  Future<void> clearAnimeUserRating(String animeId) async {
    deletes.add(animeId);
    userRating = null;
  }

  @override
  Future<bool> isAnimeReviewsClosed(String animeId) async {
    reviewChecks.add(animeId);
    return reviewsClosedLive;
  }

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    return const AnimeWitcherCommentPage(
      items: <AnimeWitcherComment>[],
      cursor: null,
      hasMore: false,
    );
  }
}

class _ReviewOverlayAccount extends _FakeAccountService {
  _ReviewOverlayAccount() : super(signedIn: true);

  final permissions = <Completer<bool>>[];
  int loadedLists = 0;

  @override
  Future<bool> isAnimeReviewsClosed(String animeId) {
    reviewChecks.add(animeId);
    final gate = Completer<bool>();
    permissions.add(gate);
    return gate.future;
  }

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) {
    loadedLists++;
    return super.loadComments(target, sort: sort, cursor: cursor, limit: limit);
  }
}

class _DeferredRating extends _FakeAccountService {
  _DeferredRating() : super(signedIn: true);

  final readGates = <String, Completer<int?>>{};
  final reviewsGate = Completer<bool>();

  @override
  Future<int?> loadAnimeUserRating(String animeId) {
    reads.add(animeId);
    return readGates.putIfAbsent(animeId, Completer<int?>.new).future;
  }

  @override
  Future<bool> isAnimeReviewsClosed(String animeId) {
    reviewChecks.add(animeId);
    return reviewsGate.future;
  }
}

MultimediaItem _otherRatingTitle() => _item(syncData: _ratedSync()).copyWith(
  title: 'العنوان الثاني',
  url: 'https://animewitcher.com/anime/next-anime',
);

class _FixedAccountController extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async {
    return ref.read(animeWitcherAccountServiceProvider).snapshot;
  }
}

MultimediaItem _item({
  String? provider,
  List<String>? tags,
  String? contentRating,
  Map<String, String>? syncData,
  NextAiring? nextAiring,
  ShowStatus status = ShowStatus.ongoing,
  String? imdbId,
}) {
  return MultimediaItem(
    title: 'تجريبي',
    url: 'https://animewitcher.com/anime/test-anime',
    posterUrl: '',
    provider: provider,
    tags: tags,
    contentRating: contentRating,
    syncData: syncData,
    nextAiring: nextAiring,
    status: status,
    imdbId: imdbId,
    description: 'قصة الأنمي تظهر هنا مع الوسوم.',
  );
}

int _unixSecondsFromNow(Duration remaining) {
  return DateTime.now().toUtc().add(remaining).millisecondsSinceEpoch ~/ 1000;
}

Widget _storyCard() {
  return const DecoratedBox(
    key: ValueKey('story-card'),
    decoration: BoxDecoration(
      color: Color(0x8C2A2A32),
      borderRadius: BorderRadius.all(Radius.circular(16)),
    ),
    child: Padding(
      padding: EdgeInsets.fromLTRB(16, 15, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'قصة',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          SizedBox(height: 8),
          Text('وصف الأنمي يظهر في بطاقة القصة.'),
        ],
      ),
    ),
  );
}

Widget _app({
  required Widget child,
  required _FakeAccountService service,
  String? fontFamily,
  Key? boundaryKey,
}) {
  final content = ProviderScope(
    overrides: [
      animeWitcherAccountServiceProvider.overrideWithValue(service),
      animeWitcherAccountControllerProvider.overrideWith(
        _FixedAccountController.new,
      ),
    ],
    child: MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        brightness: Brightness.dark,
        fontFamily: fontFamily,
        scaffoldBackgroundColor: const Color(0xFF111111),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFEEC60A),
          surface: Color(0xFF111111),
          onSurface: Color(0xFFE5E7EB),
          onSurfaceVariant: Color(0xFFB0B0B0),
        ),
      ),
      home: Scaffold(
        backgroundColor: const Color(0xFF111111),
        body: Directionality(
          textDirection: TextDirection.rtl,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
            child: child,
          ),
        ),
      ),
    ),
  );
  if (boundaryKey == null) return content;
  return RepaintBoundary(key: boundaryKey, child: content);
}

Future<void> _pumpStack(
  WidgetTester tester, {
  required MultimediaItem item,
  _FakeAccountService? service,
  bool showCountdown = true,
  bool showRatingsSummary = true,
  Key? boundaryKey,
  String? fontFamily,
}) {
  return tester.pumpWidget(
    _app(
      service: service ?? _FakeAccountService(),
      fontFamily: fontFamily,
      boundaryKey: boundaryKey,
      child: DetailsCountdownAndStory(
        item: item,
        showCountdown: showCountdown,
        showRatingsSummary: showRatingsSummary,
        storyCard: _storyCard(),
      ),
    ),
  );
}

Map<String, String> _ratedSync({
  String score = '9.1',
  String? scoreCount,
  String mal = '8.73',
  String users = '668508',
  String malId = '20',
  bool reviewsClosed = false,
  String? state,
}) {
  return <String, String>{
    'awScore': score,
    if (scoreCount != null) 'awScoreCount': scoreCount,
    'awMalScore': mal,
    'awMalScoringUsers': users,
    'malId': malId,
    if (reviewsClosed) 'awReviewsClosed': 'true',
    if (state != null) 'awState': state,
  };
}

void main() {
  Future<void> coverRatings(WidgetTester t) async {
    final navigator = t.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(body: Text('صفحة أخرى تغطي التقييم')),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets(
    'C460 late review permission cannot steal focus from a covering route',
    (t) async {
      final service = _ReviewOverlayAccount();
      await t.pumpWidget(
        _app(
          service: service,
          child: DetailsRatingsRow(
            item: _item(syncData: _ratedSync()),
            showSummary: false,
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(kDetailsRatingsReviewsButtonKey));
      await t.pump();
      expect(service.reviewChecks, ['test-anime']);
      await coverRatings(t);
      service.permissions.single.complete(false);
      await t.pumpAndSettle();
      expect(find.text('صفحة أخرى تغطي التقييم').hitTestable(), findsOneWidget);
      expect(find.byType(AnimeWitcherCommentsScreen), findsNothing);
      expect(service.loadedLists, 0);
    },
  );

  testWidgets(
    'C461 failed permission lookup cannot open reviews over the next route',
    (t) async {
      final service = _ReviewOverlayAccount();
      await t.pumpWidget(
        _app(
          service: service,
          child: DetailsRatingsRow(
            item: _item(syncData: _ratedSync()),
            showSummary: false,
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(kDetailsRatingsReviewsButtonKey));
      await t.pump();
      await coverRatings(t);
      service.permissions.single.completeError(
        StateError('fixture review permission failure'),
      );
      await t.pumpAndSettle();
      expect(find.byType(AnimeWitcherCommentsScreen), findsNothing);
      expect(find.text('صفحة أخرى تغطي التقييم').hitTestable(), findsOneWidget);
    },
  );

  testWidgets('C462 repeated review activation only opens one real thread', (
    t,
  ) async {
    final service = _ReviewOverlayAccount();
    await t.pumpWidget(
      _app(
        service: service,
        child: DetailsRatingsRow(
          item: _item(syncData: _ratedSync()),
          showSummary: false,
        ),
      ),
    );
    await t.pumpAndSettle();
    final reviews = find.byKey(kDetailsRatingsReviewsButtonKey);
    await t.tap(reviews);
    await t.pump();
    await t.tap(reviews);
    await t.pump();
    expect(service.permissions, hasLength(1));
    service.permissions.single.complete(false);
    await t.pumpAndSettle();
    expect(find.byType(AnimeWitcherCommentsScreen), findsOneWidget);
    expect(service.loadedLists, 1);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(reviews.hitTestable(), findsOneWidget);
  });

  testWidgets(
    'C463 returning to the rating surface allows one new review request',
    (t) async {
      final service = _ReviewOverlayAccount();
      await t.pumpWidget(
        _app(
          service: service,
          child: DetailsRatingsRow(
            item: _item(syncData: _ratedSync()),
            showSummary: false,
          ),
        ),
      );
      await t.pumpAndSettle();
      final reviews = find.byKey(kDetailsRatingsReviewsButtonKey);
      await t.tap(reviews);
      await t.pump();
      await coverRatings(t);
      service.permissions.single.complete(false);
      await t.pumpAndSettle();
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(reviews.hitTestable(), findsOneWidget);
      await t.tap(reviews);
      await t.pump();
      expect(service.permissions, hasLength(2));
      service.permissions.last.complete(false);
      await t.pumpAndSettle();
      expect(find.byType(AnimeWitcherCommentsScreen), findsOneWidget);
      expect(service.loadedLists, 1);
    },
  );

  testWidgets(
    'C464 permission failure still applies the current title local review policy',
    (t) async {
      final service = _ReviewOverlayAccount();
      await t.pumpWidget(
        _app(
          service: service,
          child: DetailsRatingsRow(
            item: _item(syncData: _ratedSync()),
            showSummary: false,
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(kDetailsRatingsReviewsButtonKey));
      await t.pump();
      service.permissions.single.completeError(
        StateError('fixture permission failure'),
      );
      await t.pumpAndSettle();
      expect(find.byType(AnimeWitcherCommentsScreen), findsOneWidget);
      expect(service.loadedLists, 1);
    },
  );

  testWidgets(
    'C465 a pending closed response is never toasted on another screen',
    (t) async {
      final service = _ReviewOverlayAccount();
      await t.pumpWidget(
        _app(
          service: service,
          child: DetailsRatingsRow(
            item: _item(syncData: _ratedSync()),
            showSummary: false,
          ),
        ),
      );
      await t.pumpAndSettle();
      final context = t.element(find.byKey(kDetailsRatingsRowKey));
      final notifications = ProviderScope.containerOf(context)
          .read(notificationServiceProvider);
      await t.tap(find.byKey(kDetailsRatingsReviewsButtonKey));
      await t.pump();
      await coverRatings(t);
      service.permissions.single.complete(true);
      await t.pumpAndSettle();
      expect(
        notifications.toasts.map((toast) => toast.message),
        isNot(contains(kReviewsClosedToast)),
      );
      expect(find.text('صفحة أخرى تغطي التقييم').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'C435 previous title late rating does not overwrite the next anime',
    (t) async {
      final service = _DeferredRating();
      final selected = ValueNotifier(_item(syncData: _ratedSync()));
      addTearDown(selected.dispose);
      await t.pumpWidget(
        _app(
          service: service,
          child: ValueListenableBuilder(
            valueListenable: selected,
            builder: (_, item, _) =>
                DetailsRatingsRow(item: item, showSummary: false),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(service.reads, ['test-anime']);
      selected.value = _otherRatingTitle();
      await t.pumpAndSettle();
      expect(service.reads, ['test-anime', 'next-anime']);
      service.readGates['next-anime']!.complete(9);
      await t.pumpAndSettle();
      service.readGates['test-anime']!.complete(2);
      await t.pumpAndSettle();
      expect(find.text('9/10'), findsOneWidget);
      expect(find.text('2/10'), findsNothing);
    },
  );

  testWidgets(
    'C436 previous title rating is never shown while next title is loading',
    (t) async {
      final service = _DeferredRating();
      final selected = ValueNotifier(_item(syncData: _ratedSync()));
      addTearDown(selected.dispose);
      await t.pumpWidget(
        _app(
          service: service,
          child: ValueListenableBuilder(
            valueListenable: selected,
            builder: (_, item, _) =>
                DetailsRatingsRow(item: item, showSummary: false),
          ),
        ),
      );
      await t.pumpAndSettle();
      service.readGates['test-anime']!.complete(7);
      await t.pumpAndSettle();
      expect(find.text('7/10'), findsOneWidget);
      selected.value = _otherRatingTitle();
      await t.pumpAndSettle();
      expect(find.text('7/10'), findsNothing);
      service.readGates['next-anime']!.complete(null);
      await t.pumpAndSettle();
      expect(find.text('قيّم'), findsOneWidget);
    },
  );

  testWidgets(
    'C437 a rating dialog for a replaced title cannot rate a different title',
    (t) async {
      final service = _FakeAccountService(signedIn: true);
      final selected = ValueNotifier(_item(syncData: _ratedSync()));
      addTearDown(selected.dispose);
      await t.pumpWidget(
        _app(
          service: service,
          child: ValueListenableBuilder(
            valueListenable: selected,
            builder: (_, item, _) =>
                DetailsRatingsRow(item: item, showSummary: false),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(kDetailsRatingsRateButtonKey));
      await t.pumpAndSettle();
      await t.tap(find.bySemanticsLabel('7').last);
      await t.pumpAndSettle();
      selected.value = _otherRatingTitle();
      await t.pumpAndSettle();
      await t.tap(find.text('تأكيد'));
      await t.pumpAndSettle();
      expect(service.writes, isEmpty);
      expect(find.text('7/10'), findsNothing);
    },
  );

  testWidgets(
    'C438 late reviews permission cannot open a different title thread',
    (t) async {
      final service = _DeferredRating();
      final selected = ValueNotifier(_item(syncData: _ratedSync()));
      addTearDown(selected.dispose);
      await t.pumpWidget(
        _app(
          service: service,
          child: ValueListenableBuilder(
            valueListenable: selected,
            builder: (_, item, _) =>
                DetailsRatingsRow(item: item, showSummary: false),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(kDetailsRatingsReviewsButtonKey));
      await t.pumpAndSettle();
      expect(service.reviewChecks, ['test-anime']);
      selected.value = _otherRatingTitle();
      await t.pumpAndSettle();
      service.reviewsGate.complete(false);
      await t.pumpAndSettle();
      expect(find.byType(AnimeWitcherCommentsScreen), findsNothing);
      expect(find.byKey(kDetailsRatingsReviewsButtonKey), findsOneWidget);
    },
  );

  testWidgets(
    'C439 compact AnimeWitcher score scales without losing MAL at large type',
    (t) async {
      await t.binding.setSurfaceSize(const Size(180, 640));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        _app(
          service: _FakeAccountService(),
          child: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(2)),
              child: DetailsRatingsSummary(
                ratings: AnimeDetailsRatings.fromItem(
                  _item(syncData: _ratedSync()),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final native = t.getRect(find.byKey(kDetailsRatingsCompactWitcherKey));
      final external = t.getRect(find.byKey(kDetailsRatingsCompactExternalKey));
      expect(external.top, greaterThanOrEqualTo(native.bottom));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'rate and review metadata only projects once per signed-in build',
    (tester) async {
      final service = _FakeAccountService(signedIn: true, userRating: 8);
      final item = _item(syncData: _ratedSync());
      Future<void> paint() async {
        await tester.pumpWidget(
          _app(
            service: service,
            child: DetailsRatingsRow(item: item),
          ),
        );
        await tester.pumpAndSettle();
      }

      await paint();
      var projections = 0;
      final original = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message == 'DETAILS0205_RATINGS_PROJECTION') projections++;
      };
      try {
        for (var i = 0; i < 8; i++) await paint();
      } finally {
        debugPrint = original;
      }
      expect(find.text('8/10'), findsOneWidget);
      expect(find.text('المراجعات'), findsOneWidget);
      expect(service.reads, ['test-anime']);
      if (const bool.fromEnvironment('AW_CYCLE0205_INSTRUMENTED')) {
        const stock = bool.fromEnvironment('AW_CYCLE0205_STOCK');
        expect(projections, stock ? 16 : 8);
        debugPrint('DETAILS0205 ratings projections=$projections');
      }
    },
  );

  testWidgets('a signed in rating row reads once per opened title', (
    tester,
  ) async {
    final service = _FakeAccountService(signedIn: true, userRating: 8);
    final first = _item(syncData: _ratedSync())
        .copyWith(url: 'https://animewitcher.com/anime/123');
    final second = first.copyWith(url: 'https://animewitcher.com/anime/456');
    Future<void> show(MultimediaItem item) async {
      await tester.pumpWidget(
        _app(
          service: service,
          child: DetailsRatingsRow(item: item),
        ),
      );
      await tester.pumpAndSettle();
    }

    const stock = bool.fromEnvironment('AW_CYCLE0202_STOCK');
    await show(first);
    expect(service.reads, stock ? ['123', '123'] : ['123']);
    expect(find.text('8/10'), findsOneWidget);
    await show(first);
    expect(service.reads.length, stock ? 2 : 1);
    service.userRating = 9;
    await show(second);
    expect(service.reads, stock ? ['123', '123', '456'] : ['123', '456']);
    expect(find.text('9/10'), findsOneWidget);
    if (const bool.fromEnvironment('AW_CYCLE0202_INSTRUMENTED')) {
      debugPrint('DETAILS0202 signed-in rating lookups=${service.reads}');
    }
  });

  testWidgets('sits between the adult warning and the story card', (
    tester,
  ) async {
    await _pumpStack(
      tester,
      item: _item(
        tags: const <String>['ايتشي'],
        nextAiring: NextAiring(
          episode: 2,
          unixTime: _unixSecondsFromNow(const Duration(hours: 4)),
        ),
        syncData: _ratedSync(),
      ),
    );
    await tester.pump();

    final countdown = tester.getRect(find.byType(NextAiringWidget));
    final banner = tester.getRect(find.byKey(kAdultContentWarningKey));
    final ratings = tester.getRect(find.byKey(kDetailsRatingsRowKey));
    final story = tester.getRect(find.byKey(const ValueKey('story-card')));

    expect(banner.top, greaterThanOrEqualTo(countdown.bottom));
    expect(ratings.top, greaterThanOrEqualTo(banner.bottom));
    expect(story.top, greaterThanOrEqualTo(ratings.bottom));
  });

  testWidgets('sits between countdown and story when there is no warning', (
    tester,
  ) async {
    await _pumpStack(
      tester,
      item: _item(
        tags: const <String>['دراما'],
        nextAiring: NextAiring(
          episode: 2,
          unixTime: _unixSecondsFromNow(const Duration(hours: 4)),
        ),
        syncData: _ratedSync(),
      ),
    );
    await tester.pump();

    expect(find.byKey(kAdultContentWarningKey), findsNothing);
    final countdown = tester.getRect(find.byType(NextAiringWidget));
    final ratings = tester.getRect(find.byKey(kDetailsRatingsRowKey));
    final story = tester.getRect(find.byKey(const ValueKey('story-card')));
    expect(ratings.top, greaterThanOrEqualTo(countdown.bottom));
    expect(story.top, greaterThanOrEqualTo(ratings.bottom));
  });

  testWidgets('sits immediately above the story when there is no countdown', (
    tester,
  ) async {
    await _pumpStack(
      tester,
      item: _item(syncData: _ratedSync()),
      showCountdown: false,
    );

    expect(find.byType(NextAiringWidget), findsNothing);
    final ratings = tester.getRect(find.byKey(kDetailsRatingsRowKey));
    final story = tester.getRect(find.byKey(const ValueKey('story-card')));
    expect(story.top, greaterThanOrEqualTo(ratings.bottom));
  });

  testWidgets('places Witcher on the visual left and MAL on the right', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pumpStack(
      tester,
      item: _item(syncData: _ratedSync()),
      showCountdown: false,
    );

    final witcher = tester.getRect(find.byKey(kDetailsRatingsWitcherKey));
    final mal = tester.getRect(find.byKey(kDetailsRatingsMalKey));
    expect(witcher.left, lessThan(mal.left));
    expect(find.text('تقييم انمي ويتشر'), findsOneWidget);
    expect(find.text('قيّم'), findsOneWidget);
    expect(find.text('المراجعات'), findsOneWidget);
    expect(find.text('9.1'), findsOneWidget);
    expect(find.text('8.73'), findsOneWidget);
    expect(find.text('(668508)'), findsOneWidget);
    expect(find.textContaining('تصويت'), findsNothing);
    final malStar = tester.getRect(find.byKey(kDetailsRatingsMalStarKey));
    final malScore = tester.getRect(find.text('8.73'));
    expect(malStar.left, lessThan(malScore.left));
    final badge = tester.widget<Container>(
      find.byKey(kDetailsRatingsMalBadgeKey),
    );
    expect((badge.decoration as BoxDecoration).color, kMalBadgeBlue);
    final malLabel = tester.widget<Text>(
      find.descendant(
        of: find.byKey(kDetailsRatingsMalBadgeKey),
        matching: find.text('MAL'),
      ),
    );
    expect(malLabel.style?.color, Colors.white);
    Color buttonFill(Key key) {
      return tester
          .widget<Material>(
            find
                .descendant(
                  of: find.byKey(key),
                  matching: find.byType(Material),
                )
                .first,
          )
          .color!;
    }

    expect(
      buttonFill(kDetailsRatingsReviewsButtonKey),
      buttonFill(kDetailsRatingsRateButtonKey),
    );
    expect(
      buttonFill(kDetailsRatingsReviewsButtonKey),
      isNot(AppTheme.animeWitcherAccent.withValues(alpha: 0.16)),
    );
    final star1 = tester.getRect(
      find.descendant(
        of: find.byKey(kDetailsRatingsUserStarsKey),
        matching: find.bySemanticsLabel('1'),
      ),
    );
    final star10 = tester.getRect(
      find.descendant(
        of: find.byKey(kDetailsRatingsUserStarsKey),
        matching: find.bySemanticsLabel('10'),
      ),
    );
    expect(star1.left, lessThan(star10.left));
  });

  testWidgets('metadata bar places compact ratings below episode and type', (
    tester,
  ) async {
    final item = _item(
      syncData: <String, String>{
        ..._ratedSync(),
        'awEpisodes': '20',
        'awType': 'مسلسل',
      },
    );
    expect(hasDetailsRatingsSummary(item), isTrue);

    await tester.pumpWidget(
      _app(
        service: _FakeAccountService(),
        child: MetadataBar(item: item),
      ),
    );

    final typeRect = tester.getRect(find.text('مسلسل'));
    final ratingRect = tester.getRect(find.byKey(kDetailsRatingsCompactKey));
    expect(ratingRect.top, greaterThanOrEqualTo(typeRect.bottom));
    expect(find.text('9.1'), findsOneWidget);
    expect(find.text('8.73'), findsOneWidget);
  });

  testWidgets('compact summary puts Witcher left, source right, with one dot', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        service: _FakeAccountService(),
        child: DetailsRatingsSummary(
          ratings: AnimeDetailsRatings.fromItem(_item(syncData: _ratedSync())),
        ),
      ),
    );

    final witcher = tester.getRect(
      find.byKey(kDetailsRatingsCompactWitcherKey),
    );
    final external = tester.getRect(
      find.byKey(kDetailsRatingsCompactExternalKey),
    );
    expect(witcher.left, lessThan(external.left));
    expect(find.text('•'), findsOneWidget);

    final star = tester.getRect(find.byIcon(Icons.star_rounded));
    final witcherScore = tester.getRect(find.text('9.1'));
    expect(star.left, lessThan(witcherScore.left));

    final badge = tester.getRect(
      find.byKey(kDetailsRatingsCompactExternalBadgeKey),
    );
    final malScore = tester.getRect(find.text('8.73'));
    expect(badge.left, lessThan(malScore.left));
    final badgeWidget = tester.widget<Container>(
      find.byKey(kDetailsRatingsCompactExternalBadgeKey),
    );
    expect((badgeWidget.decoration as BoxDecoration).color, kMalBadgeBlue);
  });

  testWidgets('mobile actions-only rating card hides score columns', (
    tester,
  ) async {
    await _pumpStack(
      tester,
      item: _item(syncData: _ratedSync()),
      showCountdown: false,
      showRatingsSummary: false,
    );

    expect(find.byKey(kDetailsRatingsWitcherKey), findsNothing);
    expect(find.byKey(kDetailsRatingsMalKey), findsNothing);
    expect(find.byKey(kDetailsRatingsRateButtonKey), findsOneWidget);
    expect(find.byKey(kDetailsRatingsReviewsButtonKey), findsOneWidget);
  });

  testWidgets('compact summary uses the IMDb badge on the right', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        service: _FakeAccountService(),
        child: DetailsRatingsSummary(
          ratings: AnimeDetailsRatings.fromItem(
            _item(
              imdbId: 'tt0283754',
              syncData: const <String, String>{
                'awScore': '8.37',
                'awImdbId': 'tt0283754',
                'awImdbScore': '7.4',
              },
            ),
          ),
        ),
      ),
    );

    final witcher = tester.getRect(
      find.byKey(kDetailsRatingsCompactWitcherKey),
    );
    final external = tester.getRect(
      find.byKey(kDetailsRatingsCompactExternalKey),
    );
    expect(witcher.left, lessThan(external.left));
    expect(find.text('IMDb'), findsOneWidget);
    final badgeWidget = tester.widget<Container>(
      find.byKey(kDetailsRatingsCompactExternalBadgeKey),
    );
    expect((badgeWidget.decoration as BoxDecoration).color, kImdbBadgeYellow);
    final badge = tester.getRect(
      find.byKey(kDetailsRatingsCompactExternalBadgeKey),
    );
    final score = tester.getRect(find.text('7.4'));
    expect(badge.left, lessThan(score.left));
  });

  testWidgets('shows IMDb fallback when MAL is unavailable', (tester) async {
    await _pumpStack(
      tester,
      item: _item(
        imdbId: 'tt0283754',
        syncData: const <String, String>{
          'awScore': '8.37',
          'awImdbId': 'tt0283754',
          'awImdbScore': '7.4',
        },
      ),
      showCountdown: false,
    );

    expect(find.byKey(kDetailsRatingsMalKey), findsNothing);
    expect(find.byKey(kDetailsRatingsImdbKey), findsOneWidget);
    expect(find.text('IMDb'), findsOneWidget);
    expect(find.text('7.4'), findsOneWidget);
    expect(find.text('IMDb Score'), findsOneWidget);
    final badge = tester.widget<Container>(
      find.byKey(kDetailsRatingsImdbBadgeKey),
    );
    expect((badge.decoration as BoxDecoration).color, kImdbBadgeYellow);
    final label = tester.widget<Text>(
      find.descendant(
        of: find.byKey(kDetailsRatingsImdbBadgeKey),
        matching: find.text('IMDb'),
      ),
    );
    expect(label.style?.color, Colors.black);
    final star = tester.widget<Icon>(find.byKey(kDetailsRatingsImdbStarKey));
    expect(star.color, kImdbBadgeYellow);
  });

  testWidgets('hides the MAL column without mal_id or imdb_id', (tester) async {
    await _pumpStack(
      tester,
      item: _item(
        syncData: const <String, String>{'awScore': '8.1', 'awMalScore': '7.4'},
      ),
      showCountdown: false,
    );
    expect(find.byKey(kDetailsRatingsMalKey), findsNothing);
    expect(find.byKey(kDetailsRatingsWitcherKey), findsOneWidget);
    expect(find.text('المراجعات'), findsOneWidget);
  });

  testWidgets('hides the rate button for unaired titles', (tester) async {
    await _pumpStack(
      tester,
      item: _item(
        status: ShowStatus.upcoming,
        syncData: _ratedSync(state: 'لم يتم بثه بعد'),
      ),
      showCountdown: false,
    );
    expect(find.byKey(kDetailsRatingsRateButtonKey), findsNothing);
    expect(find.byKey(kDetailsRatingsReviewsButtonKey), findsOneWidget);
    expect(find.text('(0)'), findsOneWidget);
  });

  testWidgets('shows a real Witcher vote count when rating.num exists', (
    tester,
  ) async {
    await _pumpStack(
      tester,
      item: _item(syncData: _ratedSync(scoreCount: '1200')),
      showCountdown: false,
    );
    expect(find.text('1200 تصويت'), findsOneWidget);
  });

  testWidgets('rate requires login and toasts the APK copy', (tester) async {
    final service = _FakeAccountService();
    await _pumpStack(
      tester,
      service: service,
      item: _item(syncData: _ratedSync()),
      showCountdown: false,
    );
    await tester.tap(find.byKey(kDetailsRatingsRateButtonKey));
    await tester.pump();
    final notifications = ProviderScope.containerOf(
      tester.element(find.byKey(kDetailsRatingsRowKey)),
    ).read(notificationServiceProvider);
    expect(
      notifications.toasts.map((toast) => toast.message),
      contains(kRateLoginRequiredToast),
    );
    expect(find.text('قيّم'), findsOneWidget);
    expect(find.text('تأكيد'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('reviews_closed toasts the APK copy and does not open the list', (
    tester,
  ) async {
    await _pumpStack(
      tester,
      item: _item(syncData: _ratedSync(reviewsClosed: true)),
      showCountdown: false,
    );
    await tester.tap(find.byKey(kDetailsRatingsReviewsButtonKey));
    await tester.pump();
    final notifications = ProviderScope.containerOf(
      tester.element(find.byKey(kDetailsRatingsRowKey)),
    ).read(notificationServiceProvider);
    expect(
      notifications.toasts.map((toast) => toast.message),
      contains(kReviewsClosedToast),
    );
    expect(find.text('المراجعات'), findsWidgets);
    expect(find.text('لا توجد مراجعات منشورة بعد.'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('reviews button opens the Firestore reviews list page', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pumpStack(
      tester,
      item: _item(syncData: _ratedSync()),
      showCountdown: false,
    );
    await tester.tap(find.byKey(kDetailsRatingsReviewsButtonKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.text('لا توجد مراجعات منشورة بعد.'), findsOneWidget);
    expect(find.text('المراجعات'), findsWidgets);
    expect(
      find.text('سجّل الدخول إلى حساب AnimeWitcher لإضافة مراجعة.'),
      findsOneWidget,
    );
  });

  testWidgets('signed-in rate dialog writes the selected integer', (
    tester,
  ) async {
    final service = _FakeAccountService(signedIn: true, userRating: 4);
    await _pumpStack(
      tester,
      service: service,
      item: _item(syncData: _ratedSync()),
      showCountdown: false,
    );
    await tester.pump();
    expect(find.text('4/10'), findsOneWidget);
    await tester.tap(find.byKey(kDetailsRatingsRateButtonKey));
    await tester.pumpAndSettle();
    expect(find.text('4 /10'), findsOneWidget);
    final dialogStars = find.descendant(
      of: find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(ScaleRatingBar),
      ),
      matching: find.byType(InkWell),
    );
    expect(dialogStars, findsNWidgets(10));
    await tester.tap(dialogStars.at(9));
    await tester.pumpAndSettle();
    expect(find.text('10 /10'), findsOneWidget);
    await tester.tap(find.text('تأكيد'));
    await tester.pumpAndSettle();
    expect(service.writes, contains('test-anime:10'));
    expect(service.userRating, 10);
    expect(find.text('10/10'), findsOneWidget);
    final rateIcon = tester.widget<Icon>(
      find.descendant(
        of: find.byKey(kDetailsRatingsRateButtonKey),
        matching: find.byIcon(Icons.star_rounded),
      ),
    );
    expect(rateIcon.color, AppTheme.animeWitcherAccent);
  });

  testWidgets('dialog stars stay LTR with 1 on the left', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pumpStack(
      tester,
      service: _FakeAccountService(signedIn: true, userRating: 1),
      item: _item(syncData: _ratedSync()),
      showCountdown: false,
    );
    await tester.pump();
    await tester.tap(find.byKey(kDetailsRatingsRateButtonKey));
    await tester.pumpAndSettle();
    final dialogBar = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(ScaleRatingBar),
    );
    final first = tester.getRect(
      find.descendant(of: dialogBar, matching: find.bySemanticsLabel('1')),
    );
    final tenth = tester.getRect(
      find.descendant(of: dialogBar, matching: find.bySemanticsLabel('10')),
    );
    expect(first.left, lessThan(tenth.left));
  });

  testWidgets(
    'C033 rating targets remain touch sized on a 390px Arabic phone',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      final artifacts = debugShotDirectory();
      if (artifacts != null)
        await tester.runAsync(() async {
          await TestFonts.loadFamily(AppTheme.appFontFamily, [
            for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
              'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
          ]);
          await TestFonts.loadFamily('MaterialIcons', [
            TestFonts.materialFont('MaterialIcons-Regular.otf'),
          ]);
        });
      final service = _FakeAccountService(signedIn: true, userRating: 4);
      const key = ValueKey('score-target-shot');
      await _pumpStack(
        tester,
        service: service,
        item: _item(syncData: _ratedSync()),
        showCountdown: false,
        fontFamily: artifacts == null ? null : AppTheme.appFontFamily,
        boundaryKey: key,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(kDetailsRatingsRateButtonKey));
      await tester.pumpAndSettle();
      if (artifacts != null)
        await tester.runAsync(() async {
          final image = await tester
              .renderObject<RenderRepaintBoundary>(find.byKey(key))
              .toImage(pixelRatio: 2);
          try {
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            File('${artifacts.path}/rating-targets.png')
                .writeAsBytesSync(data!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      final choices = find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(InkWell),
          )
          .evaluate()
          .where(
            (e) =>
                e.widget is InkWell &&
                e.findAncestorWidgetOfExactType<ScaleRatingBar>() != null,
          );
      expect(choices, hasLength(10));
      for (final element in choices) {
        final r = tester.getRect(
          find.byElementPredicate((e) => identical(e, element)),
        );
        expect(
          r.shortestSide,
          greaterThanOrEqualTo(48),
          reason: 'touch bounds: $r',
        );
      }
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.bySemanticsLabel('8'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('تأكيد'));
      await tester.pumpAndSettle();
      expect(service.userRating, 8);
    },
  );
  testWidgets('C034 a large-text rating dialog remains operable in landscape', (
    tester,
  ) async {
    final service = _FakeAccountService(signedIn: true, userRating: 4);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await _pumpStack(
      tester,
      service: service,
      item: _item(syncData: _ratedSync()),
      showCountdown: false,
      showRatingsSummary: false,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(kDetailsRatingsRateButtonKey));
    await tester.pumpAndSettle();
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.physicalSize = const Size(720, 300);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('تأكيد'));
    await tester.pumpAndSettle();
    expect(find.text('تأكيد').hitTestable(), findsOneWidget);
  });

  testWidgets('ratings screenshots', (tester) async {
    final loaded = await tester.runAsync(TestFonts.loadWalkthroughFonts);
    if (loaded != true) return;
    final artifacts = debugShotDirectory();
    if (artifacts == null) return;

    Future<void> shot(String name, MultimediaItem item) async {
      final key = ValueKey(name);
      await _pumpStack(
        tester,
        item: item,
        fontFamily: 'NotoSansArabic',
        boundaryKey: key,
      );
      await tester.pump();
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(key),
        );
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('${artifacts.path}/$name.png')
            .writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }

    await tester.binding.setSurfaceSize(const Size(390, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await shot(
      'details_ratings_between_warning_and_story',
      _item(
        tags: const <String>['ايتشي', 'خيال'],
        nextAiring: NextAiring(
          episode: 8,
          unixTime: _unixSecondsFromNow(
            const Duration(days: 2, hours: 5, minutes: 12),
          ),
        ),
        syncData: _ratedSync(),
      ),
    );
    await shot(
      'details_ratings_between_countdown_and_story',
      _item(
        tags: const <String>['دراما'],
        nextAiring: NextAiring(
          episode: 3,
          unixTime: _unixSecondsFromNow(const Duration(hours: 6)),
        ),
        syncData: _ratedSync(),
      ),
    );
    await shot(
      'details_ratings_above_story_no_countdown',
      _item(syncData: _ratedSync()),
    );
    await shot(
      'details_ratings_mal_hidden',
      _item(syncData: const <String, String>{'awScore': '8.4'}),
    );

    const ratedKey = ValueKey('details_ratings_after_user_rates');
    await _pumpStack(
      tester,
      service: _FakeAccountService(signedIn: true, userRating: 8),
      item: _item(syncData: _ratedSync()),
      fontFamily: 'NotoSansArabic',
      boundaryKey: ratedKey,
      showCountdown: false,
    );
    await tester.pump();
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(ratedKey),
      );
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('${artifacts.path}/details_ratings_after_user_rates.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });

    await tester.tap(find.byKey(kDetailsRatingsRateButtonKey));
    await tester.pumpAndSettle();
    expect(find.text('8 /10'), findsOneWidget);
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(ratedKey),
      );
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('${artifacts.path}/details_rate_dialog.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  });
}
