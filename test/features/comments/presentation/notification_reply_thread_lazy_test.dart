import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/account/animewitcher_account_models.dart';
import 'package:animewitcher/core/account/animewitcher_account_service.dart';
import 'package:animewitcher/core/account/animewitcher_comment_models.dart';
import 'package:animewitcher/core/account/firestore_rest_client.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/comments/presentation/animewitcher_replies_screen.dart';
import 'package:animewitcher/features/comments/presentation/widgets/animewitcher_comment_sort_control.dart';
import 'package:animewitcher/features/comments/presentation/widgets/comment_list_skeleton.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/test_fonts.dart';

const _parent = AnimeWitcherComment(
  id: 'root',
  path: 'manga_list/testing/comments/root',
  text: 'محتوى التعليق الأصلي',
  userId: 'author',
  userName: 'كاتب التعليق',
  likes: 0,
  replies: 120,
  spoiler: true,
  mangaId: 'testing',
  mangaName: 'عمل للاختبار',
);
const _rowLabel = 'محتوى الرد';
const _newestRow = 'نتيجة الترتيب الجديد';
const _skeleton = 'تعليق يحتوي على حرق — اضغط للعرض';
const _retry = 'تعذر تحميل الردود. إعادة المحاولة';
const _boundary = ValueKey('notification replies pixels');
final _date = DateTime(2024, 9, 12);

class _ReadProbe {
  final Map<int, int> reads = {};
  void reset() => reads.clear();
  int countFrom(int start) => reads.entries
      .where((entry) => entry.key >= start)
      .fold(0, (sum, entry) => sum + entry.value);
}

class _Reply extends AnimeWitcherComment {
  _Reply(this.probe, this.ordinal, {String? text, bool liked = false})
    : super(
        id: '$ordinal',
        path: '${_parent.path}/replies/$ordinal',
        text: text ?? '$_rowLabel $ordinal',
        userId: 'reply-$ordinal',
        userName: 'قارئ $ordinal',
        likes: liked ? 2 : 1,
        replies: 0,
        spoiler: false,
        likedByMe: liked,
        date: _date,
      );

  final _ReadProbe probe;
  final int ordinal;

  @override
  String get text {
    probe.reads.update(ordinal, (count) => count + 1, ifAbsent: () => 1);
    return super.text;
  }
}

class _Controller extends AnimeWitcherAccountController {
  @override
  Future<AnimeWitcherAccountSnapshot> build() async =>
      ref.read(animeWitcherAccountServiceProvider).snapshot;
}

class _Account extends AnimeWitcherAccountService {
  _Account({
    required this.pageCount,
    this.failFirst = false,
    this.failFirstNewest = false,
  }) : super(
         storage: StorageService(),
         secureStorage: SecureTokenStorage(StorageService()),
       );

  final int pageCount;
  final bool failFirst;
  final bool failFirstNewest;
  int _newestCalls = 0;
  final initial = Completer<void>();
  final probe = _ReadProbe();
  final cursors = <String?>[];
  final sorts = <AnimeWitcherCommentSort>[];
  final likes = <String>[];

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
  Future<AnimeWitcherCommentPage> loadReplies(
    AnimeWitcherComment parent, {
    AnimeWitcherCommentSort sort = AnimeWitcherCommentSort.newest,
    FirestoreDocument? cursor,
    int limit = 20,
  }) async {
    expect(parent, same(_parent));
    expect(limit, 20);
    cursors.add(cursor?.id);
    sorts.add(sort);
    if (cursors.length == 1) {
      await initial.future;
      if (failFirst) throw StateError('offline first page');
    }
    if (sort == AnimeWitcherCommentSort.newest) {
      if (_newestCalls++ == 0 && failFirstNewest) {
        throw StateError('offline first page for newest sort');
      }
      return AnimeWitcherCommentPage(
        items: [_Reply(probe, 200, text: _newestRow)],
        cursor: null,
        hasMore: false,
      );
    }
    if (pageCount == 0) {
      return const AnimeWitcherCommentPage(
        items: [],
        cursor: null,
        hasMore: false,
      );
    }
    final page = cursor == null ? 0 : int.parse(cursor.id) + 1;
    final hasMore = page + 1 < pageCount;
    final first = page == 0 ? 0 : 20 + (page - 1) * 19;
    return AnimeWitcherCommentPage(
      items: [
        if (page > 0) _Reply(probe, first - 1, text: 'مكرر من الصفحة السابقة'),
        for (var i = 0; i < (page == 0 ? 20 : 19); i++)
          _Reply(probe, first + i),
      ],
      cursor: hasMore
          ? FirestoreDocument(id: '$page', path: 'test/$page', fields: {})
          : null,
      hasMore: hasMore,
    );
  }

