import 'dart:async';
import 'dart:math' as math;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/animewitcher_notification_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_replies_screen.dart';
import 'package:animewitcher/features/comments/presentation/widgets/comment_list_skeleton.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/test_fonts.dart';

const _parent = AnimeWitcherComment(
  id: 'parent',
  path: 'anime_list/fixture/comments/parent',
  text: 'Original fixture comment',
  userId: 'original-author',
  userName: 'Original author',
  likes: 0,
  replies: 60,
  spoiler: false,
);
const _notice = AnimeWitcherNotification(
  path: 'users/reader/notifications/reply',
  type: 'anime_comment_reply',
  clicked: false,
  actorName: 'Fixture actor',
  contextName: 'Fixture anime',
);
const _profile = AnimeWitcherAccountSnapshot(
  profile: AnimeWitcherProfile(
    documentId: 'reader',
    uid: 'reader',
    userName: 'Fixture reader',
    signInMethod: AnimeWitcherSignInMethod.email,
  ),
);
const _a = FirestoreDocument(id: 'a', path: 'fixture/replies/a', fields: {});
const _b = FirestoreDocument(id: 'b', path: 'fixture/replies/b', fields: {});
const _draft = 'Draft not sent';
final _replies = find.byType(AnimeWitcherRepliesScreen);

String _body(int index) => 'Fixture reply $index';

AnimeWitcherComment _reply(int index) => AnimeWitcherComment(
  id: 'row-$index',
  path: '${_parent.path}/replies/row-$index',
  text: _body(index),
  userId: 'fixture-user',
  userName: 'Author',
  likes: 0,
  replies: 0,
  spoiler: false,
);

AnimeWitcherCommentPage _page(int start, int end, FirestoreDocument? cursor) =>
    AnimeWitcherCommentPage(
      items: [for (var index = start; index < end; index++) _reply(index)],
      cursor: cursor,
      hasMore: cursor != null,
    );

typedef _ReplyPageFixture = Future<AnimeWitcherCommentPage> Function(
  AnimeWitcherCommentSort sort,
  FirestoreDocument? cursor,
);

class _FixtureAccount extends AnimeWitcherAccountService {
  _FixtureAccount({this.pageFor})
    : super(
        storage: StorageService(),
        secureStorage: SecureTokenStorage(StorageService()),
      );

  final _ReplyPageFixture? pageFor;
  final replyCursors = <String?>[];
  final replySorts = <AnimeWitcherCommentSort>[];

  List<(AnimeWitcherCommentSort, String?)> get replyRequests => [
    for (var i = 0; i < replyCursors.length; i++)
      (replySorts[i], replyCursors[i]),
  ];
  final firstAttemptAtB = Completer<AnimeWitcherCommentPage>();
  final retryAtB = Completer<AnimeWitcherCommentPage>();
  int clicks = 0;
  bool _requestedB = false;

  @override
  AnimeWitcherAccountSnapshot get snapshot => _profile;

  @override
  bool get isSignedIn => true;

  @override
  Future<int> loadNotificationCount() async => 1;

  @override
  Future<AnimeWitcherNotificationPage> loadNotifications({
    FirestoreDocument? cursor,
    CancelToken? cancelToken,
  }) async => const AnimeWitcherNotificationPage(
    items: [_notice],
    cursor: null,
    hasMore: false,
  );

  @override
  Future<void> markNotificationsSeen(String profileId) async {}

  @override
  Future<void> markNotificationClicked(String path) async {
    expect(path, _notice.path);
    clicks++;
  }

  @override
  Future<AnimeWitcherComment?> loadNotificationTarget(
    AnimeWitcherNotification notification,
  ) async {
    expect(notification.path, _notice.path);
    return _parent;
  }

  @override
  Future<AnimeWitcherCommentPage> loadReplies(
    AnimeWitcherComment parent, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    expect(parent.path, _parent.path);
    expect(limit, 20);
    replyCursors.add(cursor?.id);
    replySorts.add(sort);
    if (pageFor case final page?) return page(sort, cursor);
    switch (cursor?.id) {
      case null:
        return _page(0, 20, _a);
      case 'a':
        return _page(20, 40, _b);
      case 'b':
        if (!_requestedB) {
          _requestedB = true;
          return firstAttemptAtB.future;
        }
        return retryAtB.future;
      default:
        throw StateError('Unexpected fixture cursor');
    }
  }
}

class _AccountController extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async => _profile;
}

Finder _row(int index) => find
    .descendant(of: _replies, matching: find.text(_body(index)))
    .hitTestable();

Finder _retry(Locale locale) => find
    .descendant(
      of: _replies,
      matching: find.ancestor(
        of: find.textContaining(
          locale.languageCode == 'ar'
              ? 'إعادة المحاولة'
              : RegExp('Try again|Retry', caseSensitive: false),
        ),
        matching: find.byWidgetPredicate(
          (widget) => widget is ButtonStyleButton,
        ),
      ),
    )
    .hitTestable();

