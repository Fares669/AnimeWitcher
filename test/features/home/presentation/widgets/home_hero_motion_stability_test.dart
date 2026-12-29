import 'dart:async';

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/core/utils/artwork_quality.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_layout.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/fallback_poster_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

void main() {
  testWidgets('resolved non-TV capability does not rebuild the hero carousel', (
    tester,
  ) async {
    final visibility = VisibilityDetectorController.instance;
    final originalInterval = visibility.updateInterval;
    final originalFallback = artworkFallbackEnabled.value;
    visibility.updateInterval = Duration.zero;
    artworkFallbackEnabled.value = false;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.reset();
      visibility.updateInterval = originalInterval;
      artworkFallbackEnabled.value = originalFallback;
    });
    final profile = Completer<DeviceProfile>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [deviceProfileProvider.overrideWith((_) => profile.future)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: HomeHeroCarousel(
              movies: [
                MultimediaItem(
                  title: 'Retained hero',
                  url: 'https://fixture.invalid/retained-hero',
                  posterUrl: '',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final frame = find.byType(HomeHeroFrame);
    final initial = tester.widget<HomeHeroFrame>(frame);
    expect(find.text('Retained hero'), findsWidgets);
    profile.complete(const DeviceProfile());
    await tester.pump();
    await tester.pump();
    final replaced = !identical(initial, tester.widget<HomeHeroFrame>(frame));
    debugPrint('NAV0696 resolved_non_tv_replaced_carousel=$replaced');
    expect(replaced, isFalse);
    expect(find.text('Retained hero'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
    'Home hero reuses artwork during motion and responds to quality changes',
    (tester) async {
      final scroll = ScrollController();
      final visibility = VisibilityDetectorController.instance;
      final originalInterval = visibility.updateInterval;
      final originalQuality = highQualityArtwork.value;
      final originalFallback = artworkFallbackEnabled.value;
      visibility.updateInterval = Duration.zero;
      highQualityArtwork.value = true;
      artworkFallbackEnabled.value = false;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 720);
      addTearDown(() {
        scroll.dispose();
        visibility.updateInterval = originalInterval;
        highQualityArtwork.value = originalQuality;
        artworkFallbackEnabled.value = originalFallback;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final artwork = find.byType(FallbackPosterImage);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            deviceProfileProvider.overrideWith(
              (_) async => DeviceProfile(isDesktopOS: true),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: CustomScrollView(
                controller: scroll,
                slivers: [
                  SliverToBoxAdapter(
                    child: HomeHeroCarousel(
                      scrollController: scroll,
                      movies: [
                        for (var i = 0; i < 2; i++)
                          MultimediaItem(
                            title: 'Hero slide $i',
                            url: 'https://example.test/title-$i',
                            posterUrl: '',
                          ),
                      ],
                    ),
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 1500)),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final original = tester.widget<FallbackPosterImage>(artwork);
      final hero = find.byType(HomeHeroCarousel);
      final caption = find.text('Hero slide 0');
      final clip = find.ancestor(of: artwork, matching: find.byType(ClipRect));
      double relativeTop(Finder child) =>
          tester.getTopLeft(child).dy - tester.getTopLeft(hero).dy;
      final originalFrame = tester.widget<ClipRect>(clip.first);
      final originalArtSize = tester.getSize(artwork);
      final originalArtTop = relativeTop(artwork);
      final originalCaptionTop = relativeTop(caption);
      for (final offset in [24.0, 72.0, 132.0, 0.0]) {
        scroll.jumpTo(offset);
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.widget<FallbackPosterImage>(artwork), same(original));
        // Moving a laid-out backdrop should not replace its frame/Stack or
        // change its dimensions. Both layers still move by the old amounts.
        expect(tester.widget<ClipRect>(clip.first), same(originalFrame));
        expect(tester.getSize(artwork), originalArtSize);
        expect(
          relativeTop(artwork),
          closeTo(originalArtTop + offset * .1, .01),
        );
        expect(
          relativeTop(caption),
          closeTo(originalCaptionTop - offset * .2, .01),
        );
      }

      await tester.tap(find.byIcon(Icons.chevron_right_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      final moving = tester.widgetList<FallbackPosterImage>(artwork).toList();
      expect(moving, hasLength(2));
      // The posters should move without rebuilding their animation wrappers.
      final wrappers = <Element>{};
      for (final image in artwork.evaluate()) {
        image.visitAncestorElements((element) {
          if (element.widget is HomeHeroCarousel) return false;
          wrappers.add(element);
          return true;
        });
      }
      double scale(Finder image) => tester
          .renderObject<RenderBox>(image)
          .getTransformTo(null)
          .entry(0, 0);
      final outgoing = scale(artwork.first);
      final incoming = scale(artwork.last);
      var builds = 0;
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, _) {
        if (wrappers.contains(element)) builds++;
      };
      try {
        await tester.pump(const Duration(milliseconds: 64));
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      expect(scale(artwork.first), greaterThan(outgoing));
      expect(scale(artwork.last), greaterThan(incoming));
      expect(builds, 0);
      expect(tester.widgetList<FallbackPosterImage>(artwork).toList(), [
        same(moving.first),
        same(moving.last),
      ]);

      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.text('Hero slide 1'), findsWidgets);
      expect(find.text('Hero slide 0'), findsNothing);
      expect(tester.widget<FallbackPosterImage>(artwork).memCacheWidth, 1536);
      highQualityArtwork.value = false;
      await tester.pump();
      expect(tester.widget<FallbackPosterImage>(artwork).memCacheWidth, 1200);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
