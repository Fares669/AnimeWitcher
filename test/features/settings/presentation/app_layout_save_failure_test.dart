import 'package:animewitcher/core/services/notification_service.dart';
import 'package:animewitcher/core/widgets/m3_toast_overlay.dart';

import 'dart:async';

import 'package:animewitcher/core/extensions/base_provider.dart';
import 'package:animewitcher/core/extensions/extension_manager.dart';
import 'package:animewitcher/core/navigation/app_layout_style.dart';
import 'package:animewitcher/core/providers/locale_provider.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/core/theme/theme_provider.dart';
import 'package:animewitcher/features/details/presentation/widgets/details_seasons_bar.dart'
    show SeasonsBarStyle, SeasonsBarStyleNotifier, seasonsBarStyleProvider;
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:animewitcher/shared/widgets/app_layout_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/memory_storage_service.dart';

class _LayoutStore extends MemoryStorageService {
  _LayoutStore() {
    settings[AppLayoutStyleNotifier.storageKey] = AppLayoutStyle.dock.name;
  }

  final gate = Completer<void>();
  final attempts = <String?>[];

  @override
  Future<void> setString(String key, String? value) async {
    if (key != AppLayoutStyleNotifier.storageKey) {
      throw StateError('Unexpected fixture write to $key');
    }
    attempts.add(value);
    await gate.future;
    await super.setString(key, value);
  }

  String? get saved => getString(AppLayoutStyleNotifier.storageKey);
}

class _NoCatalogs extends ExtensionManager {
  @override
  List<AnimeWitcherProvider> build() => const [];
}

class _Theme extends AppThemeStyleNotifier {
  @override
  AppThemeStyle build() => AppThemeStyle.dark;
}

class _Seasons extends SeasonsBarStyleNotifier {
  @override
  SeasonsBarStyle build() => SeasonsBarStyle.cards;
}

class _ArabicLocale extends LocaleNotifier {
  @override
  AppLanguage build() => AppLanguage.arabic;
}

class _EnglishLocale extends LocaleNotifier {
  @override
  AppLanguage build() => AppLanguage.english;
}

class _General extends GeneralSettingsNotifier {
  @override
  GeneralSettings build() => const GeneralSettings();
}

const _title = 'شكل التطبيق';
const _failure = 'طُبّق الشكل لهذه الجلسة فقط. تعذّر حفظه.';
const _failureEnglish =
    'Layout applied for this session only. Couldn’t save it.';
final _dialog = find.byType(AlertDialog);
final _apply = find.widgetWithText(FilledButton, 'تطبيق');
final _cancel = find.widgetWithText(TextButton, 'إلغاء');

