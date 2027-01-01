import 'dart:async';

import 'package:animewitcher/core/services/anime_clear_logo_candidates.dart';
import 'package:animewitcher/core/services/anime_logo_settings.dart';
import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart' show Box;

import 'settings_navigation.dart';

const _storedOrder = 'anime_clear_logo_source_order';
const _tmdbInput = 'fixture-tmdb-read-key';
const _tvdbInput = 'fixture-tvdb-project-key';
const _pinInput = 'fixture-subscriber-pin';

final class _SettingsBox extends Fake implements Box<dynamic> {
  final settingsValues = <String, Object?>{};

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      settingsValues.containsKey(key) ? settingsValues[key] : defaultValue;

  @override
  Future<void> put(dynamic key, dynamic value) async {
    settingsValues[key as String] = value;
  }
}

final class _Secure implements AnimeLogoCredentialStore {
  final values = <String, String>{};
  Completer<void>? nextWrite;
  bool cannotRead = false;
  bool cannotWrite = false;

  @override
  Future<String?> read(String key) async {
    if (cannotRead) throw StateError('Local secure storage read failed');
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    final gate = nextWrite;
    nextWrite = null;
    if (gate != null) await gate.future;
    if (cannotWrite) throw StateError(value);
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

ProviderContainer _container(_SettingsBox box, _Secure secure) {
  final storage = StorageService()..debugBindSettingsBox(box);
  final container = ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(storage),
      animeLogoCredentialStoreProvider.overrideWithValue(secure),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

Future<void> _showSettings(
  WidgetTester tester,
  ProviderContainer container,
  SettingsSection section, {
  Locale locale = const Locale('en'),
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: const SettingsScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await openSettingsSection(tester, section);
  await tester.pumpAndSettle();
}

Future<void> _openRow(WidgetTester tester, String key) async {
  final row = find.byKey(ValueKey(key));
  await tester.ensureVisible(row);
  await tester.pumpAndSettle();
  await tester.tap(row.hitTestable());
  await tester.pumpAndSettle();
}

void main() {
  test(
    'missing and malformed order retain the full default without writing',
    () async {
      for (final raw in [
        null,
        3,
        'tmdb,tmdb,tvdb',
        'cinemeta,unknown,tvdb',
        'tvdb',
      ]) {
        final box = _SettingsBox();
        if (raw != null) box.settingsValues[_storedOrder] = raw;
        final secure = _Secure();
        final settings = await _container(
          box,
          secure,
        ).read(animeLogoSettingsProvider.future);
        expect(settings.order, defaultAnimeLogoSourceOrder);
        expect(settings.hasCredential(AnimeLogoSource.tmdb), isFalse);
        expect(settings.hasCredential(AnimeLogoSource.tvdb), isFalse);
        expect(settings.hasCredential(AnimeLogoSource.cinemeta), isTrue);
        expect(box.settingsValues[_storedOrder], raw);
        expect(secure.values, isEmpty);
      }
    },
  );

  test('missing storage scope and secure backend still permit Cinemeta', () async {
    final secure = _Secure()..cannotRead = true;
    final container = ProviderContainer(
      overrides: [
        storageServiceProvider.overrideWith(
          (_) => throw StateError('Storage not initialized'),
        ),
        animeLogoCredentialStoreProvider.overrideWithValue(secure),
      ],
    );
    addTearDown(container.dispose);
    final subscription = container.listen(
      animeClearLogoPlanProvider,
      (_, _) {},
    );
    addTearDown(subscription.close);
    final settings = await container.read(animeLogoSettingsProvider.future);
    expect(settings.order, defaultAnimeLogoSourceOrder);
    expect(settings.secureStorageUnavailable, isTrue);
    expect(settings.tmdbCredential, isNull);
    expect(settings.tvdbApiKey, isNull);
    expect(settings.tvdbPin, isNull);
    final plan = container.read(animeClearLogoPlanProvider);
    expect(plan.pending, isFalse);
    expect(plan.sources, [AnimeLogoSource.cinemeta]);
    expect(plan.usesExternalSources, isFalse);
    expect(secure.values, isEmpty);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(animeLogoSettingsProvider).requireValue, same(settings));
    expect(container.read(animeClearLogoPlanProvider).revision, same(plan.revision));
  });

  test(
    'secure writes and reorder publish sequentially without losing changes',
    () async {
      final box = _SettingsBox();
      final secure = _Secure();
      final container = _container(box, secure);
      await container.read(animeLogoSettingsProvider.future);
      final notifier = container.read(animeLogoSettingsProvider.notifier);
      final gate = Completer<void>();
      secure.nextWrite = gate;
      final key = notifier.setTmdbCredential('Bearer $_tmdbInput');
      final reorder = notifier.setOrder(const [
        AnimeLogoSource.cinemeta,
        AnimeLogoSource.tvdb,
        AnimeLogoSource.tmdb,
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(animeLogoSettingsProvider).requireValue.tmdbCredential,
        isNull,
      );
      expect(box.settingsValues, isEmpty);
      gate.complete();
      await Future.wait([key, reorder]);
      final saved = await _container(
        box,
        secure,
      ).read(animeLogoSettingsProvider.future);
      expect(saved.order, [
        AnimeLogoSource.cinemeta,
        AnimeLogoSource.tvdb,
        AnimeLogoSource.tmdb,
      ]);
      expect(saved.tmdbCredential, _tmdbInput);
      expect(saved.toString(), isNot(contains(_tmdbInput)));
      expect(box.settingsValues, {_storedOrder: 'cinemeta,tvdb,tmdb'});
      expect(secure.values.values, [_tmdbInput]);
    },
  );

  test(
    'unavailable secure storage degrades without leaking or writing secrets',
    () async {
      final box = _SettingsBox();
      final secure = _Secure()
        ..cannotRead = true
        ..cannotWrite = true;
      final container = _container(box, secure);
      final fallback = await container.read(animeLogoSettingsProvider.future);
      expect(fallback.secureStorageUnavailable, isTrue);
      expect(fallback.tmdbCredential, isNull);
      expect(fallback.tvdbApiKey, isNull);
      await expectLater(
        container
            .read(animeLogoSettingsProvider.notifier)
            .setTmdbCredential(_tmdbInput),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'Secure storage is unavailable',
          ),
        ),
      );
      expect(secure.values, isEmpty);
      expect(box.settingsValues, isEmpty);
      expect(
        container.read(animeLogoSettingsProvider).requireValue,
        same(fallback),
      );
    },
  );

  testWidgets(
    'actual Posters and images route saves masked keys and removes TVDB PIN with key',
    (tester) async {
      final box = _SettingsBox();
      final secure = _Secure();
      final container = _container(box, secure);
      await _showSettings(tester, container, SettingsSection.images);
      const inputKey = ValueKey('anime-logo-api-key-input');
      const pinKey = ValueKey('anime-logo-tvdb-pin-input');
      const saveKey = ValueKey('anime-logo-save-key');

      await _openRow(tester, 'anime-logo-tmdb-settings');
      final tmdb = tester.widget<TextField>(find.byKey(inputKey));
      expect(tmdb.obscureText, isTrue);
      expect(tmdb.autocorrect, isFalse);
      expect(tmdb.enableSuggestions, isFalse);
      expect(
        tester.widget<FilledButton>(find.byKey(saveKey)).onPressed,
        isNull,
      );
      await tester.enterText(find.byKey(inputKey), _tmdbInput);
      // enterText dispatches the change; the button's enabled state changes
      // on the next frame, just as on a physical device.
      await tester.pump();
      final save = find.byKey(saveKey);
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
      expect(save.hitTestable(), findsOneWidget);
      final write = Completer<void>();
      secure.nextWrite = write;
      await tester.tap(save);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('anime-logo-credential-dialog')),
        findsOneWidget,
      );
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      expect(secure.values, isEmpty);
      expect(
        container.read(animeLogoSettingsProvider).requireValue.tmdbCredential,
        isNull,
      );
      write.complete();
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('anime-logo-credential-dialog')),
        findsNothing,
      );
      expect(
        container.read(animeLogoSettingsProvider).requireValue.tmdbCredential,
        _tmdbInput,
      );

