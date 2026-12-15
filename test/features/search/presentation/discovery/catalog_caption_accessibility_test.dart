import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/catalog_rating.dart';
import 'package:animewitcher/features/search/presentation/widgets/search_result_section.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/anime_catalog_shimmer.dart';
import 'package:animewitcher/shared/widgets/catalog_direction.dart';
import 'package:animewitcher/shared/widgets/multimedia_card.dart';
import 'package:animewitcher/shared/widgets/shimmer_placeholder.dart';
import 'package:flutter/foundation.dart';
// Use the same runtime widgets as the card and the search results.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../home/presentation/discovery/phone_render.dart';

const _moon = 'القمر';
const _series = 'مسلسل';
const _moonTitle = 'Moon 2 : القمر';
const _mal = CatalogRating(source: CatalogRatingSource.mal, score: 8.73);
const _imdb = CatalogRating(source: CatalogRatingSource.imdb, score: 9.58);
const _star = CatalogRating(
  source: CatalogRatingSource.animeWitcher,
  score: 7.32,
);

final class _LargerSmallType extends TextScaler {
  const _LargerSmallType();
  @override
  double scale(double size) => size <= 11 ? size * 2.4 : size + 15.4;
  @override
  double get textScaleFactor => 1.4;
}

Future<void> _render(
  WidgetTester t,
  Widget child, {
  Size viewport = const Size(320, 810),
  double scale = 2,
  TextScaler? scaler,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = viewport;
  final fallback = artworkFallbackEnabled.value;
  artworkFallbackEnabled.value = false;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  addTearDown(() {
    t.view.reset();
    artworkFallbackEnabled.value = fallback;
    debugDefaultTargetPlatformOverride = null;
  });
  await useDiscoveryFonts(t);
  await t.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createLightTheme(null),
        builder: (context, body) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: scaler ?? TextScaler.linear(scale),
            disableAnimations: true,
          ),
          child: RepaintBoundary(key: phoneRegion, child: body!),
        ),
        home: Scaffold(body: CatalogDirection(child: child)),
      ),
    ),
  );
  await t.pump();
  await t.pump(const Duration(milliseconds: 350));
}

MultimediaItem _work(
  int index, {
  String name = _moon,
  String? kind,
  Map<String, String>? scores,
  MultimediaContentType type = MultimediaContentType.anime,
}) => MultimediaItem(
  title: name,
  url: '/synthetic/$index',
  posterUrl: '',
  contentType: type,
  catalogType: kind,
  syncData: scores,
);

Widget _grid(List<MultimediaItem> items, {bool loading = false}) =>
    CustomScrollView(
      slivers: [
        SearchResultSection(
          providerName: 'اختبار',
          providerId: 'mock',
          results: items,
          isLoadingMore: loading,
        ),
      ],
    );

Widget _tile({
  String title = _moon,
  String? subtitle = _series,
  double width = 92,
  double? height,
  bool compact = false,
  CatalogRating? rating,
  VoidCallback? tap,
}) => Align(
  alignment: Alignment.topRight,
  child: SizedBox(
    width: width,
    height: height ?? width / MultimediaCardLayout.portraitGridAspectRatio,
    child: MultimediaCard(
      imageUrl: null,
      title: title,
      subtitle: subtitle,
      heroTag: 'offline-$title',
      catalogRating: rating,
      compact: compact,
      onTap: tap ?? () {},
    ),
  ),
);

Finder _caption(String text) => find.byWidgetPredicate(
  (w) => w is Text && w.data == text && w.textAlign == TextAlign.left,
);
Finder _firstPoster(Finder card) =>
    find.descendant(of: card, matching: find.byType(Hero)).first;
Finder _posterLoading() => find
    .descendant(
      of: find.byType(AnimePosterShimmer).first,
      matching: find.byType(ShimmerPlaceholder),
    )
    .first;
RenderParagraph _paragraph(WidgetTester t, Finder text) =>
    t.renderObject<RenderParagraph>(
      find.descendant(of: text, matching: find.byType(RichText)),
    );
Rect _paintRect(WidgetTester t, Finder item) {
  final box = t.renderObject<RenderBox>(item);
  return MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );
}

void _checkHeight(WidgetTester t, Finder finder) {
  final paragraph = _paragraph(t, finder);
  final style = paragraph.text.style!;
  final line = paragraph.textScaler.scale(style.fontSize!) * style.height!;
  debugPrint('CAPTION h=${paragraph.size.height} expected=$line');
  expect(paragraph.size.height, greaterThanOrEqualTo(line - 0.8));
}

