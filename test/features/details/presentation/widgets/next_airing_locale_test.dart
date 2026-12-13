import 'package:animewitcher/core/domain/entity/multimedia_item.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/details/presentation/widgets/next_airing_chip.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../home/presentation/discovery/phone_render.dart';

const _english = Locale('en');
const _arabic = Locale('ar');
final _chip = find.byType(NextAiringChip);
final _label = find.descendant(of: _chip, matching: find.byType(Text));

NextAiring _at(DateTime date) =>
    NextAiring(episode: 7, unixTime: date.millisecondsSinceEpoch ~/ 1000);

Widget _app(NextAiring airing, Locale locale) => MaterialApp(
  debugShowCheckedModeBanner: false,
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: AppTheme.createDarkTheme(null).copyWith(platform: TargetPlatform.iOS),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(textScaler: const TextScaler.linear(2), disableAnimations: true),
    child: child!,
  ),
  home: Scaffold(
    body: RepaintBoundary(
      key: phoneRegion,
      child: SizedBox.expand(
        child: ColoredBox(
          color: const Color(0xFF202733),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Center(child: NextAiringChip(nextAiring: airing)),
          ),
        ),
      ),
    ),
  ),
);

Future<void> _phone(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 190);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await useDiscoveryFonts(tester);
}

String _readLabel(WidgetTester tester) => tester.widget<Text>(_label).data!;

void main() {
  testWidgets(
    'Details airing chip translates a mounted countdown in both directions',
    (tester) async {
      await _phone(tester);
      final airing = _at(DateTime.now().add(const Duration(days: 6, hours: 8)));
      final labels = <String>[];
      State<NextAiringChip>? mounted;
      for (final (locale, direction, shot) in [
        (_english, TextDirection.ltr, 'english'),
        (_arabic, TextDirection.rtl, 'arabic'),
        (_english, TextDirection.ltr, null),
      ]) {
        await tester.pumpWidget(_app(airing, locale));
        await tester.pumpAndSettle();
        mounted ??= tester.state<State<NextAiringChip>>(_chip);
        expect(tester.state<State<NextAiringChip>>(_chip), same(mounted));
        final paragraph = tester.renderObject<RenderParagraph>(_label);
        final text = _readLabel(tester);
        labels.add(text);
        expect(paragraph.textDirection, direction);
        expect(paragraph.didExceedMaxLines, isFalse);
        final bounds = (Offset.zero & paragraph.size).inflate(0.5);
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: text.length),
        );
        expect(boxes, isNotEmpty);
        for (final box in boxes) {
          expect(bounds.contains(box.toRect().topLeft), isTrue);
          expect(bounds.contains(box.toRect().bottomRight), isTrue);
        }
        expect(tester.getRect(_chip).left, greaterThanOrEqualTo(16));
        expect(tester.getRect(_chip).right, lessThanOrEqualTo(304));
        if (shot != null) await captureDiscovery(tester, shot);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
      expect(labels, [
        'Next episode in 6 days',
        'الحلقة القادمة بعد 6 أيام',
        'Next episode in 6 days',
      ]);
    },
  );

  testWidgets(
    'Details airing chip localizes whole units, near release, and expiry',
    (tester) async {
      await _phone(tester);
      final now = DateTime.now();
      final labels = <String>[];
      for (final duration in [
        const Duration(days: 1, hours: 3),
        const Duration(hours: 4, minutes: 16),
        const Duration(hours: 1, minutes: 15),
        const Duration(minutes: 12, seconds: 30),
        const Duration(minutes: 1, seconds: 30),
        const Duration(seconds: 45),
        const Duration(minutes: -1),
      ]) {
        await tester.pumpWidget(_app(_at(now.add(duration)), _english));
        labels.add(_readLabel(tester));
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(labels, [
        'Next episode in 1 day',
        'Next episode in 4 hours',
        'Next episode in 1 hour',
        'Next episode in 12 minutes',
        'Next episode in 1 minute',
        'Next episode in under a minute',
        'Next episode is out',
      ]);
    },
  );

  testWidgets(
    'Details airing chip does not rebuild for polls in an unchanged wait bucket',
    (tester) async {
      await _phone(tester);
      final airing = _at(DateTime.now().add(const Duration(days: 2, hours: 5)));
      await tester.pumpWidget(_app(airing, _arabic));
      await tester.pumpAndSettle();
      final text = tester.widget<Text>(_label);
      expect(text.data, 'الحلقة القادمة بعد يومين');
      for (var index = 0; index < 4; index++) {
        await tester.pump(const Duration(seconds: 30));
        expect(tester.widget<Text>(_label), same(text));
      }
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );
}
