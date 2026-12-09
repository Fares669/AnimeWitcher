import 'dart:collection';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/extensions/providers/witanime_provider.dart';
import 'package:animewitcher/features/more/presentation/seasons_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _seasonLabels = ['شتاء', 'ربيع', 'صيف', 'خريف'];
const _archiveKey = PageStorageKey<String>('other-seasons');
const _rootKey = ValueKey<String>('seasons-archive-style-fixture');
const _font = 'SeasonsArchiveStyleReadex';
const _stock = bool.fromEnvironment('AW_SEASON_STYLE_STOCK');
const _choice = 'صيف عام 2026';

final class _FixtureProvider extends WitanimeProvider {
  _FixtureProvider()
    : super((uri, {cancelToken}) async => throw StateError('Unexpected $uri'));

  int archiveRequests = 0;
  final queriedSeasons = <String>[];

  @override
  Future<ProviderSeasonConfig> getSeasonConfig() async =>
      const ProviderSeasonConfig(
        past: 'ربيع عام 2026',
        current: _choice,
        next: 'خريف عام 2026',
      );

  @override
  Future<List<String>> getAllSeasons({bool refresh = false}) async {
    archiveRequests++;
    return [
      _choice, // Incomplete first year gives visible disabled buttons.
      for (var year = 2025; year >= 1963; year--)
        for (final season in _seasonLabels) '$season عام $year',
    ];
  }

  @override
  Future<ProviderMediaPage> getSeasonPage(
    String season, {
    int offset = 0,
    int limit = 30,
  }) async {
    queriedSeasons.add(season);
    return ProviderMediaPage(
      items: [
        MultimediaItem(
          title: 'عمل $season',
          url: 'https://fixture.invalid/${Uri.encodeComponent(season)}',
          posterUrl: '',
        ),
      ],
      nextOffset: 1,
      hasMore: false,
    );
  }
}

Finder _yearButton(int year, String season) => find.descendant(
  of: find
      .ancestor(
        of: find.byKey(ValueKey('other-season-year-$year')),
        matching: find.byType(Column),
      )
      .first,
  matching: find.widgetWithText(FilledButton, season),
);

Future<String> _rgba(WidgetTester tester) async => (await tester.runAsync(
  () async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_rootKey),
    );
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData())!;
      return sha256
          .convert(
            bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
          )
          .toString();
    } finally {
      image.dispose();
    }
  },
))!;

void main() {
  setUpAll(() async {
    final loader = FontLoader(_font)
      ..addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-Regular.ttf'),
      );
    await loader.load();
  });

  for (final size in [const Size(390, 844), const Size(1260, 900)]) {
    testWidgets(
      'Arabic Seasons archive shares styles while scrolling at ${size.width}',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final provider = _FixtureProvider();
        final theme = ValueNotifier(ThemeMode.light);
        addTearDown(theme.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [activeProviderProvider.overrideWithValue(provider)],
            child: RepaintBoundary(
              key: _rootKey,
              child: ValueListenableBuilder<ThemeMode>(
                valueListenable: theme,
                builder: (context, mode, _) => MaterialApp(
                  themeAnimationDuration: Duration.zero,
                  theme: ThemeData(
                    fontFamily: _font,
                    colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
                  ),
                  darkTheme: ThemeData(
                    fontFamily: _font,
                    colorScheme: ColorScheme.fromSeed(
                      seedColor: Colors.pink,
                      brightness: Brightness.dark,
                    ),
                  ),
                  themeMode: mode,
                  locale: const Locale('ar'),
                  supportedLocales: AppLocalizations.supportedLocales,
                  localizationsDelegates:
                      AppLocalizations.localizationsDelegates,
                  home: Builder(
                    builder: (context) => Scaffold(
                      body: Center(
                        child: FilledButton(
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const SeasonsScreen(),
                            ),
                          ),
                          child: const Text('افتح المواسم'),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('افتح المواسم'));
        await tester.pumpAndSettle();
        expect(provider.archiveRequests, 0);
        expect(provider.queriedSeasons, [_choice]);

        final archiveTab = find.widgetWithText(Tab, 'المواسم الأخرى');
        if (archiveTab.hitTestable().evaluate().isEmpty) {
          await tester.ensureVisible(archiveTab);
          await tester.pump();
        }
        await tester.tap(archiveTab.hitTestable());
        await tester.pumpAndSettle();
        final list = find.byKey(_archiveKey);
        expect(Directionality.of(tester.element(list)), TextDirection.rtl);
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(of: list, matching: find.byType(Scrollable))
                  .first,
            )
            .position;
        final enabled = _yearButton(2026, 'صيف');
        final disabled = _yearButton(2026, 'شتاء');
        expect(enabled.hitTestable(), findsOneWidget);
        expect(disabled.hitTestable(), findsOneWidget);
        expect(
          tester.getCenter(disabled).dx,
          greaterThan(tester.getCenter(enabled).dx),
        );
        expect(tester.widget<FilledButton>(disabled).onPressed, isNull);
        final queriesBeforeTap = List.of(provider.queriedSeasons);
        await tester.tap(disabled);
        await tester.pumpAndSettle();
        expect(provider.queriedSeasons, queriesBeforeTap);
        final lightButton = tester.widget<FilledButton>(enabled);
        final hashes = [await _rgba(tester)];

        final buttons = HashSet<FilledButton>.identity();
        final styles = HashSet<ButtonStyle>.identity();
        void collect() {
          final built = tester.widgetList<FilledButton>(
            find.descendant(of: list, matching: find.byType(FilledButton)),
          );
          for (final widget in built) {
            buttons.add(widget);
            styles.add(widget.style!);
          }
        }

        collect();
        for (final offset in [480.0, 1040.0, 1810.0, 2760.0, 3400.0]) {
          position.jumpTo(offset);
          await tester.pumpAndSettle();
          expect(position.pixels, offset);
          collect();
        }
        hashes.add(await _rgba(tester));
        position.jumpTo(0);
        await tester.pumpAndSettle();
        collect();
        hashes.add(await _rgba(tester));
        expect(buttons.length, greaterThanOrEqualTo(100));
        expect(styles.length, _stock ? buttons.length : 1);
        expect(provider.archiveRequests, 1);

        theme.value = ThemeMode.dark;
        await tester.pumpAndSettle();
        final darkButton = tester.widget<FilledButton>(enabled);
        expect(
          darkButton.style!.backgroundColor!.resolve({}),
          isNot(lightButton.style!.backgroundColor!.resolve({})),
        );
        expect(
          tester.widget<FilledButton>(disabled).style!.foregroundColor!.resolve(
            {WidgetState.disabled},
          ),
          Theme.of(tester.element(disabled)).colorScheme.onSurfaceVariant
              .withValues(alpha: 0.35),
        );
        hashes.add(await _rgba(tester));

        await tester.tap(enabled.hitTestable());
        await tester.pumpAndSettle();
        expect(provider.queriedSeasons.length, queriesBeforeTap.length + 1);
        expect(provider.queriedSeasons.last, _choice);
        expect(find.text('عمل $_choice').hitTestable(), findsWidgets);
        await tester.tap(find.byType(AppBackButton).hitTestable());
        await tester.pumpAndSettle();
        expect(enabled.hitTestable(), findsOneWidget);
        expect(provider.archiveRequests, 1);
        expect(tester.takeException(), isNull);

        debugPrint(
          'SEASON_ARCHIVE_STYLE width=${size.width.toInt()} '
          'buttons=${buttons.length} styles=${styles.length} '
          'rgba=${hashes.join(",")}',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
