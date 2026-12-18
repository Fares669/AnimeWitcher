import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_information_section.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'language switch translates known types and keeps the full supplied title',
    (tester) async {
      final language = ValueNotifier(const Locale('ar'));
      addTearDown(language.dispose);
      const title = 'An English title that should not be shortened';
      await tester.pumpWidget(
        ValueListenableBuilder<Locale>(
          valueListenable: language,
          child: MangaInformationSection(
            item: MultimediaItem(
              title: 'العنوان',
              url: 'https://example.test/manga',
              posterUrl: '',
              status: ShowStatus.ongoing,
              syncData: const {'englishTitle': title, 'awType': 'مانهوا'},
            ),
          ),
          builder: (_, locale, section) => MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: section),
          ),
        ),
      );
      expect(find.text('العنوان الإنجليزي'), findsOneWidget);
      expect(find.text('مستمر'), findsOneWidget);
      expect(find.text('مانهوا'), findsOneWidget);
      language.value = const Locale('en');
      await tester.pumpAndSettle();
      expect(find.text('English title'), findsOneWidget);
      expect(find.text('Ongoing'), findsOneWidget);
      expect(find.text('Manhwa'), findsOneWidget);
      expect(find.text('مانهوا'), findsNothing);
      expect(tester.widget<Text>(find.text(title)).maxLines, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Arabic metadata labels preserve the full English source title', (
    tester,
  ) async {
    const sourceTitle =
        'A Very Long English Manga Title That Must Stay Complete Across Multiple Lines';
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: MangaInformationSection(
              item: MultimediaItem(
                title: 'عنوان المانجا',
                url: 'https://example.test/manga',
                posterUrl: '',
                syncData: const {'englishTitle': sourceTitle},
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('العنوان الإنجليزي'), findsOneWidget);
    expect(find.text('English title'), findsNothing);
    final title = tester.widget<Text>(find.text(sourceTitle));
    expect(title.maxLines, isNull);
    expect(title.overflow, TextOverflow.visible);
    expect(tester.takeException(), isNull);
  });
}
