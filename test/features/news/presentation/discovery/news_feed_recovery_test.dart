import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_card.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
// Match the facade used by the news screen.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../home/presentation/discovery/phone_render.dart';

const _loadMore = 'تحميل المزيد';
const _retry = 'إعادة المحاولة';
const _retryMore = 'إعادة محاولة تحميل المزيد';
const _notice = 'تعذّر تحديث الأخبار';
const _failure = 'تعذّر تحميل الأخبار';
const _empty = 'لا توجد أخبار حاليًا';
const _expired = Duration(seconds: 31);
const _a = NewsItem(id: '7', title: 'المقدمة', imageUrl: '');
const _b = NewsItem(id: '8', title: 'المغامرة', imageUrl: '');
const _c = NewsItem(id: '9', title: 'الموسم الثالث', imageUrl: '');
const _d = NewsItem(id: '10', title: 'الموسم الرابع', imageUrl: '');
const _revision = NewsItem(id: '7', title: 'المقدمة الجديدة', imageUrl: '');
List<NewsItem> _stories(int count, {int from = 0}) => [
  for (var i = 0; i < count; i++)
    NewsItem(id: 'story-${i + from}', title: 'خبر ${i + from}', imageUrl: ''),
];

final class _Request {
  _Request(this.offset);
  final int offset;
  final gate = Completer<ProviderNewsPage>();
  void reply(List<NewsItem> items, {int? more}) => gate.complete(
    ProviderNewsPage(
      items: items,
      nextOffset: more ?? 0,
      hasMore: more != null,
    ),
  );
  void fail() => gate.completeError(StateError('synthetic unavailable'));
}

final class _Feed {
  late final boundLoad = load;
  final calls = <_Request>[];
  List<int> get offsets => [for (final c in calls) c.offset];
  Future<ProviderNewsPage> load(int offset, int limit) {
    expect(limit, 20);
    final call = _Request(offset);
    calls.add(call);
    return call.gate.future;
  }
}

Finder get _cards => find.byType(NewsCard);
List<NewsItem> _rows(WidgetTester t) =>
    t.widgetList<NewsCard>(_cards).map((w) => w.item).toList();
Future<void> _tick(WidgetTester t, [Duration elapsed = Duration.zero]) async {
  await t.pump(elapsed);
  await t.pump();
  await t.pump();
}

Future<void> _tap(WidgetTester t, String text) async {
  final target = find.text(text);
  if (target.hitTestable().evaluate().isEmpty) {
    await t.ensureVisible(target);
    await t.pump();
  }
  await t.tap(target.hitTestable());
  await _tick(t);
}

Future<void> _pull(WidgetTester t) async {
  await t.dragFrom(const Offset(195, 170), const Offset(0, 360));
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 60));
  }
  expect(find.byType(RefreshProgressIndicator), findsOneWidget);
}

Future<void> _mount(
  WidgetTester t,
  _Feed feed, {
  List<NewsItem> seed = const [],
  int? next = 0,
  bool snapshot = false,
  String title = 'الأخبار',
  double scale = 1,
  bool tearOff = false,
  void Function(NewsItem)? read,
  void Function(NewsItem)? anime,
}) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await useDiscoveryFonts(t);
  await t.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.createLightTheme(null),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: NewsListScreen(
        title: title,
        initialItems: seed,
        initialNextOffset: next ?? 0,
        initialHasMore: next != null,
        refreshReplacesPagination: snapshot,
        loadPage: tearOff ? feed.load : feed.boundLoad,
        onOpen: read,
        onAnimeTap: anime,
      ),
    ),
  );
  await _tick(t);
}

