import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_anime_news.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_section.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
// Match the facade used by Details.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../home/presentation/discovery/phone_render.dart';

const _retry = 'إعادة محاولة تحميل بقية الأخبار';
const _continue = 'متابعة تحميل الأخبار';
const _viewAll = 'عرض الكل';
const _old = 'الموسم الأول';
const _next = 'الموسم الثاني';
const _expired = Duration(seconds: 31);
NewsItem _story(int n, {String? title}) =>
    NewsItem(id: 'story-$n', title: title ?? 'خبر رقم $n', imageUrl: '');
List<NewsItem> _stories(int count, {int from = 0}) => [
  for (var i = 0; i < count; i++) _story(i + from),
];
ProviderNewsPage _page(List<NewsItem> items, {int? more}) => ProviderNewsPage(
  items: items,
  nextOffset: more ?? 0,
  hasMore: more != null,
);
typedef _Read = Future<ProviderNewsPage> Function(int);

final class _Request {
  _Request(this.offset);
  final int offset;
  final gate = Completer<ProviderNewsPage>();
  void reply(List<NewsItem> items, {int? more}) =>
      gate.complete(_page(items, more: more));
  void fail() => gate.completeError(StateError('synthetic news error'));
}

final class _Feed {
  final calls = <_Request>[];
  Iterable<int> get offsets => calls.map((v) => v.offset);
  Future<ProviderNewsPage> load(int offset) {
    final call = _Request(offset);
    calls.add(call);
    return call.gate.future;
  }
}

final class _Observer extends NavigatorObserver {
  int lists = 0;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) lists++;
  }
}

Future<void> _tick(WidgetTester t, [Duration elapsed = Duration.zero]) async {
  await t.pump(elapsed);
  await t.pump();
  await t.pump();
}

Finder get _rail => find.byType(NewsSection);
List<NewsItem> _rows(WidgetTester t) => t.widget<NewsSection>(_rail).items;
Future<void> _press(WidgetTester t, String label) async {
  await t.ensureVisible(find.text(label));
  await t.pump();
  await t.tap(find.text(label).hitTestable());
  await _tick(t);
}

Future<NewsListScreen> _list(WidgetTester t) async {
  await _press(t, _viewAll);
  await t.pumpAndSettle();
  return t.widget<NewsListScreen>(find.byType(NewsListScreen));
}

Future<void> _mount(
  WidgetTester t,
  _Read load, {
  String title = _old,
  double scale = 1,
  _Observer? observer,
}) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await useDiscoveryFonts(t);
  await t.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      navigatorObservers: [?observer],
      theme: AppTheme.createLightTheme(null),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          disableAnimations: true,
        ),
        child: child!,
      ),
      home: Scaffold(
        body: ListView(
          children: [
            DetailsAnimeNewsSection(
              animeId: title,
              animeTitle: title,
              loadPage: load,
            ),
          ],
        ),
      ),
    ),
  );
  await _tick(t);
}

