import 'dart:async';

import 'package:animewitcher/core/providers/locale_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/app_theme.dart';
import 'package:animewitcher/features/settings/presentation/widgets/app_language_tile.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/arabic_surface_capture.dart';

class _Language extends LocaleNotifier {
  _Language(this.initial);

  final AppLanguage initial;
  final writes = <AppLanguage>[];
  Completer<void>? gate;
  AppLanguage get current => state;

  @override
  AppLanguage build() => initial;

  @override
  Future<void> select(AppLanguage value) async {
    writes.add(value);
    await gate?.future;
    if (ref.mounted) state = value;
  }
}

const _boundary = ValueKey('language-save-draft-evidence');
const _origin = ValueKey('language-save-draft-settings');
final _dialog = find.byKey(appLanguagePickerKey);

Finder _choice(AppLanguage language) =>
    find.byKey(ValueKey<String>('app-language-${language.preference}'));

Finder _save(String label) => find.descendant(
  of: _dialog,
  matching: find.widgetWithText(FilledButton, label),
);

Future<(_Language, GlobalKey<NavigatorState>)> _open(
  WidgetTester tester,
  AppLanguage initial, {
  required Size size,
  required double scale,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final preferences = _Language(initial);
  final navigator = GlobalKey<NavigatorState>();
  final theme =
      (initial == AppLanguage.arabic
              ? AppTheme.createLightTheme(null)
              : AppTheme.createPaletteTheme(AppTheme.oceanPalette))
          .copyWith(platform: TargetPlatform.iOS);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        localeProvider.overrideWith(() => preferences),
        storageServiceProvider.overrideWith(
          (_) => throw StateError('Live storage must not be accessed'),
        ),
      ],
      child: Consumer(
        builder: (context, ref, _) => MaterialApp(
          navigatorKey: navigator,
          locale: ref.watch(localeProvider).localeOverride,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          debugShowCheckedModeBanner: false,
          theme: theme,
          builder: (context, child) => RepaintBoundary(
            key: _boundary,
            child: MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
          ),
          home: Scaffold(
            key: _origin,
            body: Builder(
              builder: (context) => ListView(
                children: [AppLanguageSettingsTile(routeContext: context)],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(appLanguageTileKey).hitTestable());
  await tester.pumpAndSettle();
  expect(_dialog, findsOneWidget);
  return (preferences, navigator);
}

Future<void> _select(WidgetTester tester, AppLanguage language) async {
  final choice = _choice(language);
  await tester.ensureVisible(choice);
  await tester.pumpAndSettle();
  await tester.tap(choice.hitTestable());
  await tester.pumpAndSettle();
  expect(tester.widget<RadioListTile<AppLanguage>>(choice).selected, isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadArabicSurfaceFonts);

  for (final (initial, selection, size, scale, save, failed) in [
    (
      AppLanguage.arabic,
      AppLanguage.english,
      const Size(320, 460),
      2.2,
      'حفظ',
      'تعذّر حفظ اللغة. حاول مرة أخرى.',
    ),
    (
      AppLanguage.english,
      AppLanguage.arabic,
      const Size(840, 560),
      1.0,
      'Save',
      "Couldn't save the language. Try again.",
    ),
  ]) {
    testWidgets(
      'F10K-048 a refused language save keeps its ${initial.preference} draft',
      (tester) async {
        final (preferences, _) = await _open(
          tester,
          initial,
          size: size,
          scale: scale,
        );
        final route = ModalRoute.of(tester.element(find.byKey(_origin)));
        await _select(tester, selection);
        expect(preferences.writes, isEmpty);
        final gate = preferences.gate = Completer<void>();
        final action = tester.widget<FilledButton>(_save(save)).onPressed!;
        action();
        await tester.pumpAndSettle();

        final pendingVisible = _dialog.hitTestable().evaluate().isNotEmpty;
        expect(preferences.writes, [selection]);
        expect(preferences.current, initial);
        await captureArabicSurface(
          tester,
          _boundary,
          '${initial.preference}-pending',
        );

        gate.completeError(StateError('inert refused locale write'));
        await tester.pumpAndSettle();
        final failedVisible = _dialog.hitTestable().evaluate().isNotEmpty;
        final retained =
            failedVisible &&
            tester
                .widget<RadioListTile<AppLanguage>>(_choice(selection))
                .selected;
        debugPrint(
          'LANGUAGE_SAVE_DRAFT ${initial.preference} pending=$pendingVisible '
          'failed=$failedVisible retained=$retained attempts=${preferences.writes.length}',
        );
        await captureArabicSurface(
          tester,
          _boundary,
          '${initial.preference}-failed',
        );
        expect(
          [pendingVisible, failedVisible, retained],
          [true, true, true],
          reason: 'Failure should retain the selected language until the user retries or cancels.',
        );
        final status = find.descendant(
          of: _dialog,
          matching: find.text(failed),
        );
        expect(status.hitTestable(), findsOneWidget);
        expect(
          tester.getSemantics(status).flagsCollection.isLiveRegion,
          isTrue,
        );
        final scroll = find.descendant(
          of: _dialog,
          matching: find.byType(SingleChildScrollView),
        );
        final statusBounds = tester.getRect(status);
        final clip = tester.getRect(scroll);
        expect(statusBounds.top, greaterThanOrEqualTo(clip.top));
        expect(statusBounds.bottom, lessThanOrEqualTo(clip.bottom));
        expect(find.textContaining('inert refused'), findsNothing);
        expect(preferences.current, initial);

        preferences.gate = null;
        await tester.tap(_save(save).hitTestable());
        await tester.pumpAndSettle();
        expect(preferences.writes, [selection, selection]);
        expect(_dialog, findsNothing);
        expect(preferences.current, selection);
        expect(ModalRoute.of(tester.element(find.byKey(_origin))), same(route));
        expect(
          Directionality.of(tester.element(find.byKey(appLanguageTileKey))),
          selection == AppLanguage.arabic
              ? TextDirection.rtl
              : TextDirection.ltr,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('Language draft control: Cancel remains side-effect-free', (
    tester,
  ) async {
    final (preferences, _) = await _open(
      tester,
      AppLanguage.arabic,
      size: const Size(390, 760),
      scale: 1,
    );
    await _select(tester, AppLanguage.english);
    await captureArabicSurface(tester, _boundary, 'ar-normal-draft');
    await tester.tap(find.widgetWithText(TextButton, 'إلغاء').hitTestable());
    await tester.pumpAndSettle();
    expect(_dialog, findsNothing);
    expect(preferences.current, AppLanguage.arabic);
    expect(preferences.writes, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
