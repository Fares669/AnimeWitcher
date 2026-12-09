import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/anime3rb_account_service.dart';
import 'package:animewitcher/core/account/anime3rb_comment_models.dart';
import 'package:animewitcher/core/account/anime3rb_comments_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/comments/presentation/anime3rb_comments_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/animated_sort_menu_button.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/test_fonts.dart';

const _target = Anime3rbCommentTarget(
  pageUrl: 'https://example.test/episodes/fixture',
  title: 'حلقة تجريبية',
  isEpisode: true,
);
const _rowText = 'تعليق';
const _duplicateText = 'نسخة لا تستبدل تعليقًا ظاهرًا';
const _boundary = ValueKey('Arabic Anime3rb comment screen');

class _UnusedAccountBackend implements Anime3rbAccountBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Account transport must not be used');
}

class _UnusedCommentsBackend implements Anime3rbCommentsBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Comment transport must not be used');
}

class _PageProbe {
  int measuringPage = -1;
  final priorReads = <int, int>{};

  void read(int creationPage) {
    final page = measuringPage;
    if (page < 0 || creationPage >= page) return;
    final stack = StackTrace.current.toString();
    if (!stack.contains('_Anime3rbCommentsScreenState._loadMore') &&
        !stack.contains('_Anime3rbCommentsScreenState._appendTopLevelPage')) {
      return;
    }
    priorReads.update(page, (count) => count + 1, ifAbsent: () => 1);
  }
}

class _Row extends Anime3rbComment {
  _Row(this.probe, this.creationPage, int ordinal, {String? text})
    : super(
        uuid: '00000000-397e-4b40-8800-${ordinal.toString().padLeft(12, '0')}',
        author: const Anime3rbCommentAuthor(uuid: 'author', name: 'قارئ'),
        bodyHtml: '',
        bodyText: text ?? '$_rowText $ordinal',
        createdAt: DateTime(2024, 6, 6),
      );

  final _PageProbe probe;
  final int creationPage;

  @override
  String get uuid {
    probe.read(creationPage);
    return super.uuid;
  }
}

class _Pages extends Anime3rbCommentsService {
  _Pages(this.account, {required this.long})
    : super(accountService: account, backend: _UnusedCommentsBackend());

  final Anime3rbAccountService account;
  final bool long;
  final probe = _PageProbe();
  final cursors = <String?>[];
  final sorts = <Anime3rbCommentSort>[];

  @override
  Future<Anime3rbCommentPage> loadComments(
    Anime3rbCommentTarget target, {
    Anime3rbCommentSort sort = Anime3rbCommentSort.popular,
    String? cursor,
    int limit = 20,
  }) async {
    expect(target, same(_target));
    expect(limit, 20);
    cursors.add(cursor);
    sorts.add(sort);
    final page = cursor == null ? 0 : int.parse(cursor) + 1;
    probe.measuringPage = long && page >= 7 ? page : -1;
    if (sort == Anime3rbCommentSort.latest || (long && page == 8)) {
      return const Anime3rbCommentPage(topic: 'fixture', items: []);
    }
    if (!long) {
      return Anime3rbCommentPage(
        topic: 'fixture',
        nextCursor: page == 0 ? '0' : null,
        hasMore: page == 0,
        items: page == 0
            ? [for (var i = 0; i < 6; i++) _Row(probe, page, i)]
            : [
                _Row(probe, page, 5, text: _duplicateText),
                _Row(probe, page, 6),
                _Row(probe, page, 6, text: _duplicateText),
              ],
      );
    }
    final first = page == 0 ? 0 : 20 + (page - 1) * 19;
    return Anime3rbCommentPage(
      topic: 'fixture',
      nextCursor: '$page',
      hasMore: true,
      items: page == 7
          ? [
              for (var i = 0; i < 20; i++)
                _Row(probe, page, i, text: _duplicateText),
            ]
          : [
              if (page > 0) _Row(probe, page, first - 1, text: _duplicateText),
              for (var i = 0; i < (page == 0 ? 20 : 19); i++)
                _Row(probe, page, first + i),
            ],
    );
  }
}

Future<_Pages> _mount(WidgetTester tester, {required bool long}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  await tester.runAsync(TestFonts.loadWalkthroughFonts);
  final account = Anime3rbAccountService(
    tokenStorage: SecureTokenStorage(StorageService()),
    backend: _UnusedAccountBackend(),
  );
  addTearDown(account.dispose);
  final pages = _Pages(account, long: long);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        anime3rbAccountServiceProvider.overrideWithValue(account),
        anime3rbCommentsServiceProvider.overrideWithValue(pages),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(fontFamily: 'NotoSansArabic'),
        home: const RepaintBoundary(
          key: _boundary,
          child: Anime3rbCommentsScreen(target: _target),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 180));
  expect(pages.cursors, [null]);
  expect(find.text('$_rowText 0').hitTestable(), findsOneWidget);
  return pages;
}

