import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/more/presentation/seasons_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../home/presentation/discovery/phone_render.dart';

const _seasonLabel = 'صيف عام 2026';
final _skeleton = find.byKey(const ValueKey('season-title-loading-skeleton'));
final _below = find.byKey(const ValueKey('season-catalogue-top'));

Future<({double skeletonHeight, double titleHeight, double shift})>
_settleTitle(WidgetTester tester, {required double scale}) async {
  tester.view.physicalSize = const Size(520, 740);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await useDiscoveryFonts(tester);
  final ready = ValueNotifier(false);
  addTearDown(ready.dispose);
  await tester.pumpWidget(
    RepaintBoundary(
      key: phoneRegion,
      child: MaterialApp(
        theme: AppTheme.createLightTheme(null),
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        debugShowCheckedModeBanner: false,
        builder: (context, navigator) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: true,
            textScaler: TextScaler.linear(scale),
          ),
          child: navigator!,
        ),
        home: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ValueListenableBuilder<bool>(
                valueListenable: ready,
                builder: (context, loaded, _) => loaded
                    ? const SeasonListTitle(title: _seasonLabel)
                    : const SeasonListTitleSkeleton(),
              ),
              // Only a position witness for the next row. No catalogue or
              // provider is started by this heading fixture.
              const SizedBox(key: ValueKey('season-catalogue-top'), height: 48),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final before = tester.getTopLeft(_below).dy;
  final skeletonHeight = tester.getSize(_skeleton).height;

  ready.value = true;
  await tester.pumpAndSettle();
  expect(_skeleton, findsNothing);
  final after = tester.getTopLeft(_below).dy;
  final titleHeight = tester.getSize(find.text(_seasonLabel)).height;
  debugPrint(
    'Season title scale=$scale: placeholder=$skeletonHeight dp, '
    'headline=$titleHeight dp, next-row movement=${after - before} dp',
  );
  expect(tester.takeException(), isNull);
  return (
    skeletonHeight: skeletonHeight,
    titleHeight: titleHeight,
    shift: after - before,
  );
}

void main() {
  testWidgets(
    'Season loading title: Enlarged Arabic text does not shift the catalogue down',
    (tester) async {
      final result = await _settleTitle(tester, scale: 53 / 17);
      expect(result.titleHeight, greaterThan(60));
      expect(result.skeletonHeight, closeTo(result.titleHeight, 2));
      expect(result.shift.abs(), lessThanOrEqualTo(2));
    },
  );

  testWidgets(
    'Season loading title: Ordinary text keeps the familiar compact placeholder',
    (tester) async {
      final result = await _settleTitle(tester, scale: 1);
      expect(result.skeletonHeight, closeTo(25.4, .01));
      expect(result.shift.abs(), lessThanOrEqualTo(1));
    },
  );
}
