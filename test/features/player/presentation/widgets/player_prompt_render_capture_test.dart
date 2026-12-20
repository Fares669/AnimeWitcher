import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/player/presentation/widgets/hotstar_player_style.dart';
import 'package:animewitcher/features/player/presentation/widgets/next_episode_overlay.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/arabic_surface_capture.dart';

void main() {
  _registerUpNextActionParity();

  const output = String.fromEnvironment('ANIMEWITCHER_PROMPT_PNG');
  testWidgets('capture matched compact player prompt in Arabic', (
    tester,
  ) async {
    const size = Size(760, 340);
    const safe = EdgeInsets.fromLTRB(48, 12, 48, 20);
    const font = 'Readex Pro';
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.runAsync(() async {
      final loader = FontLoader(font);
      for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
        loader.addFont(
          rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
        );
      }
      await loader.load();
      final icons = FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
    });
    final surface = GlobalKey();

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(
          platform: TargetPlatform.iOS,
          fontFamily: font,
          colorScheme: ColorScheme.fromSeed(
            seedColor: HotstarPlayerStyle.accent,
            brightness: Brightness.dark,
          ),
        ),
        home: Scaffold(
          body: RepaintBoundary(
            key: surface,
            child: MediaQuery(
              data: const MediaQueryData(
                size: size,
                padding: safe,
                viewPadding: safe,
                textScaler: TextScaler.linear(1.7),
              ),
              child: PlayerLtr(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const ColoredBox(color: Color(0xFF1E2439)),
                    const Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [Color(0xFF4A4D7B), Color(0xFF10131D)],
                          ),
                        ),
                      ),
                    ),
                    const Positioned(
                      left: 48,
                      right: 48,
                      bottom: 56,
                      child: LinearProgressIndicator(
                        value: .84,
                        backgroundColor: Colors.white24,
                        color: HotstarPlayerStyle.accent,
                      ),
                    ),
                    NextEpisodeOverlay(
                      animeTitle: 'بلاك كلوفر',
                      nextEpisodeTitle: 'معركة مملكة سبيد',
                      nextEpisodeNumber: 158,
                      nextEpisodeRuntime: 1440,
                      nextEpisodeIsFiller: true,
                      skipFillerLabel: 'الحلقة ١٥٩ - نهاية معركة مملكة سبيد',
                      onSkipFiller: () {},
                      onPlayNext: () {},
                      onDismiss: () {},
                      isPlaying: false,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(surface),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File(output).writeAsBytes(bytes.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
    expect(File(output).existsSync(), isTrue);
  }, skip: output.isEmpty);
}

const _upNextActionSurface = ValueKey('up-next-action-surface');

void _registerUpNextActionParity() {
  for (final (label, size, locale, motionDisabled) in const [
    ('wide-en', Size(1280, 800), Locale('en'), false),
    ('wide-ar-reduced', Size(1280, 800), Locale('ar'), true),
    ('phone-ar', Size(428, 926), Locale('ar'), false),
    ('phone-en-reduced', Size(390, 844), Locale('en'), true),
  ]) {
    testWidgets('R3 Up Next $label keeps its action geometry', (tester) async {
      await tester.runAsync(loadArabicSurfaceFonts);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final compact = size.shortestSide < 600;
      final title = locale.languageCode == 'ar'
          ? 'لقاء على الشاطئ'
          : 'A walk by the sea';
      var plays = 0;
      var dismissals = 0;
      await tester.pumpWidget(
        RepaintBoundary(
          key: _upNextActionSurface,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.createPaletteTheme(AppTheme.oceanPalette).copyWith(
              platform: compact ? TargetPlatform.iOS : TargetPlatform.linux,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(disableAnimations: motionDisabled),
              child: child!,
            ),
            home: Scaffold(
              body: PlayerLtr(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const ColoredBox(color: Color(0xFF1E2439)),
                    NextEpisodeOverlay(
                      nextEpisodeTitle: title,
                      nextEpisodeNumber: 8,
                      nextEpisodeRuntime: 1440,
                      isPlaying: false,
                      onPlayNext: () => plays++,
                      onDismiss: () => dismissals++,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final prompt = find.byType(NextEpisodeOverlay);
      final context = tester.element(prompt);
      final playLabel = AppLocalizations.of(context)!.playNow.toUpperCase();
      final closeLabel = MaterialLocalizations.of(context).closeButtonTooltip;
      final play = find.text(compact ? title : playLabel).hitTestable();
      final close =
          (compact
                  ? find.byTooltip(closeLabel)
                  : find.text(closeLabel.toUpperCase()))
              .hitTestable();
      expect(play, findsOneWidget);
      expect(close, findsOneWidget);
      if (compact) {
        expect(find.text(playLabel), findsNothing);
        expect(tester.getSize(close).shortestSide, greaterThanOrEqualTo(48));
      } else {
        // Metadata may be Arabic, but the playback controls remain physical LTR.
        expect(tester.getCenter(play).dx, lessThan(tester.getCenter(close).dx));
        final closeIcon = find.byIcon(Icons.close_rounded);
        expect(tester.widget<Icon>(closeIcon).size, 20);
        expect(
          tester.widget<Icon>(find.byIcon(Icons.play_arrow_rounded)).size,
          20,
        );
      }
      await captureArabicSurface(tester, _upNextActionSurface, '$label-rest');

      if (!compact) {
        final mouse = await tester.createGesture(
          kind: ui.PointerDeviceKind.mouse,
        );
        await mouse.addPointer(location: Offset.zero);
        try {
          await mouse.moveTo(tester.getCenter(close));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 320));
          final rotation = tester.widget<AnimatedRotation>(
            find.ancestor(
              of: find.byIcon(Icons.close_rounded),
              matching: find.byType(AnimatedRotation),
            ),
          );
          expect(rotation.turns, motionDisabled ? 0 : .25);
          expect(
            rotation.duration,
            Duration(milliseconds: motionDisabled ? 0 : 300),
          );
          await captureArabicSurface(
            tester,
            _upNextActionSurface,
            '$label-close',
          );

          await mouse.moveTo(tester.getCenter(play));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 425));
          final scale = tester.widget<AnimatedScale>(
            find.ancestor(of: play, matching: find.byType(AnimatedScale)),
          );
          expect(scale.scale, motionDisabled ? 1 : 1.03);
          expect(
            scale.duration,
            Duration(milliseconds: motionDisabled ? 0 : 150),
          );
          await captureArabicSurface(
            tester,
            _upNextActionSurface,
            '$label-play',
          );
        } finally {
          await mouse.removePointer();
        }
      }
      expect((plays, dismissals), (0, 0));
      await tester.tap(play);
      await tester.pumpAndSettle();
      expect((plays, dismissals), (1, 0));
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect((plays, dismissals), (1, 1));
      expect(tester.takeException(), isNull);
    });
  }
}