  @override
  Future<AnimeWitcherComment> toggleCommentLike(
    AnimeWitcherComment comment,
  ) async {
    likes.add(comment.id);
    return _Reply(probe, int.parse(comment.id), liked: true);
  }
}

Future<void> _mount(
  WidgetTester tester,
  _Account account, {
  double width = 390,
  double height = 844,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.reset);
  await tester.runAsync(TestFonts.loadWalkthroughFonts);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        animeWitcherAccountServiceProvider.overrideWithValue(account),
        animeWitcherAccountControllerProvider.overrideWith(_Controller.new),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(fontFamily: 'NotoSansArabic'),
        home: const RepaintBoundary(
          key: _boundary,
          child: AnimeWitcherRepliesScreen(
            parentComment: _parent,
            showParent: true,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(account.cursors, [null]);
}

Future<void> _step(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pump();
}

ScrollPosition _position(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    )
    .position;

Future<void> _pixels(WidgetTester tester, String label) async {
  final digest = await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_boundary),
    );
    final image = await boundary.toImage();
    try {
      final pixels = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256
          .convert(
            pixels.buffer.asUint8List(
              pixels.offsetInBytes,
              pixels.lengthInBytes,
            ),
          )
          .toString();
    } finally {
      image.dispose();
    }
  });
  expect(digest, isNotNull);
  debugPrint('AW_NOTIFICATION_REPLY_RGBA $label $digest');
}

void _checkOffscreen(_ReadProbe probe, String label, int start) {
  final offscreen = probe.countFrom(start);
  debugPrint('AW_NOTIFICATION_REPLY_WORK $label offscreen=$offscreen');
  if (Platform.environment['AW_NOTIFICATION_REPLIES_STOCK'] == '1') {
    expect(offscreen, greaterThanOrEqualTo(10));
  } else {
    expect(offscreen, 0);
  }
}

