import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_card.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('news time cache token retains exact formatter boundaries', () {
    final date = DateTime(2026, 6, 15, 12);
    Object? bucket(Duration elapsed) => newsCardTimeBucket(date, now: date.add(elapsed));
    expect(newsCardTimeBucket(null, now: date), isNull);
    expect(bucket(const Duration(hours: -1)), bucket(const Duration(minutes: -2)));
    expect(bucket(const Duration(minutes: -1, microseconds: -1)), isNot(bucket(const Duration(minutes: -1))));
    expect(bucket(const Duration(minutes: -1)), bucket(const Duration(seconds: 59)));
    expect(bucket(const Duration(seconds: 59)), isNot(bucket(const Duration(minutes: 1))));
    expect(bucket(const Duration(minutes: 1)), bucket(const Duration(seconds: 119)));
    expect(bucket(const Duration(minutes: 1)), isNot(bucket(const Duration(minutes: 2))));
    expect(bucket(const Duration(minutes: 59, seconds: 59)), isNot(bucket(const Duration(hours: 1))));
    expect(bucket(const Duration(hours: 1)), bucket(const Duration(minutes: 119)));
    expect(bucket(const Duration(hours: 23, minutes: 59)), isNot(bucket(const Duration(days: 1))));
    expect(bucket(const Duration(days: 1)), bucket(const Duration(hours: 47)));
    expect(bucket(const Duration(days: 29)), isNot(bucket(const Duration(days: 30))));
    expect(bucket(const Duration(days: 30)), isNot(bucket(const Duration(days: 31))));
    expect(newsCardTimeBucket(date, now: date.subtract(const Duration(days: 5))),
      isNot(newsCardTimeBucket(date.add(const Duration(days: 1)), now: date.subtract(const Duration(days: 5)))));
  });

  testWidgets('news date labels retain both locale formats and day precision', (tester) async {
    final now = DateTime.now();
    final dates = [
      now.subtract(const Duration(days: 31, hours: 1)),
      now.subtract(const Duration(hours: 2, minutes: 25)),
      DateTime(2099, 6, 15, 12),
    ];
    Widget app(String language) => MaterialApp(
      locale: Locale(language),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: SingleChildScrollView(child: Column(children: [
        for (var i = 0; i < dates.length; i++)
          NewsCard(item: NewsItem(id: '$i', title: 'Article $i', imageUrl: '', publishedAt: dates[i]))
      ]))),
    );
    await tester.pumpWidget(app('ar'));
    await tester.pumpAndSettle();
    expect(find.text('منذ 31 يوم'), findsOneWidget);
    expect(find.text('منذ ساعتين'), findsOneWidget);
    String futureLabel() => MaterialLocalizations.of(tester.element(find.byType(NewsCard).last)).formatShortDate(dates.last.toLocal());
    expect(find.text(futureLabel()), findsOneWidget);
    await tester.pumpWidget(app('en'));
    await tester.pumpAndSettle();
    expect(find.text('31 days ago'), findsOneWidget);
    expect(find.text('2 hours ago'), findsOneWidget);
    expect(find.text(futureLabel()), findsOneWidget);
    expect(find.text('منذ ساعتين'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