Future<(_LayoutStore, ProviderContainer)> _open(
  WidgetTester t, {
  bool english = false,
}) async {
  t.view.physicalSize = const Size(1024, 840);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final store = _LayoutStore();
  final prefs = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(store),
      extensionManagerProvider.overrideWith(_NoCatalogs.new),
      appThemeStyleProvider.overrideWith(_Theme.new),
      seasonsBarStyleProvider.overrideWith(_Seasons.new),
      generalSettingsProvider.overrideWith(_General.new),
      localeProvider.overrideWith(
        english ? _EnglishLocale.new : _ArabicLocale.new,
      ),
    ],
  );
  addTearDown(prefs.dispose);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: prefs,
      child: MaterialApp(
        locale: Locale(english ? 'en' : 'ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (_, child) => M3ToastOverlay(child: child!),
        home: Consumer(
          builder: (context, ref, _) => Scaffold(
            body: ListView(
              children: [
                SettingsScreen.buildSection(context, ref, SettingsSection.home),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  await _openPicker(
    t,
    AppLayoutStyle.topBar,
    openerTitle: english ? 'App layout' : _title,
  );
  expect(t.takeException(), isNull);
  return (store, prefs);
}

Future<void> _openPicker(
  WidgetTester t,
  AppLayoutStyle choice, {
  String openerTitle = _title,
}) async {
  final opener = find.text(openerTitle);
  await t.ensureVisible(opener);
  await t.pumpAndSettle();
  await t.tap(opener.hitTestable());
  await t.pumpAndSettle();
  expect(_dialog, findsOneWidget);
  final card = find.byWidgetPredicate(
    (widget) => widget is AppLayoutOptionCard && widget.style == choice,
  );
  await t.ensureVisible(card);
  await t.pumpAndSettle();
  await t.tap(card.hitTestable());
  await t.pumpAndSettle();
  expect(t.widget<AppLayoutOptionCard>(card).selected, isTrue);
}

void main() {
  testWidgets(
    'F10K-044 rejected layout save reports session-only application',
    (t) async {
      final (store, prefs) = await _open(t);
      expect(store.attempts, isEmpty);
      expect(prefs.read(appLayoutStyleProvider), AppLayoutStyle.dock);

      await t.tap(_apply.hitTestable());
      await t.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(prefs.read(appLayoutStyleProvider), AppLayoutStyle.topBar);
      expect(store.saved, AppLayoutStyle.dock.name);
      expect(store.attempts, [AppLayoutStyle.topBar.name]);
      expect(find.text(_failure), findsNothing);

      store.gate.completeError(
        StateError('fake asynchronous layout rejection'),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.widgetWithText(M3ToastOverlay, _failure), findsOneWidget);
      expect(prefs.read(appLayoutStyleProvider), AppLayoutStyle.topBar);
      expect(store.saved, AppLayoutStyle.dock.name);
      expect(store.attempts, [AppLayoutStyle.topBar.name]);
    },
  );

  testWidgets('layout save warning follows the current app locale', (t) async {
    final (store, prefs) = await _open(t, english: true);
    final apply = find.descendant(
      of: _dialog,
      matching: find.widgetWithText(FilledButton, 'Apply'),
    );
    expect(apply.hitTestable(), findsOneWidget);
    await t.tap(apply.hitTestable());
    await t.pumpAndSettle();
    store.gate.completeError(StateError('fake asynchronous layout rejection'));
    await t.pumpAndSettle();

    expect(
      find.widgetWithText(M3ToastOverlay, _failureEnglish),
      findsOneWidget,
    );
    expect(find.text(_failure), findsNothing);
    expect(prefs.read(appLayoutStyleProvider), AppLayoutStyle.topBar);
    expect(store.saved, AppLayoutStyle.dock.name);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'late rejection after leaving Settings cannot show a stale warning',
    (t) async {
      final (store, prefs) = await _open(t);
      await t.tap(_apply.hitTestable());
      await t.pumpAndSettle();
      expect(prefs.read(appLayoutStyleProvider), AppLayoutStyle.topBar);
      await t.pumpWidget(const SizedBox.shrink());
      store.gate.completeError(
        StateError('fake asynchronous layout rejection'),
      );
      await t.pumpAndSettle();

      expect(prefs.read(notificationServiceProvider).toasts, isEmpty);
      expect(t.takeException(), isNull);
      expect(prefs.read(appLayoutStyleProvider), AppLayoutStyle.topBar);
    },
  );

  testWidgets('startup selection stays best effort on a delayed save failure', (
    t,
  ) async {
    final store = _LayoutStore();
    final prefs = ProviderContainer(
      overrides: [storageServiceProvider.overrideWithValue(store)],
    );
    addTearDown(prefs.dispose);
    prefs.read(appLayoutStyleProvider.notifier).select(AppLayoutStyle.sideRail);
    expect(prefs.read(appLayoutStyleProvider), AppLayoutStyle.sideRail);
    store.gate.completeError(StateError('fake startup layout rejection'));
    await t.pump();

    expect(prefs.read(appLayoutStyleProvider), AppLayoutStyle.sideRail);
    expect(store.saved, AppLayoutStyle.dock.name);
    expect(store.attempts, [AppLayoutStyle.sideRail.name]);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'layout Cancel and successful delayed Apply retain their ordinary behavior',
    (t) async {
      final (store, prefs) = await _open(t);
      await t.tap(_cancel.hitTestable());
      await t.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(store.attempts, isEmpty);
      expect(prefs.read(appLayoutStyleProvider), AppLayoutStyle.dock);
      await _openPicker(t, AppLayoutStyle.sideRail);

      await t.tap(_apply.hitTestable());
      await t.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(prefs.read(appLayoutStyleProvider), AppLayoutStyle.sideRail);
      expect(store.saved, AppLayoutStyle.dock.name);
      expect(store.attempts, [AppLayoutStyle.sideRail.name]);

      store.gate.complete();
      await t.pumpAndSettle();
      expect(store.saved, AppLayoutStyle.sideRail.name);
      expect(find.text(_failure), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
}
