import 'package:animewitcher/core/account/account_providers.dart';
import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/catalog_label.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/media_horizontal_list.dart';
import 'package:animewitcher/features/more/presentation/broadcast_schedule_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../home/presentation/discovery/phone_render.dart';

const _hours = 'بعد 5 ساعات';
const _tomorrow = 'بعد يوم';
const _nextWeek = 'بعد 6 أيام';

NextAiring _schedule(DateTime date, {int episode = 0}) =>
    NextAiring(episode: episode, unixTime: date.millisecondsSinceEpoch ~/ 1000);

MultimediaItem _item(
  String title, {
  int year = 2026,
  String? episode,
  num? episodeNumber,
  DateTime? publishedAt,
  NextAiring? nextAiring,
}) => MultimediaItem(
  title: title,
  url: '/local/airing/$title',
  posterUrl: '',
  contentType: MultimediaContentType.anime,
  year: year,
  episodeBadge: episode,
  catalogEpisodeNumber: episodeNumber,
  publishedAt: publishedAt,
  nextAiring: nextAiring,
);

Finder _card(String title) => find.byWidgetPredicate(
  (widget) => widget is MultimediaCard && widget.title == title,
);

Finder _onCard(String title, Finder child) =>
    find.descendant(of: _card(title), matching: child);

class _ScheduleFixture implements AnimeWitcherProvider {
  _ScheduleFixture(this.items);

  final List<MultimediaItem> items;
  final requested = <String>[];

  @override
  bool get supportsBroadcastSchedule => true;

  @override
  Future<ProviderMediaPage> getBroadcastSchedulePage(
    String day, {
    int offset = 0,
    int limit = 30,
    bool refresh = false,
    CancelToken? cancelToken,
  }) async {
    requested.add(day);
    return ProviderMediaPage(
      items: items,
      nextOffset: items.length,
      hasMore: false,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError(
    'Unexpected fixture operation: ${invocation.memberName}',
  );
}

class _FixedRevision extends AccountDataRevision {
  @override
  int build() => 0;
}

Future<void> _show(
  WidgetTester tester,
  Widget child, {
  bool wide = false,
  _ScheduleFixture? schedule,
  ValueNotifier<ThemeData>? activeTheme,
  Locale locale = const Locale('ar'),
  Size? size,
  double textScale = 1,
}) async {
  final initialPlatform = debugDefaultTargetPlatformOverride;
  final initialFallback = artworkFallbackEnabled.value;
  final initialUnreachable = malArtworkUnreachable.value;
  debugDefaultTargetPlatformOverride = wide
      ? TargetPlatform.linux
      : TargetPlatform.android;
  artworkFallbackEnabled.value = false;
  malArtworkUnreachable.value = false;
  tester.view.physicalSize =
      size ?? (wide ? const Size(1024, 800) : const Size(390, 750));
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = initialPlatform;
    artworkFallbackEnabled.value = initialFallback;
    malArtworkUnreachable.value = initialUnreachable;
    tester.view.reset();
  });
  await useDiscoveryFonts(tester);
  Widget buildApp(ThemeData theme) => MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: theme,
    builder: textScale == 1
        ? null
        : (context, navigator) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: navigator!,
          ),
    home: child,
  );
  final app = activeTheme == null
      ? buildApp(AppTheme.createDarkTheme(null))
      : ValueListenableBuilder<ThemeData>(
          valueListenable: activeTheme,
          builder: (_, theme, _) => buildApp(theme),
        );
  await tester.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: schedule == null
          ? app
          : ProviderScope(
              overrides: [
                activeProviderProvider.overrideWithValue(schedule),
                accountDataRevisionProvider.overrideWith(_FixedRevision.new),
              ],
              child: app,
            ),
    ),
  );
  await tester.pumpAndSettle();
}

Widget _newEpisodes(List<MultimediaItem> items, {bool openAll = false}) {
  if (openAll) {
    return ViewAllScreen(
      title: 'الحلقات الجديدة',
      initialMediaList: items,
      category: ViewAllCategory.providerContent,
      forcePortrait: true,
    );
  }
  return Scaffold(
    body: MediaHorizontalList(
      title: 'الحلقات الجديدة',
      mediaList: items,
      category: ViewAllCategory.providerContent,
      showViewAll: false,
    ),
  );
}

({Color fill, Color text}) _paintedBadge(WidgetTester tester, Finder label) {
  final background = tester
      .element(label)
      .findAncestorWidgetOfExactType<DecoratedBox>()!;
  return (
    fill: (background.decoration as BoxDecoration).color!,
    text: tester.renderObject<RenderParagraph>(label).text.style!.color!,
  );
}