Finder _controllerList() => find.byWidgetPredicate(
  (widget) => widget is ListView && widget.controller != null,
);

ScrollPosition _position(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(of: _controllerList(), matching: find.byType(Scrollable)),
    )
    .position;

Future<void> _step(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 160));
  await tester.pump();
}

Future<void> _reachPage(
  WidgetTester tester,
  _Pages pages,
  int requestCount,
) async {
  for (var i = 0; i < 220 && pages.cursors.length < requestCount; i++) {
    final pos = _position(tester);
    final next = math.min(pos.maxScrollExtent, pos.pixels + 1800);
    if (next == pos.pixels) {
      pos.jumpTo(math.max(0.0, pos.pixels - 600));
      await _step(tester);
    } else {
      pos.jumpTo(next);
      await _step(tester);
    }
  }
  expect(pages.cursors.length, requestCount);
}

Future<void> _pixels(WidgetTester tester, String label) async {
  final digest = await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_boundary),
    );
    final frame = await boundary.toImage();
    try {
      final bytes = (await frame.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return sha256
          .convert(
            bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
          )
          .toString();
    } finally {
      frame.dispose();
    }
  });
  expect(digest, isNotNull);
  debugPrint('AW_ANIME3RB_COMMENTS_RGBA $label $digest');
}

void main() {
  testWidgets(
    'Anime3rb Comment scroll preserves original rows and terminal cursor',
    (tester) async {
      final pages = await _mount(tester, long: true);
      await _reachPage(tester, pages, 9);
      expect(pages.cursors, [null, for (var i = 0; i < 8; i++) '$i']);
      expect(pages.sorts, List.filled(9, Anime3rbCommentSort.popular));
      // 134 original rows; no spinner or duplicates at the terminal page.
      expect(
        tester
            .widget<ListView>(_controllerList())
            .childrenDelegate
            .estimatedChildCount,
        2 * 134 - 1,
      );
      for (var i = 0; i < 12; i++) {
        final pos = _position(tester);
        pos.jumpTo(pos.maxScrollExtent);
        await _step(tester);
        if (find.text('$_rowText 133').hitTestable().evaluate().isNotEmpty)
          break;
      }
      expect(find.text('$_rowText 133').hitTestable(), findsOneWidget);
      expect(find.text(_duplicateText), findsNothing);
      expect(pages.cursors.length, 9);
      await _pixels(tester, 'terminal');
      _position(tester).jumpTo(0);
      await tester.pumpAndSettle();
      expect(find.text('$_rowText 0').hitTestable(), findsOneWidget);
      expect(find.text(_duplicateText), findsNothing);
      final overlap = pages.probe.priorReads[7] ?? 0;
      final empty = pages.probe.priorReads[8] ?? 0;
      debugPrint('AW_ANIME3RB_COMMENTS_WORK overlap=$overlap empty=$empty');
      final stock = Platform.environment['AW_ANIME3RB_COMMENTS_STOCK'] == '1';
      expect(overlap, stock ? 134 : 20);
      expect(empty, stock ? 134 : 0);
      await _pixels(tester, 'oldest_visible_preserved');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Anime3rb short append keeps the first incoming row and can sort empty',
    (tester) async {
      final pages = await _mount(tester, long: false);
      await _reachPage(tester, pages, 2);
      for (var i = 0; i < 8; i++) {
        final pos = _position(tester);
        pos.jumpTo(pos.maxScrollExtent);
        await _step(tester);
        if (find.text('$_rowText 6').hitTestable().evaluate().isNotEmpty) break;
      }
      expect(find.text('$_rowText 6').hitTestable(), findsOneWidget);
      expect(find.text(_duplicateText), findsNothing);
      await _pixels(tester, 'short_append');
      tester
          .widget<AnimatedSortMenuButton>(find.byType(AnimatedSortMenuButton))
          .onSelected(Anime3rbCommentSort.latest.name);
      await tester.pumpAndSettle();
      expect(pages.cursors, [null, '0', null]);
      expect(pages.sorts.last, Anime3rbCommentSort.latest);
      expect(
        find.text('لا توجد تعليقات منشورة بعد.').hitTestable(),
        findsOneWidget,
      );
      await _pixels(tester, 'sorted_empty');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
