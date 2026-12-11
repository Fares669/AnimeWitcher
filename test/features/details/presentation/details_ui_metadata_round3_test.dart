import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/anime_information_section.dart';
import 'package:animewitcher/features/manga/presentation/widgets/manga_information_section.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _artwork = ValueKey<String>('details-metadata-round3-artwork');
const _sync = {
  'awSource': 'مانجا',
  'awCountry': 'اليابان',
  'awDuration': '٢٤ دقيقة',
  'awStudio': 'CloverWorks | unknown | استديو الرسوم',
  'awStartDate': '2024-01-08',
  'awEnglishTitle': 'A Very Long English Title For A Narrow Screen',
};
MultimediaItem _item({Map<String, String> data = _sync, int? duration}) =>
    MultimediaItem(
      title: 'المسلسل',
      url: 'https://animewitcher.com/anime/fixture',
      posterUrl: '',
      duration: duration,
      syncData: data,
    );

Future<void> _pump(
  WidgetTester tester,
  Widget body, {
  Size size = const Size(320, 920),
  double scale = 2,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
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
      home: RepaintBoundary(
        key: _artwork,
        child: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: body,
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
    'C368 condensed iOS anime metadata falls to one readable column',
    (t) async {
      await _pump(t, AnimeInformationSection(item: _item()));
      final source = t.getRect(find.text('المصدر'));
      final country = t.getRect(find.text('البلد'));
      expect(country.top, greaterThan(source.bottom));
      expect(country.right, source.right);
    },
  );

  testWidgets('C369 compact iOS manga metadata falls to one readable column', (
    t,
  ) async {
    await _pump(
      t,
      MangaInformationSection(
        item: _item(data: {'awType': 'مانجا', 'awYear': '2024'}),
      ),
    );
    final type = t.getRect(find.text('النوع'));
    final year = t.getRect(find.text('السنة'));
    expect(year.top, greaterThan(type.bottom));
    expect(year.right, type.right);
  });

  testWidgets('C370 Arabic long metadata heading is fully painted at 200%', (
    t,
  ) async {
    await _pump(t, AnimeInformationSection(item: _item()));
    final p = t.renderObject<RenderParagraph>(find.text('العنوان الإنجليزي'));
    expect(p.didExceedMaxLines, isFalse);
  });

  testWidgets('C371 compact manga title label is not cut off at 200%', (
    t,
  ) async {
    await _pump(
      t,
      MangaInformationSection(
        item: _item(data: {'englishTitle': 'Readable on all widths'}),
      ),
      size: const Size(220, 820),
    );
    final p = t.renderObject<RenderParagraph>(find.text('العنوان الإنجليزي'));
    expect(p.didExceedMaxLines, isFalse);
  });

  testWidgets('C372 normal large details preserve existing two-column order', (
    t,
  ) async {
    await _pump(
      t,
      AnimeInformationSection(item: _item()),
      size: const Size(660, 840),
      scale: 1,
    );
    final source = t.getTopRight(find.text('المصدر'));
    final country = t.getTopRight(find.text('البلد'));
    expect(country.dy, source.dy);
    expect(country.dx, lessThan(source.dx));
  });

  testWidgets('C373 Arabic-Indic episode duration does not disappear', (
    t,
  ) async {
    await _pump(t, AnimeInformationSection(item: _item()));
    expect(find.text('24 دقيقة'), findsOneWidget);
  });

  testWidgets('C374 Persian digits preserve catalogue duration priority', (
    t,
  ) async {
    await _pump(
      t,
      AnimeInformationSection(
        item: _item(data: {'awDuration': '۹۰ دقيقة'}, duration: 23),
      ),
    );
    expect(find.text('90 دقيقة'), findsOneWidget);
    expect(find.text('23 دقيقة'), findsNothing);
  });

  testWidgets(
    'C375 negative catalogue duration falls back to actual episode duration',
    (t) async {
      await _pump(
        t,
        AnimeInformationSection(
          item: _item(data: {'awDuration': '-9'}, duration: 23),
        ),
      );
      expect(find.text('23 دقيقة'), findsOneWidget);
      expect(find.text('9 دقيقة'), findsNothing);
    },
  );

  testWidgets('C376 recognized zero duration still hides the field', (t) async {
    await _pump(
      t,
      AnimeInformationSection(
        item: _item(data: {'awDuration': '0'}, duration: 0),
      ),
    );
    expect(find.text('مدة الحلقة'), findsNothing);
  });

  testWidgets(
    'C377 no action is offered for placeholder studios in mixed provider data',
    (t) async {
      final selected = <String>[];
      await _pump(
        t,
        AnimeInformationSection(
          item: _item(
            data: {'awStudio': 'N/A, CloverWorks | unknown، ؟, cloverworks'},
          ),
          onStudioTap: selected.add,
        ),
      );
      expect(find.text('N/A'), findsNothing);
      expect(find.text('unknown'), findsNothing);
      expect(find.text('؟'), findsNothing);
      await t.tap(find.text('CloverWorks'));
      expect(selected, ['CloverWorks']);
    },
  );

  testWidgets(
    'C378 all-placeholder studio data does not paint a metadata rail',
    (t) async {
      await _pump(
        t,
        AnimeInformationSection(
          item: _item(data: {'awStudio': '— | N/A | unknown'}),
        ),
      );
      expect(find.text('الاستديو'), findsNothing);
    },
  );

  testWidgets(
    'C379 manga title falls back when first source field is a placeholder',
    (t) async {
      await _pump(
        t,
        MangaInformationSection(
          item: _item(
            data: {
              'englishTitle': '?',
              'awEnglishTitle': 'Verified series title',
            },
          ),
        ),
      );
      expect(find.text('Verified series title'), findsOneWidget);
    },
  );

  testWidgets('C380 usable manga title is not overwritten by fallback title', (
    t,
  ) async {
    await _pump(
      t,
      MangaInformationSection(
        item: _item(
          data: {
            'englishTitle': 'Preferred series title',
            'awEnglishTitle': 'Fallback series title',
          },
        ),
      ),
    );
    expect(find.text('Preferred series title'), findsOneWidget);
    expect(find.text('Fallback series title'), findsNothing);
  });

  testWidgets('matched Arabic metadata render', (t) async {
    const dir = String.fromEnvironment('AW_DETAILS_METADATA_CAPTURE');
    if (dir.isEmpty) return;
    await _pump(t, AnimeInformationSection(item: _item(), onStudioTap: (_) {}));
    await t.runAsync(() async {
      final image = await t
          .renderObject<RenderRepaintBoundary>(find.byKey(_artwork))
          .toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      await File('$dir/metadata.png').writeAsBytes(bytes!.buffer.asUint8List());
    });
  });
}
