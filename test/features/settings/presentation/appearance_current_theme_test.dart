import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

const _initialStyle = AppThemeStyle.crimson;

class _Appearance extends AppThemeStyleNotifier {
  @override
  AppThemeStyle build() => _initialStyle;

  @override
  Future<void> select(AppThemeStyle style) async {
    state = style;
  }
}

class _General extends GeneralSettingsNotifier {
  @override
  GeneralSettings build() => const GeneralSettings();
}

class _Seasons extends SeasonsBarStyleNotifier {
  @override
  SeasonsBarStyle build() => SeasonsBarStyle.cards;
}

class _NoCatalogs extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => const [];
}

Finder _choice(AppThemeStyle style) =>
    find.widgetWithText(ChoiceChip, style.label());

Finder _summary(AppThemeStyle style) =>
    find.text('المظهر الحالي: ${style.label()}');

Future<void> _open(WidgetTester tester, Size size, double scale) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        appThemeStyleProvider.overrideWith(_Appearance.new),
        generalSettingsProvider.overrideWith(_General.new),
        seasonsBarStyleProvider.overrideWith(_Seasons.new),
        extensionManagerProvider.overrideWith(_NoCatalogs.new),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createPaletteTheme(AppTheme.paletteFor(_initialStyle)!),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: ListView(
              children: [
                SettingsScreen.buildSection(
                  context,
                  ref,
                  SettingsSection.appearance,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
  });

  testWidgets(
    'F10K-024 a narrow Appearance pane names the offscreen selection',
    (tester) async {
      const viewport = Size(320, 480);
      await _open(tester, viewport, 3.2);
      final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
      expect(scroll.position.pixels, 0);
      expect(
        tester.widget<ChoiceChip>(_choice(_initialStyle)).selected,
        isTrue,
      );
      expect(_choice(_initialStyle).hitTestable(), findsNothing);
      final summary = _summary(_initialStyle);
      expect(
        summary.hitTestable(),
        findsOneWidget,
        reason: 'Without scrolling, the panel must identify the active offscreen theme.',
      );
      final rect = tester.getRect(summary);
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(viewport.height));
      expect(
        tester.renderObject<RenderParagraph>(summary).didExceedMaxLines,
        isFalse,
      );

      const next = AppThemeStyle.dark;
      await tester.ensureVisible(_choice(next));
      await tester.pumpAndSettle();
      await tester.tap(_choice(next));
      await tester.pumpAndSettle();
      scroll.position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(_summary(next).hitTestable(), findsOneWidget);
      expect(_summary(_initialStyle), findsNothing);
      expect(tester.widget<ChoiceChip>(_choice(next)).selected, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('F10K-025 the wide standard-size Appearance stays uncluttered', (
    tester,
  ) async {
    await _open(tester, const Size(640, 480), 1);
    expect(_choice(_initialStyle).hitTestable(), findsOneWidget);
    expect(tester.widget<ChoiceChip>(_choice(_initialStyle)).selected, isTrue);
    expect(find.textContaining('المظهر الحالي:'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
