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
import 'package:animewitcher/features/more/presentation/more_screen.dart';
import 'package:animewitcher/features/settings/presentation/animewitcher_profile_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/account_notifications_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  Future<AnimeWitcherPublicProfile?> loadPublicProfile(String documentId) async =>
      AnimeWitcherPublicProfile(
        documentId: documentId,
        userName: _account.profile!.userName,
      );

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

class _BusyAccount extends _Account {
  _BusyAccount(super.store);

  final firstUpdate = Completer<void>();
  final edits = <(String, String)>[];
  final deletes = <String>[];

  static String path(bool reviews, int index) =>
      'anime_list/fixture-$index/${reviews ? 'reviews' : 'comments'}/shared';

  @override
  Future<AnimeWitcherCommentPage> _page(
    bool reviews,
    AnimeWitcherCommentSort sort,
    FirestoreDocument? cursor,
    int limit,
  ) async {
    requests.add((reviews, sort, cursor?.id, limit));
    return AnimeWitcherCommentPage(
      items: [
        for (var index = 0; index < 2; index++)
          if (!deletes.contains(path(reviews, index)))
            AnimeWitcherComment(
              id: 'shared',
              path: path(reviews, index),
              text: _label(index),
              userId: 'offline-reader',
              userName: 'قارئ',
              likes: 1,
              replies: 3,
              spoiler: false,
            ),
      ],
      cursor: null,
      hasMore: false,
    );
  }

  @override
  Future<AnimeWitcherComment> updateOwnComment(
    AnimeWitcherComment comment,
    String rawText, {
    required bool spoiler,
  }) async {
    edits.add((comment.path, rawText));
    if (edits.length == 1) await firstUpdate.future;
    return comment.copyWith(text: rawText, spoiler: spoiler);
  }

  @override
  Future<void> deleteOwnComment(AnimeWitcherComment comment) async {
    deletes.add(comment.path);
  }
}

class _DeleteRaceAccount extends _Account {
  _DeleteRaceAccount(super.store);

  final settleDelete = Completer<void>();
  final settleRead = Completer<void>();
  final deleteRequests = <String>[];
  final deleted = <String>{};
  AnimeWitcherCommentPage? sortedSnapshot;

  @override
  Future<AnimeWitcherCommentPage> _page(
    bool reviews,
    AnimeWitcherCommentSort sort,
    FirestoreDocument? cursor,
    int limit,
  ) async {
    requests.add((reviews, sort, cursor?.id, limit));
    if (sort == _newest && cursor == null) {
      return _Account.page(reviews, 0, 5, null);
    }
    if (sort == _oldest && cursor == null && sortedSnapshot == null) {
      final page = _Account.page(reviews, 0, 5, _n);
      // The response contains the snapshot captured before delete commits,
      // not a re-read of this fake store when the response is released.
      final captured = sortedSnapshot = AnimeWitcherCommentPage(
        items: page.items.where((row) => !deleted.contains(row.path)).toList(),
        cursor: page.cursor,
        hasMore: page.hasMore,
      );
      await settleRead.future;
      return captured;
    }
    if (sort == _oldest && cursor?.id == _n.id) {
      return _Account.page(reviews, 10, 14, null);
    }
    throw StateError('Unexpected fixture sort or cursor');
  }

  @override
  Future<void> deleteOwnComment(AnimeWitcherComment comment) async {
    deleteRequests.add(comment.path);
    await settleDelete.future;
    deleted.add(comment.path);
  }
}

class _UpdateRaceAccount extends _Account {
  _UpdateRaceAccount(super.store, {required this.omitTarget});

  final bool omitTarget;
  final settleWrite = Completer<void>();
  final settleRead = Completer<void>();
  final writes = <(String path, String? text, bool? spoiler, bool? closed)>[];
  bool writeCommitted = false;
  AnimeWitcherCommentPage? sortedSnapshot;

  AnimeWitcherComment _row(bool reviews, int index, {bool fresh = false}) =>
      AnimeWitcherComment(
        id: 'shared',
        path: _BusyAccount.path(reviews, index),
        text: _label(index),
        userId: 'offline-reader',
        userName: 'قارئ',
        likes: index == 0 && fresh ? 17 : 1,
        replies: index == 0 && fresh ? 19 : 2,
        spoiler: false,
      );

