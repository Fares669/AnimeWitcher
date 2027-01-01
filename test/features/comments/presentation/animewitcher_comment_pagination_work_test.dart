import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_comments_screen.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_replies_screen.dart';
import 'package:animewitcher/features/comments/presentation/widgets/animewitcher_comment_sort_control.dart';
import 'package:animewitcher/features/comments/presentation/widgets/comment_reaction_button.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/animewitcher_profile_link.dart';
import 'package:animewitcher/shared/widgets/mouse_drag_refresh_indicator.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _target = AnimeWitcherCommentTarget(
  collectionPath: 'anime_list/offline/comments',
  sourceDocumentPath: 'anime_list/offline',
  title: 'قائمة محلية',
);
const _pageCount = 7;
const _batch = 18;
const _expectedPriorReads = 18;

class _PathProbe {
  int page = 0;
  bool active = false;
  int prior = 0;
  int incoming = 0;

  void read(int creationPage) {
    if (!active ||
        !StackTrace.current.toString().contains('CommentPager.loadMore')) {
      return;
    }
    if (creationPage == page) {
      incoming++;
    } else {
      prior++;
    }
  }
}

class _Row extends AnimeWitcherComment {
  _Row(this.probe, this.creationPage, int ordinal, {String? body})
    : super(
        id: '$ordinal',
        path: '${_target.collectionPath}/$ordinal',
        text: body ?? 'التعليق رقم $ordinal',
        userId: ordinal == 0 ? 'me' : 'guest',
        userName: 'قارئ',
        likes: 1,
        replies: ordinal == 0 ? 1 : 0,
        spoiler: false,
      );

  final _PathProbe probe;
  final int creationPage;

  @override
  String get path {
    probe.read(creationPage);
    return super.path;
  }
}

class _AccountController extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      ref.read(animeWitcherAccountServiceProvider).snapshot;
}

class _Pages extends AnimeWitcherAccountService {
  _Pages()
    : super(
        storage: StorageService(),
        secureStorage: SecureTokenStorage(StorageService()),
      );

  final _PathProbe probe = _PathProbe();
  final List<String?> cursors = [];
  final List<AnimeWitcherCommentSort> sorts = [];
  var replyLoads = 0;
  var posted = false;

  @override
  bool get isSignedIn => true;

  @override
  AnimeWitcherAccountSnapshot get snapshot => const AnimeWitcherAccountSnapshot(
    profile: AnimeWitcherProfile(
      documentId: 'me',
      uid: 'me',
      signInMethod: AnimeWitcherSignInMethod.email,
      userName: 'قارئ',
    ),
  );

  @override
  bool ownsComment(AnimeWitcherComment comment) => comment.userId == 'me';

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    expect(target, _target);
    expect(limit, 20);
    cursors.add(cursor?.id);
    sorts.add(sort);
    if (posted || sort == AnimeWitcherCommentSort.oldest) {
      return AnimeWitcherCommentPage(
        items: [
          _Row(probe, 0, 200, body: posted ? 'نص بعد النشر' : 'ترتيب معكوس'),
        ],
        cursor: null,
        hasMore: false,
      );
    }
    final page = cursor == null ? 0 : int.parse(cursor.id) + 1;
    probe.page = page;
    final hasMore = page + 1 < _pageCount;
    return AnimeWitcherCommentPage(
      items: [
        if (page > 0)
          _Row(probe, page, page * _batch - 1, body: 'نسخة من الصفحة السابقة'),
        for (var i = 0; i < _batch; i++) _Row(probe, page, page * _batch + i),
        if (page > 0)
          _Row(probe, page, page * _batch, body: 'نسخة من الصفحة نفسها'),
      ],
      cursor: FirestoreDocument(id: '$page', path: 'offline/$page', fields: {}),
      hasMore: hasMore,
    );
  }

  @override
  Future<AnimeWitcherCommentPage> loadReplies(
    AnimeWitcherComment parent, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.oldest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    expect(parent.id, '0');
    replyLoads++;
    return AnimeWitcherCommentPage(
      items: [_Row(probe, 0, 500, body: 'رد من الاختبار')],
      cursor: null,
      hasMore: false,
    );
  }

  @override
  Future<void> deleteOwnComment(AnimeWitcherComment comment) async {
    expect(comment.id, '0');
  }

  @override
  Future<AnimeWitcherComment> toggleCommentLike(
    AnimeWitcherComment comment,
  ) async {
    expect(comment.id, '1');
    return comment.copyWith(likes: 2, likedByMe: true);
  }

  @override
  Future<void> publishComment(
    AnimeWitcherCommentTarget target,
    String rawComment, {
    bool spoiler = false,
  }) async {
    expect(rawComment, 'نشر محلي');
    expect(spoiler, isFalse);
    posted = true;
  }
}

