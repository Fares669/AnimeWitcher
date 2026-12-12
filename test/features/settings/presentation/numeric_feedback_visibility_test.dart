import 'dart:async';

import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/custom_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Preferences extends PlayerSettingsNotifier {
  final attempts = <int>[];
  Completer<void>? hold;

  @override
  Future<PlayerSettings> build() async => const PlayerSettings();

  @override
  Future<void> setSeekDuration(int seconds) async {
    attempts.add(seconds);
    await hold?.future;
    state = AsyncData(state.requireValue.copyWith(seekDuration: seconds));
  }
}

const _title = 'مدة القفز';
const _error = 'تعذّر الحفظ. حاول مرة أخرى.';
final _entry = find.widgetWithText(ListTile, _title);
final _dialog = find.byType(AlertDialog);
final _draft = find.byKey(const ValueKey('seek-duration-value'));
final _save = find.widgetWithText(CustomButton, 'حفظ');
final _status = find.text(_error);
final _scrollBody = find.descendant(
  of: _dialog,
  matching: find.byType(SingleChildScrollView),
);

Future<(_Preferences, ScrollPosition)> _open(
  WidgetTester tester, {
  required Size size,
  required double scale,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final prefs = _Preferences();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [playerSettingsProvider.overrideWith(() => prefs)],
      child: MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.createDarkTheme(null)
            .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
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
  await tester.ensureVisible(_entry);
  await tester.pumpAndSettle();
  await tester.tap(_entry.hitTestable());
  await tester.pumpAndSettle();
  expect(_dialog, findsOneWidget);
  final scroll = tester
      .state<ScrollableState>(
        find.descendant(of: _scrollBody, matching: find.byType(Scrollable)),
      )
      .position;
  scroll.jumpTo(scroll.maxScrollExtent);
  await tester.pumpAndSettle();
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
  expect(tester.widget<Text>(_draft).data, '15 ثانية');
  return (prefs, scroll);
}

Future<void> _reject(WidgetTester tester, _Preferences preferences) async {
  final write = preferences.hold = Completer<void>();
  await tester.tap(_save.hitTestable());
  await tester.pump();
  expect(preferences.attempts, [15]);
  write.completeError(StateError('inert refused preference'));
  await tester.pumpAndSettle();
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
    'F10K-032 a rejected seek draft reveals feedback in a short Arabic dialog',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final (prefs, scroll) = await _open(
          tester,
          size: const Size(360, 420),
          scale: 3.2,
        );
        final before = scroll.pixels;
        await _reject(tester, prefs);
        expect(
          _status.hitTestable(),
          findsOneWidget,
          reason:
              'Rejected save feedback must be visible without another scroll.',
        );
        final body = tester.getRect(_scrollBody);
        final error = tester.getRect(_status);
        expect(error.top, greaterThanOrEqualTo(body.top));
        expect(error.bottom, lessThanOrEqualTo(body.bottom));
        expect(scroll.pixels, greaterThan(before));
        expect(
          tester.getSemantics(_status).flagsCollection.isLiveRegion,
          isTrue,
        );
        expect(tester.widget<Text>(_draft).data, '15 ثانية');
        expect(find.textContaining('inert refused'), findsNothing);
        prefs.hold = null;
        await tester.tap(_save.hitTestable());
        await tester.pumpAndSettle();
        expect(prefs.attempts, [15, 15]);
        expect(_dialog, findsNothing);
        expect(
          find.descendant(of: _entry, matching: find.text('15 ثانية')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'F10K-033 visible ordinary seek feedback does not move the dialog',
    (tester) async {
      final (prefs, scroll) = await _open(
        tester,
        size: const Size(390, 780),
        scale: 1,
      );
      final before = scroll.pixels;
      await _reject(tester, prefs);
      expect(_status.hitTestable(), findsOneWidget);
      expect(scroll.pixels, before);
      expect(tester.widget<Text>(_draft).data, '15 ثانية');
      await tester.tap(find.text('إلغاء').hitTestable());
      await tester.pumpAndSettle();
      expect(prefs.attempts, [15]);
      expect(_dialog, findsNothing);
      expect(
        find.descendant(of: _entry, matching: find.text('10 ثانية')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
