import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/services/artwork_fallback_service.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

const _title = 'روح الدائرة';
const _genre = 'فانتازيا';
const _logo = 'https://hero.fixture.invalid/clearlogo.png';

final _logoFinder = find.byKey(const ValueKey('home-hero-clear-logo'));
final _fallbackFinder = find.byKey(
  const ValueKey('home-hero-clear-logo-fallback'),
);

MultimediaItem _item({
  String? logo,
  MultimediaContentType type = MultimediaContentType.anime,
}) => MultimediaItem(
  title: _title,
  url: 'https://fixture.invalid/spirit-circle',
  posterUrl: '',
  logoUrl: logo,
  contentType: type,
  tags: const [_genre],
  syncData: const {'malId': '65323'},
);

void _prepare(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  final visibility = VisibilityDetectorController.instance;
  final oldVisibility = visibility.updateInterval;
  final oldQuality = highQualityArtwork.value;
  final oldLookup = artworkFallbackEnabled.value;
  visibility.updateInterval = Duration.zero;
  highQualityArtwork.value = false;
  artworkFallbackEnabled.value = false;
  addTearDown(() {
    tester.view.reset();
    visibility.updateInterval = oldVisibility;
    highQualityArtwork.value = oldQuality;
    artworkFallbackEnabled.value = oldLookup;
    imageCache
      ..clear()
      ..clearLiveImages();
  });
}

Future<void> _show(
  WidgetTester tester,
  MultimediaItem movie, {
  required bool enabled,
  required FutureOr<AnimeHeroArtwork> Function(AnimeHeroArtworkRequest) art,
  List<MultimediaItem> otherMovies = const [],
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
        animeHeroArtworkProvider.overrideWith((_, request) => art(request)),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: HomeHeroCarousel(
            movies: [movie, ...otherMovies],
            cinematicAnimeDetails: enabled,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _seedLogo(Future<ImageInfo> image) async {
  final provider = ResizeImage.resizeIfNeeded(
    300,
    null,
    CachedNetworkImageProvider(_logo, cacheManager: posterCacheManager),
  );
  final key = await provider.obtainKey(ImageConfiguration.empty);
  imageCache.putIfAbsent(key, () => OneFrameImageStreamCompleter(image));
}

ImageInfo _logoFrame() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const Rect.fromLTWH(2, 2, 14, 5),
    ui.Paint()..color = Colors.white,
  );
  final picture = recorder.endRecording();
  final result = ImageInfo(image: picture.toImageSync(18, 9));
  picture.dispose();
  return result;
}

void main() {
  testWidgets('title stays visible until the requested clearlogo is decoded', (
    tester,
  ) async {
    _prepare(tester);
    final semantics = tester.ensureSemantics();
    try {
      final artwork = Completer<AnimeHeroArtwork>();
      final image = Completer<ImageInfo>();
      await _seedLogo(image.future);
      await _show(
        tester,
        _item(),
        enabled: true,
        art: (request) {
          expect(request.malId, 65323);
          expect(request.includeBanner, isFalse);
          return artwork.future;
        },
      );

      final heroBottom = tester.getRect(find.byType(HomeHeroCarousel)).bottom;
      final captionBottom = tester.getRect(_fallbackFinder).bottom;
      // The title is down in the former genre area, not above it.
      expect(captionBottom, closeTo(heroBottom - 30, 0.5));
      expect(find.text(_genre), findsNothing);
      expect(find.text(_title), findsOneWidget);
      expect(_fallbackFinder, findsOneWidget);
      expect(_logoFinder, findsNothing);

      artwork.complete(const (logoUrl: _logo, bannerUrl: null));
      await tester.pump();
      await tester.pump();
      expect(find.text(_title), findsOneWidget);
      expect(_logoFinder, findsNothing);

      image.complete(_logoFrame());
      await tester.pump();
      await tester.pump();
      expect(_logoFinder, findsOneWidget);
      expect(_fallbackFinder, findsNothing);
      expect(find.text(_title), findsNothing);
      expect(find.bySemanticsLabel(_title), findsOneWidget);
      expect(tester.getSize(_logoFinder).width, lessThanOrEqualTo(300));
      expect(tester.getRect(_logoFinder).bottom, closeTo(captionBottom, 0.5));
      expect(find.text(_genre), findsNothing);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('a broken supplied logo leaves the text without a new lookup', (
    tester,
  ) async {
    _prepare(tester);
    final image = Completer<ImageInfo>();
    await _seedLogo(image.future);
    await _show(
      tester,
      _item(logo: _logo),
      enabled: true,
      art: (_) => throw StateError('No lookup for known title art'),
    );

    image.completeError(StateError('Fixture image could not decode'));
    await tester.pump();
    await tester.pump();
    expect(_fallbackFinder, findsOneWidget);
    expect(find.text(_title), findsOneWidget);
    expect(_logoFinder, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('missing clearlogo displays the localized text only', (
    tester,
  ) async {
    _prepare(tester);
    await _show(
      tester,
      _item(logo: '   '),
      enabled: true,
      art: (_) => const (logoUrl: null, bannerUrl: null),
    );
    expect(_fallbackFinder, findsOneWidget);
    expect(find.text(_title), findsOneWidget);
    expect(_logoFinder, findsNothing);
  });

  testWidgets('lower title has breathing room above the carousel dots', (
    tester,
  ) async {
    _prepare(tester);
    await _show(
      tester,
      _item(),
      enabled: true,
      art: (_) => const (logoUrl: null, bannerUrl: null),
      otherMovies: [_item().copyWith(title: 'Other anime', url: '/other')],
    );
    final indicator = tester.getRect(find.byKey(const ValueKey('hcd_0')));
    final title = tester.getRect(_fallbackFinder);
    expect(indicator.top - title.bottom, greaterThanOrEqualTo(5));
    expect(find.text(_genre), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final type in [
    MultimediaContentType.anime,
    MultimediaContentType.manga,
  ]) {
    testWidgets('keeps the legacy ${type.name} hero outside the new mode', (
      tester,
    ) async {
      _prepare(tester);
      var calls = 0;
      await _show(
        tester,
        _item(type: type),
        enabled: type == MultimediaContentType.manga,
        art: (_) {
          calls++;
          return const (logoUrl: null, bannerUrl: null);
        },
      );
      expect(calls, 0);
      expect(find.text(_genre), findsOneWidget);
      expect(find.text(_title), findsOneWidget);
      expect(_logoFinder, findsNothing);
      expect(_fallbackFinder, findsNothing);
    });
  }
}
