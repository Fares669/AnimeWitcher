import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/catalog_label.dart';
import 'package:animewitcher/core/utils/catalog_rating.dart';
import 'package:animewitcher/features/home/presentation/view_all_screen.dart';
import 'package:animewitcher/features/home/presentation/widgets/media_horizontal_list.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/cards_wrapper.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _stock = bool.fromEnvironment('HOME_CATALOG_SLOT_BASELINE');
const _frameKey = ValueKey('home-catalog-slot-frame');

// A known blank manga image is enough for a native eligibility check. No
// artwork request, account service, or native catalogue is started.
class _NoArtwork extends Fake implements ArtworkFallbackService {
  @override
  ({String? cover, String? banner}) cachedManga(int? malId, String title) =>
      (cover: null, banner: null);
}

class _MutableItem extends MultimediaItem {
  _MutableItem()
    : super(
        url: '/fixture/mutable',
        title: 'عمل من مصدر متغير',
        posterUrl: '',
        contentType: MultimediaContentType.anime,
        provider: 'fixture',
      );

  String liveType = 'مسلسل';

  @override
  String get catalogType => liveType;
}

Future<String> _pixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frameKey),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      return sha256
          .convert(
            bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
          )
          .toString();
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    // Explicit, identical font setup for both isolated stock and candidate
    // runs. No predecessor test should determine the glyphs we compare.
    final readex = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      readex.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await readex.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets('unchanged mounted Home catalogue cards skip repeated shelf builds', (
    tester,
  ) async {
    final oldPlatform = debugDefaultTargetPlatformOverride;
    final oldStrategy = FocusManager.instance.highlightStrategy;
    final oldFallback = artworkFallbackEnabled.value;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    artworkFallbackEnabled.value = false;
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.reset();
      debugDefaultTargetPlatformOverride = oldPlatform;
      FocusManager.instance.highlightStrategy = oldStrategy;
      artworkFallbackEnabled.value = oldFallback;
    });

    final sync = <String, String>{
      'malId': '1001',
      'englishTitle': 'Old lookup',
      'awEnglishTitle': 'Old English',
      'awMalScore': '7.5',
      'awScore': '6',
    };
    final mangaSync = <String, String>{'mangaId': 'fixture-manga'};
    final manga = MultimediaItem(
      title: 'كتاب القصص',
      url: 'https://animewitcher.com/manga/fixture-manga',
      provider: 'com.fares669.animewitcher.native',
      posterUrl: '',
      contentType: MultimediaContentType.manga,
      syncData: mangaSync,
    );
    final mutable = _MutableItem();
    final release = MultimediaItem(
      title: 'الحلقة الجديدة',
      url: '/fixture/release',
      posterUrl: '',
      provider: 'fixture',
      contentType: MultimediaContentType.anime,
      episodeBadge: 'الحلقة 2',
      publishedAt: DateTime.utc(2020, 2, 5),
    );
    final ordinary = <MultimediaItem>[
      for (var index = 0; index < 5; index++)
        MultimediaItem(
          title: 'مغامرة $index',
          url: '/fixture/$index',
          posterUrl: '',
          contentType: MultimediaContentType.anime,
          provider: 'fixture',
          year: 2024,
          syncData: index == 0 ? sync : null,
        ),
      manga,
    ];
    final items = List<MultimediaItem>.unmodifiable([
      ...ordinary,
      mutable,
      release,
    ]);
    final revision = ValueNotifier(0);
    final locale = ValueNotifier(const Locale('ar'));
    final highlighted = Set<MultimediaItem>.identity();
    final opened = <(int, MultimediaItem)>[];
    var scope = 'home-ranking';
    var prefix = 'ranking';
    addTearDown(revision.dispose);
    addTearDown(locale.dispose);
    final theme = AppTheme.createDarkTheme(null)
        .copyWith(platform: TargetPlatform.android);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          artworkFallbackServiceProvider.overrideWithValue(_NoArtwork()),
        ],
        child: ValueListenableBuilder<Locale>(
          valueListenable: locale,
          builder: (_, language, _) => MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: language,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                navigationMode: NavigationMode.directional,
              ),
              child: child!,
            ),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topCenter,
                child: RepaintBoundary(
                  key: _frameKey,
                  child: ValueListenableBuilder<int>(
                    valueListenable: revision,
                    builder: (_, current, _) => MediaHorizontalList(
                      title: 'مختارات هذا الموسم',
                      mediaList: items,
                      category: ViewAllCategory.providerContent,
                      flightShelfIdentity: scope,
                      heroTagPrefix: prefix,
                      forcePortrait: true,
                      cardTiming: MultimediaCardTiming.catalog,
                      highlightedWatching: highlighted,
                      showViewAll: false,
                      onTap: (item) => opened.add((current, item)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Finder card(MultimediaItem item) => find.byKey(
      ValueKey((item.provider, item.url, item.contentType)),
      skipOffstage: false,
    );
    Finder wrapper(MultimediaItem item) => find.descendant(
      of: card(item),
      matching: find.byType(CardsWrapper, skipOffstage: false),
      skipOffstage: false,
    );
    MultimediaCard config(MultimediaItem item) =>
        tester.widget<MultimediaCard>(card(item));

    for (final item in items) {
      expect(card(item), findsOneWidget);
      expect(wrapper(item), findsOneWidget);
    }
    expect(
      tester.getCenter(card(ordinary.first)).dx,
      greaterThan(tester.getCenter(card(ordinary[1])).dx),
    );
    final target = ordinary[2];
    expect(card(target).hitTestable(), findsOneWidget);
    final focus = tester
        .widget<Focus>(
          find.descendant(
            of: wrapper(target),
            matching: find.byType(Focus),
          ).first,
        )
        .focusNode!;
    focus.requestFocus();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(focus));
    final cards = [for (final item in items) tester.element(card(item))];
    final wrappers = [for (final item in items) tester.element(wrapper(item))];
    final geometry = [for (final item in ordinary) tester.getRect(card(item))];
    final frames = <String>[await _pixels(tester)];

    final cardBuilds = List<int>.filled(items.length, 0);
    final wrapperBuilds = List<int>.filled(items.length, 0);
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      final cardIndex = cards.indexOf(element);
      if (cardIndex >= 0) cardBuilds[cardIndex]++;
      final wrapperIndex = wrappers.indexOf(element);
      if (wrapperIndex >= 0) wrapperBuilds[wrapperIndex]++;
    };
    try {
      // Other Home sections complete independently and publish new parent
      // configurations. The current shelf's exact rows have not changed.
      for (var tick = 1; tick <= 8; tick++) {
        revision.value = tick;
        await tester.pump(const Duration(milliseconds: 16));
      }
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    frames.add(await _pixels(tester));
    debugPrint(
      'HOME_CATALOG_SLOT_BUILDS cards=$cardBuilds wrappers=$wrapperBuilds',
    );
    debugPrint('HOME_CATALOG_SLOT_INITIAL=${frames.join(",")}');
    final expected = [
      ...List<int>.filled(ordinary.length, _stock ? 8 : 0),
      8,
      8,
    ];
    expect(cardBuilds, expected);
    expect(wrapperBuilds, expected);
    expect(frames[1], frames[0]);
    expect(
      [for (final item in ordinary) tester.getRect(card(item))],
      geometry,
    );
    for (var i = 0; i < items.length; i++) {
      expect(tester.element(card(items[i])), same(cards[i]));
      expect(tester.element(wrapper(items[i])), same(wrappers[i]));
    }
    expect(FocusManager.instance.primaryFocus, same(focus));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(opened, [(8, target)]);

    // Actual retained map enrichment and public labels still invalidate the
    // affected card, rather than treating its identity as immutable metadata.
    sync
      ..remove('malId')
      ..['mal_id'] = '1002'
      ..['englishTitle'] = 'Current lookup'
      ..['awEnglishTitle'] = 'Current English'
      ..remove('awMalScore')
      ..['imdb_rate'] = '8.4';
    mutable.liveType = 'فيلم';
    highlighted.add(ordinary.first);
    revision.value++;
    await tester.pumpAndSettle();
    expect(config(ordinary.first).malId, 1002);
    expect(config(ordinary.first).lookupTitle, 'Current lookup');
    expect(
      config(ordinary.first).catalogRating?.source,
      CatalogRatingSource.imdb,
    );
    expect(config(ordinary.first).catalogRating?.score, 8.4);
    expect(config(ordinary.first).highlightWatching, isTrue);
    expect(config(mutable).subtitle, 'فيلم');
    frames.add(await _pixels(tester));

    // The native manga ID's mutable proof controls the real long-press
    // affordance. It must not inherit authorization from an older card.
    expect(
      tester.widget<CardsWrapper>(wrapper(manga)).onLongPress,
      isNotNull,
    );
    mangaSync['mangaId'] = 'different-manga';
    revision.value++;
    await tester.pumpAndSettle();
    expect(tester.widget<CardsWrapper>(wrapper(manga)).onLongPress, isNull);
    mangaSync['mangaId'] = 'fixture-manga';
    sync
      ..remove('imdb_rate')
      ..['awScore'] = '9';
    revision.value++;
    await tester.pumpAndSettle();
    expect(
      tester.widget<CardsWrapper>(wrapper(manga)).onLongPress,
      isNotNull,
    );
    expect(
      config(ordinary.first).catalogRating?.source,
      CatalogRatingSource.animeWitcher,
    );
    expect(config(ordinary.first).catalogRating?.score, 9);
    locale.value = const Locale('en');
    await tester.pumpAndSettle();
    // Missing-poster labels may repeat the title. Verify the real compact
    // card caption rather than assuming the text has only one occurrence.
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            widget.data == 'Current English' &&
            widget.maxLines == 1 &&
            widget.textAlign == TextAlign.left,
      ),
      findsOneWidget,
    );
    expect(find.text('Old English'), findsNothing);
    expect(FocusManager.instance.primaryFocus, same(focus));
    frames.add(await _pixels(tester));

    final earlierRegistry = config(target).flightSourceRegistry;
    final earlierTag = config(target).heroTag;
    scope = 'changed-shelf';
    prefix = 'new-prefix';
    revision.value++;
    await tester.pumpAndSettle();
    expect(config(target).flightSourceRegistry, isNot(same(earlierRegistry)));
    expect(config(target).heroTag, isNot(earlierTag));
    expect(tester.element(card(target)), same(cards[2]));
    expect(FocusManager.instance.primaryFocus, same(focus));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(opened, [(8, target), (12, target)]);
    frames.add(await _pixels(tester));
    debugPrint('HOME_CATALOG_SLOT_FRAMES=${frames.join(",")}');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
