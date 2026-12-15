import 'dart:async';

import 'package:animewitcher/core/storage/settings_repository.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/player_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';

const _boundary = ValueKey('player-preferences-retry-surface');
const _decoder = ValueKey('settings-decoding');

class _RestoreScript {
  final reads = <Completer<PlayerSettings>>[];
  final writes = <bool>[];

  Future<PlayerSettings> next() {
    final read = Completer<PlayerSettings>();
    reads.add(read);
    return read.future;
  }
}

class _Preferences extends PlayerSettingsNotifier {
  _Preferences(this.script);

  final _RestoreScript script;

  @override
  Future<PlayerSettings> build() => script.next();

  @override
  Future<void> setHardwareDecoding(bool value) async {
    script.writes.add(value);
  }
}

Future<void> _open(
  WidgetTester t,
  _RestoreScript script,
  Locale locale, {
  required Size size,
  required double scale,
  required bool light,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      // Model an exhausted retry policy without waiting on real I/O or clocks.
      retry: (count, error) => null,
      overrides: [
        playerSettingsProvider.overrideWith(() => _Preferences(script)),
        settingsRepositoryProvider.overrideWith(
          (_) => throw StateError('Unexpected real settings repository read'),
        ),
        storageServiceProvider.overrideWith(
          (_) => throw StateError('Unexpected real storage read'),
        ),
      ],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme:
            (light
                    ? AppTheme.createLightTheme(null)
                    : AppTheme.createDarkTheme(null))
                .copyWith(platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: RepaintBoundary(
          key: _boundary,
          child: Consumer(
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
    ),
  );
  await t.pumpAndSettle();
  expect(script.reads, hasLength(1));
  expect(find.byKey(_decoder), findsNothing);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadArabicSurfaceFonts);

  for (final english in [false, true]) {
    final locale = Locale(english ? 'en' : 'ar');
    testWidgets('F10K-047 ${locale.languageCode} offers a real recovery action '
        'after an exhausted restore', (t) async {
      final script = _RestoreScript();
      final size = english ? const Size(840, 660) : const Size(320, 480);
      await _open(
        t,
        script,
        locale,
        size: size,
        scale: english ? 1 : 2.4,
        light: english,
      );

      final unavailable = find.text(
        english
            ? 'Player settings are unavailable.'
            : 'إعدادات المشغل غير متاحة حاليًا.',
      );
      final pending = find.text(
        english ? 'Loading player settings…' : 'جارٍ تحميل إعدادات المشغل…',
      );
      final strings = AppLocalizations.of(t.element(pending))!;
      final retry = find.text(strings.retry);
      expect(pending, findsOneWidget);
      expect(retry, findsNothing);
      script.reads.single.completeError(StateError('inert restore failure'));
      await t.pumpAndSettle();
      expect(unavailable, findsOneWidget);
      expect(find.byKey(_decoder), findsNothing);
      expect(
        t
            .getSemantics(unavailable)
            .getSemanticsData()
            .flagsCollection
            .isLiveRegion,
        isTrue,
      );
      await captureArabicSurface(
        t,
        _boundary,
        'unavailable-${locale.languageCode}',
      );
      expect(
        retry.hitTestable(),
        findsOneWidget,
        reason: 'F10K-047: unavailable settings need a visible retry',
      );
      final copy = t.getRect(retry);
      expect(copy.left, greaterThanOrEqualTo(0));
      expect(copy.right, lessThanOrEqualTo(size.width));
      expect(copy.bottom, lessThanOrEqualTo(size.height));

      if (english) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pumpAndSettle();
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await t.tap(retry.hitTestable());
      }
      await t.pumpAndSettle();
      expect(script.reads, hasLength(2));
      expect(pending, findsOneWidget);
      expect(retry, findsNothing);
      expect(find.byKey(_decoder), findsNothing);
      // A key arriving while the read is pending cannot request another read.
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(script.reads, hasLength(2));

      // A second transient failure remains recoverable, not a dead end.
      script.reads.last.completeError(StateError('inert retry failure'));
      await t.pumpAndSettle();
      expect(retry.hitTestable(), findsOneWidget);
      await t.tap(retry.hitTestable());
      await t.pumpAndSettle();
      expect(script.reads, hasLength(3));
      script.reads.last.complete(
        const PlayerSettings(hardwareDecoding: false, preferredPlayer: 'vlc'),
      );
      await t.pumpAndSettle();
      expect(unavailable, findsNothing);
      expect(pending, findsNothing);
      expect(retry, findsNothing);
      expect(find.text('VLC'), findsOneWidget);
      final decoder = find.descendant(
        of: find.byKey(_decoder),
        matching: find.byType(Switch),
      );
      expect(t.widget<Switch>(decoder).value, isFalse);
      expect(script.writes, isEmpty);
      expect(t.takeException(), isNull);
    });
  }
}
