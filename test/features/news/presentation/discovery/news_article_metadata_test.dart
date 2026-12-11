import "dart:ui" show SemanticsAction;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_card.dart';
import 'package:animewitcher/features/news/presentation/news_list_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

const _mixedHeadline = '٢٠٢٦ Élan (2)';
const _arabicHeadline = 'عرض جديد لهذا الموسم';

final _subjects = [
  NewsItem(
    id: 'foreign-with-punctuation',
    title: _mixedHeadline,
    imageUrl: '',
    newsUrl: 'https://news.fixture.invalid/article-one',
    animeId: 'fixture-first-anime',
    publishedAt: DateTime(2020, 1, 7, 17, 30),
  ),
  const NewsItem(
    id: 'other-article',
    title: _arabicHeadline,
    imageUrl: '',
    newsUrl: 'https://news.fixture.invalid/article-two',
    animeId: 'fixture-second-anime',
  ),
];

Future<void> _open(
  WidgetTester t, {
  required void Function(NewsItem) onAnimeTap,
}) async {
  t.view.physicalSize = const Size(800, 640);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: NewsListScreen(
        initialItems: _subjects,
        initialHasMore: false,
        loadPage: (offset, limit) async =>
            const ProviderNewsPage(items: [], nextOffset: 0, hasMore: false),
        onOpen: (_) {},
        onAnimeTap: onAnimeTap,
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    '[328] Feed assistive actions identify their article without opening a different card',
    (t) async {
      final active = t.ensureSemantics();
      try {
        final targets = <NewsItem>[];
        await _open(t, onAnimeTap: targets.add);
        final firstLink = find.bySemanticsLabel('فتح الأنمي: $_mixedHeadline');
        final secondLink = find.bySemanticsLabel(
          'فتح الأنمي: $_arabicHeadline',
        );
        expect(firstLink, findsOneWidget);
        expect(secondLink, findsOneWidget);
        expect(
          find.bySemanticsLabel('تعليقات الخبر: $_mixedHeadline'),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel('تعليقات الخبر: $_arabicHeadline'),
          findsOneWidget,
        );
        final node = t.getSemantics(secondLink);
        final owner = node.owner!;
        owner.performAction(node.id, SemanticsAction.tap);
        await t.pumpAndSettle();
        expect(targets, [_subjects.last]);
      } finally {
        active.dispose();
      }
    },
  );

  testWidgets(
    '[329] Relative News timestamp announces the exact publication date to screen readers',
    (t) async {
      final active = t.ensureSemantics();
      try {
        await _open(t, onAnimeTap: (_) {});
        final card = find.byType(NewsCard).first;
        final context = t.element(card);
        final expectedDate = MaterialLocalizations.of(context)
            .formatFullDate(_subjects.first.publishedAt!.toLocal());
        expect(
          find.bySemanticsLabel(RegExp(RegExp.escape(expectedDate))),
          findsOneWidget,
        );
        expect(
          find.descendant(of: card, matching: find.textContaining('منذ')),
          findsOneWidget,
        );
      } finally {
        active.dispose();
      }
    },
  );

  testWidgets(
    '[330] News mixed headline keeps a Latin title and parentheses together under Arabic layout',
    (t) async {
      await _open(t, onAnimeTap: (_) {});
      final mixed = t.renderObject<RenderParagraph>(find.text(_mixedHeadline));
      final arabic = t.renderObject<RenderParagraph>(
        find.text(_arabicHeadline),
      );
      expect(mixed.textDirection, TextDirection.ltr);
      expect(arabic.textDirection, TextDirection.rtl);
    },
  );
}