void main() {
  testWidgets(
    'Arabic notification thread lazily builds long paginated replies',
    (tester) async {
      final account = _Account(pageCount: 6);
      await _mount(tester, account);
      expect(find.text(_skeleton), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(CommentListSkeleton), findsOneWidget);
      await _pixels(tester, 'loading');

      account.probe.reset();
      account.initial.complete();
      await _step(tester);
      expect(find.text('التعليق الأصلي').hitTestable(), findsOneWidget);
      expect(find.text('عمل للاختبار').hitTestable(), findsOneWidget);
      expect(find.text(_parent.text), findsNothing);
      expect(find.text('$_rowLabel 0').hitTestable(), findsOneWidget);
      _checkOffscreen(account.probe, 'initial_page', 10);
      await _pixels(tester, 'first_page');

      await tester.tap(find.text(_skeleton));
      await tester.pumpAndSettle();
      expect(find.text(_parent.text).hitTestable(), findsOneWidget);
      await _pixels(tester, 'revealed');

      for (var i = 0; i < 100 && account.cursors.length < 6; i++) {
        final position = _position(tester);
        position.jumpTo(
          math.min(position.pixels + 600, position.maxScrollExtent),
        );
        await _step(tester);
      }
      expect(account.cursors, [null, '0', '1', '2', '3', '4']);
      expect(account.sorts, List.filled(6, AnimeWitcherCommentSort.oldest));
      for (var i = 0; i < 15; i++) {
        final position = _position(tester);
        position.jumpTo(position.maxScrollExtent);
        await _step(tester);
        if (find.text('$_rowLabel 114').hitTestable().evaluate().isNotEmpty)
          break;
      }
      expect(find.text('$_rowLabel 114').hitTestable(), findsOneWidget);
      expect(find.text('مكرر من الصفحة السابقة'), findsNothing);

      _position(tester).jumpTo(0);
      await tester.pumpAndSettle();
      account.probe.reset();
      await tester.tap(
        find.byIcon(Icons.favorite_border_rounded).hitTestable().first,
      );
      await tester.pumpAndSettle();
      expect(account.likes, ['0']);
      expect(find.byIcon(Icons.favorite_rounded).hitTestable(), findsOneWidget);
      expect(_position(tester).pixels, 0);
      _checkOffscreen(account.probe, 'like_after_six_pages', 10);
      await _pixels(tester, 'liked');
      expect(account.cursors.length, 6);

      tester
          .widget<AnimeWitcherCommentSortControl>(
            find.byType(AnimeWitcherCommentSortControl),
          )
          .onSelected(AnimeWitcherCommentSort.newest.name);
      await tester.pumpAndSettle();
      expect(account.cursors.last, isNull);
      expect(account.sorts.last, AnimeWitcherCommentSort.newest);
      expect(find.text('نتيجة الترتيب الجديد').hitTestable(), findsOneWidget);
      expect(find.text(_parent.text).hitTestable(), findsOneWidget);
      await _pixels(tester, 'new_sort');
    },
  );

  testWidgets('a failed sort cannot append new-order replies to old rows', (
    tester,
  ) async {
    // The old collection is terminal. Any subsequent cursor-less request
    // caused only by scrolling would belong to the still uncommitted sort.
    final account = _Account(pageCount: 1, failFirstNewest: true);
    await _mount(tester, account);
    account.initial.complete();
    await tester.pumpAndSettle();
    expect(find.text('$_rowLabel 0').hitTestable(), findsOneWidget);
    expect(account.cursors, [null]);

    Future<void> chooseNewest() async {
      await tester.tap(find.byTooltip('ترتيب الردود').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.text('الأحدث').hitTestable().first);
      await tester.pumpAndSettle();
    }

    await chooseNewest();
    expect(account.cursors, [null, null]);
    expect(account.sorts, [
      AnimeWitcherCommentSort.oldest,
      AnimeWitcherCommentSort.newest,
    ]);
    expect(find.text('$_rowLabel 0').hitTestable(), findsOneWidget);
    expect(find.text(_newestRow), findsNothing);

    for (var i = 0; i < 50; i++) {
      final position = _position(tester);
      if (position.extentAfter < 1) break;
      position.jumpTo(
        math.min(position.maxScrollExtent, position.pixels + 420),
      );
      await _step(tester);
    }
    expect(_position(tester).extentAfter, lessThan(1));
    expect(find.text('$_rowLabel 19').hitTestable(), findsOneWidget);
    expect(
      find.text(_newestRow),
      findsNothing,
      reason: 'Scroll must not mix an uncommitted order into the old rows.',
    );
    expect(account.cursors, [null, null]);

    // Explicit recovery must replace, not append to, the prior collection.
    _position(tester).jumpTo(0);
    await _step(tester);
    final retry = find.text(_retry).hitTestable();
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(account.cursors, [null, null, null]);
    expect(account.sorts.last, AnimeWitcherCommentSort.newest);
    expect(find.text(_newestRow).hitTestable(), findsOneWidget);
    expect(find.text('$_rowLabel 0'), findsNothing);
    expect(find.text(_retry), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('short notification thread keeps retry and empty states', (
    tester,
  ) async {
    final account = _Account(pageCount: 0, failFirst: true);
    await _mount(tester, account, width: 850, height: 640);
    account.initial.complete();
    await tester.pumpAndSettle();
    expect(find.text(_retry).hitTestable(), findsOneWidget);
    expect(find.text(_skeleton).hitTestable(), findsOneWidget);
    await _pixels(tester, 'inline_error');
    await tester.tap(find.text(_retry));
    await tester.pumpAndSettle();
    expect(account.cursors, [null, null]);
    expect(find.text(_retry), findsNothing);
    expect(find.text('لا توجد ردود بعد.').hitTestable(), findsOneWidget);
    expect(find.text('التعليق الأصلي').hitTestable(), findsOneWidget);
    expect(account.probe.reads, isEmpty);
    await _pixels(tester, 'retry_empty');
  });
}
