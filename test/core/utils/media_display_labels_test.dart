import 'package:animewitcher/core/utils/media_display_labels.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('missing or generic AniZip text keeps the original creative title', () {
    for (final invalid in [null, '  ', 'Episode 12', 'Subbed']) {
      expect(
        episodeCreativeDisplayTitle(
          english: true,
          title: 'المصدر',
          aniZipEnglishTitle: invalid,
        ),
        'المصدر',
      );
    }
    expect(
      episodeCreativeDisplayTitle(
        english: false,
        title: 'المصدر',
        aniZipEnglishTitle: 'The Source',
      ),
      'المصدر',
    );
  });

  testWidgets('media labels translate only known catalogue vocabulary', (
    tester,
  ) async {
    final language = ValueNotifier(const Locale('ar'));
    addTearDown(language.dispose);
    await tester.pumpWidget(
      ValueListenableBuilder<Locale>(
        valueListenable: language,
        child: Builder(
          builder: (context) => Column(
            children: [
              Text(
                localizedEpisodeLabel(
                  context,
                  episode: 0,
                  serverName: 'مترجم',
                ).primary,
              ),
              Text(
                localizedEpisodeLabel(
                  context,
                  episode: 12,
                  serverName: 'حلقة 12 والأخيرة',
                  title: 'العنوان الإبداعي 12',
                  aniZipEnglishTitle: '  An Ending  ',
                ).full,
              ),
              Text(
                localizedEpisodeLabel(
                  context,
                  episode: 12,
                  serverName: 'عنوان مصدر خاص 12',
                  title: 'المصدر',
                  aniZipEnglishTitle: 'Episode 12',
                ).full,
              ),
            ],
          ),
        ),
        builder: (_, locale, fixture) => MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(body: fixture),
        ),
      ),
    );
    expect(find.text('مترجم'), findsOneWidget);
    expect(find.textContaining('An Ending'), findsNothing);
    expect(find.text('حلقة 12 والأخيرة: العنوان الإبداعي 12'), findsOneWidget);
    expect(find.text('عنوان مصدر خاص 12: المصدر'), findsOneWidget);

    language.value = const Locale('en');
    await tester.pumpAndSettle();
    expect(find.text('Subtitled'), findsOneWidget);
    expect(find.text('Episode 12 (final): An Ending'), findsOneWidget);
    expect(find.text('عنوان مصدر خاص 12: المصدر'), findsOneWidget);

    language.value = const Locale('ar');
    await tester.pumpAndSettle();
    expect(find.text('مترجم'), findsOneWidget);
    expect(find.textContaining('An Ending'), findsNothing);
    expect(find.text('Subtitled'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