void _ratingFits(WidgetTester t, Finder badge, String score) {
  final tile = _paintRect(t, find.byType(MultimediaCard).first);
  final label = _paintRect(t, badge);
  final value = _paintRect(t, find.text(score));
  expect(label.left, greaterThanOrEqualTo(tile.left));
  expect(label.right, lessThanOrEqualTo(value.left + 0.1));
  expect(value.right, lessThanOrEqualTo(tile.right));
  expect(value.bottom, lessThanOrEqualTo(tile.bottom + 0.1));
  expect(value.height, greaterThanOrEqualTo(11));
  expect(t.takeException(), isNull);
}

void main() {
  testWidgets(
    'Caption fit: Search results show the complete Arabic type line at double text size',
    (t) async {
      await _render(
        t,
        _grid([
          _work(1, kind: 'فيلم'),
          _work(2, name: 'البرج'),
          _work(3, name: 'الرحلة', kind: 'خاصة'),
        ]),
      );
      await captureDiscovery(t, 'catalog-label-2x');
      _checkHeight(t, _caption('فيلم'));
      expect(_paragraph(t, _caption('فيلم')).didExceedMaxLines, isFalse);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Caption fit: A short Arabic name stays visible in the three-column handset catalogue at 250 percent',
    (t) async {
      await _render(
        t,
        _grid([_work(1), _work(2, name: 'بالون'), _work(3, name: 'بحر')]),
        scale: 2.5,
      );
      final cards = find.byType(MultimediaCard);
      expect(cards, findsNWidgets(3));
      expect(t.getTopLeft(cards.first).dy, t.getTopLeft(cards.last).dy);
      expect(_paragraph(t, _caption(_moon)).didExceedMaxLines, isFalse);
      expect(t.getSize(_firstPoster(cards.first)).height, greaterThan(60));
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Caption fit: Nonlinear accessibility text scales the secondary line from its own font size',
    (t) async {
      await _render(
        t,
        _tile(subtitle: 'مانجا', width: 130),
        scaler: const _LargerSmallType(),
      );
      _checkHeight(t, _caption('مانجا'));
      _checkHeight(t, _caption(_moon));
    },
  );
  testWidgets(
    'Caption fit: The compact branch measures its smaller metadata face rather than the regular face',
    (t) async {
      await _render(
        t,
        _tile(compact: true, subtitle: 'MOVIE', width: 120),
        scale: 1.75,
      );
      final type = _caption('MOVIE');
      expect(t.widget<Text>(type).style!.fontSize, 10);
      _checkHeight(t, type);
      expect(_paragraph(t, type).size.height, lessThan(22));
    },
  );
  testWidgets(
    'Caption fit: A MAL badge and its full decimal score cannot consume the film classification',
    (t) async {
      await _render(
        t,
        _grid([
          _work(1, kind: 'فيلم', scores: const {'awMalScore': '8.73'}),
        ]),
      );
      _ratingFits(
        t,
        find.byKey(const Key('catalog-rating-mal-source')),
        '8.73',
      );
      final kind = _caption('فيلم');
      expect(_paragraph(t, kind).didExceedMaxLines, isFalse);
      expect(
        _paintRect(t, kind).overlaps(_paintRect(t, find.text('8.73'))),
        isFalse,
      );
    },
  );
  testWidgets(
    'Caption fit: A large IMDb badge stays inside the tile with its number on the correct side',
    (t) async {
      await _render(t, _tile(rating: _imdb, subtitle: 'OVA'), scale: 3);
      _ratingFits(
        t,
        find.byKey(const Key('catalog-rating-imdb-source')),
        '9.58',
      );
      expect(
        _paintRect(t, _firstPoster(find.byType(MultimediaCard))).height,
        greaterThan(20),
      );
    },
  );
  testWidgets(
    'Caption fit: A local star rating does not collapse the adjacent type into a zero-width label',
    (t) async {
      await _render(t, _tile(rating: _star, subtitle: 'فيلم'), scale: 2.5);
      _ratingFits(
        t,
        find.byKey(const Key('catalog-rating-witcher-source')),
        '7.32',
      );
      expect(_paragraph(t, _caption('فيلم')).didExceedMaxLines, isFalse);
    },
  );
  testWidgets(
    'Caption fit: A score without a subtitle keeps the full source badge and score inside a narrow card',
    (t) async {
      await _render(
        t,
        _tile(subtitle: null, rating: _mal, width: 80),
        scale: 2.5,
      );
      _ratingFits(
        t,
        find.byKey(const Key('catalog-rating-mal-source')),
        '8.73',
      );
    },
  );
  testWidgets(
    'Caption fit: Loading and finished posters in the same results row reserve matching caption heights',
    (t) async {
      await _render(t, _grid([_work(1)], loading: true));
      final poster = _firstPoster(find.byType(MultimediaCard));
      final real = t.getSize(poster).height;
      final first = t.getSize(_posterLoading()).height;
      debugPrint('CAPTION stable loading=$first loaded=$real');
      expect(first, closeTo(real, 1));
    },
  );
  testWidgets(
    'Caption fit: Default handset caption allocation and fixed three-card width are unchanged',
    (t) async {
      await _render(t, _grid([_work(1)], loading: true), scale: 1);
      final tile = find.byType(MultimediaCard);
      final rect = t.getRect(tile);
      expect(rect.width, 92);
      expect(rect.height, closeTo(92 / .52, .01));
      expect(
        MultimediaCardLayout.animeCaptionExtent(t.element(tile)),
        closeTo(36.8, .01),
      );
      expect(
        rect.height - t.getSize(_firstPoster(tile)).height,
        closeTo(36.8, .85),
      );
    },
  );
  testWidgets(
    'Caption fit: Unlabelled results still reserve the same title baseline as labelled siblings',
    (t) async {
      await _render(
        t,
        _grid([
          _work(1, type: MultimediaContentType.other),
          _work(2, name: 'البرج'),
        ]),
        scale: 1.8,
      );
      expect(
        t.getTopLeft(_caption(_moon)).dy,
        closeTo(t.getTopLeft(_caption('البرج')).dy, .1),
      );
    },
  );
  testWidgets(
    'Caption fit: Mixed-script title and numeric caption retain the established physical left alignment',
    (t) async {
      await _render(
        t,
        _tile(title: _moonTitle, subtitle: 'S2 · 12', width: 178),
        scale: 1.5,
      );
      final title = t.widget<Text>(_caption(_moonTitle));
      final sub = t.widget<Text>(_caption('S2 · 12'));
      expect(title.textDirection, TextDirection.ltr);
      expect(sub.textDirection, TextDirection.ltr);
      expect(
        t.getTopLeft(_caption(_moonTitle)).dx,
        t.getTopLeft(_caption('S2 · 12')).dx,
      );
    },
  );
  testWidgets(
    'Caption fit: Scaled metadata remains part of the card activation surface with one spoken label',
    (t) async {
      var taps = 0;
      await _render(
        t,
        _tile(tap: () => taps++, subtitle: 'خاصة', width: 120),
        scale: 2,
      );
      expect(find.bySemanticsLabel('القمر، خاصة'), findsOneWidget);
      await t.tap(_caption('خاصة').hitTestable());
      expect(taps, 1);
    },
  );
  testWidgets(
    'Caption fit: Changing the text size on a mounted card recalculates the reserved line immediately',
    (t) async {
      final scale = ValueNotifier<double>(1);
      addTearDown(scale.dispose);
      await _render(
        t,
        ValueListenableBuilder<double>(
          valueListenable: scale,
          builder: (context, value, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(value)),
            child: child!,
          ),
          child: _tile(width: 120),
        ),
      );
      final finder = _caption(_series);
      final initial = t.getSize(finder).height;
      scale.value = 2.25;
      await t.pump();
      expect(t.getSize(finder).height, greaterThan(initial * 2));
      scale.value = 1;
      await t.pump();
      expect(t.getSize(finder).height, initial);
    },
  );
  testWidgets(
    'Caption fit: Wide rated cards keep metadata and rating together when there is space',
    (t) async {
      await _render(
        t,
        _tile(width: 230, rating: _mal, subtitle: 'فيلم'),
        viewport: const Size(390, 844),
        scale: 1.25,
      );
      expect(
        _paintRect(t, _caption('فيلم')).center.dy,
        closeTo(_paintRect(t, find.text('8.73')).center.dy, 1),
      );
      _ratingFits(
        t,
        find.byKey(const Key('catalog-rating-mal-source')),
        '8.73',
      );
    },
  );
  testWidgets(
    'Caption fit: Unbounded rail captions keep the poster aspect ratio and avoid cutting the subtitle',
    (t) async {
      await _render(
        t,
        SingleChildScrollView(
          child: Align(
            alignment: Alignment.topRight,
            child: SizedBox(
              width: 130,
              child: MultimediaCard(
                title: _moon,
                subtitle: 'منذ ساعة',
                imageUrl: null,
                heroTag: 'unbounded',
                onTap: () {},
              ),
            ),
          ),
        ),
        scale: 1.8,
      );
      final poster = t.getSize(_firstPoster(find.byType(MultimediaCard)));
      expect(poster.aspectRatio, closeTo(2 / 3, .01));
      _checkHeight(t, _caption('منذ ساعة'));
    },
  );
  testWidgets(
    'Caption fit: A short rail can retain its poster and readable score without growing a second metadata line',
    (t) async {
      await _render(t, _tile(height: 108, rating: _mal, subtitle: 'OVA'));
      final poster = _firstPoster(find.byType(MultimediaCard));
      expect(t.getSize(poster).height, greaterThan(32));
      expect(
        _paintRect(t, _caption('OVA')).center.dy,
        closeTo(_paintRect(t, find.text('8.73')).center.dy, 1),
      );
      _ratingFits(
        t,
        find.byKey(const Key('catalog-rating-mal-source')),
        '8.73',
      );
    },
  );
}