      await _openRow(tester, 'anime-logo-tmdb-settings');
      expect(
        tester.widget<TextField>(find.byKey(inputKey)).controller!.text,
        isEmpty,
      );
      await tester.tap(find.text('Cancel').hitTestable().last);
      await tester.pumpAndSettle();

      await _openRow(tester, 'anime-logo-tvdb-settings');
      expect(tester.widget<TextField>(find.byKey(pinKey)).obscureText, isTrue);
      await tester.enterText(find.byKey(inputKey), _tvdbInput);
      await tester.enterText(find.byKey(pinKey), _pinInput);
      await tester.pump();
      expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
      expect(save.hitTestable(), findsOneWidget);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('anime-logo-credential-dialog')),
        findsNothing,
      );
      var saved = await _container(
        box,
        secure,
      ).read(animeLogoSettingsProvider.future);
      expect(saved.tvdbApiKey, _tvdbInput);
      expect(saved.tvdbPin, _pinInput);
      expect(box.settingsValues, isEmpty);

      await _openRow(tester, 'anime-logo-tvdb-settings');
      expect(
        tester.widget<TextField>(find.byKey(pinKey)).controller!.text,
        isEmpty,
      );
      final remove = find.byKey(const ValueKey('anime-logo-remove-key'));
      await tester.ensureVisible(remove);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      saved = await _container(
        box,
        secure,
      ).read(animeLogoSettingsProvider.future);
      expect(saved.tvdbApiKey, isNull);
      expect(saved.tvdbPin, isNull);
      expect(saved.tmdbCredential, _tmdbInput);
      expect(secure.values.values, [_tmdbInput]);
      expect(box.settingsValues, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Arabic user can reorder logo sources and save from the real settings pane',
    (tester) async {
      final box = _SettingsBox();
      final secure = _Secure();
      final container = _container(box, secure);
      await _showSettings(
        tester,
        container,
        SettingsSection.images,
        locale: const Locale('ar'),
      );
      await _openRow(tester, 'anime-logo-priority-settings');
      final origin = find.byTooltip('ترتيب Cinemeta');
      final rows = find.byType(ReorderableListView);
      expect(rows, findsOneWidget);
      expect(Directionality.of(tester.element(origin)), TextDirection.rtl);
      expect(
        find.ancestor(
          of: origin,
          matching: find.byType(ReorderableDragStartListener),
        ),
        findsOneWidget,
      );
      await tester.tap(origin);
      await tester.pumpAndSettle();
      await tester.tap(find.text('نقل لأعلى'));
      await tester.pumpAndSettle();
      expect(box.settingsValues, isEmpty);
      await tester.tap(
        find.widgetWithText(FilledButton, 'حفظ').hitTestable().last,
      );
      await tester.pumpAndSettle();
      expect(box.settingsValues, {_storedOrder: 'tmdb,cinemeta,tvdb'});
      final saved = await _container(
        box,
        secure,
      ).read(animeLogoSettingsProvider.future);
      expect(saved.order, [
        AnimeLogoSource.tmdb,
        AnimeLogoSource.cinemeta,
        AnimeLogoSource.tvdb,
      ]);
      expect(secure.values, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'About credits show official bundled TMDB logo and source attribution',
    (tester) async {
      final container = _container(_SettingsBox(), _Secure());
      await _showSettings(tester, container, SettingsSection.about);
      await _openRow(tester, 'anime-logo-credits-settings');
      final dialog = find.byKey(const ValueKey('anime-logo-credits-dialog'));
      expect(dialog, findsOneWidget);
      expect(
        find.descendant(of: dialog, matching: find.byType(SvgPicture)),
        findsOneWidget,
      );
      expect(
        find.text(
          'This product uses the TMDB API but is not endorsed or certified by TMDB.',
        ),
        findsOneWidget,
      );
      expect(find.text('Artwork provided by TheTVDB'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