Finder _list() => find.byWidgetPredicate(
  (widget) => widget is ListView && widget.controller != null,
);

ScrollableState _scroll(WidgetTester tester) => tester.state(
  find.descendant(of: _list(), matching: find.byType(Scrollable)),
);

Future<void> _step(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 220));
  await tester.pump();
}

class _AgeComment extends AnimeWitcherComment {
  _AgeComment(int i)
    : currentDate = i == 0
          ? DateTime.now().subtract(const Duration(hours: 2, minutes: 20))
          : null,
      super(
        id: 'like-$i',
        path: 'anime_list/offline/comments/like-$i',
        text: 'رد اختبار $i',
        userId: 'guest',
        userName: 'قارئ',
        likes: 1,
        replies: 0,
        spoiler: false,
      );

  DateTime? currentDate;
  @override
  DateTime? get date => currentDate;
}

class _HeldLikes extends _Pages {
  final rows = <AnimeWitcherComment>[for (var i = 0; i < 5; i++) _AgeComment(i)];
  final requests = <AnimeWitcherComment>[];
  final gates = <Completer<AnimeWitcherComment>>[];
  Object session = Object();
  String viewer = 'me';
  String? extraOwnedPath;

  @override
  Object get animeLibrarySessionIdentity => session;

  @override
  AnimeWitcherAccountSnapshot get snapshot => AnimeWitcherAccountSnapshot(
    profile: AnimeWitcherProfile(
      documentId: viewer,
      uid: viewer,
      signInMethod: AnimeWitcherSignInMethod.email,
      userName: 'Viewer',
    ),
  );

  @override
  bool ownsComment(AnimeWitcherComment comment) =>
      comment.userId == viewer || comment.path == extraOwnedPath;

  @override
  Future<AnimeWitcherCommentPage> loadComments(
    AnimeWitcherCommentTarget target, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    expect(target, _target);
    cursors.add(cursor?.id);
    return AnimeWitcherCommentPage(
      items: List.of(rows),
      cursor: null,
      hasMore: false,
    );
  }

  @override
  Future<AnimeWitcherComment> toggleCommentLike(AnimeWitcherComment comment) {
    requests.add(comment);
    final gate = Completer<AnimeWitcherComment>();
    gates.add(gate);
    return gate.future;
  }

  AnimeWitcherComment toggledLast() => requests.last.copyWith(
    likedByMe: !requests.last.likedByMe,
    likes: requests.last.likedByMe
        ? requests.last.likes - 1
        : requests.last.likes + 1,
  );

  void acceptLast() {
    final result = toggledLast();
    rows[rows.indexWhere((row) => row.path == result.path)] = result;
    gates.last.complete(result);
  }
}

class _LikeViewer extends _AccountController {
  void sync() {
    state = AsyncData(ref.read(animeWitcherAccountServiceProvider).snapshot);
  }
}

const _likeFrame = ValueKey('comment-like-pending-frame');

