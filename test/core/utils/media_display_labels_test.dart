import 'package:animewitcher/core/utils/media_display_labels.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
                ).full,
              ),
              Text(
                localizedEpisodeLabel(
                  context,
                  episode: 12,
                  serverName: 'عنوان مصدر خاص 12',
                ).primary,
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
    expect(find.text('حلقة 12 والأخيرة: العنوان الإبداعي 12'), findsOneWidget);
    expect(find.text('عنوان مصدر خاص 12'), findsOneWidget);

    language.value = const Locale('en');
    await tester.pumpAndSettle();
    expect(find.text('Subtitled'), findsOneWidget);
    expect(
      find.text('Episode 12 (final): العنوان الإبداعي 12'),
      findsOneWidget,
    );
    expect(find.text('عنوان مصدر خاص 12'), findsOneWidget);

    language.value = const Locale('ar');
    await tester.pumpAndSettle();
    expect(find.text('مترجم'), findsOneWidget);
    expect(find.text('Subtitled'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
