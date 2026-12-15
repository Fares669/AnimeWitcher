import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/search/presentation/search_text_direction.dart';
import 'package:animewitcher/features/search/presentation/widgets/phone_suggestion_box.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_action_buttons.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_start_page.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/test_fonts.dart';

Future<void> _mount(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(390, 844),
  double scale = 1,
  TargetPlatform platform = TargetPlatform.iOS,
}) async {
  debugDefaultTargetPlatformOverride = platform;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.reset();
    debugDefaultTargetPlatformOverride = null;
  });
  await tester.runAsync(() async {
    await TestFonts.loadFamily('Readex Pro', [
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold'])
        'assets/fonts/readex_pro/ReadexPro-$weight.ttf',
    ]);
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.createLightTheme(null),
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, navigator) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: navigator!,
      ),
      home: Scaffold(body: Center(child: child)),
    ),
  );
  await tester.pump();
}

Widget _filter(VoidCallback onPressed, {bool loading = false, int count = 0}) =>
    SearchActionButtons(
      sortValue: 'favorites',
      sortItems: const [],
      onSortSelected: (_) {},
      onFilterPressed: onPressed,
      sortTooltip: 'الترتيب',
      filterTooltip: 'الفلاتر',
      sortIcon: Icons.swap_vert_rounded,
      sortSystemImage: 'star.fill',
      showSort: false,
      isFilterLoading: loading,
      filterCount: count,
    );

final _english = MultimediaItem(
  title: 'Vinland Saga (2)',
  url: '/vinland-saga',
  posterUrl: '',
  provider: 'fixture',
  year: 2023,
);

Widget _suggestions({
  List<MultimediaItem> items = const [],
  bool loading = false,
  String query = 'فينلاند',
  VoidCallback? all,
  ValueChanged<MultimediaItem>? onOpen,
  double height = 340,
}) => ConstrainedBox(
  constraints: BoxConstraints(maxWidth: 350, maxHeight: height),
  child: PhoneSuggestionBox(
    query: query,
    items: items,
    loading: loading,
    onOpen: onOpen ?? (_) {},
    onSeeAll: all ?? () {},
  ),
);