double _badgeContrast(({Color fill, Color text}) badge) {
  final a = badge.fill.computeLuminance();
  final b = badge.text.computeLuminance();
  return a > b ? (a + 0.05) / (b + 0.05) : (b + 0.05) / (a + 0.05);
}

void main() {
  for (final (language, theme, hours, soon, direction) in [
    (
      'ar',
      AppTheme.createLightTheme(null),
      _hours,
      'بعد أقل من دقيقة',
      TextDirection.rtl,
    ),
    (
      'en',
      AppTheme.createPaletteTheme(AppTheme.oceanPalette),
      'In 5 hours',
      'In under a minute',
      TextDirection.ltr,
    ),
  ]) {
    testWidgets('Airing design: compact $language keeps complete countdowns', (
      tester,
    ) async {
      final now = DateTime.now();
      final schedule = _ScheduleFixture([
        _item(
          'Morning launch',
          nextAiring: _schedule(now.add(const Duration(hours: 5, minutes: 20))),
        ),
        _item(
          'Starting now',
          nextAiring: _schedule(now.add(const Duration(seconds: 45))),
        ),
        _item('Undated item', year: 2001),
        _item(
          'Expired item',
          year: 2002,
          nextAiring: _schedule(now.subtract(const Duration(minutes: 5))),
        ),
      ]);
      final activeTheme = ValueNotifier(theme);
      addTearDown(activeTheme.dispose);
      await _show(
        tester,
        const BroadcastScheduleScreen(),
        schedule: schedule,
        activeTheme: activeTheme,
        locale: Locale(language),
        size: const Size(320, 680),
        textScale: 2.4,
      );
      await captureDiscovery(tester, 'broadcast-design-320-$language');
      final stockLabels = [
        for (final possible in [
          _hours,
          'بعد أقل من دقيقة',
          hours,
          soon,
        ].toSet())
          ...find.text(possible).evaluate(),
      ];
      for (final label in stockLabels) {
        final render = label.renderObject as RenderParagraph;
        debugPrint(
          'AIRING_DESIGN $language ${render.text.toPlainText()} '
          'width=${render.size.width.toStringAsFixed(1)} '
          'clipped=${render.didExceedMaxLines}',
        );
      }
      for (final (title, text) in [
        ('Morning launch', hours),
        ('Starting now', soon),
      ]) {
        final label = _onCard(title, find.text(text));
        expect(label, findsOneWidget);
        expect(tester.widget<Text>(label).textDirection, direction);
        final render = tester.renderObject<RenderParagraph>(label);
        expect(render.text.style?.fontFamily, AppTheme.appFontFamily);
        expect(render.didExceedMaxLines, isFalse);
        expect(label.hitTestable(), findsOneWidget);
        final poster = tester.getRect(
          _onCard(title, find.byType(ClipRRect)).first,
        );
        final textBounds = tester.getRect(label);
        expect(poster.contains(textBounds.topLeft), isTrue);
        expect(poster.contains(textBounds.bottomRight), isTrue);
        final badge = _paintedBadge(tester, label);
        expect(_badgeContrast(badge), greaterThanOrEqualTo(4.5));
        expect(badge.fill, theme.colorScheme.primary);
      }
      expect(find.text('2001'), findsNothing);
      expect(find.text('2002'), findsNothing);
      expect(_card('Undated item'), findsOneWidget);
      expect(_card('Expired item'), findsOneWidget);
      expect(schedule.requested, hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Airing cards: Broadcast badge tracks episode colors across themes',
    (tester) async {
      final now = DateTime.now();
      final schedule = _ScheduleFixture([
        _item(
          'موعد البث القادم',
          nextAiring: _schedule(now.add(const Duration(hours: 5, minutes: 20))),
        ),
        _item('مرجع رقم الحلقة', episode: 'الحلقة ١٠'),
        _item('موعد غير متوفر', year: 2001),
      ]);
      final amber = AppTheme.createPaletteTheme(AppTheme.amberPalette);
      final ocean = AppTheme.createPaletteTheme(AppTheme.oceanPalette);
      final activeTheme = ValueNotifier(amber);
      addTearDown(activeTheme.dispose);
      await _show(
        tester,
        const BroadcastScheduleScreen(),
        schedule: schedule,
        activeTheme: activeTheme,
      );
      final countdown = _onCard('موعد البث القادم', find.text(_hours));
      final episodeBadge = _onCard('مرجع رقم الحلقة', find.text('الحلقة ١٠'));
      final firstCountdown = tester.element(countdown);
      final samples = <({Color fill, Color text})>[];
      for (final (themeName, theme) in [('amber', amber), ('ocean', ocean)]) {
        activeTheme.value = theme;
        await tester.pumpAndSettle();
        expect(tester.element(countdown), same(firstCountdown));
        expect(tester.widget<Text>(countdown).textDirection, TextDirection.rtl);
        expect(tester.widget<Text>(countdown).maxLines, 2);
        final expected = (
          fill: theme.colorScheme.primary,
          text: theme.colorScheme.onPrimary,
        );
        final reference = _paintedBadge(tester, episodeBadge);
        final airing = _paintedBadge(tester, countdown);
        expect(reference, expected);
        expect(_badgeContrast(reference), greaterThanOrEqualTo(4.5));
        expect(
          _onCard('موعد غير متوفر', find.textContaining('بعد ')),
          findsNothing,
        );
        expect(find.text('2001'), findsNothing);
        samples.add(airing);
        debugPrint(
          'BROADCAST_BADGE $themeName fill=${airing.fill} text=${airing.text} '
          'referenceContrast=${_badgeContrast(reference).toStringAsFixed(2)}:1',
        );
        await captureDiscovery(tester, 'broadcast-badge-$themeName');
      }
      expect(samples, [
        (fill: amber.colorScheme.primary, text: amber.colorScheme.onPrimary),
        (fill: ocean.colorScheme.primary, text: ocean.colorScheme.onPrimary),
      ]);
      for (final sample in samples) {
        expect(_badgeContrast(sample), greaterThanOrEqualTo(4.5));
      }
      expect(schedule.requested, hasLength(1));
    },
  );

  for (final wide in [false, true]) {
    testWidgets('Airing cards: Broadcast replaces its year at wide=$wide', (
      tester,
    ) async {
      final now = DateTime.now();
      final schedule = _ScheduleFixture([
        _item(
          'موعد الساعات',
          nextAiring: _schedule(now.add(const Duration(hours: 5, minutes: 20))),
        ),
        _item(
          'موعد الغد',
          nextAiring: _schedule(now.add(const Duration(days: 1, hours: 2))),
        ),
        _item(
          'موعد الأسبوع',
          nextAiring: _schedule(now.add(const Duration(days: 6, hours: 2))),
        ),
        _item('موعد غير متوفر', year: 2001),
        _item(
          'موعد انتهى',
          year: 2002,
          nextAiring: _schedule(now.subtract(const Duration(minutes: 5))),
        ),
        _item(
          'موعد غير صالح',
          year: 2003,
          nextAiring: NextAiring(episode: 0, unixTime: -1),
        ),
      ]);
      await _show(
        tester,
        const BroadcastScheduleScreen(),
        wide: wide,
        schedule: schedule,
      );
      await captureDiscovery(
        tester,
        wide ? 'broadcast-airing-wide' : 'broadcast-airing-phone',
      );
      debugPrint(
        'Broadcast airing: wide=$wide, years=${find.text('2026').evaluate().length}, '
        'countdowns=${find.textContaining('بعد ').evaluate().length}',
      );
      expect(find.text('جدول البث'), findsOneWidget);
      expect(schedule.requested, hasLength(1));
      expect(_onCard('موعد الساعات', find.text(_hours)), findsOneWidget);
      expect(_onCard('موعد الغد', find.text(_tomorrow)), findsOneWidget);
      expect(_onCard('موعد الأسبوع', find.text(_nextWeek)), findsOneWidget);
      expect(find.text('2026'), findsNothing);
      expect(find.text('2001'), findsNothing);
      expect(find.text('2002'), findsNothing);
      expect(find.text('2003'), findsNothing);
      for (final title in ['موعد غير متوفر', 'موعد انتهى', 'موعد غير صالح']) {
        expect(_card(title), findsOneWidget);
        expect(_onCard(title, find.textContaining('بعد ')), findsNothing);
      }
      final countdown = tester.widget<Text>(find.text(_hours));
      expect(countdown.textDirection, TextDirection.rtl);
      expect(tester.takeException(), isNull);
    });
  }

  for (final openAll in [false, true]) {
    testWidgets(
      'Airing cards: Same first episode owns future time, grid=$openAll',
      (tester) async {
        final now = DateTime.now();
        final first = _item(
          'عرض الحلقة الأولى',
          episode: 'الحلقة ١',
          publishedAt: now.add(const Duration(hours: 5, minutes: 20)),
          nextAiring: _schedule(
            now.add(const Duration(days: 6, hours: 2)),
            episode: 2,
          ),
        );
        final second = _item(
          'عرض الحلقة الثانية',
          episode: 'الحلقة ٢',
          publishedAt: now.subtract(const Duration(hours: 3, minutes: 20)),
          nextAiring: _schedule(
            now.add(const Duration(days: 6, hours: 2)),
            episode: 3,
          ),
        );
        await _show(tester, _newEpisodes([first, second], openAll: openAll));
        if (!openAll)
          await captureDiscovery(tester, 'new-episodes-airing-phone');

        expect(_onCard(first.title, find.text('الحلقة ١')), findsOneWidget);
        expect(_onCard(first.title, find.text(_hours)), findsOneWidget);
        expect(_onCard(first.title, find.text(_nextWeek)), findsNothing);
        expect(
          find.bySemanticsLabel(RegExp('عرض الحلقة الأولى.*الحلقة ١.*$_hours')),
          findsOneWidget,
        );
        expect(_onCard(second.title, find.text('الحلقة ٢')), findsOneWidget);
        expect(_onCard(second.title, find.text('منذ 3 ساعات')), findsOneWidget);
        expect(
          _onCard(second.title, find.textContaining('بعد ')),
          findsNothing,
        );
        expect(find.text('2026'), findsNothing);
        final countdown = tester.widget<Text>(find.text(_hours));
        expect(countdown.textDirection, TextDirection.rtl);
      },
    );
  }

  testWidgets(
    'Airing cards: First episode without a valid matching date has no year',
    (tester) async {
      final now = DateTime.now();
      final missing = _item(
        'الحلقة الأولى بلا موعد',
        episodeNumber: 1,
        year: 2004,
        nextAiring: _schedule(
          now.add(const Duration(days: 6, hours: 2)),
          episode: 2,
        ),
      );
      final aired = _item(
        'الحلقة الأولى المعروضة',
        episode: 'حلقة 1',
        year: 2005,
        publishedAt: now.subtract(const Duration(hours: 3, minutes: 20)),
        nextAiring: _schedule(
          now.add(const Duration(days: 6, hours: 2)),
          episode: 2,
        ),
      );
      await _show(tester, _newEpisodes([missing, aired]));

      expect(_card(missing.title), findsOneWidget);
      expect(_card(aired.title), findsOneWidget);
      expect(find.text('2004'), findsNothing);
      expect(find.text('2005'), findsNothing);
      expect(find.textContaining('بعد '), findsNothing);
      expect(_onCard(aired.title, find.text('منذ 3 ساعات')), findsOneWidget);
    },
  );

  testWidgets('Airing cards: Visible one-shot clock updates and expires', (
    tester,
  ) async {
    var now = DateTime.utc(2027, 1, 23, 18);
    final expires = now.add(const Duration(seconds: 65));
    final item = _item('اختبار الساعة', nextAiring: _schedule(expires));
    await _show(
      tester,
      Scaffold(
        body: Center(
          child: MultimediaCard.fromItem(
            item: item,
            heroTag: 'local-airing-clock',
            onTap: () {},
            timing: MultimediaCardTiming.broadcast,
            airingClock: () => now,
          ),
        ),
      ),
    );
    expect(find.text('بعد دقيقة'), findsOneWidget);
    final card = _card(item.title);
    final originalBounds = tester.getRect(card);
    now = now.add(const Duration(seconds: 10));
    await tester.pump(const Duration(seconds: 10));
    expect(find.text('بعد أقل من دقيقة'), findsOneWidget);
    expect(tester.getRect(card), originalBounds);
    now = expires;
    await tester.pump(const Duration(seconds: 55));
    expect(find.textContaining('بعد '), findsNothing);
    expect(tester.getRect(card), originalBounds);
    expect(find.text('2026'), findsNothing);
  });

  testWidgets('Airing cards: An unrelated catalogue keeps its year', (
    tester,
  ) async {
    final item = _item('كتالوج عادي', year: 1999);
    await _show(
      tester,
      Scaffold(
        body: MediaHorizontalList(
          title: 'آخر الأعمال المضافة',
          mediaList: [item],
          category: ViewAllCategory.providerContent,
          showViewAll: false,
        ),
      ),
    );
    expect(_onCard(item.title, find.text('1999')), findsOneWidget);
    expect(_onCard(item.title, find.text('مسلسل')), findsOneWidget);
    expect(_onCard(item.title, find.textContaining('بعد ')), findsNothing);
  });
}