  @override
  Future<AnimeWitcherCommentPage> _page(
    bool reviews,
    AnimeWitcherCommentSort sort,
    FirestoreDocument? cursor,
    int limit,
  ) async {
    requests.add((reviews, sort, cursor?.id, limit));
    if (sort == _newest && cursor == null) {
      return AnimeWitcherCommentPage(
        items: [for (var index = 0; index < 5; index++) _row(reviews, index)],
        cursor: null,
        hasMore: false,
      );
    }
    if (sort == _oldest && cursor == null && sortedSnapshot == null) {
      // Capture the pre-write text/replies setting but current unrelated
      // counters, with a different order than the original displayed page.
      final captured = sortedSnapshot = AnimeWitcherCommentPage(
        items: [
          _row(reviews, 1),
          if (!omitTarget) _row(reviews, 0, fresh: true),
          for (var index = 2; index < 5; index++) _row(reviews, index),
        ],
        cursor: _n,
        hasMore: true,
      );
      await settleRead.future;
      return captured;
    }
    if (sort == _oldest && cursor?.id == _n.id) {
      return _Account.page(reviews, 10, 14, null);
    }
    throw StateError('Unexpected fixture sort or cursor');
  }

  @override
  Future<AnimeWitcherComment> updateOwnComment(
    AnimeWitcherComment comment,
    String rawText, {
    required bool spoiler,
  }) async {
    writes.add((comment.path, rawText, spoiler, null));
    await settleWrite.future;
    writeCommitted = true;
    // Like production, this is the original action row plus edited fields.
    return comment.copyWith(text: rawText, spoiler: spoiler);
  }

  @override
  Future<AnimeWitcherComment> closeOwnCommentReplies(
    AnimeWitcherComment comment,
  ) async {
    writes.add((comment.path, null, null, true));
    await settleWrite.future;
    writeCommitted = true;
    return comment.copyWith(repliesClosed: true);
  }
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

Future<void> _openFromProfile(
  WidgetTester t,
  _Account service,
  MemoryStorageService store,
  NotificationService notifications,
  bool reviews, {
  Locale locale = const Locale('ar'),
}) async {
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
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(fontFamily: 'Readex Pro'),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: const MoreScreen(),
      ),
    ),
  );
  await t.pumpAndSettle();

  // More's account identity opens the same entry used by the app's sidebar.
  // Settings now intentionally opens a separate private management page.
  final account = find.text(_account.profile!.userName!);
  expect(account.hitTestable(), findsOneWidget);
  await t.tap(account.hitTestable());
  await t.pumpAndSettle();
  final profile = find.byType(AnimeWitcherProfileScreen);
  expect(profile, findsOneWidget);
  expect(find.byType(AccountNotificationsButton), findsOneWidget);

  final title = switch ((
    locale.languageCode == 'en',
    reviews,
  )) {
    (true, true) => 'My reviews',
    (true, false) => 'My comments',
    (false, true) => 'مراجعاتي',
    (false, false) => 'تعليقاتي',
  };
  final tile = find.byKey(
    ValueKey(reviews ? 'profile-reviews' : 'profile-comments'),
  );
  if (tile.evaluate().isEmpty || tile.hitTestable().evaluate().isEmpty) {
    await t.scrollUntilVisible(
      tile,
      225,
      scrollable: find.descendant(
        of: profile,
        matching: find.byType(Scrollable),
      ).first,
    );
  }
  await Scrollable.ensureVisible(t.element(tile), alignment: 0.5);
  await t.pumpAndSettle();
  expect(find.text(title).hitTestable(), findsOneWidget);
  expect(t.widget<ListTile>(tile).onTap, isNotNull);
  expect(tile.hitTestable(), findsOneWidget);
  await t.tap(tile.hitTestable());
  await t.pumpAndSettle();
  expect(t.widget<AnimeWitcherMyCommentsScreen>(_mine).isReviews, reviews);
  expect(_row(0), findsOneWidget);
}

Finder _ownCard(String text) =>
    find.ancestor(of: find.text(text), matching: find.byType(Material)).first;

Finder _manage(String text, String tooltip) =>
    find.descendant(of: _ownCard(text), matching: find.byTooltip(tooltip));

FocusNode _controlFocus(WidgetTester t, Finder button) => Focus.of(
  t.element(find.descendant(of: button, matching: find.byType(Icon)).first),
);

