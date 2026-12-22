import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/features/news/presentation/news_utils.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

const _article = NewsItem(
  id: 'fixture-story',
  title: 'عنوان الخبر الأصلي',
  imageUrl: '',
  newsUrl: 'https://news.example.invalid/story',
);

Widget _app(Widget child, String language) => ProviderScope(
  child: MaterialApp(
    locale: Locale(language),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    builder: (_, child) => M3ToastOverlay(child: child!),
    home: child,
  ),
);

class _NoBrowser extends UrlLauncherPlatform {
  final urls = <String>[];

  @override
  Null get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    urls.add(url);
    expect(options.mode, PreferredLaunchMode.externalApplication);
    return urls.length > 1;
  }
}

void main() {
  testWidgets(
    'empty News first-page failure switches locale without refetching',
    (t) async {
      var requests = 0;
      final feed = NewsListScreen(
        initialItems: const [],
        loadPage: (offset, _) async {
          expect(offset, 0);
          requests++;
          throw StateError('Mock offline');
        },
      );
      await t.pumpWidget(_app(feed, 'en'));
      await t.pumpAndSettle();
      expect(find.text('News'), findsOneWidget);
      expect(find.text('Could not load the news'), findsOneWidget);
      expect(find.text('Try again to see the latest news.'), findsOneWidget);
      expect(requests, 1);
      await t.pumpWidget(_app(feed, 'ar'));
      await t.pumpAndSettle();
      expect(find.text('الأخبار'), findsOneWidget);
      expect(find.text('تعذّر تحميل الأخبار'), findsOneWidget);
      expect(find.text('أعِد المحاولة لعرض أحدث الأخبار.'), findsOneWidget);
      expect(requests, 1);
    },
  );

  testWidgets(
    'News pagination localizes its actions but not the original story',
    (t) async {
      final offsets = <int>[];
      final feed = NewsListScreen(
        title: 'عنوان قائمة مخصص',
        initialItems: const [_article],
        initialNextOffset: 20,
        loadPage: (offset, _) async {
          offsets.add(offset);
          throw StateError('Mock offline while paginating');
        },
      );
      await t.pumpWidget(_app(feed, 'en'));
      await t.pumpAndSettle();
      expect(find.text('عنوان قائمة مخصص'), findsOneWidget);
      expect(find.text(_article.title), findsOneWidget);
      final more = find.text('Load more');
      expect(more, findsOneWidget);
      await t.ensureVisible(more);
      await t.tap(more);
      await t.pumpAndSettle();
      expect(find.text('Retry loading more'), findsOneWidget);
      expect(find.text(_article.title), findsOneWidget);
      expect(offsets, [20]);
      await t.pumpWidget(_app(feed, 'ar'));
      await t.pumpAndSettle();
      expect(find.text('إعادة محاولة تحميل المزيد'), findsOneWidget);
      expect(find.text(_article.title), findsOneWidget);
      expect(offsets, [20]);
    },
  );

  testWidgets(
    'News link error and Retry are English and keep the original URL',
    (t) async {
      final previous = UrlLauncherPlatform.instance;
      final fake = _NoBrowser();
      UrlLauncherPlatform.instance = fake;
      addTearDown(() => UrlLauncherPlatform.instance = previous);
      final opener = NewsArticleOpener();
      await t.pumpWidget(
        _app(
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => opener.open(context, _article),
                child: const Text('Open story'),
              ),
            ),
          ),
          'en',
        ),
      );
      await t.tap(find.text('Open story'));
      await t.pumpAndSettle();
      expect(find.text('Could not open the article.'), findsOneWidget);
      expect(find.text('تعذّر فتح رابط الخبر.'), findsNothing);
      await t.tap(find.text('Retry'));
      await t.pumpAndSettle();
      expect(fake.urls, [_article.newsUrl, _article.newsUrl]);
    },
  );
}
