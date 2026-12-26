import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';

import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_anime_news.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_card.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

const _notice = 'تعذّر فتح رابط الخبر.';
const _scope = 'مسلسل الاختبار';

final class _Launcher extends UrlLauncherPlatform {
  _Launcher(this.answer);
  final Future<bool> Function(int)? answer;
  final urls = <String>[];

  @override
  Null get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    urls.add(url);
    expect(options.mode, PreferredLaunchMode.externalApplication);
    return answer?.call(urls.length) ?? true;
  }
}

_Launcher _installLauncher([Future<bool> Function(int)? answer]) {
  final saved = UrlLauncherPlatform.instance;
  final fake = _Launcher(answer);
  UrlLauncherPlatform.instance = fake;
  addTearDown(() => UrlLauncherPlatform.instance = saved);
  return fake;
}

NewsItem _news(int i, {bool linked = true}) => NewsItem(
  id: 'fixture-$i',
  title: 'عنوان الخبر $i',
  imageUrl: '',
  newsUrl: linked ? 'https://news.fixture.invalid/article-$i' : null,
  animeId: 'native-series',
);

ProviderNewsPage _page(
  List<NewsItem> rows, {
  int next = 11,
  bool more = false,
}) => ProviderNewsPage(items: rows, nextOffset: next, hasMore: more);

Finder _card(NewsItem item) => find.byWidgetPredicate(
  (widget) => widget is NewsCard && widget.item.id == item.id,
);

Finder _headline(NewsItem item) => find
    .descendant(of: _card(item), matching: find.text(item.title))
    .hitTestable();

Finder _firstInk(NewsItem item) =>
    find.descendant(of: _card(item), matching: find.byType(InkWell)).first;

Future<void> _mount(
  WidgetTester t,
  Future<ProviderNewsPage> Function(int) load,
) async {
  t.view.physicalSize = const Size(950, 780);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        builder: (_, child) => M3ToastOverlay(child: child!),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ListView(
            children: [
              DetailsAnimeNewsSection(
                animeId: 'native-series',
                animeTitle: _scope,
                loadPage: load,
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _viewAll(WidgetTester t) async {
  await t.tap(find.text('عرض الكل').hitTestable());
  await t.pumpAndSettle();
  expect(find.byType(NewsListScreen), findsOneWidget);
}

void main() {
  testWidgets(
    '[331] Compact Details News does not advertise an external tap without a valid URL',
    (t) async {
      final fake = _installLauncher();
      final item = _news(0, linked: false);
      await _mount(t, (_) async => _page([item]));
      expect(t.widget<InkWell>(_firstInk(item)).onTap, isNull);
      expect(
        find.descendant(
          of: _card(item),
          matching: find.byTooltip('تعليقات الخبر'),
        ),
        findsOneWidget,
      );
      expect(fake.urls, isEmpty);
    },
  );

  testWidgets(
    '[332] OS refusal of compact Details News can be retried on the exact same headline',
    (t) async {
      final fake = _installLauncher((attempt) async => attempt > 1);
      final item = _news(0);
      await _mount(t, (_) async => _page([item]));
      await t.tap(_headline(item));
      await t.pumpAndSettle();
      expect(fake.urls, [item.newsUrl]);
      expect(find.text(_notice).hitTestable(), findsOneWidget);
      await t.tap(
        find
            .descendant(
              of: find.byType(M3ToastOverlay),
              matching: find.text('إعادة المحاولة'),
            )
            .hitTestable(),
      );
      await t.pumpAndSettle();
      expect(fake.urls, [item.newsUrl, item.newsUrl]);
      expect(find.text(_notice), findsNothing);
      expect(_headline(item), findsOneWidget);
    },
  );

  testWidgets(
    '[333] A pending compact Details article launch cannot be duplicated by tapping its neighbor',
    (t) async {
      final pending = Completer<bool>();
      final fake = _installLauncher((_) => pending.future);
      final first = _news(0), second = _news(1);
      await _mount(t, (_) async => _page([first, second]));
      await t.tap(_headline(first));
      await t.pump();
      await t.tap(_headline(second));
      await t.pump();
      pending.complete(true);
      await t.pumpAndSettle();
      expect(fake.urls, [first.newsUrl]);
      expect(_headline(second), findsOneWidget);
    },
  );

  testWidgets(
    '[334] Details all-News gallery catches a failed platform launch and leaves article tiles actionable',
    (t) async {
      final fake = _installLauncher(
        (_) async => throw PlatformException(code: 'fixture-unavailable'),
      );
      final items = [for (var i = 0; i < 11; i++) _news(i)];
      await _mount(t, (_) async => _page(items));
      await _viewAll(t);
      await t.tap(_headline(items.first));
      await t.pumpAndSettle();
      expect(fake.urls, [items.first.newsUrl]);
      expect(find.text(_notice).hitTestable(), findsOneWidget);
      expect(_headline(items.first), findsOneWidget);
      expect(find.byType(NewsListScreen), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '[335] Details View All does not offer a phantom external tap for a document-only article',
    (t) async {
      final fake = _installLauncher();
      final absent = _news(0, linked: false);
      await _mount(
        t,
        (_) async => _page([absent, for (var i = 1; i < 11; i++) _news(i)]),
      );
      await _viewAll(t);
      expect(t.widget<InkWell>(_firstInk(absent)).onTap, isNull);
      expect(_headline(absent), findsOneWidget);
      expect(fake.urls, isEmpty);
    },
  );

  testWidgets(
    '[336] A failed eleventh-article check keeps Details news and retries only its failed lookahead cursor',
    (t) async {
      final offsets = <int>[];
      final recovered = Completer<ProviderNewsPage>();
      await _mount(t, (offset) async {
        offsets.add(offset);
        if (offset == 0) {
          return _page(
            [for (var i = 0; i < 10; i++) _news(i)],
            next: 40,
            more: true,
          );
        }
        if (offsets.length == 2) throw StateError('fixture page failure');
        return recovered.future;
      });
      final first = _news(0);
      expect(offsets, [0, 40]);
      expect(_headline(first), findsOneWidget);
      expect(find.text('عرض الكل'), findsNothing);
      final retry = find.text('إعادة محاولة تحميل بقية الأخبار').hitTestable();
      expect(retry, findsOneWidget);
      await t.tap(retry);
      await t.pump();
      expect(offsets, [0, 40, 40]);
      expect(_headline(first), findsOneWidget);
      recovered.complete(_page([_news(10)], next: 80));
      await t.pumpAndSettle();
      expect(find.text('عرض الكل').hitTestable(), findsOneWidget);
      expect(retry, findsNothing);
      await _viewAll(t);
      expect(offsets, [0, 40, 40]);
    },
  );
}