Future<bool> _tabTo(WidgetTester t, FocusNode node) async {
  for (var count = 0; count < 24 && !node.hasPrimaryFocus; count++) {
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
  }
  return node.hasPrimaryFocus;
}

Future<void> _press(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyEvent(key);
  await _paint(t);
}

Future<void> _edit(
  WidgetTester t, {
  required String edit,
  required String save,
  required String text,
}) async {
  await t.tap(find.text(edit).hitTestable());
  await _paint(t);
  final dialog = find.byType(AlertDialog);
  expect(dialog, findsOneWidget);
  await t.enterText(
    find.descendant(of: dialog, matching: find.byType(TextField)),
    text,
  );
  await t.pump();
  await t.tap(
    find.descendant(of: dialog, matching: find.text(save)).hitTestable(),
  );
  await _paint(t);
  expect(dialog, findsNothing);
}

void main() {
  for (final (reviews, writeFirst, omitTarget) in [
    (false, true, false),
    (false, false, false),
    (true, true, false),
    (true, false, false),
    (false, true, true),
  ]) {
    final mutation = reviews ? 'review close replies' : 'comment edit';
    final order = omitTarget
        ? 'omitted target'
        : writeFirst
        ? 'write then stale sort'
        : 'sort then write';
    testWidgets('My personal update race: $mutation / $order', (t) async {
      final store = MemoryStorageService();
      final service = _UpdateRaceAccount(store, omitTarget: omitTarget);
      final limit = reviews ? kAnimeWitcherReviewsPageSize : 20;
      final initialRead = (reviews, _newest, null, limit);
      final sortRead = (reviews, _oldest, null, limit);
      final target = _BusyAccount.path(reviews, 0);
      const changed = 'نص التعليق بعد التعديل';
      final expectedWrite = reviews
          ? (target, null, null, true)
          : (target, changed, true, null);
      try {
        await _openFromProfile(
          t,
          service,
          store,
          NotificationService(),
          reviews,
        );
        expect(_row(1), findsOneWidget);
        expect(service.requests, [initialRead]);
        await t.tap(_manage(_label(0), 'إدارة التعليق').hitTestable());
        await _paint(t);
        await t.tap(find.text(reviews ? 'منع الردود' : 'تعديل').hitTestable());
        await _paint(t);
        final dialog = find.byType(AlertDialog);
        expect(dialog, findsOneWidget);
        if (reviews) {
          expect(find.text('منع الردود؟'), findsOneWidget);
        } else {
          expect(find.text('تعديل التعليق'), findsOneWidget);
          final field = find.descendant(
            of: dialog,
            matching: find.byType(TextField),
          );
          expect(t.widget<TextField>(field).controller!.text, _label(0));
          await t.enterText(field, changed);
          final spoiler = find.widgetWithText(
            CheckboxListTile,
            'يحتوي على حرق',
          );
          await Scrollable.ensureVisible(t.element(spoiler));
          await _paint(t);
          await t.tap(spoiler.hitTestable());
          await t.pump();
        }
        await t.tap(
          find
              .descendant(
                of: dialog,
                matching: find.text(reviews ? 'منع' : 'حفظ'),
              )
              .hitTestable(),
        );
        await _paint(t);
        expect(dialog, findsNothing);
        expect(service.writes, [expectedWrite]);
        expect(service.writeCommitted, isFalse);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);

        await t.tap(find.byKey(kMyCommentsSortButtonKey).hitTestable());
        await _paint(t);
        await t.tap(find.text('الأقدم').hitTestable().first);
        await _paint(t);
        expect(service.requests, [initialRead, sortRead]);
        final snapshot = service.sortedSnapshot!;
        expect(snapshot.items.first.path, _BusyAccount.path(reviews, 1));
        expect(
          snapshot.items.where((row) => row.path == target),
          hasLength(omitTarget ? 0 : 1),
        );
        expect(find.byType(CommentListSkeleton), findsOneWidget);

        if (writeFirst) {
          service.settleWrite.complete();
          await _paint(t);
          expect(service.writeCommitted, isTrue);
          expect(find.byType(CommentListSkeleton), findsOneWidget);
        }
        service.settleRead.complete();
        await _paint(t);
        if (!writeFirst) {
          final busyRow = find.text(_label(0));
          expect(busyRow, findsOneWidget);
          expect(t.getRect(_list()).overlaps(t.getRect(busyRow)), isTrue);
          expect(find.byType(LinearProgressIndicator), findsOneWidget);
          service.settleWrite.complete();
          await _paint(t);
        }

        expect(service.writeCommitted, isTrue);
        expect(service.writes, [expectedWrite]);
        expect(service.requests, [initialRead, sortRead]);
        expect(find.byType(CommentListSkeleton), findsNothing);
        expect(_row(1), findsOneWidget);
        expect(
          find.text(_label(0)),
          omitTarget || !reviews ? findsNothing : findsOneWidget,
        );
        expect(
          find.text(changed),
          !omitTarget && !reviews ? findsOneWidget : findsNothing,
        );
        if (!omitTarget) {
          final body = reviews ? _label(0) : changed;
          final card = _ownCard(body);
          expect(
            t.getTopLeft(_row(1)).dy,
            lessThan(t.getTopLeft(find.text(body)).dy),
          );
          expect(
            find.descendant(of: card, matching: find.text('17')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: card, matching: find.text('19')),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: card,
              matching: find.text(reviews ? 'الردود متوقفة' : 'حرق'),
            ),
            findsOneWidget,
            reason: 'The confirmed update must survive the old page response.',
          );
        }

        for (var step = 0; step < 12; step++) {
          final position = _position(t);
          if (position.extentAfter <= 1) break;
          position.jumpTo(position.maxScrollExtent);
          await _paint(t);
        }
        expect(service.requests, [
          initialRead,
          sortRead,
          (reviews, _oldest, _n.id, limit),
        ]);
        expect(_row(13), findsOneWidget);
        expect(service.writes, [expectedWrite]);
        expect(t.takeException(), isNull);
      } finally {
        await t.pumpWidget(const SizedBox.shrink());
        if (!service.settleRead.isCompleted) service.settleRead.complete();
        if (!service.settleWrite.isCompleted) service.settleWrite.complete();
        await t.pump();
      }
    }, skip: !AnimeWitcherAccountConfig.firebaseConfigured);
  }

  for (final deleteFirst in [true, false]) {
    final order = deleteFirst ? 'delete then stale sort' : 'sort then delete';
    testWidgets(
      'My Comments mutation race: $order',
      (t) async {
        final store = MemoryStorageService();
        final service = _DeleteRaceAccount(store);
        const initialRead = (false, _newest, null, 20);
        const sortRead = (false, _oldest, null, 20);
        const target = 'anime_list/fixture/comments/row-0';
        try {
          await _openFromProfile(
            t,
            service,
            store,
            NotificationService(),
            false,
          );
          expect(_row(1), findsOneWidget);
          expect(service.requests, [initialRead]);
          final manage = _manage(_label(0), 'إدارة التعليق').hitTestable();
          Future<Finder> openDelete() async {
            await t.tap(manage);
            await t.pumpAndSettle();
            await t.tap(find.text('حذف').hitTestable());
            await _paint(t);
            return find.byType(AlertDialog);
          }

          final cancelled = await openDelete();
          await t.tap(
            find
                .descendant(of: cancelled, matching: find.text('إلغاء'))
                .hitTestable(),
          );
          await _paint(t);
          expect(service.deleteRequests, isEmpty);
          expect(_row(0), findsOneWidget);

          final confirmed = await openDelete();
          await t.tap(
            find
                .descendant(of: confirmed, matching: find.text('حذف'))
                .hitTestable(),
          );
          await _paint(t);
          expect(service.deleteRequests, [target]);
          expect(service.deleted, isEmpty);
          expect(find.byType(LinearProgressIndicator), findsOneWidget);

          await t.tap(find.byKey(kMyCommentsSortButtonKey).hitTestable());
          await _paint(t);
          await t.tap(find.text('الأقدم').hitTestable().first);
          await _paint(t);
          expect(service.requests, [initialRead, sortRead]);
          expect(service.sortedSnapshot!.items.first.path, target);
          expect(find.byType(CommentListSkeleton), findsOneWidget);

          if (deleteFirst) {
            service.settleDelete.complete();
            await _paint(t);
            expect(service.deleted, {target});
            expect(find.byType(CommentListSkeleton), findsOneWidget);
          }
          service.settleRead.complete();
          await _paint(t);
          if (!deleteFirst) {
            final busyRow = find.text(_label(0));
            expect(busyRow, findsOneWidget);
            expect(t.getRect(_list()).overlaps(t.getRect(busyRow)), isTrue);
            expect(find.byType(LinearProgressIndicator), findsOneWidget);
            service.settleDelete.complete();
            await _paint(t);
          }

          expect(service.deleted, {target});
          expect(service.deleteRequests, [target]);
          expect(
            find.text(_label(0)),
            findsNothing,
            reason: 'A read captured before deletion must not resurrect the deleted row.',
          );
          expect(_row(1), findsOneWidget);
          expect(service.requests, [initialRead, sortRead]);
          expect(find.byType(CommentListSkeleton), findsNothing);

          for (var step = 0; step < 12; step++) {
            final position = _position(t);
            if (position.extentAfter <= 1) break;
            position.jumpTo(position.maxScrollExtent);
            await _paint(t);
          }
          expect(service.requests, [
            initialRead,
            sortRead,
            (false, _oldest, _n.id, 20),
          ]);
          expect(_row(13), findsOneWidget);
          expect(service.deleteRequests, [target]);
          expect(t.takeException(), isNull);
        } finally {
          await t.pumpWidget(const SizedBox.shrink());
          if (!service.settleRead.isCompleted) service.settleRead.complete();
          if (!service.settleDelete.isCompleted)
            service.settleDelete.complete();
          await t.pump();
        }
      },
      skip: !AnimeWitcherAccountConfig.firebaseConfigured,
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
  for (final (label, reviews) in [
    ('My Comments', false),
    ('My Reviews', true),
  ]) {
    testWidgets(
      '$label keyboard cannot reopen a busy card while other controls work',
      (t) async {
        final store = MemoryStorageService();
        final service = _BusyAccount(store);
        final english = reviews;
        final manage = english ? 'Manage comment' : 'إدارة التعليق';
        final edit = english ? 'Edit' : 'تعديل';
        final save = english ? 'Save' : 'حفظ';
        final delete = english ? 'Delete' : 'حذف';
        final first = _label(0);
        final second = _label(1);
        final firstPath = _BusyAccount.path(reviews, 0);
        final secondPath = _BusyAccount.path(reviews, 1);
        const changed = 'نص محدّث Arc 12';
        const redundant = 'تعديل مكرر غير مقصود';

        try {
          await _openFromProfile(
            t,
            service,
            store,
            NotificationService(),
            reviews,
            locale: Locale(english ? 'en' : 'ar'),
          );
          expect(_row(1), findsOneWidget);
          final a = _controlFocus(t, _manage(first, manage));
          final popup = find.descendant(
            of: _ownCard(first),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is PopupMenuButton<Object?> &&
                  widget.tooltip == manage,
            ),
          );
          final previousMenu = t.widget<PopupMenuButton<Object?>>(popup);
          final previousEditChoice = previousMenu
              .itemBuilder(t.element(popup))
              .whereType<PopupMenuItem<Object?>>()
              .first
              .value;
          expect(await _tabTo(t, a), isTrue);
          await _press(t, LogicalKeyboardKey.enter);
          expect(find.text(edit).hitTestable(), findsOneWidget);
          await _edit(t, edit: edit, save: save, text: changed);

          Finder pending() => find.descendant(
            of: _ownCard(first),
            matching: find.byType(LinearProgressIndicator),
          );
          expect(service.edits, [(firstPath, changed)]);
          expect(pending(), findsOneWidget);
          expect(_manage(first, manage).hitTestable(), findsNothing);
          // IgnorePointer is supposed to prevent hit-testing, not erase the
          // visible and spoken comment while an update is pending.
          expect(find.text(first), findsOneWidget);
          expect(
            t.getRect(_list()).overlaps(t.getRect(find.text(first))),
            isTrue,
          );
          final semantics = t.ensureSemantics();
          try {
            await t.pump();
            expect(t.getSemantics(find.text(first)).label, contains(first));
          } finally {
            semantics.dispose();
          }

          final busyFocused = await _tabTo(
            t,
            _controlFocus(t, _manage(first, manage)),
          );
          var busyMenuOpened = false;
          if (busyFocused) {
            await _press(t, LogicalKeyboardKey.enter);
            busyMenuOpened = find
                .text(edit)
                .hitTestable()
                .evaluate()
                .isNotEmpty;
            if (busyMenuOpened) {
              await _edit(t, edit: edit, save: save, text: redundant);
            }
          }
          debugPrint(
            '$label busy focus=$busyFocused menu=$busyMenuOpened '
            'edit calls=${service.edits.length}',
          );
          expect(
            (busyFocused, busyMenuOpened, service.edits.length),
            (false, false, 1),
            reason: 'Keyboard must not reopen or edit the same busy card.',
          );

          // Already captured popup callbacks cannot bypass the busy gate.
          // The production popup's action enum is private. Keep the actual
          // enum value above without widening the callback parameter type.
          final onSelected = (previousMenu as dynamic).onSelected as Function;
          Function.apply(onSelected, [previousEditChoice]);
          await _paint(t);
          expect(find.byType(AlertDialog), findsNothing);
          expect(service.edits, [(firstPath, changed)]);

          final sort = _controlFocus(t, find.byKey(kMyCommentsSortButtonKey));
          expect(await _tabTo(t, sort), isTrue);
          await _press(t, LogicalKeyboardKey.enter);
          expect(
            find.text(english ? 'Oldest' : 'الأقدم').hitTestable(),
            findsOneWidget,
          );
          await _press(t, LogicalKeyboardKey.escape);
          expect(sort.hasPrimaryFocus, isTrue);
          expect(service.requests, [
            (
              reviews,
              _newest,
              null,
              reviews ? kAnimeWitcherReviewsPageSize : 20,
            ),
          ]);

          final b = _controlFocus(t, _manage(second, manage));
          expect(await _tabTo(t, b), isTrue);
          await _press(t, LogicalKeyboardKey.enter);
          expect(find.text(edit).hitTestable(), findsOneWidget);
          await _press(t, LogicalKeyboardKey.escape);
          expect(b.hasPrimaryFocus, isTrue);
          expect(pending(), findsOneWidget);
          expect(service.edits, [(firstPath, changed)]);
          expect(service.deletes, isEmpty);

          if (reviews) {
            service.firstUpdate.completeError(StateError('fixture offline'));
          } else {
            service.firstUpdate.complete();
          }
          await _paint(t);
          expect(find.byType(LinearProgressIndicator), findsNothing);
          expect(
            b.hasPrimaryFocus,
            isTrue,
            reason: 'Finishing A must not steal focus from B.',
          );

          final readyA = reviews ? first : changed;
          final ready = _controlFocus(t, _manage(readyA, manage));
          expect(await _tabTo(t, ready), isTrue);
          await _press(t, LogicalKeyboardKey.enter);
          expect(find.text(edit).hitTestable(), findsOneWidget);
          if (reviews) {
            await _edit(t, edit: edit, save: save, text: changed);
            expect(service.edits, [(firstPath, changed), (firstPath, changed)]);
          } else {
            await _press(t, LogicalKeyboardKey.escape);
          }
          expect(find.text(changed).hitTestable(), findsOneWidget);

          // The second row shares A's document ID but has a different path.
          // Its confirmed delete must not affect A's edited row.
          expect(await _tabTo(t, b), isTrue);
          await _press(t, LogicalKeyboardKey.enter);
          await t.tap(find.text(delete).hitTestable());
          await _paint(t);
          final confirm = find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text(delete),
          );
          expect(service.deletes, isEmpty);
          expect(confirm.hitTestable(), findsOneWidget);
          await t.tap(confirm.hitTestable());
          await _paint(t);
          expect(service.deletes, [secondPath]);
          expect(_row(1), findsNothing);
          expect(find.text(changed).hitTestable(), findsOneWidget);
          expect(t.takeException(), isNull);
        } finally {
          await t.pumpWidget(const SizedBox.shrink());
          if (!service.firstUpdate.isCompleted) service.firstUpdate.complete();
          await t.pump();
        }
      },
      skip: !AnimeWitcherAccountConfig.firebaseConfigured,
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  for (final (label, reviews) in [
    ('My Comments', false),
    ('My Reviews', true),
  ]) {
    testWidgets(
      '$label resets pagination before scrolling for a new sort',
      (t) async {
        final store = MemoryStorageService();
        final service = _Account(store);
        await _openFromProfile(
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
