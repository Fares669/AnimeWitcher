import 'dart:async';

import 'package:animewitcher/core/storage/storage_service.dart';
import 'package:animewitcher/features/settings/presentation/general_settings_provider.dart';
import 'package:animewitcher/features/settings/presentation/settings_screen.dart';
import 'package:animewitcher/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart' show Box;

import 'settings_navigation.dart';

const _storedKey = 'cinematic_anime_details';
const _rowKey = ValueKey('settings-cinematic-anime-details');
const _arabicTitle = 'تصميم سينمائي لصفحات الأنمي';
const _englishTitle = 'Cinematic anime pages';

final class _SettingsBox extends Fake implements Box<dynamic> {
  final storedValues = <String, Object?>{};
  final writes = <Object?>[];
  Completer<void>? nextWrite;
  bool failNextWrite = false;

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      storedValues.containsKey(key) ? storedValues[key] : defaultValue;

  @override
  Future<void> put(dynamic key, dynamic value) async {
    if (key == _storedKey) {
      writes.add(value);
      final pending = nextWrite;
      nextWrite = null;
      if (pending != null) await pending.future;
      if (failNextWrite) {
        failNextWrite = false;
        throw StateError('Settings store is temporarily unavailable');
      }
    }
    storedValues[key as String] = value;
  }
}

ProviderContainer _container(_SettingsBox box) {
  final storage = StorageService()..debugBindSettingsBox(box);
  final container = ProviderContainer(
    overrides: [storageServiceProvider.overrideWithValue(storage)],
  );
  addTearDown(container.dispose);
  return container;
}

bool _enabled(ProviderContainer container) =>
    container.read(generalSettingsProvider).cinematicAnimeDetails;

Future<void> _showAppearance(
  WidgetTester tester,
  ProviderContainer container,
  Locale locale,
) async {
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
  await openSettingsSection(tester, SettingsSection.appearance);
  await tester.ensureVisible(find.byKey(_rowKey));
  await tester.pumpAndSettle();
}

Finder _toggle() => find.descendant(
  of: find.byKey(_rowKey),
  matching: find.byType(Switch),
);

void main() {
  test(
    'old installations and malformed preferences keep the original pages',
    () {
      final empty = _SettingsBox();
      final malformed = _SettingsBox()..storedValues[_storedKey] = 'true';
      expect(_enabled(_container(empty)), isFalse);
      expect(_enabled(_container(malformed)), isFalse);
      expect(empty.writes, isEmpty);
      expect(malformed.writes, isEmpty);
    },
  );

  test('overlapping saves are applied in request order', () async {
    final gate = Completer<void>();
    final box = _SettingsBox()..nextWrite = gate;
    final container = _container(box);
    final notifier = container.read(generalSettingsProvider.notifier);
    final enable = notifier.setCinematicAnimeDetails(true);
    final disable = notifier.setCinematicAnimeDetails(false);
    await Future<void>.delayed(Duration.zero);
    expect(box.writes, [true]);
    expect(_enabled(container), isFalse);

    gate.complete();
    await Future.wait([enable, disable]);
    expect(box.writes, [true, false]);
    expect(_enabled(_container(box)), isFalse);
  });

  testWidgets('Arabic appearance switch enables and restores the old layout', (
    tester,
  ) async {
    final box = _SettingsBox();
    final container = _container(box);
    await _showAppearance(tester, container, const Locale('ar'));

    final title = find.text(_arabicTitle);
    expect(title.hitTestable(), findsOneWidget);
    expect(Directionality.of(tester.element(title)), TextDirection.rtl);
    expect(tester.widget<Switch>(_toggle()).value, isFalse);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(_toggle()).value, isTrue);
    expect(_enabled(container), isTrue);
    expect(_enabled(_container(box)), isTrue);

    await tester.tap(_toggle());
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(_toggle()).value, isFalse);
    expect(_enabled(container), isFalse);
    expect(_enabled(_container(box)), isFalse);
    expect(box.writes, [true, false]);
  });

  testWidgets('English appearance toggle reports a failed save and can retry', (
    tester,
  ) async {
    final box = _SettingsBox()..failNextWrite = true;
    final container = _container(box);
    await _showAppearance(tester, container, const Locale('en'));

    expect(find.text(_englishTitle).hitTestable(), findsOneWidget);
    await tester.tap(_toggle());
    await tester.pumpAndSettle();
    expect(find.text('Could not save. Try again.'), findsOneWidget);
    expect(tester.widget<Switch>(_toggle()).value, isFalse);
    expect(_enabled(container), isFalse);
    expect(box.storedValues.containsKey(_storedKey), isFalse);

    await tester.ensureVisible(_toggle());
    await tester.pumpAndSettle();
    await tester.tap(_toggle());
    await tester.pumpAndSettle();
    expect(find.text('Could not save. Try again.'), findsNothing);
    expect(tester.widget<Switch>(_toggle()).value, isTrue);
    expect(_enabled(_container(box)), isTrue);
  });
}
