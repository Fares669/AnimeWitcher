import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Preferences extends PlayerSettingsNotifier {
  @override
  Future<PlayerSettings> build() async =>
      const PlayerSettings(skipSegmentsEnabled: true);
}

const _title = 'تخطي حلقات الفلر';
final _row = find.widgetWithText(SettingsTile, _title);
typedef _Samples = ({
  double firstOffset,
  double settledOffset,
  double firstStrokeAlpha,
  double settledStrokeAlpha,
});

bool _inside(FocusNode node, Element row) {
  var found = false;
  node.context?.visitAncestorElements((element) {
    found |= identical(element, row);
    return !found;
  });
  return found;
}

double _paintedStrokeAlpha(WidgetTester tester) {
  final animated = find.descendant(
    of: _row,
    matching: find.byType(AnimatedContainer),
  );
  final paint = tester.widget<Container>(
    find.descendant(of: animated, matching: find.byType(Container)).first,
  );
  return ((paint.decoration! as BoxDecoration).border! as Border).top.color.a;
}

Future<_Samples> _focus(WidgetTester tester, {required bool reduce}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 360);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [playerSettingsProvider.overrideWith(_Preferences.new)],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(2),
            disableAnimations: reduce,
          ),
          child: child!,
        ),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: ListView(
              children: [
                SettingsScreen.buildSection(
                  context,
                  ref,
                  SettingsSection.player,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();

  final row = tester.element(_row);
  final target = FocusScope.of(row).descendants.singleWhere(
    (node) => !node.skipTraversal && node.canRequestFocus && _inside(node, row),
  );
  final position = tester
      .state<ScrollableState>(find.byType(Scrollable))
      .position;
  expect(position.pixels, 0);
  expect(_row.hitTestable(), findsNothing);
  expect(_paintedStrokeAlpha(tester), 0);
  // Request the actual row's primary focus without moving its ScrollPosition
  // through the test harness. The Settings row owns that recentering.
  target.requestFocus();
  FocusManager.instance.applyFocusChangesIfNeeded();
  await tester.pump();
  expect(target.hasPrimaryFocus, isTrue);
  final firstOffset = position.pixels;
  final firstStrokeAlpha = _paintedStrokeAlpha(tester);
  await tester.pumpAndSettle();
  expect(_row.hitTestable(), findsOneWidget);
  expect(position.pixels, greaterThan(0));
  expect(tester.takeException(), isNull);
  return (
    firstOffset: firstOffset,
    settledOffset: position.pixels,
    firstStrokeAlpha: firstStrokeAlpha,
    settledStrokeAlpha: _paintedStrokeAlpha(tester),
  );
}

void main() {
  setUpAll(() async {
    final font = FontLoader(AppTheme.appFontFamily);
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      font.addFont(
        rootBundle.load('assets/fonts/readex_pro/ReadexPro-$weight.ttf'),
      );
    }
    await font.load();
  });

  testWidgets(
    'F10K-034 reduced motion reveals the focused Settings row without a tween',
    (tester) async {
      final timing = await _focus(tester, reduce: true);
      expect(
        timing.firstOffset,
        closeTo(timing.settledOffset, 0.1),
        reason:
            'Reduce Motion must not leave focus recentering after the first frame: $timing',
      );
      expect(timing.firstStrokeAlpha, 1);
      expect(timing.settledStrokeAlpha, 1);
    },
  );

  testWidgets(
    'F10K-035 ordinary Settings focus keeps its animated transition',
    (tester) async {
      final timing = await _focus(tester, reduce: false);
      expect(timing.firstOffset, lessThan(timing.settledOffset));
      expect(timing.firstStrokeAlpha, lessThan(1));
      expect(timing.settledStrokeAlpha, 1);
    },
  );
}