Future<String> _likePixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_likeFrame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256
          .convert(bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes))
          .toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  testWidgets('held comment likes update only the affected card on pending edges', (
    t,
  ) async {
    t.view.physicalSize = const Size(430, 1200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final account = _HeldLikes();
    final notices = NotificationService();
    final viewer = _LikeViewer();
    final container = ProviderContainer(
      overrides: [
        animeWitcherAccountServiceProvider.overrideWithValue(account),
        animeWitcherAccountControllerProvider.overrideWith(() => viewer),
        notificationServiceProvider.overrideWithValue(notices),
      ],
    );
    addTearDown(() {
      container.dispose();
      notices.dispose();
    });
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => RepaintBoundary(key: _likeFrame, child: child!),
          home: const AnimeWitcherCommentsScreen(target: _target),
        ),
      ),
    );
    await t.pumpAndSettle();
    final route = find.byType(AnimeWitcherCommentsScreen);
    final field = find.byType(TextField);
    Finder card(int i) => find.ancestor(
      of: find.text(account.rows[i].text),
      matching: find.byType(Material),
    ).first;
    Finder like(int i) => find.descendant(
      of: card(i),
      matching: find.byType(CommentReactionButton),
    ).first;
    Finder author(int i) => find.descendant(
      of: card(i),
      matching: find.byType(AnimeWitcherProfileLink),
    );
    CommentReactionButton state(int i) => t.widget<CommentReactionButton>(like(i));
    expect(account.cursors, [null]);
    expect(route, findsOneWidget);
    expect(Directionality.of(t.element(route)), TextDirection.rtl);
    expect(find.text('منذ ساعتين'), findsOneWidget);
    for (var i = 0; i < 5; i++) {
      expect(card(i), findsOneWidget);
      expect(author(i), findsOneWidget);
      expect(like(i).hitTestable(), findsOneWidget);
    }

    // A retained action while the draft owns focus must not disturb the draft.
    await t.enterText(field, 'مسودة لا تختفي');
    await t.pumpAndSettle();
    final editor = t.widget<TextField>(field).controller!;
    final draftFocus = FocusManager.instance.primaryFocus;
    state(1).onTap();
    await t.pump(const Duration(milliseconds: 16));
    expect(state(1).busy, isTrue);
    expect(FocusManager.instance.primaryFocus, same(draftFocus));
    account.gates.last.complete(account.requests.last);
    await t.pumpAndSettle();
    expect(state(1).busy, isFalse);
    expect(FocusManager.instance.primaryFocus, same(draftFocus));
    expect(editor.text, 'مسودة لا تختفي');
    draftFocus?.unfocus();
    await t.pumpAndSettle();

    final routeElement = t.element(route);
    final cards = <Element>{for (var i = 0; i < 5; i++) t.element(card(i))};
    final authors = <Element>{for (var i = 0; i < 5; i++) t.element(author(i))};
    expect(cards, hasLength(5));
    expect(authors, hasLength(5));
    var screenBuilds = 0, cardBuilds = 0, authorBuilds = 0;
    (int, int, int) counts() => (screenBuilds, cardBuilds, authorBuilds);
    (int, int, int) delta((int, int, int) before) => (
      screenBuilds - before.$1,
      cardBuilds - before.$2,
      authorBuilds - before.$3,
    );
    final started = <(int, int, int)>[];
    final ended = <(int, int, int)>[];
    final pendingFrames = <String>[];
    final settledFrames = <String>[await _likePixels(t)];
    final oldHook = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      oldHook?.call(element, builtOnce);
      if (identical(element, routeElement)) screenBuilds++;
      if (cards.contains(element)) cardBuilds++;
      if (authors.contains(element)) authorBuilds++;
    };
    try {
      final targets = [1, 2, 3, 4, 1, 2];
      for (var step = 0; step < targets.length; step++) {
        final i = targets[step];
        final old = state(i);
        final oldCount = old.count;
        final oldLiked = old.selected!;
        final previousRequests = account.requests.length;
        var before = counts();
        await t.tap(like(i).hitTestable());
        await t.pump(const Duration(milliseconds: 16));
        await t.pump(const Duration(milliseconds: 100));
        started.add(delta(before));
        expect(account.requests, hasLength(previousRequests + 1));
        expect(account.requests.last.id, account.rows[i].id);
        expect(state(i).busy, isTrue);
        for (var other = 0; other < 5; other++) {
          if (other != i) expect(state(other).busy, isFalse);
        }
        expect(state(i).count, oldCount);
        expect(state(i).selected, oldLiked);
        expect(t.widget<TextField>(field).controller, same(editor));
        expect(editor.text, 'مسودة لا تختفي');
        pendingFrames.add(await _likePixels(t));

        before = counts();
        if (step == 0) {
          // The visible busy control must reject another physical tap too.
          await t.tap(like(i).hitTestable());
        }
        old.onTap(); // Retained pre-pending callback also obeys the guard.
        await t.pump(const Duration(milliseconds: 16));
        expect(account.requests, hasLength(previousRequests + 1));
        expect(delta(before), (0, 0, 0));

        before = counts();
        final failed = step == targets.length - 1;
        if (failed) {
          account.gates.last.completeError(StateError('fixture-like-failure'));
        } else {
          account.acceptLast();
        }
        await t.pumpAndSettle();
        ended.add(delta(before));
        expect(state(i).busy, isFalse);
        expect(state(i).selected, failed ? oldLiked : !oldLiked);
        expect(state(i).count, failed ? oldCount : (oldLiked ? oldCount - 1 : oldCount + 1));
        expect(t.widget<TextField>(field).controller, same(editor));
        for (var other = 0; other < 5; other++) {
          expect(cards, contains(t.element(card(other))));
          expect(authors, contains(t.element(author(other))));
        }
        settledFrames.add(await _likePixels(t));
      }
    } finally {
      debugOnRebuildDirtyWidget = oldHook;
    }
    debugPrint(
      'COMMENT_LIKE_PENDING starts=$started ends=$ended '
      'pendingFrames=${pendingFrames.join(",")} settledFrames=${settledFrames.join(",")}',
    );
    const baseline = bool.fromEnvironment('COMMENT_LIKE_PENDING_BASELINE');
    expect(started, List<(int, int, int)>.filled(6, baseline ? (1, 5, 5) : (0, 1, 1)));
    expect(ended, [for (var i = 0; i < 5; i++) (1, 5, 5), baseline ? (1, 5, 5) : (0, 1, 1)]);
    expect(notices.toasts.single.type, ToastType.error);
    expect(notices.toasts.single.message, 'حدث خطأ. حاول مرة أخرى.');

    // Incidental time and ownership refresh on another row stays exact.
    final age = account.rows.first as _AgeComment;
    age.currentDate = DateTime.now().subtract(const Duration(hours: 3, minutes: 20));
    account.extraOwnedPath = age.path;
    await t.tap(like(3).hitTestable());
    await t.pump(const Duration(milliseconds: 16));
    expect(find.text('منذ 3 ساعات'), findsOneWidget);
    expect(find.descendant(of: card(0), matching: find.byTooltip('إدارة التعليق')), findsOneWidget);
    account.extraOwnedPath = null;
    account.gates.last.complete(account.requests.last);
    await t.pumpAndSettle();
    expect(find.descendant(of: card(0), matching: find.byTooltip('إدارة التعليق')), findsNothing);
    expect(find.descendant(of: card(0), matching: find.byTooltip('الإبلاغ عن تعليق')), findsOneWidget);

    // A refresh can already contain the acknowledged marker. Releasing the
    // held response may not add a second delta or leave the button busy.
    await t.tap(like(4).hitTestable());
    await t.pump(const Duration(milliseconds: 16));
    final refreshed = account.toggledLast();
    account.rows[4] = refreshed;
    await t.widget<MouseDragRefreshIndicator>(find.byType(MouseDragRefreshIndicator)).onRefresh();
    await t.pump(const Duration(milliseconds: 16));
    expect(account.cursors, [null, null]);
    expect(state(4).selected, refreshed.likedByMe);
    expect(state(4).count, refreshed.likes);
    account.gates.last.complete(refreshed);
    await t.pumpAndSettle();
    expect(state(4).busy, isFalse);
    expect(state(4).count, refreshed.likes);

    // Same service, new account/session: stale held response cannot patch
    // the new viewer's row, and its pending UI still settles on completion.
    final staleState = state(3);
    await t.tap(like(3).hitTestable());
    await t.pump(const Duration(milliseconds: 16));
    account.session = Object();
    account.viewer = 'other-viewer';
    viewer.sync();
    await t.pump(const Duration(milliseconds: 16));
    expect(state(3).busy, isTrue);
    account.gates.last.complete(account.toggledLast());
    await t.pumpAndSettle();
    expect(state(3).busy, isFalse);
    expect(state(3).selected, staleState.selected);
    expect(state(3).count, staleState.count);
    expect(editor.text, 'مسودة لا تختفي');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Arabic Comments appends without revisiting prior paths', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final account = _Pages();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          animeWitcherAccountServiceProvider.overrideWithValue(account),
          animeWitcherAccountControllerProvider.overrideWith(
            _AccountController.new,
          ),
        ],
        child: const MaterialApp(
          locale: Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: AnimeWitcherCommentsScreen(target: _target),
        ),
      ),
    );
    await _step(tester);
    expect(find.text('التعليقات'), findsOneWidget);
    expect(find.text('التعليق رقم 0'), findsOneWidget);
    expect(account.cursors, [null]);
    account.probe.active = true;
    for (
      var jump = 0;
      account.cursors.length < _pageCount && jump < 30;
      jump++
    ) {
      final position = _scroll(tester).position;
      position.jumpTo(position.maxScrollExtent);
      await _step(tester);
    }
    account.probe.active = false;
    expect(account.cursors, [null, '0', '1', '2', '3', '4', '5']);
    final list = tester.widget<ListView>(_list());
    expect(
      list.childrenDelegate.estimatedChildCount,
      2 * _pageCount * _batch - 1,
    );
    expect(account.probe.incoming, 6 * 20);
    expect(account.probe.prior, _expectedPriorReads);
    debugPrint(
      'comments route pager path reads: prior=${account.probe.prior} '
      'incoming=${account.probe.incoming} rows=${_pageCount * _batch}',
    );

    final position = _scroll(tester).position;
    position.jumpTo(position.maxScrollExtent);
    await _step(tester);
    position.jumpTo(position.maxScrollExtent);
    await _step(tester);
    expect(find.text('التعليق رقم 125').hitTestable(), findsOneWidget);
    expect(find.text('نسخة من الصفحة السابقة'), findsNothing);
    expect(find.text('نسخة من الصفحة نفسها'), findsNothing);
    position.jumpTo(0);
    await _step(tester);
    await tester.tap(find.byTooltip('الردود').hitTestable().first);
    await tester.pumpAndSettle();
    expect(find.byType(AnimeWitcherRepliesScreen), findsOneWidget);
    expect(find.text('رد من الاختبار'), findsOneWidget);
    expect(account.replyLoads, 1);
    Navigator.of(tester.element(find.byType(AnimeWitcherRepliesScreen))).pop();
    await tester.pumpAndSettle();
    expect(find.text('التعليق رقم 0').hitTestable(), findsOneWidget);
    expect(account.cursors.length, 7);
    final like = find.byTooltip('إعجاب').hitTestable().at(1);
    await tester.tap(like);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.favorite_rounded), findsOneWidget);
    // Actual delete and publish interactions use only local fixture writes.
    await tester.tap(find.byTooltip('إدارة التعليق').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('حذف'));
    await tester.pumpAndSettle();
    final confirm = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('حذف'),
    );
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(find.text('التعليق رقم 0'), findsNothing);
    final sort = tester.widget<AnimeWitcherCommentSortControl>(
      find.byType(AnimeWitcherCommentSortControl),
    );
    sort.onSelected(AnimeWitcherCommentSort.oldest.name);
    await tester.pumpAndSettle();
    expect(account.sorts.last, AnimeWitcherCommentSort.oldest);
    expect(find.text('ترتيب معكوس').hitTestable(), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'نشر محلي');
    await tester.tap(find.byTooltip('نشر'));
    await tester.pumpAndSettle();
    expect(account.posted, isTrue);
    expect(account.cursors.last, isNull);
    expect(find.text('نص بعد النشر').hitTestable(), findsOneWidget);
    // The product success toast has a delayed removal even after settling.
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });
}
