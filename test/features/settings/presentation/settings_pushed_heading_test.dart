import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/providers/anime_data_source_settings_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/core/utils/window_controls_inset.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart';
import 'package:animewitcher/features/settings/presentation/app_version_provider.dart';
import 'package:animewitcher/features/settings/presentation/cache_provider.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_back_button.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _General extends GeneralSettingsNotifier {
  @override
  GeneralSettings build() => const GeneralSettings();
}

class _Appearance extends AppThemeStyleNotifier {
  @override
  AppThemeStyle build() => AppThemeStyle.dark;
}

class _Seasons extends SeasonsBarStyleNotifier {
  @override
  SeasonsBarStyle build() => SeasonsBarStyle.cards;
}

class _NoCatalogs extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => const [];
}

class _Player extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async => const PlayerSettings();
}

class _Images extends AnimeDataSourceSettingsNotifier {
  @override
  AnimeDataSourceSettings build() => const AnimeDataSourceSettings();
}

const _settings = 'الإعدادات';
const _opener = 'فتح الإعدادات';

Future<void> _open(WidgetTester tester, Size size, double scale) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.view.padding = const FakeViewPadding(top: 28);
  debugWindowControlsInsetOverride = 0;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    tester.view.reset();
    debugWindowControlsInsetOverride = null;
    debugDefaultTargetPlatformOverride = null;
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageServiceProvider.overrideWithValue(MemoryStorageService()),
        generalSettingsProvider.overrideWith(_General.new),
        appThemeStyleProvider.overrideWith(_Appearance.new),
        seasonsBarStyleProvider.overrideWith(_Seasons.new),
        extensionManagerProvider.overrideWith(_NoCatalogs.new),
        playerSettingsProvider.overrideWith(_Player.new),
        animeDataSourceSettingsProvider.overrideWith(_Images.new),
        appVersionProvider.overrideWith((_) async => '1.6.7'),
        cacheSizeProvider.overrideWith((_) async => 0),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => const SettingsScreen(),
                  ),
                ),
                child: const Text(_opener),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(_opener));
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
    'F10K-026 a compact pushed Settings route keeps its full heading and Back',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await _open(tester, const Size(300, 560), 3.2);
        final title = find.text(_settings);
        final paragraph = tester.renderObject<RenderParagraph>(title);
        expect(
          paragraph.didExceedMaxLines,
          isFalse,
          reason: 'The pushed Arabic Settings heading must not be ellipsized to make room for Back.',
        );
        expect(tester.getSemantics(title).flagsCollection.isHeader, isTrue);
        final back = find.byType(AppBackButton);
        expect(back.hitTestable(), findsOneWidget);
        expect(tester.getRect(back).overlaps(tester.getRect(title)), isFalse);
        expect(tester.getTopLeft(title).dy, greaterThanOrEqualTo(28));
        expect(
          tester.getBottomLeft(title).dy,
          lessThanOrEqualTo(
            tester.getTopLeft(find.text('المشاهدة والقراءة')).dy,
          ),
        );
        await tester.tap(back);
        await tester.pumpAndSettle();
        expect(find.text(_opener).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'F10K-027 standard Settings Back stays left of the centered title',
    (tester) async {
      await _open(tester, const Size(390, 660), 1);
      final title = tester.getRect(find.text(_settings));
      final back = find.byType(AppBackButton);
      final target = tester.getRect(back);
      expect(title.center.dx, closeTo(195, 1));
      expect(target.center.dx, lessThan(65));
      expect(target.right, lessThanOrEqualTo(title.left));
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(find.text(_opener).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
