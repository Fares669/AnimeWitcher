import 'dart:async';
import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/network/poster_cache.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:octo_image/octo_image.dart';
import 'package:visibility_detector/visibility_detector.dart';

const _title = 'طريق الظلال (4) UHD';
const _banner = 'https://hero.fixture.invalid/panorama.png';
const _poster = 'https://hero.fixture.invalid/portrait.png';
const _nextBanner = 'https://hero.fixture.invalid/reordered.png';
const _vector = 'https://hero.fixture.invalid/title.SvG?variant=night';

MultimediaItem _item({String poster = '', String? banner, String? logo}) =>
    MultimediaItem(
      title: _title,
      url: '/catalog/shadows',
      posterUrl: poster,
      bannerUrl: banner,
      logoUrl: logo,
    );

Finder get _caption => find.byWidgetPredicate(
  (w) => w is Text && w.data == _title && w.style?.shadows?.isNotEmpty == true,
);
Finder _image(String url) => find.byWidgetPredicate((widget) {
  if (widget is! OctoImage) return false;
  final image = widget.image;
  final provider = image is ResizeImage ? image.imageProvider : image;
  return provider is CachedNetworkImageProvider && provider.url == url;
});

void _prepare(WidgetTester t) {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  final oldVisibility = VisibilityDetectorController.instance.updateInterval;
  final oldLookup = artworkFallbackEnabled.value;
  final oldQuality = highQualityArtwork.value;
  VisibilityDetectorController.instance.updateInterval = Duration.zero;
  artworkFallbackEnabled.value = false;
  highQualityArtwork.value = false;
  addTearDown(() {
    t.view.reset();
    VisibilityDetectorController.instance.updateInterval = oldVisibility;
    artworkFallbackEnabled.value = oldLookup;
    highQualityArtwork.value = oldQuality;
    imageCache
      ..clear()
      ..clearLiveImages();
  });
}

Future<void> _show(WidgetTester t, ValueListenable<MultimediaItem> item) async {
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        deviceProfileProvider.overrideWith((_) async => const DeviceProfile()),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: item,
            builder: (_, movie, _) => HomeHeroCarousel(movies: [movie]),
          ),
        ),
      ),
    ),
  );
  await t.pump();
}

Future<void> _display(WidgetTester t, MultimediaItem item) async {
  _prepare(t);
  final input = ValueNotifier(item);
  addTearDown(input.dispose);
  await _show(t, input);
}

Future<void> _seed(String url, Future<ImageInfo> frame) async {
  final provider = ResizeImage.resizeIfNeeded(
    390,
    null,
    CachedNetworkImageProvider(url, cacheManager: posterCacheManager),
  );
  final key = await provider.obtainKey(ImageConfiguration.empty);
  imageCache.putIfAbsent(key, () => OneFrameImageStreamCompleter(frame));
}

ImageInfo _frame(int width, int height, Color color) {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(color, ui.BlendMode.src);
  final picture = recorder.endRecording();
  final result = ImageInfo(image: picture.toImageSync(width, height));
  picture.dispose();
  return result;
}

void main() {
  testWidgets(
    '[337] Hero fallback captions treat an Arabic name and its parenthetical episode as RTL',
    (t) async {
      await _display(t, _item());
      final paragraph = t.renderObject<RenderParagraph>(_caption);
      expect(paragraph.textDirection, TextDirection.rtl);
    },
  );

  testWidgets(
    '[338] A query-bearing SVG title receives a vector renderer, not a failing raster decode',
    (t) async {
      await _display(t, _item(logo: _vector));
      expect(find.byType(SvgPicture), findsOneWidget);
      expect(_image(_vector), findsNothing);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
    },
  );

  testWidgets(
    '[339] Empty catalogue logo metadata displays the visible title without mounting an invalid image',
    (t) async {
      await _display(t, _item(logo: '   '));
      expect(_image('   '), findsNothing);
      expect(_caption.hitTestable(), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    '[340] A broken Hero banner paints the available catalogue poster before falling to text-only',
    (t) async {
      _prepare(t);
      final banner = Completer<ImageInfo>();
      await _seed(_banner, banner.future);
      await _seed(_poster, SynchronousFuture(_frame(6, 4, Colors.green)));
      final movie = ValueNotifier(_item(poster: _poster, banner: _banner));
      addTearDown(movie.dispose);
      await _show(t, movie);
      expect(_image(_banner), findsOneWidget);
      banner.completeError(StateError('fixture invalid image'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 140));
      expect(_image(_poster), findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w is RawImage && w.image?.width == 6),
        findsWidgets,
      );
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    '[341] A healthy hero banner never mounts an unused duplicate poster',
    (t) async {
      _prepare(t);
      await _seed(_banner, SynchronousFuture(_frame(8, 4, Colors.indigo)));
      final movie = ValueNotifier(_item(poster: _poster, banner: _banner));
      addTearDown(movie.dispose);
      await _show(t, movie);
      expect(_image(_banner), findsOneWidget);
      expect(_image(_poster), findsNothing);
      expect(
        find.byWidgetPredicate((w) => w is RawImage && w.image?.width == 8),
        findsWidgets,
      );
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    '[342] A retired banner failure cannot paint the previous title art over a replacement banner',
    (t) async {
      _prepare(t);
      final retired = Completer<ImageInfo>();
      await _seed(_banner, retired.future);
      await _seed(_nextBanner, SynchronousFuture(_frame(10, 4, Colors.indigo)));
      final movie = ValueNotifier(_item(poster: _poster, banner: _banner));
      addTearDown(movie.dispose);
      await _show(t, movie);
      expect(_image(_banner), findsOneWidget);
      movie.value = MultimediaItem(
        title: 'العنوان البديل',
        url: '/catalog/other',
        posterUrl: '',
        bannerUrl: _nextBanner,
      );
      await t.pump();
      retired.completeError(StateError('fixture retired invalid image'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 140));
      expect(_image(_poster), findsNothing);
      expect(_image(_nextBanner), findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w is RawImage && w.image?.width == 10),
        findsWidgets,
      );
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}
