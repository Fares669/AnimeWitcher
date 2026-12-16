import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/custom_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Preferences extends PlayerSettingsNotifier {
  _Preferences(this.initial);
  final int initial;
  final writes = <int>[];

  @override
  Future<PlayerSettings> build() async =>
      PlayerSettings(readaheadSeconds: initial);

  @override
  Future<void> setReadaheadSeconds(int seconds) async {
    writes.add(seconds);
    state = AsyncData(state.requireValue.copyWith(readaheadSeconds: seconds));
  }
}

const _title = 'عمق التخزين المؤقت';
final _bufferTile = find.widgetWithText(ListTile, _title);
final _valueLabel = find.byKey(const ValueKey('buffer-depth-value'));
final _save = find.widgetWithText(CustomButton, 'حفظ');

Future<_Preferences> _mount(WidgetTester tester, int seconds) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 720);
  addTearDown(tester.view.reset);
  final preferences = _Preferences(seconds);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [playerSettingsProvider.overrideWith(() => preferences)],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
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
  return preferences;
}

String _rowValue(WidgetTester tester) => tester
    .widgetList<Text>(
      find.descendant(of: _bufferTile, matching: find.byType(Text)),
    )
    .map((text) => text.data!)
    .singleWhere((text) => text != _title);

Future<void> _open(WidgetTester tester) async {
  await Scrollable.ensureVisible(tester.element(_bufferTile), alignment: .5);
  await tester.pumpAndSettle();
  await tester.tap(_bufferTile.hitTestable());
  await tester.pumpAndSettle();
  expect(_valueLabel.hitTestable(), findsOneWidget);
}

SemanticsData _sliderReadout(WidgetTester tester) {
  final values = <SemanticsData>[];
  void collect(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (data.hasAction(SemanticsAction.increase)) values.add(data);
    node.visitChildren((child) {
      collect(child);
      return true;
    });
  }

  collect(tester.getSemantics(find.byType(Slider)));
  return values.single;
}

void main() {
  testWidgets(
    'F10K-030 a persisted partial minute is the actual buffer preview and readout',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final preferences = await _mount(tester, 90);
        final rowValue = _rowValue(tester);
        await _open(tester);
        final visible = tester.widget<Text>(_valueLabel).data!;
        final slider = _sliderReadout(tester);
        expect(
          [rowValue, visible, slider.value],
          ['90 ثانية', '90 ثانية', '90 ثانية'],
          reason: 'Opening without an edit must show and announce the same exact stored 90 seconds.',
        );
        expect(slider.decreasedValue, '1 دقيقة');
        expect(slider.increasedValue, '2 دقيقة');
        await tester.tap(_save.hitTestable());
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(preferences.writes, isEmpty);
        expect(_rowValue(tester), '90 ثانية');
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'F10K-031 whole-minute buffer editing still saves its explicit choice',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final preferences = await _mount(tester, 180);
        expect(_rowValue(tester), '3 دقيقة');
        await _open(tester);
        expect(tester.widget<Text>(_valueLabel).data, '3 دقيقة');
        expect(_sliderReadout(tester).value, '3 دقيقة');
        final focus = tester
            .widget<Focus>(
              find
                  .descendant(
                    of: find.byType(CustomSlider),
                    matching: find.byType(Focus),
                  )
                  .first,
            )
            .focusNode!;
        focus.requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump(const Duration(milliseconds: 510));
        await tester.pumpAndSettle();
        expect(tester.widget<Text>(_valueLabel).data, '4 دقيقة');
        expect(_sliderReadout(tester).value, '4 دقيقة');
        expect(preferences.writes, isEmpty);
        await tester.tap(_save.hitTestable());
        await tester.pumpAndSettle();
        expect(preferences.writes, [240]);
        expect(_rowValue(tester), '4 دقيقة');
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );
}