void main() {
  testWidgets(
    'Title news: A first page claiming a stuck cursor keeps its stories and an explicit way to recover',
    (t) async {
      final s = _Feed();
      await _mount(t, s.load);
      s.calls.single.reply(_stories(3), more: 0);
      await _tick(t);
      expect(_rows(t), hasLength(3));
      expect(find.text(_viewAll), findsNothing);
      await _press(t, _retry);
      expect(s.offsets, [0, 0]);
      s.calls.last.reply(_stories(1, from: 11));
      await _tick(t);
      expect(_rows(t).single.id, 'story-11');
    },
  );
  testWidgets(
    'Title news: A backward cursor revises a visible story but retries the requested position',
    (t) async {
      final s = _Feed();
      await _mount(t, s.load);
      s.calls.single.reply(_stories(10), more: 30);
      await _tick(t);
      final revised = _story(0, title: 'تصحيح العنوان');
      s.calls.last.reply([revised], more: 9);
      await _tick(t);
      expect(_rows(t).first, same(revised));
      expect(find.text(_viewAll), findsNothing);
      await _press(t, _retry);
      expect(s.offsets, [0, 30, 30]);
      s.calls.last.reply([_story(10)]);
      await _tick(t);
      final complete = await _list(t);
      expect(complete.initialItems, hasLength(11));
      expect(complete.initialItems.first, same(revised));
    },
  );
  testWidgets(
    'Title news: An advancing run of duplicate pages pauses before a runaway lookup',
    (t) async {
      final offsets = <int>[];
      await _mount(t, (cursor) async {
        offsets.add(cursor);
        return _page(
          _stories(cursor == 0 ? 10 : 2),
          more: cursor >= 160 ? null : cursor + 10,
        );
      });
      expect(offsets, [for (var n = 0; n < 12; n++) n * 10]);
      expect(_rows(t), hasLength(10));
      expect(find.text(_viewAll), findsNothing);
      expect(find.text(_continue).hitTestable(), findsOneWidget);
      expect(find.text(_retry), findsNothing);
    },
  );
  testWidgets(
    'Title news: An empty advancing catalogue stops quietly without a false news section',
    (t) async {
      final offsets = <int>[];
      await _mount(t, (cursor) async {
        offsets.add(cursor);
        return _page([], more: cursor >= 180 ? null : cursor + 10);
      });
      expect(offsets, hasLength(12));
      expect(_rail, findsNothing);
      expect(find.text(_continue), findsNothing);
      expect(find.text(_retry), findsNothing);
    },
  );
  testWidgets(
    'Title news: Continuing a sparse rail resumes from the next unconsumed cursor with the existing ten stories',
    (t) async {
      final offsets = <int>[];
      await _mount(t, (cursor) async {
        offsets.add(cursor);
        if (cursor == 0) return _page(_stories(10), more: 10);
        if (cursor == 120) return _page([_story(10)], more: 137);
        return _page([], more: cursor + 10);
      });
      expect(find.text(_viewAll), findsNothing);
      await _press(t, _continue);
      expect(offsets.last, 120);
      expect(offsets.where((v) => v == 0), hasLength(1));
      final list = await _list(t);
      expect(list.initialNextOffset, 137);
      expect(list.initialHasMore, isTrue);
      expect(list.initialItems.map((v) => v.id), [
        for (var i = 0; i < 11; i++) 'story-$i',
      ]);
    },
  );
  testWidgets(
    'Title news: The final automatic request may still reveal the eleventh actual story',
    (t) async {
      final offsets = <int>[];
      await _mount(t, (cursor) async {
        offsets.add(cursor);
        if (cursor == 0) return _page(_stories(10), more: 10);
        if (cursor == 110) return _page([_story(10)]);
        return _page([], more: cursor + 10);
      });
      expect(offsets, hasLength(12));
      expect(_rows(t), hasLength(10));
      expect(find.text(_continue), findsNothing);
      final list = await _list(t);
      expect(list.initialHasMore, isFalse);
      expect(list.initialItems, hasLength(11));
    },
  );
  testWidgets(
    'Title news: An expired optional request cannot reinsert its rail later and move the title page',
    (t) async {
      final s = _Feed();
      await _mount(t, s.load);
      await _tick(t, _expired);
      expect(_rail, findsNothing);
      expect(find.text(_retry), findsNothing);
      s.calls.single.reply(_stories(3));
      await _tick(t);
      expect(_rail, findsNothing);
      expect(s.calls, hasLength(1));
    },
  );
  testWidgets(
    'Title news: A frozen visible continuation offers retry without discarding ten stories',
    (t) async {
      final s = _Feed();
      await _mount(t, s.load);
      s.calls.single.reply(_stories(10), more: 14);
      await _tick(t);
      final frozen = s.calls.last;
      await _tick(t, _expired);
      expect(_rows(t), hasLength(10));
      expect(find.text(_retry).hitTestable(), findsOneWidget);
      await _press(t, _retry);
      expect(s.offsets, [0, 14, 14]);
      s.calls.last.reply([_story(11)]);
      await _tick(t);
      frozen.fail();
      await _tick(t);
      expect(t.takeException(), isNull);
      expect(find.text(_viewAll), findsOneWidget);
      expect(find.text(_retry), findsNothing);
    },
  );
  testWidgets(
    'Title news: A changed anime does not inherit a former lookahead timeout',
    (t) async {
      final a = _Feed();
      final b = _Feed();
      await _mount(t, a.load);
      a.calls.single.reply(_stories(9), more: 10);
      await _tick(t);
      await _tick(t, const Duration(seconds: 27));
      await _mount(t, b.load, title: _next);
      await _tick(t, const Duration(seconds: 6));
      b.calls.single.reply([_story(82)]);
      await _tick(t);
      a.calls.last.fail();
      await _tick(t);
      expect(_rows(t).single.id, 'story-82');
      expect(find.text(_retry), findsNothing);
    },
  );
  testWidgets(
    'Title news: A continued page failure retries the continuation rather than requesting page zero',
    (t) async {
      final offsets = <int>[];
      await _mount(t, (cursor) async {
        offsets.add(cursor);
        if (cursor == 0) return _page(_stories(5), more: 10);
        if (cursor == 120) {
          if (offsets.where((n) => n == 120).length == 1) {
            throw StateError('offline fixture');
          }
          return _page([_story(6)]);
        }
        return _page([], more: cursor + 10);
      }, scale: 2);
      await _press(t, _continue);
      expect(_rows(t), hasLength(5));
      expect(find.text(_continue), findsNothing);
      await _press(t, _retry);
      expect(_rows(t), hasLength(6));
      expect(offsets.sublist(11), [110, 120, 120]);
    },
  );
  testWidgets(
    'Title news: Two activations in one frame open one full news list',
    (t) async {
      final observer = _Observer();
      await _mount(t, (_) async => _page(_stories(11)), observer: observer);
      // A queued accessibility action may already have resolved its target
      // when the first pointer activation pushes a route.
      final queued = t.widget<NewsSection>(_rail).onViewAll!;
      await t.tap(find.text(_viewAll).hitTestable());
      queued();
      await t.pumpAndSettle();
      expect(observer.lists, 1);
      expect(find.byType(NewsListScreen, skipOffstage: false), findsOneWidget);
    },
  );
  testWidgets(
    'Title news: Returning from the full list restores the same invitation without reloading',
    (t) async {
      final s = _Feed();
      await _mount(t, s.load);
      s.calls.single.reply(_stories(11));
      await _tick(t);
      await _list(t);
      Navigator.of(t.element(find.byType(NewsListScreen))).pop();
      await t.pumpAndSettle();
      final next = await _list(t);
      expect(next.initialItems, hasLength(11));
      expect(s.calls, hasLength(1));
    },
  );
  testWidgets(
    'Title news: A detached View All action cannot mix old headlines with a replacement title',
    (t) async {
      await _mount(t, (_) async => _page(_stories(11)));
      final old = t.widget<NewsSection>(_rail).onViewAll!;
      await _mount(t, (_) async => _page(_stories(2, from: 37)), title: _next);
      old();
      await t.pumpAndSettle();
      expect(find.byType(NewsListScreen), findsNothing);
      expect(_rows(t).first.id, 'story-37');
    },
  );
  testWidgets(
    'Title news: A retry that resolves into a first-page error still owns its former visible stories',
    (t) async {
      final s = _Feed();
      await _mount(t, s.load);
      s.calls.single.reply(_stories(2), more: 0);
      await _tick(t);
      await _press(t, _retry);
      s.calls.last.fail();
      await _tick(t);
      expect(_rows(t), hasLength(2));
      expect(find.text(_retry), findsOneWidget);
      expect(s.offsets, [0, 0]);
    },
  );
}