ScrollPosition _position(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.descendant(of: _replies, matching: find.byType(ListView)),
        matching: find.byType(Scrollable),
      ),
    )
    .position;

Future<void> _paint(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
  await tester.pump();
}

Future<void> _moveToTail(WidgetTester tester) async {
  for (var i = 0; i < 80; i++) {
    final position = _position(tester);
    if (position.extentAfter <= 1) return;
    position.jumpTo(
      math.min(
        position.maxScrollExtent,
        position.pixels + position.viewportDimension * 0.7,
      ),
    );
    await _paint(tester);
  }
  fail('Could not reach the bottom of the fixture thread');
}

Future<void> _openThroughNotification(
  WidgetTester tester,
  _FixtureAccount account, {
  required Locale locale,
  required double scale,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  await tester.runAsync(TestFonts.loadWalkthroughFonts);
  final toasts = NotificationService();
  addTearDown(toasts.clearToasts);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountServiceProvider.overrideWithValue(account),
        animeWitcherAccountControllerProvider.overrideWith(
          _AccountController.new,
        ),
        notificationServiceProvider.overrideWithValue(toasts),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(fontFamily: 'NotoSansArabic'),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: const Scaffold(body: Center(child: AccountNotificationsButton())),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byType(AccountNotificationsButton));
  await tester.pumpAndSettle();
  await tester.tap(find.textContaining('Fixture actor', findRichText: true));
  await tester.pumpAndSettle();
  expect(_replies, findsOneWidget);
  expect(find.text(_parent.text).hitTestable(), findsOneWidget);
  expect(account.clicks, 1);
  expect(account.replyCursors, [null]);
}

Future<void> _failThirdPage(
  WidgetTester tester,
  _FixtureAccount account,
) async {
  await _moveToTail(tester);
  expect(account.replyCursors, [null, 'a', 'b']);
  expect(_row(39), findsOneWidget);
  account.firstAttemptAtB.completeError(StateError('fixture page unavailable'));
  await _paint(tester);
  expect(_row(39), findsOneWidget);
  expect(account.replyCursors, [null, 'a', 'b']);
}

