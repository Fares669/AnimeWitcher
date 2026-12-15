import 'dart:io';
import 'dart:ui' as ui;

import 'package:animewitcher/features/player/presentation/widgets/hotstar_player_style.dart';
import 'package:animewitcher/features/player/presentation/widgets/next_episode_overlay.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
