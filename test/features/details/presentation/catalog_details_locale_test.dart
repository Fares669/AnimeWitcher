import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/utils/catalog_title.dart';
import 'package:animewitcher/core/utils/catalog_vocabulary.dart';
import 'package:animewitcher/features/details/presentation/widgets/anime_information_section.dart';
import 'package:animewitcher/features/details/presentation/widgets/animewitcher_report_dialog.dart';
import 'package:animewitcher/features/details/presentation/widgets/premium_details_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/features/search/presentation/search_domain.dart';
import 'package:animewitcher/features/details/presentation/widgets/episode_browse.dart';

import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

MultimediaItem _item({String? english, String? artworkEnglish}) =>
    MultimediaItem(
      title: 'العنوان الأصلي',
      url: 'anime://stable-id',
      posterUrl: '',
      duration: 1,
      contentType: MultimediaContentType.anime,
      catalogType: 'مسلسل',
      syncData: {
        if (english != null) 'awEnglishTitle': english,
        if (artworkEnglish != null) 'englishTitle': artworkEnglish,
        'awSeason': 'شتاء عام 2024',
        'awState': 'مكتمل',
        'awEpisodes': '1',
        'awStudio': 'استديو الرواية',
      },
    );

Widget _app(Locale locale, Widget body) => ProviderScope(
  child: MaterialApp(
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: Center(child: body)),
  ),
);

void main() {
  test('only useful explicit catalogue aliases are selected', () {
    expect(
      catalogEnglishTitle(_item(english: ' English Name ')),
      'English Name',
    );
    expect(
      catalogEnglishTitle(_item(english: 'null', artworkEnglish: 'Known name')),
      'Known name',
    );
    expect(catalogEnglishTitle(_item(english: 'اسم آخر')), isNull);
    expect(catalogEnglishTitle(_item(english: '—')), isNull);
    expect(catalogEnglishTitle(_item()), isNull);
  });

  test('the vocabulary maps only known terms; custom names remain intact', () {
    expect(catalogEnglishLabel('genres', 'إيتشي'), 'Ecchi');
    expect(catalogEnglishLabel('genres', 'اعادة بعث'), 'Reincarnation');
    expect(catalogEnglishLabel('genres', 'دراما'), 'Drama');
    expect(catalogEnglishLabel('studios', 'دراما'), 'دراما');
    expect(catalogEnglishLabel('types', 'أوفا (OVA)'), 'OVA');
    expect(catalogEnglishLabel('statuses', 'تم ايقاف انتاجه'), 'Cancelled');
  });

  testWidgets('search domain and episode filters use current app locale', (
    tester,
  ) async {
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Builder(
          builder: (context) =>
              Text(searchDomainHint(context, SearchDomain.manga)),
        ),
        const EpisodeBrowseBar(episodes: []),
      ],
    );
    await tester.pumpWidget(_app(const Locale('en'), body));
    await tester.pumpAndSettle();
    expect(find.text('Search manga'), findsOneWidget);
    expect(find.text('Unwatched'), findsOneWidget);
    await tester.pumpWidget(_app(const Locale('ar'), body));
    await tester.pumpAndSettle();
    expect(find.text('ابحث عن مانجا'), findsOneWidget);
    expect(find.text('لم تُشاهد'), findsOneWidget);
  });

  testWidgets(
    'locale rerenders cards without changing identity or route value',
    (tester) async {
      final language = ValueNotifier(const Locale('ar'));
      addTearDown(language.dispose);
      final entry = _item(artworkEnglish: 'Official English Name');
      MultimediaItem? selected;
      await tester.pumpWidget(
        ValueListenableBuilder<Locale>(
          valueListenable: language,
          builder: (_, locale, _) => _app(
            locale,
            MultimediaCard.fromItem(
              key: ValueKey(entry.url),
              item: entry,
              heroTag: entry.url,
              onTap: () => selected = entry,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('العنوان الأصلي'), findsNWidgets(2));
      expect(find.text('مسلسل'), findsOneWidget);
      language.value = const Locale('en');
      await tester.pumpAndSettle();
      expect(find.text('Official English Name'), findsNWidgets(2));
      expect(find.text('Series'), findsOneWidget);
      expect(find.text('العنوان الأصلي'), findsNothing);
      await tester.tap(find.text('Official English Name').last);
      expect(identical(selected, entry), isTrue);
      expect(selected?.url, 'anime://stable-id');
      expect(selected?.title, 'العنوان الأصلي');

      final missing = _item(artworkEnglish: 'unknown');
      await tester.pumpWidget(
        _app(
          const Locale('en'),
          MultimediaCard.fromItem(
            item: missing,
            heroTag: missing.url,
            onTap: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('العنوان الأصلي'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Details labels and units translate, provider studio retained', (
    tester,
  ) async {
    final item = _item(english: 'English Name');
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        MetadataBar(item: item),
        AnimeInformationSection(item: item),
      ],
    );
    await tester.pumpWidget(_app(const Locale('en'), content));
    await tester.pumpAndSettle();
    for (final english in [
      'Completed',
      'Winter 2024',
      '1 episode',
      'Series',
      'Episode duration',
      '1 minute',
      'Studio',
      'English title',
    ]) {
      expect(find.text(english), findsOneWidget, reason: english);
    }
    expect(find.text('استديو الرواية'), findsOneWidget);
    await tester.pumpWidget(_app(const Locale('ar'), content));
    await tester.pumpAndSettle();
    for (final arabic in [
      'مكتمل',
      'شتاء 2024',
      'حلقة',
      'مسلسل',
      'مدة الحلقة',
      '1 دقيقة',
      'الاستديو',
      'العنوان الإنجليزي',
      'استديو الرواية',
    ]) {
      expect(find.text(arabic), findsOneWidget, reason: arabic);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('title-report validation follows English without sending', (
    tester,
  ) async {
    var sends = 0;
    await tester.pumpWidget(
      _app(
        const Locale('en'),
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => AnimeWitcherReportDialog(
                title: 'عنوان من المصدر',
                submit: (_) async => sends++,
              ),
            ),
            child: const Text('Open report'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open report'));
    await tester.pumpAndSettle();
    expect(find.text('Report an issue'), findsOneWidget);
    expect(find.text('عنوان من المصدر'), findsOneWidget);
    await tester.tap(find.text('Send report'));
    await tester.pumpAndSettle();
    expect(find.text('Describe the issue before sending.'), findsOneWidget);
    expect(sends, 0);
    expect(tester.takeException(), isNull);
  });
}
