import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_section_header.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_card.dart';
import 'package:animewitcher/features/home/presentation/widgets/news_section.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_start_page.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/test_fonts.dart';

const _title = 'أحدث أخبار أفلام ومسلسلات الأنمي';
const _longQuery =
    'الموسم الثاني من حكايات المسافر الذي عاد إلى المدينة بعد أعوام طويلة';
const _capture = ValueKey('discovery-readability');
Widget _news({VoidCallback? onViewAll}) => NewsSection(
  title: _title,
  onViewAll: onViewAll ?? () {},
  items: [
    NewsItem(
      id: '1',
      title: 'الإعلان عن الموسم الجديد وموعد عرض الحلقات الأولى',
      imageUrl: '',
      publishedAt: DateTime.now().subtract(
        const Duration(hours: 2, minutes: 3),
      ),
    ),
    NewsItem(
      id: '2',
      title: 'الإعلان عن الملصق الرسمي للموسم القادم من المسلسل',
      imageUrl: '',
      publishedAt: DateTime.now().subtract(const Duration(minutes: 5)),
    ),
  ],
);

Future<void> _screen(
  WidgetTester t,
  Widget child, {
  double scale = 1,
  bool dark = false,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(360, 640);
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    await TestFonts.loadFamily('Readex Pro', [
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
        'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
    ]);
    await TestFonts.loadFamily('MaterialIcons', [
      TestFonts.materialFont('MaterialIcons-Regular.otf'),
    ]);
  });
  // The headless engine has no OS Arabic fallback when a Material component
  // provides a weight but no family. Keep the application font for these
  // chip labels, rather than measuring Ahem's missing-glyph squares.
  final base = dark
      ? AppTheme.createDarkTheme(null)
      : AppTheme.createLightTheme(null);
  final theme = base.copyWith(
    chipTheme: base.chipTheme.copyWith(
      labelStyle: base.chipTheme.labelStyle?.copyWith(
        fontFamily: AppTheme.appFontFamily,
      ),
    ),
  );
  await t.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      debugShowCheckedModeBanner: false,
      theme: theme,
      builder: (context, navigator) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: navigator!,
      ),
      home: RepaintBoundary(
        key: _capture,
        child: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    ),
  );
  await t.pump();
}

Future<void> _shot(WidgetTester t, String name) async {
  final dir = Platform.environment['ANIMEWITCHER_TEST_SHOTS'];
  if (dir == null || dir.isEmpty) return;
  await t.runAsync(() async {
    final boundary = t.renderObject<RenderRepaintBoundary>(
      find.byKey(_capture),
    );
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await Directory(dir).create(recursive: true);
      await File('$dir/$name.png').writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  });
}

SearchStartPage _recents({
  ValueChanged<String>? onRemove,
  ValueChanged<String>? onRun,
}) => SearchStartPage(
  recents: const [_longQuery, 'ون بيس'],
  onRecent: onRun ?? (_) {},
  onClearRecents: () {},
  onRemoveRecent: onRemove ?? (_) {},
);

