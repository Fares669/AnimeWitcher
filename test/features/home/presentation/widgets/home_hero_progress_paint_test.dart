import 'dart:ui' as ui;

import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/providers/device_info_provider.dart';
import 'package:animewitcher/core/utils/artwork_host_fallback.dart';
import 'package:animewitcher/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

const _frameKey = ValueKey('navigation07-hero-frame');
const _firstDotKey = ValueKey('hcd_0');
const _title1 = 'مدينة الغد';
const _title2 = 'وادي النجوم';

Future<String> _pixels(WidgetTester tester) async {
  final frame = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frameKey),
  );
  return (await tester.runAsync(() async {
    final image = await frame.toImage(pixelRatio: 1.25);
    try {
      final bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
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
    final font = FontLoader('Readex Pro')
      ..addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-Regular.ttf'),
      );
    await font.load();
  });

  testWidgets(
    'active hero fill changes pixels without building its subtree each tick',
    (tester) async {
      final platform = defaultTargetPlatform;
      final handset = platform == TargetPlatform.android;
      final visibility = VisibilityDetectorController.instance;
      final originalInterval = visibility.updateInterval;
      final originalFallback = artworkFallbackEnabled.value;
      visibility.updateInterval = Duration.zero;
      artworkFallbackEnabled.value = false;
      tester.view.physicalSize = handset
          ? const Size(390, 844)
          : const Size(1200, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        visibility.updateInterval = originalInterval;
        artworkFallbackEnabled.value = originalFallback;
        tester.view.reset();
      });
      MultimediaItem? opened;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            deviceProfileProvider.overrideWith(
              (_) async => DeviceProfile(isDesktopOS: !handset),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              brightness: handset ? Brightness.dark : Brightness.light,
              fontFamily: 'Readex Pro',
            ),
            home: Scaffold(
              body: RepaintBoundary(
                key: _frameKey,
                child: HomeHeroCarousel(
                  movies: [
                    for (final (index, title) in [_title1, _title2].indexed)
                      MultimediaItem(
                        title: title,
                        url: 'https://fixture.invalid/title/$index',
                        posterUrl: '',
                      ),
                  ],
                  onTap: (item) => opened = item,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text(_title1), findsWidgets);
      expect(find.text(_title2), findsNothing);
      final firstDot = find.byKey(_firstDotKey);
      expect(firstDot, findsOneWidget);
      final startDot = tester.getRect(firstDot);

      var rebuilt = false;
      var rebuildFrames = 0;
      final originalRebuildListener = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        originalRebuildListener?.call(element, builtOnce);
        element.visitAncestorElements((ancestor) {
          if (ancestor.widget.key != _firstDotKey) return true;
          rebuilt = true;
          return false;
        });
      };
      final hashes = <String>[];
      try {
        for (var i = 0; i < 24; i++) {
          rebuilt = false;
          await tester.pump(const Duration(milliseconds: 16));
          if (rebuilt) rebuildFrames++;
          expect(tester.getRect(firstDot), startDot);
          if (i == 0 || i == 7 || i == 23) hashes.add(await _pixels(tester));
        }
      } finally {
        debugOnRebuildDirtyWidget = originalRebuildListener;
      }
      debugPrint('NAV07 ${platform.name} rebuild_frames=$rebuildFrames');
      if (!const bool.fromEnvironment('NAV07_STOCK')) expect(rebuildFrames, 0);
      expect(hashes.toSet(), hasLength(3), reason: 'the fill still animates');

      // The visible indicator and first slide survive to five seconds;
      // the same transition starts afterward and the second slide settles.
      await tester.pump(const Duration(milliseconds: 4606));
      expect(find.text(_title1), findsWidgets);
      expect(find.text(_title2), findsNothing);
      hashes.add(await _pixels(tester));
      await tester.pump(const Duration(milliseconds: 11));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 56));
      expect(find.text(_title2), findsWidgets);
      hashes.add(await _pixels(tester));
      final secondDot = find.byKey(const ValueKey('hcd_1'));
      final width = tester.getSize(secondDot).width;
      final fill = find.descendant(
        of: secondDot,
        matching: find.byType(CustomPaint),
      );
      final clip = find.descendant(
        of: secondDot,
        matching: find.byType(ClipRRect),
      );
      final painter = tester.widget<CustomPaint>(fill).painter;
      final mask = tester.widget<ClipRRect>(clip);
      await tester.pump(const Duration(milliseconds: 177));
      expect(tester.getSize(secondDot).width, greaterThan(width));
      expect(tester.widget<CustomPaint>(fill).painter, same(painter));
      expect(tester.widget<ClipRRect>(clip), same(mask));
      hashes.add(await _pixels(tester));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      expect(find.text(_title1), findsNothing);
      expect(find.text(_title2), findsWidgets);
      hashes.add(await _pixels(tester));
      final selected = find.text(_title2).first;
      await tester.tap(selected);
      expect(opened?.title, _title2);
      expect(tester.takeException(), isNull);
      for (final (index, hash) in hashes.indexed) {
        debugPrint('NAV07 ${platform.name} rgba[$index]=$hash');
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.linux,
    }),
  );
}
