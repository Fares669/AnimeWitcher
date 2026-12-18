import 'dart:async';
import 'dart:math' as math;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_config.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_my_comments_screen.dart';
import 'package:animewitcher/features/comments/presentation/widgets/comment_list_skeleton.dart';
import 'package:animewitcher/features/settings/presentation/account_screen.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';
import '../../../support/test_fonts.dart';

const _account = AnimeWitcherAccountSnapshot(
  profile: AnimeWitcherProfile(
    documentId: 'offline-reader',
    uid: 'offline-account',
    userName: 'قارئ',
    signInMethod: AnimeWitcherSignInMethod.email,
  ),
);
const _newest = AnimeWitcherCommentSort.newest;
const _oldest = AnimeWitcherCommentSort.oldest;
const _a = FirestoreDocument(id: 'old-a', path: 'fixture/old-a', fields: {});
const _b = FirestoreDocument(id: 'old-b', path: 'fixture/old-b', fields: {});
const _n = FirestoreDocument(id: 'new-a', path: 'fixture/new-a', fields: {});
final _mine = find.byType(AnimeWitcherMyCommentsScreen);

typedef _Read = (bool, AnimeWitcherCommentSort, String?, int);

class _AccountController extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async => _account;
}

class _Account extends AnimeWitcherAccountService {
  _Account(MemoryStorageService store)
    : super(storage: store, secureStorage: SecureTokenStorage(store));

  final requests = <_Read>[];
  final oldAppend = Completer<AnimeWitcherCommentPage>();
  final sortedFirst = Completer<AnimeWitcherCommentPage>();
  bool _requestedSortedFirst = false;

  @override
  AnimeWitcherAccountSnapshot get snapshot => _account;

  @override
  bool get isSignedIn => true;

  @override
  Future<AnimeWitcherCommentPage> loadMyComments({
    AnimeWitcherCommentSort sort = _newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) => _page(false, sort, cursor, limit);

  @override
  Future<AnimeWitcherCommentPage> loadMyReviews({
    AnimeWitcherCommentSort sort = _newest,
    FirestoreDocument? cursor,
    int limit = kAnimeWitcherReviewsPageSize,
  }) => _page(true, sort, cursor, limit);

  Future<AnimeWitcherCommentPage> _page(
    bool reviews,
    AnimeWitcherCommentSort sort,
    FirestoreDocument? cursor,
    int limit,
  ) async {
    requests.add((reviews, sort, cursor?.id, limit));
    if (sort == _newest && cursor == null) return page(reviews, 0, 4, _a);
    if (sort == _newest && cursor?.id == _a.id) return oldAppend.future;
    if (sort == _oldest && cursor == null) {
      if (!_requestedSortedFirst) {
        _requestedSortedFirst = true;
        return sortedFirst.future;
      }
      return page(reviews, 10, 14, _n);
    }
    if (sort == _oldest && cursor?.id == _n.id) {
      return page(reviews, 13, 16, null);
    }
    // Record a stale request without simulating any real API or provider work.
    return page(reviews, 90, 91, null);
  }

  static AnimeWitcherCommentPage page(
    bool reviews,
    int start,
    int end,
    FirestoreDocument? cursor,
  ) => AnimeWitcherCommentPage(
    items: [
      for (var i = start; i < end; i++)
        AnimeWitcherComment(
          id: 'row-$i',
          path: 'anime_list/fixture/${reviews ? 'reviews' : 'comments'}/row-$i',
          text: _label(i),
          userId: 'offline-reader',
          userName: 'قارئ',
          likes: 1,
          replies: 0,
          spoiler: false,
          published: true,
        ),
    ],
    cursor: cursor,
    hasMore: cursor != null,
  );
}

String _label(int index) => 'نص الاختبار $index';
Finder _list() => find.descendant(of: _mine, matching: find.byType(ListView));
Finder _scroll() =>
    find.descendant(of: _list(), matching: find.byType(Scrollable));
Finder _row(int index) => find.text(_label(index)).hitTestable();

ScrollPosition _position(WidgetTester t) =>
    t.state<ScrollableState>(_scroll()).position;

Future<void> _paint(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 320));
  await t.pump();
}

