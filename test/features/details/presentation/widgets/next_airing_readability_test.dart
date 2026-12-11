import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/next_airing_chip.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/apple_liquid_glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../home/presentation/discovery/phone_render.dart';

Future<void> _display(
  WidgetTester t,
  int timestamp, {
  double scale = 1,
  bool light = false,
  Color artwork = const Color(0xFF172437),
}) async {
  await useDiscoveryFonts(t);
  final theme = light
      ? AppTheme.createLightTheme(null)
      : AppTheme.createDarkTheme(null);
  await t.pumpWidget(
    MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: theme.copyWith(platform: TargetPlatform.iOS),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: Scaffold(
          body: Center(
            child: RepaintBoundary(
              key: phoneRegion,
              child: Container(
                color: artwork,
                padding: const EdgeInsets.all(16),
                width: 320,
                child: NextAiringChip(
                  nextAiring: NextAiring(episode: 0, unixTime: timestamp),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  int at(Duration offset) =>
      DateTime.now().add(offset).millisecondsSinceEpoch ~/ 1000;

  testWidgets('a missing airing time is not an announcement of availability', (
    t,
  ) async {
    final schedule = NextAiring.fromJson({'episode': 11});
    await _display(t, schedule.unixTime);
    expect(find.text('الحلقة القادمة متاحة'), findsNothing);
    expect(find.byKey(kNextAiringChipKey), findsNothing);
    await _display(t, at(const Duration(hours: 4, minutes: 25)));
    expect(find.text('الحلقة القادمة بعد 4 ساعات'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'an invalid epoch cannot break the page when a refreshed schedule arrives',
    (t) async {
      await _display(t, at(const Duration(minutes: 27)));
      await _display(t, 9000000000000000);
      expect(t.takeException(), isNull);
      expect(find.byKey(kNextAiringChipKey), findsNothing);
      await _display(t, at(const Duration(minutes: -1)));
      expect(find.text('الحلقة القادمة متاحة'), findsOneWidget);
    },
  );

  testWidgets('a millisecond epoch is not displayed as millions of days', (
    t,
  ) async {
    final target = DateTime.now().add(const Duration(days: 6, hours: 10));
    await _display(t, target.millisecondsSinceEpoch);
    expect(find.text('الحلقة القادمة بعد 6 أيام'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'large Arabic text leaves the actual wait visible on a slim phone',
    (t) async {
      await _display(t, at(const Duration(minutes: 42, seconds: 45)), scale: 2);
      await captureDiscovery(t, 'airing-label');
      final wait = find.text('الحلقة القادمة بعد 42 دقيقة');
      final paragraph = t.renderObject<RenderParagraph>(wait);
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(
        t.getRect(find.byKey(kNextAiringChipKey)).contains(t.getCenter(wait)),
        isTrue,
      );
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('next airing has readable contrast over bright and dark covers', (
    t,
  ) async {
    final ratios = <double>[];
    for (final light in [true, false]) {
      final artwork = light ? Colors.black : Colors.white;
      await _display(
        t,
        at(const Duration(days: 1, hours: 4)),
        light: light,
        artwork: artwork,
      );
      final glass = t.widget<AppleLiquidGlassSurface>(
        find.byType(AppleLiquidGlassSurface),
      );
      final text = t.widget<Text>(find.text('الحلقة القادمة بعد يوم'));
      final fg = text.style!.color!.computeLuminance();
      final bg = Color.alphaBlend(
        glass.fallbackColor,
        artwork,
      ).computeLuminance();
      ratios.add(fg > bg ? (fg + .05) / (bg + .05) : (bg + .05) / (fg + .05));
    }
    debugPrint('next airing cover contrast: $ratios');
    expect(ratios, everyElement(greaterThanOrEqualTo(4.5)));
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'long press gives a local date and time instead of only a rounded wait',
    (t) async {
      final epoch = at(const Duration(days: 3, hours: 1));
      await _display(t, epoch);
      final chip = find.byKey(kNextAiringChipKey);
      final local = DateTime.fromMillisecondsSinceEpoch(epoch * 1000);
      final strings = MaterialLocalizations.of(t.element(chip));
      final day = strings.formatFullDate(local);
      final time = strings.formatTimeOfDay(TimeOfDay.fromDateTime(local));
      await t.longPress(chip);
      await t.pump(const Duration(milliseconds: 280));
      expect(find.textContaining(day, findRichText: true), findsOneWidget);
      expect(find.textContaining(time, findRichText: true), findsOneWidget);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}