void main() {
  testWidgets('Arabic append retry keeps the loaded reply pages and draft', (
    tester,
  ) async {
    const locale = Locale('ar');
    final account = _FixtureAccount();
    await _openThroughNotification(tester, account, locale: locale, scale: 2);
    final composer = find.descendant(
      of: _replies,
      matching: find.byType(TextField),
    );
    await tester.enterText(composer, _draft);
    const draft = TextEditingValue(
      text: _draft,
      selection: TextSelection(baseOffset: 2, extentOffset: 5),
    );
    tester.testTextInput.updateEditingValue(draft);
    await _paint(tester);
    final fieldElement = tester.element(composer);
    final focus = tester.widget<TextField>(composer).focusNode!;
    final scroll = _position(tester);
    void expectPreserved() {
      expect(tester.element(composer), same(fieldElement));
      final field = tester.widget<TextField>(composer);
      expect(field.focusNode, same(focus));
      expect(focus.hasFocus, isTrue);
      expect(field.controller?.value, draft);
      expect(_position(tester), same(scroll));
    }

    expectPreserved();
    await _failThirdPage(tester, account);
    expectPreserved();
    // Legacy Retry was in the header. Keep the fallback in the stock witness
    // so its cursor behavior is checked independently of the placement.
    final retryWasAtTail = _retry(locale).evaluate().isNotEmpty;
    if (!retryWasAtTail) {
      scroll.jumpTo(0);
      await _paint(tester);
    }
    final retry = _retry(locale);
    expect(retry, findsOneWidget);
    final semantics = tester.ensureSemantics();
    late final bool retryAnnounced;
    try {
      await tester.pump();
      retryAnnounced = find
          .bySemanticsLabel('تعذر تحميل المزيد من الردود. إعادة المحاولة')
          .evaluate()
          .isNotEmpty;
    } finally {
      semantics.dispose();
    }
    expect(Directionality.of(tester.element(retry)), TextDirection.rtl);
    expect(
      tester.getRect(retry).bottom,
      lessThanOrEqualTo(tester.getRect(composer).top),
    );
    await tester.tap(retry);
    await _paint(tester);

    expect(account.replyCursors, [null, 'a', 'b', 'b']);
    expect(account.replySorts, List.filled(4, AnimeWitcherCommentSort.oldest));
    expect(retryWasAtTail, isTrue);
    expect(retryAnnounced, isTrue);
    expectPreserved();
    await _moveToTail(tester);
    expect(_row(39), findsOneWidget);
    expect(find.byType(CommentListSkeleton), findsOneWidget);
    expect(_retry(locale), findsNothing);
    expect(account.replyCursors, [null, 'a', 'b', 'b']);

    // The recovered page repeats one item. The pager still deduplicates it.
    account.retryAtB.complete(_page(39, 59, null));
    await _paint(tester);
    expectPreserved();
    await _moveToTail(tester);
    expect(_row(58), findsOneWidget);
    expect(_retry(locale), findsNothing);
    expect(find.byType(CommentListSkeleton), findsNothing);
    expect(account.replyCursors, [null, 'a', 'b', 'b']);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'retrying failed sort starts fresh from the notification thread',
    (tester) async {
      const locale = Locale('ar');
      const oldest = AnimeWitcherCommentSort.oldest;
      const newest = AnimeWitcherCommentSort.newest;
      const newCursor = FirestoreDocument(
        id: 'new-a',
        path: 'fixture/replies/new-a',
        fields: {},
      );
      final retry = Completer<AnimeWitcherCommentPage>();
      var newestInitials = 0;
      final account = _FixtureAccount(
        pageFor: (sort, cursor) async {
          if (sort == oldest && cursor == null) return _page(0, 3, _a);
          if (sort == oldest && cursor?.id == 'a') {
            // A full server page can be filtered down to no new visible rows.
            return _page(2, 3, _b);
          }
          if (sort == newest && cursor == null) {
            if (newestInitials++ == 0) throw StateError('fixture sort offline');
            return retry.future;
          }
          if (sort == newest && cursor?.id == newCursor.id) {
            return _page(84, 88, null);
          }
          throw StateError('Unexpected fixture sort or cursor');
        },
      );
      await _openThroughNotification(tester, account, locale: locale, scale: 2);
      final composer = find.descendant(
        of: _replies,
        matching: find.byType(TextField),
      );
      await tester.enterText(composer, _draft);
      const draft = TextEditingValue(
        text: _draft,
        selection: TextSelection(baseOffset: 2, extentOffset: 5),
      );
      tester.testTextInput.updateEditingValue(draft);
      await _paint(tester);
      final scroll = _position(tester);
      final composerElement = tester.element(composer);
      final focus = tester.widget<TextField>(composer).focusNode;

      void expectPreserved() {
        expect(_position(tester), same(scroll));
        expect(tester.element(composer), same(composerElement));
        final field = tester.widget<TextField>(composer);
        expect(field.controller?.value, draft);
        expect(field.focusNode, same(focus));
      }

      expect(scroll.maxScrollExtent, inExclusiveRange(30, 520));
      scroll.jumpTo(30);
      await _paint(tester);
      expect(scroll.pixels, 30);
      expect(account.replyRequests, [(oldest, null), (oldest, 'a')]);
      await tester.tap(find.byTooltip('ترتيب الردود').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.text('الأحدث').hitTestable().first);
      await tester.pumpAndSettle();

      final beforeRetry = [(oldest, null), (oldest, 'a'), (newest, null)];
      expect(
        account.replyRequests,
        beforeRetry,
        reason: 'Moving the short list to the top must not use the old cursor.',
      );
      expectPreserved();
      await _moveToTail(tester);
      expect(_row(2), findsOneWidget);
      expect(account.replyRequests, beforeRetry);

      scroll.jumpTo(0);
      await _paint(tester);
      expect(find.text(_parent.text).hitTestable(), findsOneWidget);
      final retryButton = _retry(locale);
      expect(retryButton, findsOneWidget);
      expect(Directionality.of(tester.element(retryButton)), TextDirection.rtl);
      await tester.tap(retryButton);
      await _paint(tester);
      expect(account.replyRequests, [...beforeRetry, (newest, null)]);
      expect(find.byType(CommentListSkeleton), findsOneWidget);
      expect(_retry(locale), findsNothing);
      expectPreserved();

      retry.complete(_page(80, 84, newCursor));
      await _paint(tester);
      expect(_row(80), findsOneWidget);
      expect(_row(0), findsNothing);
      expect(_retry(locale), findsNothing);
      expectPreserved();
      await _moveToTail(tester);
      expect(_row(87), findsOneWidget);
      expect(account.replyRequests, [
        ...beforeRetry,
        (newest, null),
        (newest, newCursor.id),
      ]);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('recovering the append removes the stale English error', (
    tester,
  ) async {
    const locale = Locale('en');
    final account = _FixtureAccount();
    await _openThroughNotification(tester, account, locale: locale, scale: 1);
    await _failThirdPage(tester, account);

    // A deliberate scroll close to the tail still retries, even without
    // tapping the footer. Its successful result must clear the old error.
    final position = _position(tester);
    position.jumpTo(math.max(0.0, position.pixels - 20));
    await _paint(tester);
    expect(account.replyCursors, [null, 'a', 'b', 'b']);
    account.retryAtB.complete(_page(39, 59, null));
    await _paint(tester);
    await _moveToTail(tester);
    expect(_row(58), findsOneWidget);

    _position(tester).jumpTo(0);
    await _paint(tester);
    expect(find.text(_parent.text).hitTestable(), findsOneWidget);
    expect(_row(0), findsOneWidget);
    expect(_retry(locale), findsNothing);
    expect(account.replyCursors.length, 4);
    expect(tester.takeException(), isNull);
  });
}