void main() {
  testWidgets(
    'a long recent query has an immediately reachable delete without losing the full search',
    (t) async {
      String? removed;
      String? ran;
      await _screen(
        t,
        _recents(onRemove: (q) => removed = q, onRun: (q) => ran = q),
        scale: 1.55,
      );
      final chip = find.byKey(const ValueKey('search-recent-$_longQuery'));
      final remove = find.descendant(
        of: chip,
        matching: find.byIcon(Icons.close_rounded),
      );
      final rect = t.getRect(chip);
      final reachable = remove.hitTestable().evaluate().isNotEmpty;
      debugPrint(
        'DISCOVERY recent width=${rect.width} deleteX=${t.getCenter(remove).dx} reachable=$reachable',
      );
      await _shot(t, 'search-recents');
      expect(reachable, isTrue);
      await t.tap(remove);
      expect(removed, _longQuery);
      expect(ran, isNull);
      await t.tap(find.text(_longQuery).hitTestable());
      expect(ran, _longQuery);
    },
  );
  testWidgets('recent removal is announced for the particular query', (
    t,
  ) async {
    await _screen(t, _recents());
    final chip = t.widget<InputChip>(
      find.byKey(const ValueKey('search-recent-ون بيس')),
    );
    expect(chip.deleteButtonTooltipMessage, contains('ون بيس'));
  });
  testWidgets(
    'the actual light-theme recent clear label has readable contrast',
    (t) async {
      await _screen(t, _recents());
      final text = find.text('مسح الكل');
      final rich = find.descendant(of: text, matching: find.byType(RichText));
      final fg = t.widget<RichText>(rich).text.style!.color!;
      final bg = Theme.of(t.element(text)).scaffoldBackgroundColor;
      final ratio =
          (bg.computeLuminance() + .05) / (fg.computeLuminance() + .05);
      debugPrint('DISCOVERY recent clear contrast=$ratio');
      expect(ratio, greaterThanOrEqualTo(4.5));
    },
  );
  testWidgets(
    'Home exposes an Arabic rail heading independently of its action',
    (t) async {
      await _screen(t, _news());
      final data = t.getSemantics(find.text(_title)).getSemanticsData();
      expect(data.flagsCollection.isHeader, isTrue);
      expect(data.hasAction(ui.SemanticsAction.tap), isFalse);
    },
  );
  testWidgets('long Home section names remain readable in enlarged Arabic text', (
    t,
  ) async {
    await _screen(
      t,
      HomeSectionHeader(
        title: _title,
        action: HomeViewAllButton(onTap: () {}),
      ),
      scale: 2,
    );
    final para = t.renderObject<RenderParagraph>(find.text(_title));
    debugPrint(
      'DISCOVERY Home header truncated=${para.didExceedMaxLines}, height=${para.size.height}',
    );
    expect(para.didExceedMaxLines, isFalse);
    expect(
      t.getTopLeft(find.byType(HomeViewAllButton)).dy,
      greaterThanOrEqualTo(t.getBottomLeft(find.text(_title)).dy),
    );
  });
  testWidgets(
    'large-text Home news keeps captions inside cards and View All above them',
    (t) async {
      var opened = 0;
      await _screen(t, _news(onViewAll: () => opened++), scale: 2, dark: true);
      final card = find.byType(NewsCard).first;
      final date = find.descendant(
        of: card,
        matching: find.textContaining('منذ'),
      );
      final rect = t.getRect(card);
      final caption = t.getRect(date);
      debugPrint(
        'DISCOVERY compact news tile height=${rect.height} bottom=${rect.bottom} dateBottom=${caption.bottom}',
      );
      await _shot(t, 'home-news');
      expect(caption.bottom, lessThanOrEqualTo(rect.bottom));
      await t.tap(find.byType(HomeViewAllButton));
      expect(opened, 1);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'the first rail at standard text size keeps its established layout',
    (t) async {
      await _screen(t, _news());
      expect(t.getSize(find.byType(NewsCard).first), const Size(200, 172));
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('Home relative news time uses Arabic dual and plural forms', (
    t,
  ) async {
    await _screen(t, _news());
    expect(find.text('منذ ساعتين'), findsOneWidget);
    expect(find.text('منذ 5 دقائق'), findsOneWidget);
  });
  testWidgets(
    'View All stays legible in light mode without changing the brand',
    (t) async {
      await _screen(t, _news());
      final text = find.descendant(
        of: find.byType(HomeViewAllButton),
        matching: find.byType(RichText),
      );
      final fg = t.widget<RichText>(text).text.style!.color!;
      final theme = Theme.of(t.element(text));
      final ratio =
          (theme.scaffoldBackgroundColor.computeLuminance() + .05) /
          (fg.computeLuminance() + .05);
      debugPrint('DISCOVERY Home View All light contrast=$ratio');
      expect(ratio, greaterThanOrEqualTo(4.5));
      expect(theme.colorScheme.primary, AppTheme.animeWitcherAccent);
    },
  );
}