Future<void> _openFromSettings(
  WidgetTester t,
  _Account service,
  MemoryStorageService store,
  NotificationService notifications,
  bool reviews,
) async {
  t.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(390, 844);
  addTearDown(t.view.reset);
  addTearDown(notifications.clearToasts);
  await t.runAsync(
    () => TestFonts.loadFamily('Readex Pro', [
      'assets/fonts/readex_pro/ReadexPro-Regular.ttf',
      'assets/fonts/readex_pro/ReadexPro-Bold.ttf',
    ]),
  );
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountServiceProvider.overrideWithValue(service),
        animeWitcherAccountControllerProvider.overrideWith(
          _AccountController.new,
        ),
        accountNotificationCountProvider.overrideWith((_) async => 0),
        storageServiceProvider.overrideWithValue(store),
        notificationServiceProvider.overrideWithValue(notifications),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(fontFamily: 'Readex Pro'),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: const SettingsScreen(),
      ),
    ),
  );
  await t.pumpAndSettle();

  final account = find.byKey(const ValueKey('settings-witcher-account'));
  if (account.evaluate().isEmpty) {
    await t.scrollUntilVisible(
      account,
      240,
      scrollable: find.byType(Scrollable),
    );
  }
  await Scrollable.ensureVisible(t.element(account), alignment: 0.5);
  await t.pumpAndSettle();
  await t.tap(account.hitTestable());
  await t.pumpAndSettle();
  expect(find.byType(AnimeWitcherAccountScreen), findsOneWidget);
  expect(find.byType(AccountNotificationsButton), findsOneWidget);

  final tile = find.widgetWithText(
    SettingsTile,
    reviews ? 'مراجعاتي' : 'تعليقاتي',
  );
  await Scrollable.ensureVisible(t.element(tile), alignment: 0.5);
  await t.pumpAndSettle();
  expect(t.widget<SettingsTile>(tile).onTap, isNotNull);
  await t.tap(tile.hitTestable());
  await t.pumpAndSettle();
  expect(t.widget<AnimeWitcherMyCommentsScreen>(_mine).isReviews, reviews);
  expect(_row(0), findsOneWidget);
}

void main() {
  for (final (label, reviews) in [
    ('My Comments', false),
    ('My Reviews', true),
  ]) {
    testWidgets(
      '$label resets pagination before scrolling for a new sort',
      (t) async {
        final store = MemoryStorageService();
        final service = _Account(store);
        await _openFromSettings(
          t,
          service,
          store,
          NotificationService(),
          reviews,
        );
        final limit = reviews ? kAnimeWitcherReviewsPageSize : 20;
        _Read read(AnimeWitcherCommentSort sort, [String? id]) =>
            (reviews, sort, id, limit);
        final beforeSort = [read(_newest), read(_newest, _a.id)];
        expect(service.requests, [read(_newest)]);

        final position = _position(t);
        expect(position.maxScrollExtent, inExclusiveRange(30, 520));
        position.jumpTo(30);
        await _paint(t);
        expect(service.requests, beforeSort);
        // A provider page can be filtered/deduplicated down to no new rows,
        // yet still return a valid cursor for that same order.
        service.oldAppend.complete(_Account.page(reviews, 3, 4, _b));
        await t.pumpAndSettle();
        expect(position.pixels, 30);
        expect(position.maxScrollExtent, lessThan(520));

        await t.tap(find.byKey(kMyCommentsSortButtonKey).hitTestable());
        await t.pumpAndSettle();
        await t.tap(find.text('الأقدم').hitTestable().first);
        await _paint(t);
        final sorted = [...beforeSort, read(_oldest)];
        expect(
          service.requests,
          sorted,
          reason: 'Sort scroll reset must not use a cursor from the old order.',
        );
        final pending = t.widget<CommentListSkeleton>(
          find.byType(CommentListSkeleton),
        );
        expect(pending.mine && !pending.footer, isTrue);
        expect(_row(0), findsNothing);

        service.sortedFirst.completeError(
          StateError('fixture temporarily offline'),
        );
        await t.pumpAndSettle();
        expect(_row(0), findsOneWidget);
        _position(t).jumpTo(math.min(30.0, _position(t).maxScrollExtent));
        await _paint(t);
        expect(service.requests, sorted);

        _position(t).jumpTo(0);
        await _paint(t);
        await t.drag(_list(), const Offset(0, 330));
        await t.pumpAndSettle();
        final refetched = [...sorted, read(_oldest)];
        expect(service.requests, refetched);
        expect(_row(10), findsOneWidget);
        expect(_row(0), findsNothing);
        expect(_position(t).pixels, 0);

        for (var attempt = 0; attempt < 8; attempt++) {
          final current = _position(t);
          if (current.extentAfter <= 1) break;
          current.jumpTo(current.maxScrollExtent);
          await _paint(t);
        }
        expect(service.requests, [...refetched, read(_oldest, _n.id)]);
        expect(_row(15), findsOneWidget);
        expect(find.byType(CommentListSkeleton), findsNothing);
        expect(t.takeException(), isNull);
      },
      // The real Account actions are disabled without a configured client.
      // Repository CI supplies an inert key; all account reads above are fakes.
      skip: !AnimeWitcherAccountConfig.firebaseConfigured,
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
}