void main() {
  test('201 Arabic-Indic numeric prefixes do not reverse a Latin title', () {
    expect(
      searchTextDirection('٢٠٢٤ Dandadan', fallback: TextDirection.rtl),
      TextDirection.ltr,
    );
    expect(
      searchTextDirection('۱۲۳ One Piece', fallback: TextDirection.rtl),
      TextDirection.ltr,
    );
  });

  test('202 Arabic punctuation and marks before a title remain neutral', () {
    expect(
      searchTextDirection('،؟ َ One Piece', fallback: TextDirection.rtl),
      TextDirection.ltr,
    );
  });

  test(
    '203 a Latin title starting with a diacritic still decides direction',
    () {
      expect(
        searchTextDirection('É صوت', fallback: TextDirection.rtl),
        TextDirection.ltr,
      );
    },
  );

  test('204 punctuation and numbers alone respect an LTR host', () {
    expect(
      searchTextDirection('(١٢٣)،', fallback: TextDirection.ltr),
      TextDirection.ltr,
    );
  });

  test('205 the first Arabic letter wins even if a Latin alias follows', () {
    expect(
      searchTextDirection(
        '🎬 123 «ناروتو / Naruto»',
        fallback: TextDirection.ltr,
      ),
      TextDirection.rtl,
    );
  });

  test('206 CJK-first mixed titles keep the title in visual LTR order', () {
    expect(
      searchTextDirection('葬送のフリーレン: رحلة', fallback: TextDirection.rtl),
      TextDirection.ltr,
    );
  });

  testWidgets('207 the desktop filter is reachable with Tab and Enter', (
    t,
  ) async {
    var pressed = 0;
    await _mount(t, _filter(() => pressed++), platform: TargetPlatform.linux);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    debugPrint('DISC207 keyboardActivations=$pressed');
    expect(pressed, 1);
  });

  testWidgets('208 the busy filter is inactive for touch and accessibility', (
    t,
  ) async {
    var pressed = 0;
    await _mount(t, _filter(() => pressed++, loading: true));
    final indicator = find.byType(CircularProgressIndicator);
    final data = t.getSemantics(indicator).getSemanticsData();
    expect(data.flagsCollection.isEnabled, ui.Tristate.isFalse);
    expect(data.hasAction(ui.SemanticsAction.tap), isFalse);
    expect(data.value, 'جارٍ تحميل الفلاتر');
    await t.tap(indicator);
    await t.pump();
    expect(pressed, 0);
  });

  testWidgets(
    '209 filter activation is announced exactly once with its count',
    (t) async {
      await _mount(t, _filter(() {}, count: 121));
      final filters = find.bySemanticsLabel('الفلاتر');
      expect(filters, findsOneWidget);
      final data = t.getSemantics(filters).getSemanticsData();
      expect(data.hasAction(ui.SemanticsAction.tap), isTrue);
      expect(data.value, 'عدد الفلاتر المفعّلة: 121');
      expect(find.text('99+'), findsOneWidget);
    },
  );

  testWidgets(
    '210 the suggestion state changes in a live region for screen readers',
    (t) async {
      await _mount(t, _suggestions(loading: true));
      final label = find.text('جارٍ البحث…');
      final node = t.getSemantics(label);
      var live = false;
      SemanticsNode? current = node;
      while (current != null) {
        live |= current.getSemanticsData().flagsCollection.isLiveRegion;
        current = current.parent;
      }
      debugPrint('DISC210 loadingLiveRegion=$live');
      expect(live, isTrue);
    },
  );

  testWidgets(
    '211 Arabic phone suggestions preserve full Latin title punctuation',
    (t) async {
      await _mount(t, _suggestions(items: [_english]));
      final title = t.widget<Text>(find.text(_english.title));
      debugPrint('DISC211 explicitTitleDirection=${title.textDirection}');
      expect(title.textDirection, TextDirection.ltr);
    },
  );

  testWidgets('212 the suggestions full-search footer has a 48px hit target', (
    t,
  ) async {
    var tapped = 0;
    await _mount(t, _suggestions(all: () => tapped++));
    final footer = find.byKey(
      const ValueKey<String>('phone-suggestion-see-all'),
    );
    final rect = t.getRect(footer);
    await t.tapAt(rect.topLeft + const Offset(3, 3));
    debugPrint('DISC212 footerHeight=${rect.height} cornerActivated=$tapped');
    expect(tapped, 1);
    expect(rect.height, greaterThanOrEqualTo(48));
  });

  testWidgets('213 no-suggestion fallback still runs an explicit full search', (
    t,
  ) async {
    var tapped = 0;
    await _mount(t, _suggestions(query: 'ون بيس', all: () => tapped++));
    expect(find.text('لم يتم العثور على نتائج'), findsOneWidget);
    await t.tap(find.text('عرض كل النتائج لـ "ون بيس"'));
    expect(tapped, 1);
  });

  testWidgets('214 suggestion artwork and title open the exact original item', (
    t,
  ) async {
    final picked = <MultimediaItem>[];
    await _mount(t, _suggestions(items: [_english], onOpen: picked.add));
    final row = find.byKey(const ValueKey('phone-suggestion-/vinland-saga'));
    await t.tapAt(t.getRect(row).topRight + const Offset(-10, 10));
    await t.tap(find.text(_english.title));
    expect(picked, [_english, _english]);
  });

  testWidgets(
    '215 with very limited keyboard space the suggestion footer can be scrolled into view',
    (t) async {
      var tapped = 0;
      await _mount(
        t,
        _suggestions(
          height: 110,
          items: [
            _english,
            MultimediaItem(
              title: 'الموسم الثاني: بداية الرحلة',
              url: '/season-2',
              posterUrl: '',
              provider: 'fixture',
            ),
          ],
          all: () => tapped++,
        ),
        scale: 2,
      );
      final footer = find.byKey(
        const ValueKey<String>('phone-suggestion-see-all'),
      );
      await t.ensureVisible(footer);
      await t.pumpAndSettle();
      expect(footer.hitTestable(), findsOneWidget);
      await t.tap(footer.hitTestable());
      expect(tapped, 1);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    '216 the recent query pill preserves a Latin title in the Arabic interface',
    (t) async {
      await _mount(
        t,
        SearchStartPage(
          recents: const ['Monster (2004)'],
          onRecent: (_) {},
          onRemoveRecent: (_) {},
          onClearRecents: () {},
        ),
      );
      final title = t.widget<Text>(find.text('Monster (2004)'));
      debugPrint('DISC216 explicitRecentDirection=${title.textDirection}');
      expect(title.textDirection, TextDirection.ltr);
    },
  );
}
