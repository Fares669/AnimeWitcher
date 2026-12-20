import 'dart:ui' show SemanticsAction;

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/player/presentation/player_gesture_handler.dart';
import 'package:animewitcher/features/player/presentation/widgets/hotstar_edge_rail.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_ltr.dart';
import 'package:animewitcher/features/player/presentation/widgets/player_osd_overlay.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../support/arabic_surface_capture.dart';

const _surface = ValueKey('localized-player-osd');
const _viewport = Size(760, 300);
const _safe = EdgeInsets.fromLTRB(64, 25, 64, 40);
const _rails = [
  (
    name: 'volume',
    input: 'Volume 53%',
    icon: Icons.volume_up,
    english: 'Volume level',
    arabic: 'مستوى الصوت',
    isLeft: true,
  ),
  (
    name: 'brightness',
    input: 'Brightness',
    icon: Icons.brightness_6,
    english: 'Brightness level',
    arabic: 'مستوى السطوع',
    isLeft: false,
  ),
  (
    name: 'auto',
    input: 'Auto',
    icon: Icons.brightness_auto,
    english: 'Brightness level',
    arabic: 'مستوى السطوع',
    isLeft: false,
  ),
];

class _SwipeSeek extends PlayerGestureHandler {
  _SwipeSeek(this.seek);

  final PlayerGestureState seek;

  @override
  PlayerGestureState build() => seek;
}

String _formatClock(Duration value) =>
    '${value.inMinutes}:${(value.inSeconds % 60).toString().padLeft(2, '0')}';

void main() {
  setUpAll(loadArabicSurfaceFonts);

  for (final (language, direction, label, value) in [
    ('en', TextDirection.ltr, 'Playback position', '1:40, Back 0:20'),
    ('ar', TextDirection.rtl, 'موضع التشغيل', '1:40، رجوع 0:20'),
  ]) {
    testWidgets('picture-swipe seek uses the $language announcement', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            playerGestureHandlerProvider.overrideWith(
              () => _SwipeSeek(
                const PlayerGestureState(
                  swipeSeekStartValue: Duration(minutes: 2),
                  swipeSeekValue: Duration(seconds: 100),
                ),
              ),
            ),
          ],
          child: MaterialApp(
            locale: Locale(language),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: PlayerLtr(
                child: PlayerOSDVolumeOverlay(
                  getDuration: () => const Duration(minutes: 5),
                  formatDuration: _formatClock,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final labelNode = find.semantics.byLabel(label);
      expect(labelNode, findsOne);
      final data = labelNode.evaluate().single.getSemanticsData();
      expect(data.value, value);
      expect(data.textDirection, direction);
      expect(
        tester.widget<Text>(find.text('1:40 [-0:20]')).textDirection,
        TextDirection.ltr,
      );
      expect(tester.takeException(), isNull);
    });
  }

  for (final (language, scenario) in [
    ('en', 'P587 English OSD announces volume and brightness in English'),
    ('ar', 'P588 Arabic OSD keeps one RTL level announcement per rail'),
  ]) {
    testWidgets(scenario, (tester) async {
      tester.view
        ..physicalSize = _viewport
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final observed = <(String, TextDirection?)>[];
      var taps = 0;
      for (final input in _rails) {
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(language),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              platform: TargetPlatform.iOS,
              brightness: Brightness.dark,
              fontFamily: AppTheme.appFontFamily,
            ),
            home: Scaffold(
              body: RepaintBoundary(
                key: _surface,
                child: MediaQuery(
                  data: const MediaQueryData(
                    size: _viewport,
                    viewPadding: _safe,
                    textScaler: TextScaler.linear(2),
                  ),
                  child: PlayerLtr(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        GestureDetector(
                          onTap: () => taps++,
                          behavior: HitTestBehavior.opaque,
                          child: const ColoredBox(color: Color(0xFF202039)),
                        ),
                        PlayerOsdOverlay(
                          showOSD: true,
                          osdValue: .53,
                          osdLabel: input.input,
                          osdIcon: input.icon,
                          osdAlignment: Alignment.center,
                          supportsVolumeBoost: false,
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

        final rail = find.byType(HotstarEdgeRail);
        final context = tester.element(rail);
        expect(AppLocalizations.of(context)?.localeName, language);
        expect(Directionality.of(context), TextDirection.ltr);
        final bounds = tester.getRect(rail);
        expect(bounds.size, const Size(54, 196));
        expect(bounds.top, greaterThanOrEqualTo(_safe.top));
        expect(
          bounds.bottom,
          lessThanOrEqualTo(_viewport.height - _safe.bottom),
        );
        if (input.isLeft) {
          expect(bounds.left, _safe.left);
        } else {
          expect(bounds.right, _viewport.width - _safe.right);
        }
        final percent = find.text('53%');
        expect(percent, findsOneWidget);
        expect(tester.widget<Text>(percent).textDirection, TextDirection.ltr);
        expect(find.semantics.byLabel('53%'), findsNothing);
        final announced = find.semantics.byValue('53%');
        expect(announced, findsOne);
        final data = announced.evaluate().single.getSemanticsData();
        expect(data.hasAction(SemanticsAction.tap), isFalse);
        observed.add((data.label, data.textDirection));
        debugPrint(
          'OSD587 $language/${input.name}: "${data.label}" '
          '${data.textDirection} ${data.value} bounds=$bounds',
        );
        await captureArabicSurface(
          tester,
          _surface,
          'player-osd-$language-${input.name}',
        );
        final previousTaps = taps;
        await tester.tapAt(bounds.center);
        expect(taps, previousTaps + 1);
      }

      expect(observed, [
        for (final input in _rails)
          language == 'en'
              ? (input.english, TextDirection.ltr)
              : (input.arabic, TextDirection.rtl),
      ]);
    });
  }
}
