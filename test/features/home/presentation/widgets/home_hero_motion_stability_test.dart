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

  testWidgets(
    'leading Hero skips fully offscreen scroll work and resumes in the first frame',
    (tester) async {
      final scroll = ScrollController();
      final mode = ValueNotifier((leading: false, reducedMotion: false));
      final visibility = VisibilityDetectorController.instance;
      final originalInterval = visibility.updateInterval;
      final originalFallback = artworkFallbackEnabled.value;
      // Deliberately leave the visibility callback throttled during return.
      visibility.updateInterval = const Duration(seconds: 1);
      artworkFallbackEnabled.value = false;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 720);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        visibility.notifyNow();
        await tester.pump();
        scroll.dispose();
        mode.dispose();
        visibility.updateInterval = originalInterval;
        artworkFallbackEnabled.value = originalFallback;
        tester.view.reset();
      });

      final movies = [
        MultimediaItem(
          title: 'Leading hero trace',
          url: 'https://fixture.invalid/leading-hero',
          posterUrl: '',
        ),
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            deviceProfileProvider.overrideWith(
              (_) async => const DeviceProfile(isDesktopOS: true),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: ValueListenableBuilder(
                valueListenable: mode,
                builder: (context, state, _) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    disableAnimations: state.reducedMotion,
                    reduceMotion: state.reducedMotion,
                  ),
                  child: CustomScrollView(
                    controller: scroll,
                    slivers: [
                      SliverToBoxAdapter(
                        child: HomeHeroCarousel(
                          scrollController: scroll,
                          parallaxStartsAtScrollOrigin: state.leading,
                          movies: movies,
                        ),
                      ),
                      const SliverToBoxAdapter(child: SizedBox(height: 3000)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      visibility.notifyNow();
      await tester.pump();

      final hero = find.byType(HomeHeroCarousel, skipOffstage: false);
      final artwork = find.byType(FallbackPosterImage, skipOffstage: false);
      final caption = find.text('Leading hero trace', skipOffstage: false);
      final clip = find
          .ancestor(
            of: artwork,
            matching: find.byType(ClipRect, skipOffstage: false),
          )
          .first;
      double artTop() =>
          tester.getTopLeft(artwork).dy - tester.getTopLeft(hero).dy;
      double captionTop() =>
          tester.getTopLeft(caption).dy - tester.getTopLeft(hero).dy;
      final initialArtTop = artTop();
      final initialCaptionTop = captionTop();
      final originalHeight = tester.getSize(hero).height;

      Future<int> countHiddenBuilds() async {
        final height = tester.getSize(hero).height;
        scroll.jumpTo(height + 100);
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.getBottomLeft(hero).dy, lessThan(0));
        visibility.notifyNow();
        await tester.pump();
        // The leading SliverToBoxAdapter retains its child while the
        // viewport is on a different rail.
        expect(hero, findsOneWidget);
        final layers = find
            .descendant(
              of: clip,
              matching: find.byWidgetPredicate(
                (w) => w is ValueListenableBuilder<int>,
                skipOffstage: false,
              ),
              skipOffstage: false,
            )
            .evaluate()
            .toSet();
        expect(layers, hasLength(2));
        var builds = 0;
        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previous?.call(element, builtOnce);
          if (layers.contains(element)) builds++;
        };
        try {
          for (var i = 1; i <= 120; i++) {
            scroll.jumpTo(height + 100 + i * 5);
            await tester.pump(const Duration(milliseconds: 16));
          }
        } finally {
          debugOnRebuildDirtyWidget = previous;
        }
        return builds;
      }

      // Same widget, viewport, offset sequence and artwork state. With no
      // geometric contract, preserve the previous unrestricted behavior.
      final unbounded = await countHiddenBuilds();
      scroll.jumpTo(0);
      await tester.pump(const Duration(milliseconds: 16));
      mode.value = (leading: true, reducedMotion: false);
      await tester.pump();
      final leading = await countHiddenBuilds();
      scroll.jumpTo(72);
      await tester.pump(const Duration(milliseconds: 16));
      expect(artTop(), closeTo(initialArtTop + 72 * .1, .01));
      expect(captionTop(), closeTo(initialCaptionTop - 72 * .2, .01));

      // A height change can make a previously culled layer visible while
      // its raw scroll offset has not changed at all. The next frame must
      // already paint from the actual offset, including with Reduce Motion.
      mode.value = (leading: true, reducedMotion: true);
      await tester.pump();
      scroll.jumpTo(originalHeight + 50);
      await tester.pump(const Duration(milliseconds: 16));
      scroll.jumpTo(originalHeight + 100);
      await tester.pump(const Duration(milliseconds: 16));
      final hiddenOffset = scroll.offset;
      tester.view.physicalSize = const Size(1200, 1100);
      await tester.pump();
      expect(tester.getBottomLeft(hero).dy, greaterThan(0));
      expect(scroll.offset, hiddenOffset);
      expect(artTop(), closeTo(initialArtTop + hiddenOffset * .1, .01));
      final resizedCaptionTop = captionTop();
      // Revisit the previously notified offset. This must still repaint,
      // not reuse the stale notification from before the viewport grew.
      scroll.jumpTo(originalHeight + 50);
      await tester.pump(const Duration(milliseconds: 16));
      expect(artTop(), closeTo(initialArtTop + scroll.offset * .1, .01));
      expect(captionTop(), closeTo(resizedCaptionTop + 50 * .2, .01));
      final resized = await countHiddenBuilds();
      scroll.jumpTo(72);
      await tester.pump(const Duration(milliseconds: 16));
      final reducedCaptionTop = captionTop();
      expect(artTop(), closeTo(initialArtTop + 72 * .1, .01));
      scroll.jumpTo(0);
      await tester.pump(const Duration(milliseconds: 16));
      expect(artTop(), closeTo(initialArtTop, .01));
      expect(captionTop(), closeTo(reducedCaptionTop + 72 * .2, .01));
      debugPrint(
        'HERO_OFFSCREEN_120 unbounded_builds=$unbounded '
        'leading_builds=$leading resized_reduced_builds=$resized',
      );
      expect(unbounded, 240);
      expect(leading, 0);
      expect(resized, 0);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
