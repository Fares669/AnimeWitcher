import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:animewitcher/core/account/anime3rb_account_service.dart';
import 'package:animewitcher/core/account/anime3rb_comment_models.dart';
import 'package:animewitcher/core/account/anime3rb_comments_service.dart';
import 'package:animewitcher/core/platform/platform_capabilities.dart';
import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/storage/secure_token_storage.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/comments/presentation/anime3rb_comments_screen.dart';
import 'package:animewitcher/features/comments/presentation/widgets/comment_list_skeleton.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/animated_sort_menu_button.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _target = Anime3rbCommentTarget(
  pageUrl: 'https://example.test/episodes/fixture',
  title: 'حلقة تجريبية',
  isEpisode: true,
);
const _frame = ValueKey('c69-comment-frame');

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

class _Request {
  _Request(this.target, this.sort, this.cursor, this.limit);

  final Anime3rbCommentTarget target;
  final Anime3rbCommentSort sort;
  final String? cursor;
  final int limit;
  final answer = Completer<Anime3rbCommentPage>();
  (double, double)? position;

  List<Object?> get signature => [
    target.pageUrl, target.title, target.isEpisode, sort.name, cursor, limit,
    position?.$1, position?.$2,
  ];
}

class _Pages extends Anime3rbCommentsService {
  _Pages(Anime3rbAccountService account)
      : super(accountService: account, backend: _UnusedCommentsBackend());

  final requests = <_Request>[];
  ScrollController? controller;

  @override
  Future<Anime3rbCommentPage> loadComments(
    Anime3rbCommentTarget target, {
    Anime3rbCommentSort sort = Anime3rbCommentSort.popular,
    String? cursor,
    int limit = 20,
  }) {
    final request = _Request(target, sort, cursor, limit);
    requests.add(request);
    final current = controller;
    if (current != null && current.hasClients) {
      final p = current.position;
      request.position = (p.pixels, p.maxScrollExtent);
    }
    return request.answer.future;
  }
}

List<Anime3rbComment> _rows(String group, [int count = 20]) => [
  for (var i = 0; i < count; i++)
    Anime3rbComment(
      uuid: '$group-$i',
      author: const Anime3rbCommentAuthor(uuid: 'author', name: 'قارئ'),
      bodyHtml: '',
      bodyText: 'row $group ${i.toString().padLeft(2, '0')}',
      createdAt: DateTime.utc(2024, 6, 6),
      upvotesCount: i,
      downvotesCount: 1,
    ),
];

Anime3rbCommentPage _page(List<Anime3rbComment> items, [String? cursor]) =>
    Anime3rbCommentPage(topic: 'fixture', items: items, nextCursor: cursor,
      hasMore: cursor != null, totalCount: 100);

/// A public virtual page getter can synchronously move an actual old viewport
/// during overlapping initial completions. Preserve original admission even
/// inside that setter, not just after the final setState.
class _ReentrantPage extends Anime3rbCommentPage {
  _ReentrantPage(List<Anime3rbComment> rows, this.onTotalCount)
      : super(topic: 'fixture', items: rows, nextCursor: 'c4', hasMore: true,
          totalCount: 100);

  final VoidCallback onTotalCount;

  @override
  int? get totalCount {
    onTotalCount();
    return super.totalCount;
  }
}

