import 'package:animewitcher/core/providers/locale_provider.dart';
import 'package:animewitcher/features/player/presentation/player_display_text.dart';
import 'package:animewitcher/features/player/presentation/widgets/next_episode_overlay.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Locale extends LocaleNotifier {
  _Locale(this.language);

  final AppLanguage language;

  @override
  AppLanguage build() => language;

  void set(AppLanguage language) => state = language;
}

void main() {
  test(
    'runtime feedback reads the current preference without rebuilding playback',
    () {
      final locale = _Locale(AppLanguage.arabic);
      final textProvider = Provider(
        (ref) =>
            () => playerDisplayText(
              ref,
              english: 'No playback sources found',
              arabic: 'لم يتم العثور على مصادر تشغيل',
            ),
      );
      final container = ProviderContainer(
        overrides: [localeProvider.overrideWith(() => locale)],
      );
      addTearDown(container.dispose);
      final text = container.read(textProvider);
      expect(text(), 'لم يتم العثور على مصادر تشغيل');
      locale.set(AppLanguage.english);
      expect(text(), 'No playback sources found');
      expect(container.read(textProvider), same(text));
    },
  );

  testWidgets('Up Next keeps the source title and switches its own semantics', (
    tester,
  ) async {
    final locale = ValueNotifier(const Locale('ar'));
    addTearDown(locale.dispose);
    await tester.binding.setSurfaceSize(const Size(428, 926));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var playNext = 0;
    Widget createCard() => NextEpisodeOverlay(
      // A creative title belongs to the provider.
      nextEpisodeTitle: 'لقاء على الشاطئ',
      nextEpisodeNumber: 8,
      nextEpisodeIsFinal: true,
      nextEpisodeRating: 9.5,
      nextEpisodeRuntime: 3660,
      nextEpisodeIsFiller: true,
      skipFillerLabel: 'الحلقة ١٠',
      onSkipFiller: () {},
      isPlaying: false,
      onPlayNext: () => playNext++,
      onDismiss: () {},
    );
    await tester.pumpWidget(
      ValueListenableBuilder<Locale>(
        valueListenable: locale,
        child: createCard(),
        builder: (_, language, card) => MaterialApp(
          locale: language,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: Stack(children: [card!])),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('حلقة 8 والأخيرة'), findsOneWidget);
    expect(find.bySemanticsLabel('التقييم 9.5 من 10'), findsOneWidget);
    expect(
      find.bySemanticsLabel('المدة: ساعة واحدة ودقيقة واحدة'),
      findsOneWidget,
    );
    locale.value = const Locale('en');
    await tester.pump(const Duration(milliseconds: 450));
    expect(find.text('Episode 8 (Final)'), findsOneWidget);
    expect(find.text('لقاء على الشاطئ'), findsOneWidget);
    expect(
      find.bySemanticsLabel('Runtime: 1 hour and 1 minute'),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('Rating 9.5 out of 10'), findsOneWidget);
    expect(playNext, 0);
    expect(tester.takeException(), isNull);
  });
}