void main() {
  testWidgets(
    'News timeline: A new empty source reloads instead of borrowing the completed former feed',
    (t) async {
      final a = _Feed(), b = _Feed();
      await _mount(t, a);
      a.calls.single.reply([_a]);
      await t.pumpAndSettle();
      expect(_rows(t), [_a]);
      await _mount(t, b);
      expect(b.offsets, [0]);
      expect(_cards, findsNothing);
      b.calls.single.reply([_b]);
      await _tick(t);
      expect(_rows(t), [_b]);
    },
  );
  testWidgets(
    'News timeline: A replacement starts with its own positive cursor and no initial wait',
    (t) async {
      final a = _Feed(), b = _Feed();
      await _mount(t, a, seed: [_a], next: 20);
      await _mount(t, b, seed: [_b], next: 63);
      expect(b.calls, isEmpty);
      await _tap(t, _loadMore);
      expect(a.calls, isEmpty);
      expect(b.offsets, [63]);
      expect(_rows(t), [_b]);
      b.calls.single.reply([_c]);
      await _tick(t);
      expect(_rows(t), [_b, _c]);
    },
  );
  testWidgets(
    'News timeline: A changed supplied preview wins even when its loader stays identical',
    (t) async {
      final s = _Feed();
      await _mount(t, s, seed: [_a], next: null);
      await _mount(t, s, seed: [_b, _c], next: null);
      expect(_rows(t), [_b, _c]);
      expect(s.calls, isEmpty);
    },
  );
  testWidgets(
    'News timeline: An exhausted feed can receive a continuation hint without swapping the cards',
    (t) async {
      final s = _Feed();
      await _mount(t, s, seed: [_a], next: null);
      await _mount(t, s, seed: [_a], next: 0);
      expect(find.text(_loadMore).hitTestable(), findsOneWidget);
      await _tap(t, _loadMore);
      expect(s.offsets, [0]);
      s.calls.single.reply([_revision]);
      await _tick(t);
      expect(_rows(t), [_revision]);
    },
  );
  testWidgets(
    'News timeline: A corrected cursor for an unchanged seed is used on the next user press',
    (t) async {
      final s = _Feed();
      await _mount(t, s, seed: [_a], next: 33);
      await _mount(t, s, seed: [_a], next: 19);
      await _tap(t, _loadMore);
      expect(s.offsets, [19]);
      s.calls.single.reply([_b]);
      await _tick(t);
      expect(_rows(t), [_a, _b]);
    },
  );
  testWidgets(
    'News timeline: A late continuation cannot splice the old seed into a replacement from that provider',
    (t) async {
      final s = _Feed();
      await _mount(t, s, seed: [_a], next: 10);
      await _tap(t, _loadMore);
      await _mount(t, s, seed: [_c], next: 42);
      s.calls.single.reply([_b]);
      await _tick(t);
      expect(_rows(t), [_c]);
      expect(find.text(_loadMore), findsOneWidget);
      await _tap(t, _loadMore);
      expect(s.offsets, [10, 42]);
      s.calls.last.reply([_d]);
      await _tick(t);
      expect(_rows(t), [_c, _d]);
    },
  );
  testWidgets(
    'News timeline: An explicitly empty replacement cannot fetch from an exhausted source',
    (t) async {
      final a = _Feed(), b = _Feed();
      await _mount(t, a);
      await _mount(t, b, next: null);
      expect(b.calls, isEmpty);
      expect(find.text(_empty), findsOneWidget);
      a.calls.single.fail();
      await _tick(t);
      expect(find.text(_failure), findsNothing);
    },
  );
  testWidgets(
    'News timeline: A bound loader re-read on a heading update keeps exactly one pending first page',
    (t) async {
      final s = _Feed();
      await _mount(t, s, tearOff: true);
      await _mount(t, s, title: 'آخر الأخبار', tearOff: true);
      expect(s.offsets, [0]);
      expect(find.text('آخر الأخبار'), findsOneWidget);
      s.calls.single.reply([_a]);
      await t.pumpAndSettle();
      expect(_rows(t), [_a]);
    },
  );
  testWidgets(
    'News timeline: Corrected metadata with the same article ID replaces the original heading',
    (t) async {
      final s = _Feed();
      await _mount(t, s, seed: [_a], next: null);
      await _mount(t, s, seed: [_revision], next: null);
      expect(find.text(_revision.title), findsOneWidget);
      expect(find.text(_a.title), findsNothing);
      expect(s.calls, isEmpty);
    },
  );
  testWidgets(
    'News timeline: An externally replaced preview clears a failed pull notice for the former snapshot',
    (t) async {
      final a = _Feed();
      await _mount(t, a, seed: [_a], next: null);
      await _pull(t);
      a.calls.single.fail();
      await t.pumpAndSettle();
      expect(find.text(_notice), findsOneWidget);
      await _mount(t, a, seed: [_b], next: null);
      expect(find.text(_notice), findsNothing);
      expect(_rows(t), [_b]);
      expect(a.offsets, [0]);
    },
  );
  testWidgets(
    'News timeline: A reader moved deep into one feed starts the next from its first card',
    (t) async {
      final a = _Feed(), b = _Feed();
      await _mount(t, a, seed: _stories(24), next: null);
      final controller = t.widget<ListView>(find.byType(ListView)).controller!;
      controller.jumpTo(2300);
      await _tick(t);
      expect(controller.offset, greaterThan(1000));
      await _mount(t, b, seed: _stories(24, from: 42), next: null);
      expect(t.widget<ListView>(find.byType(ListView)).controller!.offset, 0);
      expect(_rows(t).first.id, 'story-42');
      expect(b.calls, isEmpty);
    },
  );
  testWidgets(
    'News timeline: An equivalent copied preview does not roll back loaded pages or repeat a request',
    (t) async {
      final s = _Feed();
      await _mount(t, s, seed: [_a], next: 12);
      await _tap(t, _loadMore);
      s.calls.single.reply([_b], more: 29);
      await _tick(t);
      await _mount(t, s, seed: [_a], next: 12, title: 'نشرة اليوم');
      expect(_rows(t), [_a, _b]);
      await _tap(t, _loadMore);
      expect(s.offsets, [12, 29]);
      s.calls.last.reply([_c]);
      await _tick(t);
      expect(_rows(t), [_a, _b, _c]);
    },
  );
  testWidgets(
    'News timeline: A first page that never resolves becomes a readable retry without claiming an empty feed',
    (t) async {
      final s = _Feed();
      await _mount(t, s, scale: 1.7);
      await _tick(t, _expired);
      expect(find.text(_failure), findsOneWidget);
      expect(find.text(_empty), findsNothing);
      expect(s.offsets, [0]);
      await _tap(t, _retry);
      expect(s.offsets, [0, 0]);
      s.calls.last.reply([_b]);
      await _tick(t);
      expect(_rows(t), [_b]);
    },
  );
  testWidgets(
    'News timeline: An initial load and a pull share one wait and release the pull indicator together',
    (t) async {
      final s = _Feed();
      await _mount(t, s);
      await _pull(t);
      expect(s.offsets, [0]);
      await _tick(t, _expired);
      await _tick(t, const Duration(seconds: 1));
      expect(find.byType(RefreshProgressIndicator), findsNothing);
      expect(find.text(_retry).hitTestable(), findsOneWidget);
      expect(s.offsets, [0]);
    },
  );
  testWidgets(
    'News timeline: A delayed result after a timed-out initial read cannot bypass a user retry',
    (t) async {
      final s = _Feed();
      await _mount(t, s);
      await _tick(t, _expired);
      s.calls.single.reply([_a]);
      await _tick(t);
      expect(_cards, findsNothing);
      expect(find.text(_failure), findsOneWidget);
    },
  );
  testWidgets(
    'News timeline: A stalled positive cursor exposes its own retry without clearing visible news',
    (t) async {
      final s = _Feed();
      await _mount(t, s, seed: [_a], next: 49);
      await _tap(t, _loadMore);
      await _tick(t, _expired);
      expect(_rows(t), [_a]);
      expect(find.text(_notice), findsNothing);
      expect(find.text(_retryMore).hitTestable(), findsOneWidget);
      await _tap(t, _retryMore);
      expect(s.offsets, [49, 49]);
      s.calls.last.reply([_b]);
      await _tick(t);
      expect(_rows(t), [_a, _b]);
      expect(find.text(_loadMore), findsNothing);
    },
  );
  testWidgets(
    'News timeline: An expired general continuation cannot steal the cursor after a successful manual refresh',
    (t) async {
      final s = _Feed();
      await _mount(t, s, seed: [_a], next: 4);
      await _tap(t, _loadMore);
      await _tick(t, _expired);
      await _pull(t);
      s.calls.last.reply([_c], more: 14);
      await _tick(t);
      s.calls.first.reply([_b], more: 7);
      await t.pumpAndSettle();
      expect(_rows(t), [_c]);
      await _tap(t, _loadMore);
      expect(s.offsets, [4, 0, 14]);
      s.calls.last.reply([_d]);
      await _tick(t);
      expect(_rows(t), [_c, _d]);
    },
  );
  testWidgets(
    'News timeline: A suspended pull on a read-only seed leaves an actionable refresh message',
    (t) async {
      final s = _Feed();
      await _mount(t, s, seed: [_a], next: null);
      await _pull(t);
      await _tick(t, _expired);
      await _tick(t, const Duration(seconds: 1));
      expect(_rows(t), [_a]);
      expect(find.text(_notice), findsOneWidget);
      final retry = find.descendant(
        of: find.byKey(const ValueKey('news-refresh-notice')),
        matching: find.byType(IconButton),
      );
      await t.tap(retry.hitTestable());
      await _tick(t);
      expect(s.offsets, [0, 0]);
      s.calls.last.reply([_c]);
      await _tick(t);
      s.calls.first.fail();
      await _tick(t);
      expect(_rows(t), [_c]);
      expect(find.text(_notice), findsNothing);
    },
  );
  testWidgets(
    'News timeline: A late healthy page inside the wait window is still accepted without a retry',
    (t) async {
      final s = _Feed();
      await _mount(t, s);
      await _tick(t, const Duration(seconds: 29));
      s.calls.single.reply([_a]);
      await _tick(t);
      await _tick(t, const Duration(seconds: 2));
      expect(_rows(t), [_a]);
      expect(find.text(_retry), findsNothing);
      expect(s.offsets, [0]);
    },
  );
  testWidgets(
    'News timeline: A snapshot refresh retires a pending append and its old deadline',
    (t) async {
      final s = _Feed();
      await _mount(t, s, seed: [_a], next: 17, snapshot: true);
      await _tap(t, _loadMore);
      await _pull(t);
      expect(s.offsets, [17, 0]);
      s.calls.last.reply([_b], more: 44);
      await t.pumpAndSettle();
      await _tick(t, _expired);
      expect(find.text(_retryMore), findsNothing);
      await _tap(t, _loadMore);
      expect(s.offsets, [17, 0, 44]);
      s.calls.first.reply([_revision]);
      s.calls.last.reply([_d]);
      await _tick(t);
      expect(_rows(t), [_b, _d]);
    },
  );
  testWidgets(
    'News timeline: The general feed still combines a valid pending continuation with a successful pull',
    (t) async {
      final s = _Feed();
      await _mount(t, s, seed: [_a], next: 18);
      await _tap(t, _loadMore);
      await _pull(t);
      expect(s.offsets, [18, 0]);
      s.calls.last.reply([_b], more: 41);
      await _tick(t);
      s.calls.first.reply([_c], more: 58);
      await t.pumpAndSettle();
      expect(_rows(t), [_b, _c]);
      await _tap(t, _loadMore);
      expect(s.offsets, [18, 0, 58]);
      s.calls.last.reply([]);
      await _tick(t);
    },
  );
  testWidgets(
    'News timeline: A failed pull cannot cancel the independent pending snapshot append',
    (t) async {
      final s = _Feed();
      await _mount(t, s, seed: [_a], next: 14, snapshot: true);
      await _tap(t, _loadMore);
      await _pull(t);
      expect(s.offsets, [14, 0]);
      s.calls.last.fail();
      await _tick(t);
      s.calls.first.reply([_b]);
      await t.pumpAndSettle();
      expect(_rows(t), [_a, _b]);
      expect(find.text(_notice), findsOneWidget);
      expect(find.text(_retryMore), findsNothing);
    },
  );
  testWidgets(
    'News timeline: A retired card tap cannot dispatch its article inside a replacement feed',
    (t) async {
      final a = _Feed(), b = _Feed();
      final reads = <NewsItem>[];
      await _mount(t, a, seed: [_a], next: null, read: reads.add);
      final held = t.widget<NewsCard>(_cards).onOpen!;
      await _mount(t, b, seed: [_b], next: null, read: reads.add);
      held();
      expect(reads, isEmpty);
      await t.tap(find.text(_b.title).hitTestable());
      await _tick(t);
      expect(reads, [_b]);
    },
  );
  testWidgets(
    'News timeline: A queued linked-title action cannot invoke the new feed with a former article',
    (t) async {
      const linked = NewsItem(
        id: '1',
        title: 'رابط العمل',
        animeId: '31',
        imageUrl: '',
      );
      final a = _Feed(), b = _Feed();
      final reads = <NewsItem>[];
      await _mount(t, a, seed: [linked], next: null, anime: reads.add);
      final held = t.widget<NewsCard>(_cards).onAnimeTap!;
      await _mount(t, b, seed: [_b], next: null);
      expect(held, returnsNormally);
      expect(reads, isEmpty);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'News timeline: An edited article cannot launch the stale card after in-place reconciliation',
    (t) async {
      final s = _Feed();
      final reads = <NewsItem>[];
      await _mount(t, s, seed: [_a], next: 42, read: reads.add);
      final held = t.widget<NewsCard>(_cards).onOpen!;
      await _tap(t, _loadMore);
      s.calls.single.reply([_revision]);
      await _tick(t);
      held();
      expect(reads, isEmpty);
      t.widget<NewsCard>(_cards).onOpen!();
      expect(reads, [_revision]);
    },
  );
  testWidgets(
    'News timeline: A previous next-page action cannot page a newly selected feed',
    (t) async {
      final a = _Feed(), b = _Feed();
      await _mount(t, a, seed: [_a], next: 7);
      final held = t
          .widget<ButtonStyleButton>(
            find.ancestor(
              of: find.text(_loadMore),
              matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
            ),
          )
          .onPressed!;
      await _mount(t, b, seed: [_b], next: 12);
      held();
      await _tick(t);
      expect(b.calls, isEmpty);
      await _tap(t, _loadMore);
      expect(b.offsets, [12]);
      b.calls.single.reply([_c]);
      await _tick(t);
    },
  );
  testWidgets(
    'News timeline: A queued refresh retry cannot issue a first-page fetch against the new source',
    (t) async {
      final a = _Feed(), b = _Feed();
      await _mount(t, a, seed: [_a], next: null);
      await _pull(t);
      a.calls.single.fail();
      await t.pumpAndSettle();
      final held = t
          .widget<IconButton>(
            find.descendant(
              of: find.byKey(const ValueKey('news-refresh-notice')),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed!;
      await _mount(t, b, seed: [_b], next: null);
      held();
      await _tick(t);
      expect(b.calls, isEmpty);
      expect(_rows(t), [_b]);
    },
  );
  testWidgets(
    'News timeline: A previously failed footer cannot repeat a newer successful continuation',
    (t) async {
      final s = _Feed();
      await _mount(t, s, seed: [_a], next: 7);
      await _tap(t, _loadMore);
      s.calls.single.fail();
      await _tick(t);
      final held = t
          .widget<ButtonStyleButton>(
            find.ancestor(
              of: find.text(_retryMore),
              matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
            ),
          )
          .onPressed!;
      await _tap(t, _retryMore);
      s.calls.last.reply([_b], more: 25);
      await _tick(t);
      held();
      await _tick(t);
      expect(s.offsets, [7, 7]);
      expect(_rows(t), [_a, _b]);
    },
  );
  testWidgets(
    'News timeline: A title-only change preserves an already pending positive page',
    (t) async {
      final s = _Feed();
      await _mount(t, s, seed: [_a], next: 7, tearOff: true);
      await _tap(t, _loadMore);
      await _mount(
        t,
        s,
        seed: [_a],
        next: 7,
        title: 'أحدث الأخبار',
        tearOff: true,
      );
      s.calls.single.reply([_c]);
      await _tick(t);
      expect(_rows(t), [_a, _c]);
      expect(find.text('أحدث الأخبار'), findsOneWidget);
      expect(s.offsets, [7]);
    },
  );
  testWidgets(
    'News timeline: A fully dismissed list cannot still dispatch its old article action',
    (t) async {
      final s = _Feed();
      final read = <NewsItem>[];
      await _mount(t, s, seed: [_a], next: null, read: read.add);
      final held = t.widget<NewsCard>(_cards).onOpen!;
      await t.pumpWidget(const SizedBox.shrink());
      held();
      expect(read, isEmpty);
      expect(t.takeException(), isNull);
    },
  );
}