Future<String> _pixels(WidgetTester t) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  return (await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256.convert(bytes.buffer.asUint8List(bytes.offsetInBytes,
        bytes.lengthInBytes)).toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'));
    }
    await font.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  for (final wide in [false, true]) {
    testWidgets('C69 actual Anime3rb comment scroll ${wide ? 'TV' : 'phone'}', (t) async {
      final mode = wide ? 'tv' : 'phone';
      final previousPlatform = debugDefaultTargetPlatformOverride;
      final previousCaps = PlatformCapabilities.debugOverride;
      debugDefaultTargetPlatformOverride = wide ? TargetPlatform.linux : TargetPlatform.iOS;
      PlatformCapabilities.debugOverride = PlatformCapabilities.forEnvironment(
        isWeb: false, operatingSystem: wide ? 'tizen' : 'ios', isTv: wide);
      t.view.physicalSize = wide ? const Size(1280, 720) : const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = previousPlatform;
        PlatformCapabilities.debugOverride = previousCaps;
        t.view.reset();
      });
      final account = Anime3rbAccountService(
        tokenStorage: SecureTokenStorage(StorageService()),
        backend: _UnusedAccountBackend());
      final pages = _Pages(account);
      final notices = NotificationService();
      addTearDown(account.dispose);
      addTearDown(notices.dispose);
      final frames = <Object?>[];
      final screen = find.byType(Anime3rbCommentsScreen);
      final list = find.descendant(of: screen, matching: find.byWidgetPredicate(
        (widget) => widget is ListView && widget.controller != null));
      final footer = find.byWidgetPredicate((widget) =>
        widget is CommentListSkeleton && widget.footer);
      final skeleton = find.byWidgetPredicate((widget) =>
        widget is CommentListSkeleton && !widget.footer);
      final sort = find.byType(AnimatedSortMenuButton);
      final requests = pages.requests;
      ListView grid() => t.widget<ListView>(list);
      ScrollPosition position() => pages.controller!.position;
      void expectRows(int count, {required bool trailing}) {
        expect(grid().childrenDelegate.estimatedChildCount,
          2 * (count + (trailing ? 1 : 0)) - 1);
      }
      Future<void> step() async {
        await t.pump();
        await t.pump(const Duration(milliseconds: 32));
      }
      Future<void> complete(int index, Anime3rbCommentPage page) async {
        requests[index].answer.complete(page);
        await step();
      }
      Future<void> fail(int index, Object error) async {
        requests[index].answer.completeError(error);
        await step();
      }
      Future<void> top() async {
        position().jumpTo(0);
        await step();
      }
      Future<void> capture(String phase) async {
        final loading = skeleton.evaluate().isNotEmpty;
        final rows = <Object?>[];
        Object? metrics;
        if (loading) {
          expect(skeleton, findsOneWidget, reason: phase);
          expect(list, findsNothing, reason: phase);
          expect(pages.controller?.hasClients ?? false, isFalse);
        } else {
          final p = position();
          expect(identical(grid().controller, pages.controller), isTrue);
          metrics = [grid().childrenDelegate.estimatedChildCount,
            p.pixels, p.maxScrollExtent, p.viewportDimension, p.extentAfter];
          final visible = find.byWidgetPredicate((widget) => widget is Text &&
            (widget.data?.startsWith('row ') ?? false)).hitTestable();
          for (final element in visible.evaluate()) {
            final widget = element.widget as Text;
            final rect = t.getRect(find.byWidget(widget));
            rows.add([widget.data, rect.left, rect.top, rect.width, rect.height]);
          }
          expect(rows, isNotEmpty, reason: phase);
        }
        final loadingRects = <Object?>[];
        for (final element in find.byType(CommentListSkeleton).evaluate()) {
          final widget = element.widget as CommentListSkeleton;
          final rect = t.getRect(find.byWidget(widget));
          loadingRects.add([widget.footer, rect.left, rect.top,
            rect.width, rect.height]);
        }
        frames.add([phase, t.widget<AnimatedSortMenuButton>(sort).selectedValue,
          loading, metrics, rows, loadingRects, await _pixels(t)]);
      }
      Future<void> reachRequest(int count) async {
        for (var i = 0; i < 12 && requests.length < count; i++) {
          final p = position();
          expect(p.maxScrollExtent, greaterThan(320));
          final target = p.pixels == p.maxScrollExtent
            ? p.maxScrollExtent - 128 : p.maxScrollExtent;
          p.jumpTo(target);
          await step();
        }
        expect(requests, hasLength(count));
        final admitted = requests.last.position!;
        expect(admitted.$2 - admitted.$1, lessThanOrEqualTo(320));
      }
      Future<void> tailWhileBlocked(Finder last) async {
        final requestCount = requests.length;
        for (var i = 0; i < 16; i++) {
          final p = position();
          p.jumpTo(p.maxScrollExtent);
          await step();
          if (p.extentAfter == 0 && last.evaluate().isNotEmpty) break;
        }
        expect(last, findsOneWidget);
        expect(position().extentAfter, 0);
        expect(requests, hasLength(requestCount));
      }
      Future<void> sweep(String phase, Finder last) async {
        await tailWhileBlocked(last);
        final p = position();
        final max = p.maxScrollExtent;
        expect(max, greaterThan(320));
        final requestCount = requests.length;
        var offsets = 0;
        void moved() => offsets++;
        p.addListener(moved);
        try {
          for (var i = 0; i < 64; i++) {
            final target = max - 64 + i;
            p.jumpTo(target);
            await t.pump(const Duration(milliseconds: 16));
            expect(identical(position(), p), isTrue);
            expect(p.pixels, target);
            expect(p.maxScrollExtent, closeTo(max, 0.000001));
            expect(p.extentAfter, lessThan(320));
          }
        } finally {
          p.removeListener(moved);
        }
        expect(offsets, 64);
        expect(requests, hasLength(requestCount));
        // ignore: avoid_print
        print('C69_COMMENT_OFFSETS $mode $phase $offsets');
        await capture(phase);
      }
      RefreshIndicator refreshWidget() =>
        t.widget<RefreshIndicator>(find.byType(RefreshIndicator));

      // C69_REG_BEGIN
      await t.pumpWidget(ProviderScope(
        overrides: [
          anime3rbAccountServiceProvider.overrideWithValue(account),
          anime3rbCommentsServiceProvider.overrideWithValue(pages),
          notificationServiceProvider.overrideWithValue(notices),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: Locale(wide ? 'en' : 'ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.createDarkTheme(null).copyWith(platform:
            wide ? TargetPlatform.linux : TargetPlatform.iOS),
          builder: (context, child) => MediaQuery(data: MediaQuery.of(context)
            .copyWith(navigationMode: wide ? NavigationMode.directional : NavigationMode.traditional),
            child: RepaintBoundary(key: _frame, child: child!)),
          home: const Anime3rbCommentsScreen(target: _target),
        ),
      ));
      await step();
      expect(requests, hasLength(1));
      await capture('initial');
      final initial = _rows('P');
      await complete(0, _page(initial, 'c1'));
      pages.controller = grid().controller;
      expectRows(20, trailing: true);
      expect(find.text('row P 00').hitTestable(), findsOneWidget);
      await capture('first-ready');

      // C69_ACCEPT_BEGIN first
      await reachRequest(2);
      // C69_ACCEPT_END first
      expect(requests[1].cursor, 'c1');
      await sweep('held', footer);
      await top();
      await fail(1, StateError('append fixture offline'));
      expectRows(20, trailing: true);
      expect(requests, hasLength(2));
      expect(footer, findsNothing);
      expect(notices.toasts.single.type, ToastType.error);
      expect(notices.toasts.single.message, wide
        ? 'Could not complete the comment action. Try again.'
        : 'Bad state: append fixture offline');
      final errorWire = [notices.toasts.single.type.name, notices.toasts.single.message];
      await capture('failure');

      // Reattaching after append error must wait for the next real movement.
      // C69_ACCEPT_BEGIN retry
      await reachRequest(3);
      // C69_ACCEPT_END retry
      expect(requests[2].cursor, 'c1');
      await tailWhileBlocked(footer);
      await capture('retry-held');
      await complete(2, _page([
        initial.first.copyWith(bodyText: 'row duplicate should not replace'),
        ..._rows('Q', 19),
      ]));
      expectRows(39, trailing: false);
      await sweep('terminal', find.text('row Q 18'));
      expect(footer, findsNothing);
      await top();
      expect(find.text('row P 00').hitTestable(), findsOneWidget);
      expect(find.text('row duplicate should not replace'), findsNothing);
      await capture('terminal-top');

      // Invoke the mounted public refresh callback; this swaps the actual grid
      // for the full skeleton, so no imaginary scroll work is counted here.
      final refresh = refreshWidget().onRefresh();
      expect(requests, hasLength(4));
      await step();
      await capture('refresh-held');
      await complete(3, _page(_rows('R'), 'c2'));
      await refresh;
      expectRows(20, trailing: true);
      await top();
      expect(find.text('row R 00').hitTestable(), findsOneWidget);
      expect(find.text('row P 00'), findsNothing);
      await capture('refresh-ready');

      // The route historically does not retire an append when a new sort's
      // initial request starts. Test the actual original overlap, without
      // changing this separate public-thread request policy.
      // C69_ACCEPT_BEGIN overlap
      await reachRequest(5);
      // C69_ACCEPT_END overlap
      expect(requests[4].cursor, 'c2');
      await t.tap(sort);
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));
      final newest = find.text(wide ? 'Newest' : 'الأحدث').hitTestable();
      expect(newest, findsOneWidget);
      frames.add(['sort-menu', await _pixels(t)]);
      await t.tap(newest);
      for (var i = 0; i < 16 && requests.length < 6; i++) {
        await t.pump(const Duration(milliseconds: 32));
      }
      await t.pump(const Duration(milliseconds: 350));
      expect(requests, hasLength(6));
      expect(requests[5].sort, Anime3rbCommentSort.latest);
      expect(requests[5].cursor, isNull);
      await capture('overlap-sort-pending');
      await complete(4, _page(_rows('S'), 'c3'));
      expect(requests, hasLength(6));
      await capture('overlap-append-settled');
      await fail(5, StateError('overlapping initial fixture offline'));
      // The original retained rows and installed cursor still allow demand
      // despite _error. Hoisting an extra error gate would lose that path.
      expectRows(40, trailing: true);
      await top();
      expect(find.text('row R 00').hitTestable(), findsOneWidget);
      await capture('overlap-error-retained');
      // C69_ACCEPT_BEGIN after-overlap-error
      await reachRequest(7);
      // C69_ACCEPT_END after-overlap-error
      expect(requests[6].cursor, 'c3');
      expect(requests[6].sort, Anime3rbCommentSort.latest);
      await tailWhileBlocked(footer);
      await capture('overlap-next-held');
      await complete(6, _page(_rows('T')));
      expectRows(60, trailing: false);
      await top();
      await capture('overlap-terminal');

      // Two actual refresh callbacks may overlap. One settles a terminal
      // viewport; the other exposes a virtual getter with a real offset
      // event after cursor/hasMore writes but before its setState completes.
      final handler = refreshWidget().onRefresh;
      final first = handler();
      final second = handler();
      expect(requests, hasLength(9));
      await step();
      await capture('double-refresh-held');
      await complete(7, _page(_rows('U')));
      await first;
      expectRows(20, trailing: false);
      await top();
      expect(find.text('row U 00').hitTestable(), findsOneWidget);
      await capture('first-refresh-terminal');
      final realPosition = position();
      expect(realPosition.maxScrollExtent, greaterThan(320));
      var getterCalls = 0;
      // C69_ACCEPT_BEGIN virtual
      await complete(8, _ReentrantPage(_rows('V'), () {
        getterCalls++;
        realPosition.jumpTo(realPosition.maxScrollExtent);
      }));
      await second;
      // C69_ACCEPT_END virtual
      expect(getterCalls, 1);
      expect(requests, hasLength(10));
      expect(requests.last.cursor, 'c4');
      expect(requests.last.position!.$1, requests.last.position!.$2);
      expectRows(20, trailing: true);
      await sweep('virtual-held', footer);
      await complete(9, _page(_rows('W'), 'c5'));
      expectRows(40, trailing: true);
      await top();
      expect(find.text('row V 00').hitTestable(), findsOneWidget);
      expect(find.text('row U 00'), findsNothing);
      expect(requests, hasLength(10));
      await capture('final-ready');

      expect(requests.map((r) => [r.sort.name, r.cursor]).toList(), [
        ['popular', null], ['popular', 'c1'], ['popular', 'c1'],
        ['popular', null], ['popular', 'c2'], ['latest', null],
        ['latest', 'c3'], ['latest', null], ['latest', null], ['latest', 'c4'],
      ]);
      for (final request in requests) {
        expect(request.target, same(_target));
        expect(request.limit, 20);
      }
      expect(t.takeException(), isNull);
      notices.clearToasts();
      await t.pumpWidget(const SizedBox.shrink());
      await step();
      // C69_REG_END
      expect(t.takeException(), isNull);
      expect(frames, hasLength(19));
      final wire = sha256.convert(utf8.encode(jsonEncode([
        frames, errorWire, getterCalls, requests.map((r) => r.signature).toList(),
      ]))).toString();
      // ignore: avoid_print
      print('C69_COMMENT_WIRE $mode ${requests.length} ${frames.length} $wire');
    });
  }
}
